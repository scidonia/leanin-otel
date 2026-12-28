import Grpc
import GrpcLeanin.Error
import GrpcLeanin.Channel
import GrpcLeanin.Call
import GrpcLeanin.Unary
import TransportLeanin.Client
import LeanIn.Runtime.Basic
import LeanIn.Runtime.Clock
import LeanIn.Task.Basic
import LeanIn.Task.Error
import LeanIn.Sched.Executor

/-!
Loopback cleartext h2c unary smoke check for the optional `leanin-otel-otlp` package.

The executable starts a stdlib-only Go cleartext HTTP/2 peer under `tests/peer`, runs an echo call
and a zero-byte-response call through `GrpcLeanin.unary` over an explicit `.cleartext` channel,
prints `PASS SMOKE-ECHO` / `PASS SMOKE-EMPTY` or `FAIL <row>: detail`, and exits nonzero when a
row fails or its peer cannot start. All traffic stays on `127.0.0.1`.
-/

namespace GrpcSmoke

open GrpcLeanin

private def echoPath : String := "/leanin.otel.grpc.smoke.Smoke/Echo"

private def emptyPath : String := "/leanin.otel.grpc.smoke.Smoke/Empty"

/-! ## Row result monad -/

private structure RowState (α : Type) where
  run : LeanIn.Task.Async (Except String α)

private instance : Monad RowState where
  pure value := ⟨pure (.ok value)⟩
  bind action next := ⟨⟨fun k ctx =>
    action.run.step (fun result ctx' =>
      match result with
      | .ok value => (next value).run.step k ctx'
      | .error detail => k (.error detail) ctx') ctx⟩⟩

private instance : MonadExcept String RowState where
  throw detail := ⟨pure (.error detail)⟩
  tryCatch action handler := ⟨⟨fun k ctx =>
    action.run.step (fun result ctx' =>
      match result with
      | .ok value => k (.ok value) ctx'
      | .error detail => (handler detail).run.step k ctx') ctx⟩⟩

private def ioAsync {α : Type} (action : IO α) : LeanIn.Task.Async α :=
  LeanIn.Task.Async.ofIO action

private def ensure (condition : Bool) (detail : String) : RowState Unit :=
  if condition then pure () else throw detail

private def liftRowIO {α : Type} (action : IO α) : RowState α :=
  ⟨⟨fun k ctx => do
    let value ← action
    k (.ok value) ctx⟩⟩

/-- Lift an action whose failure is a typed `GrpcLeanin.Error`, keeping the `Except` as a value. -/
private def liftRaw {α : Type} (action : LeanIn.Task.Async (Except GrpcLeanin.Error α)) :
    RowState (Except GrpcLeanin.Error α) :=
  ⟨⟨fun k ctx => action.step (fun result ctx' => k (.ok result) ctx') ctx⟩⟩

/-! ## Diagnostics -/

private def bytesEq (a b : ByteArray) : Bool :=
  a.toList == b.toList

private def bytesOfList (xs : List UInt8) : ByteArray :=
  xs.foldl (fun acc byte => acc.push byte) ByteArray.empty

private def showError (error : GrpcLeanin.Error) : String :=
  s!"code {reprStr (GrpcLeanin.Error.code error)} message {reprStr (GrpcLeanin.Error.message error)} error {reprStr error}"

/-! ## Fixture process -/

private abbrev PeerChild := IO.Process.Child
  { stdin := .piped, stdout := .piped, stderr := .inherit }

private structure Peer where
  child : PeerChild
  addr : String
  tempDir : System.FilePath

private inductive WatchOutcome (α : Type) where
  | value (value : α)
  | failure (detail : String)

private def withWatchdog {α : Type} (ms : UInt32) (label : String) (action : IO α) :
    IO α := do
  let promise ← IO.Promise.new (α := Option (WatchOutcome α))
  let _worker ← IO.asTask (do
    try
      let value ← action
      promise.resolve (some (.value value))
    catch error =>
      promise.resolve (some (.failure (toString error)))) _root_.Task.Priority.dedicated
  let _timer ← IO.asTask (do
    IO.sleep ms
    promise.resolve (some (.failure s!"watchdog timeout: {label} after {ms} ms")))
    _root_.Task.Priority.dedicated
  match ← IO.wait promise.result? with
  | some (some (.value value)) => pure value
  | some (some (.failure detail)) => throw (IO.userError detail)
  | _ => throw (IO.userError s!"watchdog: {label} resolved without an outcome")

private def readLineFrom (handle : IO.FS.Handle) (limit : Nat) : IO String := do
  let mut bytes : Array UInt8 := #[]
  let mut go := true
  while go && bytes.size < limit do
    let chunk ← handle.read 1
    if chunk.size == 0 then
      go := false
    else if chunk.get! 0 == 10 then
      go := false
    else
      bytes := bytes.push (chunk.get! 0)
  pure (String.fromUTF8? (ByteArray.mk bytes) |>.getD "")

private def takeUntilQuote (text : String) : String :=
  String.ofList (text.toList.takeWhile fun c => c != '"')

private def jsonStringField (line field : String) : Option String :=
  let key := "\"" ++ field ++ "\":\""
  match line.splitOn key with
  | [] => none
  | [_] => none
  | _ :: rest =>
      let tail := String.intercalate key rest
      let value := takeUntilQuote tail
      if value.isEmpty then none else some value

private def parseCleartextReady (line : String) : Option String :=
  jsonStringField line "addr"

/-- The cleartext peer wrapper keeps a FIFO as the peer's stdin. The wrapper reads one control line
from its own stdin; on teardown it closes the FIFO write end, which gives the peer a clean stdin EOF
before the wrapper waits for it. -/
private def cleartextPeerScript : String :=
  "set -e\n" ++
  "fifo=\"$1/peer-stdin.fifo\"\n" ++
  "mkfifo \"$fifo\"\n" ++
  "go run -C \"$2/tests/peer\" . < \"$fifo\" 3>&- &\n" ++
  "pid=$!\n" ++
  "exec 3>\"$fifo\"\n" ++
  "read -r _ || true\n" ++
  "exec 3>&-\n" ++
  "wait $pid\n"

private def startCleartextPeer : IO Peer := do
  let tempDir ← IO.FS.createTempDir
  let root ← IO.currentDir
  let child ←
    try
      IO.Process.spawn {
        cmd := "bash"
        args := #["-c", cleartextPeerScript, "_", tempDir.toString, root.toString]
        cwd := some root
        env := #[
          ("GOPROXY", some "off"),
          ("GOSUMDB", some "off"),
          ("GOWORK", some "off"),
          ("GOTOOLCHAIN", some "local") ]
        inheritEnv := true
        stdin := .piped
        stdout := .piped
        stderr := .inherit }
    catch error => do
      try IO.FS.removeDirAll tempDir catch _ => pure ()
      throw (IO.userError s!"could not start cleartext peer: {error}")
  let line ←
    try withWatchdog 30000 "cleartext peer ready line" (readLineFrom child.stdout 8192)
    catch error => do
      try child.kill catch _ => pure ()
      try let _ ← child.wait catch _ => pure ()
      try IO.FS.removeDirAll tempDir catch _ => pure ()
      throw error
  let text := line.trimAscii.toString
  match parseCleartextReady text with
  | some addr => pure { child := child, addr := addr, tempDir := tempDir }
  | none => do
      try child.kill catch _ => pure ()
      try let _ ← child.wait catch _ => pure ()
      try IO.FS.removeDirAll tempDir catch _ => pure ()
      throw (IO.userError s!"cleartext peer printed no valid ready line: {reprStr text}")

private def stopPeerProcess (peer : Peer) : IO Unit := do
  try
    peer.child.stdin.putStr "stop\n"
    peer.child.stdin.flush
  catch _ => pure ()
  let finished ← IO.Promise.new (α := Option Bool)
  let _waiter ← IO.asTask (do
    try
      let _ ← peer.child.wait
      finished.resolve (some true)
    catch _ =>
      finished.resolve (some true)) _root_.Task.Priority.dedicated
  let _timer ← IO.asTask (do
    IO.sleep 5000
    finished.resolve (some false)) _root_.Task.Priority.dedicated
  let done ← match ← IO.wait finished.result? with
    | some (some finished) => pure finished
    | _ => pure false
  if !done then
    try peer.child.kill catch _ => pure ()
    try let _ ← peer.child.wait catch _ => pure ()

private def stopPeer (peer : Peer) : IO Unit := do
  stopPeerProcess peer
  try IO.FS.removeDirAll peer.tempDir catch _ => pure ()

private def withCleartextPeer (action : Peer → IO (Except String Unit)) :
    IO (Except String Unit) := do
  let started ←
    try
      let peer ← startCleartextPeer
      pure (Except.ok peer)
    catch error =>
      pure (.error s!"peer setup failed: {error}")
  match started with
  | .error detail => pure (.error detail)
  | .ok peer =>
      let result ←
        try action peer
        catch error => pure (.error s!"exception: {error}")
      stopPeer peer
      pure result

/-! ## Worker-lane helpers -/

private def pinnedAction {α : Type} (action : LeanIn.Task.Async α) : LeanIn.Runtime.Pinned α :=
  LeanIn.Runtime.Pinned.awaitShared
    (LeanIn.Runtime.Shared.ofEAsync (LeanIn.Task.EAsync.ofAsync action))

private def callOnWorker {cap : Nat} {α : Type} (e : LeanIn.Runtime.Executor cap) (worker : Nat)
    (action : LeanIn.Task.Async α) : LeanIn.Task.Async (Except String α) := do
  match ← LeanIn.Runtime.Pinned.startOn e worker (pinnedAction action) with
  | .error refusal => pure (.error s!"Pinned.startOn {worker} refused: {reprStr refusal}")
  | .ok entry =>
      match ← LeanIn.Runtime.PinnedEntry.await entry with
      | .completed value => pure (.ok value)
      | .failed cause => pure (.error s!"the pinned entry failed: {cause}")
      | .cancelled cause => pure (.error s!"the pinned entry was cancelled: {cause}")
      | .laneStopped => pure (.error "the pinned entry settled laneStopped")

private def callRow {cap : Nat} {α : Type} (e : LeanIn.Runtime.Executor cap) (worker : Nat)
    (action : LeanIn.Task.Async α) : RowState α :=
  ⟨callOnWorker e worker action⟩

private def newChannelWith {cap : Nat} (e : LeanIn.Runtime.Executor cap) (worker : Nat)
    (config : GrpcLeanin.ChannelConfig) : RowState GrpcLeanin.Channel := do
  let hooks ← liftRowIO LeanIn.Runtime.Hooks.new
  let hc ← liftRowIO LeanIn.Runtime.HarnessClock.new
  let clock := LeanIn.Runtime.HarnessClock.clockWithWake hc (LeanIn.Runtime.sharedPush e)
  let controls ← liftRowIO (TransportLeanin.Controls.withoutStop hooks clock)
  let result ← callRow e worker
    (ioAsync (GrpcLeanin.Channel.new e config clock (pure controls)))
  match result with
  | .ok channel => pure channel
  | .error error => throw s!"Channel.new failed: {showError error}"

private def runWithExecutorN (workers : Nat)
    (program : LeanIn.Runtime.Executor 256 → RowState (Option GrpcLeanin.Channel)) :
    IO (Except String Unit) := do
  let e ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 workers
  let (_, result) ← LeanIn.Runtime.runCarriers e workers (program e).run
  match result with
  | .error detail => pure (.error detail)
  | .ok channel? =>
      match channel? with
      | none => pure (.ok ())
      | some channel =>
          match ← GrpcLeanin.Channel.close channel with
          | none => pure (.ok ())
          | some error => pure (.error s!"Channel.close returned error: {showError error}")

/-! ## Rows -/

private def rowEcho : IO (Except String Unit) := withCleartextPeer fun peer => do
  runWithExecutorN 1 fun e => do
    let channel ← newChannelWith e 0
      { authority := peer.addr, security := .cleartext }
    let payload := bytesOfList [0x0a, 0x02, 0x68, 0x69]
    let result ← liftRaw (GrpcLeanin.unary channel echoPath payload {})
    match result with
    | .ok response => do
        ensure (response.info.status.code == .ok)
          s!"expected status ok, got {reprStr response.info.status.code}"
        ensure (!response.info.trailersOnly)
          "OK unary response was marked trailers-only"
        ensure (bytesEq response.payload payload)
          "echoed payload differs from the request payload"
        pure (some channel)
    | .error error => throw s!"expected OK unary result over h2c, got {showError error}"

private def rowEmpty : IO (Except String Unit) := withCleartextPeer fun peer => do
  runWithExecutorN 1 fun e => do
    let channel ← newChannelWith e 0
      { authority := peer.addr, security := .cleartext }
    let payload := bytesOfList [0x0a, 0x01, 0x7a]
    let result ← liftRaw (GrpcLeanin.unary channel emptyPath payload {})
    match result with
    | .ok response => do
        ensure (response.info.status.code == .ok)
          s!"expected status ok for zero-byte response message, got {reprStr response.info.status.code}"
        ensure (!response.info.trailersOnly)
          "OK zero-byte response was marked trailers-only"
        ensure (response.payload.size == 0)
          s!"expected empty response payload, got {response.payload.size} bytes"
        ensure (bytesEq response.payload ByteArray.empty)
          "zero-byte response payload is not byte-equal to empty"
        pure (some channel)
    | .error error =>
        throw s!"expected OK unary result with zero-byte message, got {showError error}"

/-! ## Reporting and entry point -/

private def reportRow (id : String) (result : Except String Unit) : IO Bool := do
  match result with
  | .ok () =>
      IO.println s!"PASS {id}"
      pure true
  | .error detail =>
      IO.println s!"FAIL {id}: {detail}"
      pure false

private def runRow (id : String) (action : IO (Except String Unit)) : IO Bool := do
  let result ←
    try action
    catch error => pure (.error s!"exception: {error}")
  reportRow id result

def main : IO UInt32 := do
  let failureCount ← IO.mkRef (0 : Nat)
  let report (id : String) (action : IO (Except String Unit)) : IO Unit := do
    let ok ← runRow id action
    if !ok then failureCount.modify (· + 1)
  report "SMOKE-ECHO" rowEcho
  report "SMOKE-EMPTY" rowEmpty
  let failures ← failureCount.get
  if failures == 0 then
    pure 0
  else
    pure 1

end GrpcSmoke

def main : IO UInt32 := GrpcSmoke.main
