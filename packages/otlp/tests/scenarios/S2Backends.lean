import Otel.Config
import Otel.Export
import Otel.Export.Backend
import Otel.Install
import Otel.Otlp.Backends
import Otel.Otlp.Protobuf
import Otel.Resource
import Lean.Data.Json
import Grpc
import GrpcLeanin.Error
import GrpcLeanin.Channel
import GrpcLeanin.Call
import GrpcLeanin.Unary
import TransportLeanin.Client
import TransportLeanin.Config
import LeanIn.Runtime.Basic
import LeanIn.Runtime.Clock
import LeanIn.Task.Basic
import LeanIn.Task.Error
import LeanIn.Sched.Executor

/-!
Loopback behavior contract `SELECT1` for `Otel.Otlp.backends` protocol selection through one
shared environment configuration.

The executable starts a loopback Go `otlp-peer` and a loopback Python plain-HTTP peer, then for
each shared-config environment list (`http/json`, `http/protobuf`, `grpc`) parses via
`Otel.Config.parse`, installs with `Options.otlpBackends := Otel.Otlp.backends`, emits one
deterministic trace span, flushes, and checks the corresponding peer's captured request and
control state plus the install warnings and active traces signal. It prints `PASS SELECT1` and
exits 0 when every relation holds, or `FAIL SELECT1: <detail>` and exits nonzero otherwise.
All traffic stays on `127.0.0.1`.
-/

namespace S2BackendsContract

private def fixedTraceId : Otel.TraceId := ⟨0x0102030405060708, 0x090a0b0c0d0e0f10⟩
private def fixedSpanId : Otel.SpanId := ⟨0x1112131415161718⟩
private def fixedNow : Nat := 1700000000000000000

private def tracePath : String :=
  "/opentelemetry.proto.collector.trace.v1.TraceService/Export"

private def controlPath : String :=
  "/leanin.otel.grpc.smoke.OtlpControl/State"

/-! ## Assertions -/

private def require (detail : String) (condition : Bool) : IO Unit :=
  if condition then pure () else throw (IO.userError detail)

private def requireEq {α : Type} [BEq α] [Repr α] (label : String) (actual expected : α) :
    IO Unit :=
  if actual == expected then pure ()
  else throw (IO.userError s!"{label}: expected {repr expected}, got {repr actual}")

private def requireValue {α : Type} (label : String) : Option α → IO α
  | some value => pure value
  | none => throw (IO.userError label)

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

private def headerValue? (headers : List (String × String)) (key : String) : Option String :=
  let lower := key.toLower
  (headers.find? (fun entry => entry.1.toLower == lower)).map Prod.snd

/-! ## Hex and JSON helpers -/

private def hexChar (n : Nat) : Char :=
  if n < 10 then Char.ofNat (48 + n) else Char.ofNat (87 + n)

private def hexOfBytes (bytes : ByteArray) : String :=
  String.ofList (bytes.toList.flatMap fun byte =>
    let n := byte.toNat
    [hexChar (n / 16), hexChar (n % 16)])

private def hexVal (c : Char) : Option Nat :=
  let n := c.toNat
  if 48 <= n && n <= 57 then some (n - 48)
  else if 97 <= n && n <= 102 then some (n - 87)
  else if 65 <= n && n <= 70 then some (n - 55)
  else none

private def bytesOfHex (hex : String) : Option ByteArray := do
  let chars := hex.toList
  if chars.length % 2 != 0 then none else pure ()
  let rec go : List Char → Option (List UInt8)
    | [] => some []
    | a :: b :: rest => do
        let av ← hexVal a
        let bv ← hexVal b
        let tail ← go rest
        pure (UInt8.ofNat (av * 16 + bv) :: tail)
    | _ :: [] => none
  let bytes ← go chars
  pure (ByteArray.mk bytes.toArray)

private def stringOfHex? (hex : String) : Option String := do
  let bytes ← bytesOfHex hex
  String.fromUTF8? bytes

private def objField? (json : Lean.Json) (key : String) : Option Lean.Json :=
  match json.getObjVal? key with
  | .ok value => some value
  | .error _ => none

private def jsonStr? (json : Lean.Json) : Option String :=
  match json.getStr? with
  | .ok text => some text
  | .error _ => none

private def jsonArr? (json : Lean.Json) : Option (List Lean.Json) :=
  match json.getArr? with
  | .ok array => some array.toList
  | .error _ => none

private def jsonNat? (json : Lean.Json) : Option Nat :=
  match json.getNat? with
  | .ok value => some value
  | .error _ => none

private def jsonBool? (json : Lean.Json) : Option Bool :=
  match json.getBool? with
  | .ok value => some value
  | .error _ => none

/-! ## HTTP peer request capture -/

private structure HttpRequestRecord where
  method : String
  path : String
  headers : List (String × String)
  bodyHex : String
  bodyLength : Nat

private def parseHeaderPairs (json : Lean.Json) : Option (List (String × String)) := do
  let items ← jsonArr? json
  items.mapM fun item => do
    let pair ← jsonArr? item
    match pair with
    | [keyJson, valueJson] =>
        let key ← jsonStr? keyJson
        let value ← jsonStr? valueJson
        pure (key, value)
    | _ => none

private def parseHttpRecord (line : String) : Option HttpRequestRecord := do
  let json ← match Lean.Json.parse line with
    | .ok value => some value
    | .error _ => none
  let method ← (objField? json "method").bind jsonStr?
  let path ← (objField? json "path").bind jsonStr?
  let headersJson ← objField? json "headers"
  let headers ← parseHeaderPairs headersJson
  let bodyHex ← (objField? json "bodyHex").bind jsonStr?
  let bodyLength ← (objField? json "bodyLength").bind jsonNat?
  pure { method := method, path := path, headers := headers, bodyHex := bodyHex, bodyLength := bodyLength }

private def parseHttpRecords (content : String) : Except String (List HttpRequestRecord) := do
  let lines := content.splitOn "\n" |>.filterMap fun line =>
    let trimmed := line.trimAscii.toString
    if trimmed.isEmpty then none else some trimmed
  lines.mapM fun line =>
    match parseHttpRecord line with
    | some record => pure record
    | none => throw s!"invalid http peer record line: {line}"

private def readHttpRecords (path : System.FilePath) : IO (List HttpRequestRecord) := do
  if ← path.pathExists then
    let content ← IO.FS.readFile path
    match parseHttpRecords content with
    | .ok records => pure records
    | .error detail => throw (IO.userError detail)
  else pure []

/-! ## Fixture processes -/

private abbrev FixtureChild := IO.Process.Child
  { stdin := .piped, stdout := .piped, stderr := .inherit }

private structure Fixture where
  child : FixtureChild
  addr : String
  tempDir : System.FilePath
  outPath : Option System.FilePath := none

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

private def parseReadyAddr (line : String) : Option String :=
  match Lean.Json.parse line.trimAscii.toString with
  | .error _ => none
  | .ok json =>
      match (objField? json "addr").bind jsonStr? with
      | some addr =>
          if addr.startsWith "127.0.0.1:" then some addr else none
      | none => none

private def goPeerScript : String :=
  "set -e\n" ++
  "fifo=\"$1/peer-stdin.fifo\"\n" ++
  "mkfifo \"$fifo\"\n" ++
  "go run -C \"$2/tests/otlp-peer\" . < \"$fifo\" 3>&- &\n" ++
  "pid=$!\n" ++
  "exec 3>\"$fifo\"\n" ++
  "read -r _ || true\n" ++
  "exec 3>&-\n" ++
  "wait $pid\n"

private def httpPeerScript : String :=
  "set -e\n" ++
  "fifo=\"$1/peer-stdin.fifo\"\n" ++
  "mkfifo \"$fifo\"\n" ++
  "python3 -B \"$2/tests/scenarios/http_peer.py\" --out \"$3\" < \"$fifo\" 3>&- &\n" ++
  "pid=$!\n" ++
  "exec 3>\"$fifo\"\n" ++
  "read -r _ || true\n" ++
  "exec 3>&-\n" ++
  "wait $pid\n"

private def abortFixtureStart {α : Type} (child : FixtureChild)
    (tempDir : System.FilePath) (message : String) : IO α := do
  try child.kill catch _ => pure ()
  try let _ ← withWatchdog 3000 "fixture stop after start failure" child.wait catch _ => pure ()
  try IO.FS.removeDirAll tempDir catch _ => pure ()
  throw (IO.userError message)

private def startGoPeer : IO Fixture := do
  let tempDir ← IO.FS.createTempDir
  let root ← IO.currentDir
  let child ←
    try
      IO.Process.spawn {
        cmd := "bash"
        args := #["-c", goPeerScript, "_", tempDir.toString, root.toString]
        cwd := some root
        env := #[
          ("GOPROXY", some "off"),
          ("GOSUMDB", some "off"),
          ("GOWORK", some "off"),
          ("GOTOOLCHAIN", some "local")]
        inheritEnv := true
        stdin := .piped
        stdout := .piped
        stderr := .inherit }
    catch error => do
      try IO.FS.removeDirAll tempDir catch _ => pure ()
      throw (IO.userError s!"could not start otlp peer: {error}")
  let line ←
    try withWatchdog 30000 "otlp peer ready line" (readLineFrom child.stdout 8192)
    catch error =>
      abortFixtureStart child tempDir (toString error)
  match parseReadyAddr line with
  | some addr => pure { child := child, addr := addr, tempDir := tempDir }
  | none =>
      abortFixtureStart child tempDir
        s!"otlp peer printed no valid ready line: {reprStr line.trimAscii.toString}"

private def startHttpPeer : IO Fixture := do
  let tempDir ← IO.FS.createTempDir
  let root ← IO.currentDir
  let outPath := tempDir / "requests.jsonl"
  let child ←
    try
      IO.Process.spawn {
        cmd := "bash"
        args := #["-c", httpPeerScript, "_", tempDir.toString, root.toString,
          outPath.toString]
        cwd := some root
        env := #[("PYTHONDONTWRITEBYTECODE", some "1")]
        inheritEnv := true
        stdin := .piped
        stdout := .piped
        stderr := .inherit }
    catch error => do
      try IO.FS.removeDirAll tempDir catch _ => pure ()
      throw (IO.userError s!"could not start http peer: {error}")
  let line ←
    try withWatchdog 30000 "http peer ready line" (readLineFrom child.stdout 8192)
    catch error =>
      abortFixtureStart child tempDir (toString error)
  match parseReadyAddr line with
  | some addr =>
      pure { child := child, addr := addr, tempDir := tempDir, outPath := some outPath }
  | none =>
      abortFixtureStart child tempDir
        s!"http peer printed no valid ready line: {reprStr line.trimAscii.toString}"

private def stopFixture (fixture : Fixture) : IO Unit := do
  try
    fixture.child.stdin.putStr "stop\n"
    fixture.child.stdin.flush
  catch _ => pure ()
  let finished ← IO.Promise.new (α := Option Bool)
  let _waiter ← IO.asTask (do
    try
      let _ ← fixture.child.wait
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
    try fixture.child.kill catch _ => pure ()
    try let _ ← fixture.child.wait catch _ => pure ()
  try IO.FS.removeDirAll fixture.tempDir catch _ => pure ()

private def withFixture (start : IO Fixture) (action : Fixture → IO Unit) : IO Unit := do
  let fixture ← start
  try
    action fixture
  finally
    stopFixture fixture

/-! ## Control call over its own loopback channel -/

private def pinnedAction {α : Type} (action : LeanIn.Task.Async α) :
    LeanIn.Runtime.Pinned α :=
  LeanIn.Runtime.Pinned.awaitShared
    (LeanIn.Runtime.Shared.ofEAsync (LeanIn.Task.EAsync.ofAsync action))

private def callOnWorker {cap : Nat} {α : Type} (e : LeanIn.Runtime.Executor cap)
    (worker : Nat) (action : LeanIn.Task.Async α) :
    LeanIn.Task.Async (Except String α) := do
  match ← LeanIn.Runtime.Pinned.startOn e worker (pinnedAction action) with
  | .error refusal =>
      pure (.error s!"Pinned.startOn {worker} refused: {reprStr refusal}")
  | .ok entry =>
      match ← LeanIn.Runtime.PinnedEntry.await entry with
      | .completed value => pure (.ok value)
      | .failed cause => pure (.error s!"the pinned entry failed: {cause}")
      | .cancelled cause => pure (.error s!"the pinned entry was cancelled: {cause}")
      | .laneStopped => pure (.error "the pinned entry settled laneStopped")

private def controlProgram {cap : Nat} (e : LeanIn.Runtime.Executor cap) (addr : String) :
    LeanIn.Task.Async (Except String (ByteArray × GrpcLeanin.Channel)) := do
  let hooks ← LeanIn.Task.Async.ofIO LeanIn.Runtime.Hooks.new
  let clock := LeanIn.Runtime.Clock.live hooks
  let controls ← LeanIn.Task.Async.ofIO (TransportLeanin.Controls.withoutStop hooks clock)
  let channelConfig : GrpcLeanin.ChannelConfig :=
    { authority := addr, security := .cleartext }
  match ← callOnWorker e 0
      (LeanIn.Task.Async.ofIO
        (GrpcLeanin.Channel.new e channelConfig clock (pure controls))) with
  | .error detail => pure (.error detail)
  | .ok (Except.error error) =>
      pure (.error s!"control Channel.new failed: {GrpcLeanin.Error.message error}")
  | .ok (Except.ok channel) =>
      match ← callOnWorker e 0
          (GrpcLeanin.unary channel controlPath ByteArray.empty {}) with
      | .error detail => pure (.error detail)
      | .ok (Except.error error) =>
          pure (.error s!"control unary failed: {GrpcLeanin.Error.message error}")
      | .ok (Except.ok response) =>
          if response.info.status.code == .ok then
            pure (.ok (response.payload, channel))
          else
            pure (.error s!"control status {response.info.status.code.number}")

private def fetchControl (addr : String) : IO (Except String ByteArray) := do
  try
    let e ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
    let (_, result) ← LeanIn.Runtime.runCarriers e 1 (controlProgram e addr)
    match result with
    | .error detail => pure (.error detail)
    | .ok (payload, channel) =>
        match ← GrpcLeanin.Channel.close channel with
        | none => pure (.ok payload)
        | some error =>
            pure (.error s!"control channel close failed: {GrpcLeanin.Error.message error}")
  catch error =>
    pure (.error s!"control fetch exception: {error}")

private structure ControlRequest where
  path : String
  payloadHex : String
  wireValid : Bool

private structure ControlState where
  connections : Nat
  streams : Nat
  requests : List ControlRequest

private def parseControlState (bytes : ByteArray) : Except String ControlState := do
  let text ←
    match String.fromUTF8? bytes with
    | some text => pure text
    | none => throw "control response is not valid UTF-8"
  let json ← Lean.Json.parse text
  let connectionsJson ← json.getObjVal? "connections"
  let connections ← connectionsJson.getNat?
  let streamsJson ← json.getObjVal? "streams"
  let streams ← streamsJson.getNat?
  let requestsJson ← json.getObjVal? "requests"
  let requestsArr ← requestsJson.getArr?
  let requests ← requestsArr.toList.mapM fun item => do
    let pathJson ← item.getObjVal? "path"
    let path ← pathJson.getStr?
    let payloadJson ← item.getObjVal? "payloadHex"
    let payloadHex ← payloadJson.getStr?
    let validJson ← item.getObjVal? "wireValid"
    let wireValid ← validJson.getBool?
    pure { path := path, payloadHex := payloadHex, wireValid := wireValid }
  pure { connections := connections, streams := streams, requests := requests }

private def controlState (addr : String) : IO ControlState := do
  match ← fetchControl addr with
  | .error detail => throw (IO.userError s!"control fetch failed: {detail}")
  | .ok bytes =>
      match parseControlState bytes with
      | .ok state => pure state
      | .error detail => throw (IO.userError s!"control response parse failed: {detail}")

/-! ## Installed trace run -/

private def envFor (endpoint protocol : String) : List (String × String) :=
  [ ("OTEL_EXPORTER_OTLP_ENDPOINT", endpoint)
  , ("OTEL_EXPORTER_OTLP_PROTOCOL", protocol)
  , ("OTEL_TRACES_EXPORTER", "otlp")
  , ("OTEL_LOGS_EXPORTER", "none")
  , ("OTEL_METRICS_EXPORTER", "none")
  , ("OTEL_BSP_SCHEDULE_DELAY", "0")
  , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]

private def expectedSpan (config : Otel.Config) (name : String) : Otel.SpanData :=
  { ctx :=
      { traceId := fixedTraceId
        spanId := fixedSpanId
        flags := 1 }
    name := name
    startUnixNano := fixedNow
    endUnixNano := fixedNow
    resource := Otel.Resource.build config none
    scope := { name := "leanin-otel", version := "0.1.0" } }

private def runInstalledTrace (env : List (String × String)) (spanName : String) :
    IO Otel.Config := do
  let parsed := Otel.Config.parse env
  requireEq "SELECT1 parse warnings empty" parsed.warnings ([] : List Otel.Warning)
  let console ← IO.mkRef ([] : List String)
  let warns ← IO.mkRef ([] : List String)
  let failures ← IO.mkRef ([] : List Otel.ExportFailure)
  let opts : Otel.Install.Options :=
    { clock := Otel.Clock.fixed fixedNow 0
      consoleWrite := fun line => console.modify (· ++ [line])
      errorReporter := fun failure => failures.modify (· ++ [failure])
      newTraceId := pure fixedTraceId
      newSpanId := pure fixedSpanId
      warn := fun message => warns.modify (· ++ [message])
      otlpBackends := Otel.Otlp.backends }
  let bundle ← Otel.Install.installFromParseResult parsed opts
  try
    require "SELECT1 active traces signal" (bundle.activeSignals.contains Otel.Signal.traces)
    let protocolWarnings := bundle.warnings.filter fun warning =>
      match warning with
      | .unsupportedProtocol _ _ => true
      | .unlinkedProtocol _ _ => true
      | _ => false
    requireEq "SELECT1 no unsupported/unlinked protocol warnings"
      protocolWarnings ([] : List Otel.Install.InstallWarning)
    let span ← bundle.tracer.startSpan spanName
    span.endSpan
    let _ ← withWatchdog 10000 "SELECT1 flush" bundle.flush
    requireEq "SELECT1 no export failures"
      (← failures.get) ([] : List Otel.ExportFailure)
    pure parsed.config
  finally
    try
      let _ ← withWatchdog 5000 "SELECT1 shutdown" bundle.shutdown
      pure ()
    catch _ => pure ()

private def checkBackends : IO Unit := do
  let backends := Otel.Otlp.backends
  requireEq "SELECT1 Otel.Otlp.backends length" backends.length 2
  match backends with
  | [first, second] =>
      let http1 :=
        first.protocols.contains .httpJson && first.protocols.contains .httpProtobuf
      let grpc1 := first.protocols.contains .grpc
      let http2 :=
        second.protocols.contains .httpJson && second.protocols.contains .httpProtobuf
      let grpc2 := second.protocols.contains .grpc
      require
        "SELECT1 Otel.Otlp.backends contains one HTTP backend advertising both protocols and one gRPC backend advertising grpc"
        ((http1 && grpc2 && !grpc1 && !http2) || (http2 && grpc1 && !grpc2 && !http1))
  | _ => throw (IO.userError "SELECT1 Otel.Otlp.backends is not a two-entry list")

private def checkJsonBody (record : HttpRequestRecord) : IO Unit := do
  let text ←
    match stringOfHex? record.bodyHex with
    | some text => pure text
    | none => throw (IO.userError "SELECT1 http/json body is not valid UTF-8 hex")
  let json ←
    match Lean.Json.parse text with
    | .ok json => pure json
    | .error error => throw (IO.userError s!"SELECT1 http/json body is not valid JSON: {error}")
  let groups ← requireValue "SELECT1 http/json resourceSpans array"
    ((objField? json "resourceSpans").bind jsonArr?)
  let group ← requireValue "SELECT1 http/json first resourceSpans" groups[0]?
  let scopeSpans ← requireValue "SELECT1 http/json scopeSpans array"
    ((objField? group "scopeSpans").bind jsonArr?)
  let scopeSpan ← requireValue "SELECT1 http/json first scopeSpans" scopeSpans[0]?
  let spans ← requireValue "SELECT1 http/json spans array"
    ((objField? scopeSpan "spans").bind jsonArr?)
  let span ← requireValue "SELECT1 http/json first span" spans[0]?
  let name ← requireValue "SELECT1 http/json span name"
    ((objField? span "name").bind jsonStr?)
  requireEq "SELECT1 http/json span name" name "select-json-span"

private def checkHttpCase (goPeer : Fixture) (protocol spanName contentType : String)
    (bodyCheck : HttpRequestRecord → Otel.Config → IO Unit) : IO Unit := do
  withFixture startHttpPeer fun httpPeer => do
    let outPath ← requireValue "SELECT1 http peer out path" httpPeer.outPath
    let config ← runInstalledTrace (envFor s!"http://{httpPeer.addr}" protocol) spanName
    let records ← readHttpRecords outPath
    requireEq s!"SELECT1 {protocol} http request count" records.length 1
    let record ← match records with
      | [only] => pure only
      | _ => throw (IO.userError s!"SELECT1 {protocol} expected exactly one http request")
    requireEq s!"SELECT1 {protocol} http method" record.method "POST"
    requireEq s!"SELECT1 {protocol} http path" record.path "/v1/traces"
    requireEq s!"SELECT1 {protocol} Content-Type"
      (headerValue? record.headers "Content-Type") (some contentType)
    bodyCheck record config
    let state ← controlState goPeer.addr
    requireEq s!"SELECT1 {protocol} no gRPC OTLP connection" state.connections 0
    requireEq s!"SELECT1 {protocol} no gRPC OTLP stream" state.streams 0
    requireEq s!"SELECT1 {protocol} no gRPC requests" state.requests.length 0

private def checkProtobufBody (spanName : String) (record : HttpRequestRecord)
    (config : Otel.Config) : IO Unit := do
  let expected := Otel.Otlp.Protobuf.encodeTraces [expectedSpan config spanName]
  requireEq "SELECT1 http/protobuf body" record.bodyHex (hexOfBytes expected)
  requireEq "SELECT1 http/protobuf body length" record.bodyLength expected.size

private def checkGrpcCase (goPeer : Fixture) : IO Unit := do
  let config ← runInstalledTrace (envFor s!"http://{goPeer.addr}" "grpc") "select-grpc-span"
  let state ← controlState goPeer.addr
  requireEq "SELECT1 gRPC connection count" state.connections 1
  requireEq "SELECT1 gRPC stream count" state.streams 1
  requireEq "SELECT1 gRPC request count" state.requests.length 1
  let record ← match state.requests with
    | [only] => pure only
    | _ => throw (IO.userError "SELECT1 gRPC expected exactly one recorded request")
  requireEq "SELECT1 gRPC path" record.path tracePath
  require "SELECT1 gRPC wireValid" record.wireValid
  let expected := Otel.Otlp.Protobuf.encodeTraces [expectedSpan config "select-grpc-span"]
  requireEq "SELECT1 gRPC payload" record.payloadHex (hexOfBytes expected)

private def rowSelect : IO Unit := do
  checkBackends
  withFixture startGoPeer fun goPeer => do
    checkHttpCase goPeer "http/json" "select-json-span" "application/json"
      (fun record _config => checkJsonBody record)
    checkHttpCase goPeer "http/protobuf" "select-protobuf-span" "application/x-protobuf"
      (fun record config => checkProtobufBody "select-protobuf-span" record config)
    checkGrpcCase goPeer

end S2BackendsContract

def main : IO UInt32 := do
  let outcome : Except String Unit ←
    try
      S2BackendsContract.rowSelect
      pure (.ok ())
    catch error =>
      pure (.error (toString error))
  match outcome with
  | .ok () =>
      IO.println "PASS SELECT1"
      pure 0
  | .error detail =>
      IO.println s!"FAIL SELECT1: {detail}"
      pure 1
