import Otel.Config
import Otel.Export
import Otel.Export.Backend
import Otel.Otlp.Backends
import Otel.Otlp.Protobuf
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
Loopback behavior contract `GRPC1` for the optional `leanin-otel-otlp` package's gRPC backend.

The executable parses an explicit environment list with `Otel.Config.parse`, selects the gRPC
backend from `Otel.Otlp.backends`, starts one backend session through the transport-neutral
`OtlpBackend.start` seam, constructs the three signal exporters from that session, exports one
deterministic batch per signal over the session's single shared channel to the stdlib-only Go
`otlp-peer` fixture on `127.0.0.1`, checks the peer control state and exact protobuf payloads and
headers, exercises configure refusals through the same seam, then shuts the session down twice and
observes the post-close export refusal. It prints `PASS GRPC1` and exits 0 when every relation
holds, or `FAIL GRPC1: <detail>` and exits nonzero otherwise. All traffic stays on `127.0.0.1`.
-/

namespace S1GrpcContract

private def tracePath : String :=
  "/opentelemetry.proto.collector.trace.v1.TraceService/Export"

private def logsPath : String :=
  "/opentelemetry.proto.collector.logs.v1.LogsService/Export"

private def metricsPath : String :=
  "/opentelemetry.proto.collector.metrics.v1.MetricsService/Export"

private def controlPath : String :=
  "/leanin.otel.grpc.smoke.OtlpControl/State"

/-! ## Assertions -/

private def require (label : String) (condition : Bool) : IO Unit :=
  if condition then pure () else throw (IO.userError label)

private def requireEq {α : Type} [BEq α] [Repr α] (label : String) (actual expected : α) :
    IO Unit :=
  if actual == expected then pure ()
  else throw (IO.userError s!"{label}: expected {repr expected}, got {repr actual}")

private def containsSubstring (text needle : String) : Bool :=
  (text.splitOn needle).length > 1

private def requireSubstring (label text needle : String) : IO Unit :=
  require s!"{label}: expected {repr text} to contain {repr needle}"
    (containsSubstring text needle)

private def headerValue? (headers : List (String × String)) (key : String) : Option String :=
  (headers.find? (fun entry => entry.1 == key)).map (·.2)

private def requireHeader (label : String) (headers : List (String × String))
    (key value : String) : IO Unit :=
  requireEq s!"{label} header {key}" (headerValue? headers key) (some value)

private def checkConfigureError (error : Otel.ExportError) (needles : List String) : IO Unit := do
  requireEq "configure error operation" error.operation "configure"
  requireEq "configure error status" error.status none
  requireEq "configure error details" error.details ""
  for needle in needles do
    requireSubstring s!"configure error message {needle}" error.message needle

private def requireConfigureStart {α : Type} (result : Except Otel.ExportError α)
    (needles : List String) : IO Unit :=
  match result with
  | .ok _ =>
      throw (IO.userError
        s!"expected configure refusal containing {reprStr needles}, got a started value")
  | .error error => checkConfigureError error needles

private def requireExportError (label : String) (result : Except Otel.ExportError Unit)
    (expectedStatus : Option Nat) (expectedDetails expectedMessage : String) : IO Unit :=
  match result with
  | .ok () => throw (IO.userError s!"{label}: expected export error, got ok")
  | .error error => do
      requireEq s!"{label} operation" error.operation "export"
      requireEq s!"{label} status" error.status expectedStatus
      requireEq s!"{label} details" error.details expectedDetails
      requireEq s!"{label} message" error.message expectedMessage

/-! ## Configuration, deterministic records and encoders -/

private def peerEnv (addr : String) : List (String × String) :=
  [ ("OTEL_EXPORTER_OTLP_ENDPOINT", s!"http://{addr}")
  , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc")
  , ("OTEL_TRACES_EXPORTER", "otlp")
  , ("OTEL_LOGS_EXPORTER", "otlp")
  , ("OTEL_METRICS_EXPORTER", "otlp")
  , ("OTEL_EXPORTER_OTLP_HEADERS", "x-generic=base")
  , ("OTEL_EXPORTER_OTLP_TRACES_HEADERS", "x-traces=t1")
  , ("OTEL_EXPORTER_OTLP_LOGS_HEADERS", "x-logs=l1")
  , ("OTEL_EXPORTER_OTLP_METRICS_HEADERS", "x-metrics=m1")
  , ("OTEL_EXPORTER_OTLP_TIMEOUT", "2500")
  , ("OTEL_EXPORTER_OTLP_TRACES_TIMEOUT", "1200") ]

private def sampleSpan (name : String) : Otel.SpanData :=
  { ctx :=
      { traceId := { hi := 1, lo := 2 }
        spanId := { value := 3 }
        flags := 1 }
    name := name
    startUnixNano := 1000
    endUnixNano := 2000
    attributes := [("marker", Otel.Value.string name)]
    status := { code := .ok }
    resource := { attributes := [("service.name", Otel.Value.string "s1-contract")] }
    scope := { name := "s1-contract", version := "1" } }

private def sampleLog (body : String) : Otel.LogRecord :=
  { timeUnixNano := 3000
    observedTimeUnixNano := 3000
    severityNumber := 9
    severityText := "INFO"
    body := Otel.Value.string body
    attributes := [("marker", Otel.Value.string body)] }

private def sampleMetric (name : String) : Otel.MetricData :=
  .sum
    { name := name
      points := [{ timeUnixNano := 4000, value := .int 7 }]
      temporality := .cumulative
      monotonic := true }

private def hexChar (n : Nat) : Char :=
  if n < 10 then Char.ofNat (48 + n) else Char.ofNat (87 + n)

private def hexOfBytes (bytes : ByteArray) : String :=
  String.ofList (bytes.toList.flatMap fun byte =>
    let n := byte.toNat
    [hexChar (n / 16), hexChar (n % 16)])

/-! ## Control response parsing -/

private structure ControlRequest where
  path : String
  payloadHex : String
  wireValid : Bool
  metadata : Lean.Json

private structure ControlState where
  connections : Nat
  totalConnections : Nat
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
  let totalJson ← json.getObjVal? "totalConnections"
  let totalConnections ← totalJson.getNat?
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
    let metadata ← item.getObjVal? "metadata"
    pure { path := path, payloadHex := payloadHex, wireValid := wireValid, metadata := metadata }
  pure {
    connections := connections
    totalConnections := totalConnections
    streams := streams
    requests := requests }

private def metadataField? (metadata : Lean.Json) (key : String) : Option String :=
  match metadata.getObjVal? key with
  | .ok value =>
      match value.getStr? with
      | .ok text => some text
      | .error _ => none
  | .error _ => none

private def checkRequests (actual : List ControlRequest)
    (expected : List (String × ByteArray × String × String)) : IO Unit :=
  match actual, expected with
  | [], [] => pure ()
  | request :: rest, (path, payload, signalKey, signalValue) :: expectedRest => do
      requireEq "control request path" request.path path
      requireEq "control request payload" request.payloadHex (hexOfBytes payload)
      require "control request wireValid" request.wireValid
      requireEq "control request generic header"
        (metadataField? request.metadata "x-generic") (some "base")
      requireEq s!"control request {signalKey} header"
        (metadataField? request.metadata signalKey) (some signalValue)
      for other in ["x-traces", "x-logs", "x-metrics"] do
        if other != signalKey then
          requireEq s!"control request {other} header absent for {signalKey}"
            (metadataField? request.metadata other) none
      checkRequests rest expectedRest
  | actualRest, expectedRest =>
      throw (IO.userError
        s!"control request count mismatch: got {actualRest.length}, expected {expectedRest.length}")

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

private def peerScript : String :=
  "set -e\n" ++
  "fifo=\"$1/peer-stdin.fifo\"\n" ++
  "mkfifo \"$fifo\"\n" ++
  "go run -C \"$2/tests/otlp-peer\" . < \"$fifo\" 3>&- &\n" ++
  "pid=$!\n" ++
  "exec 3>\"$fifo\"\n" ++
  "read -r _ || true\n" ++
  "exec 3>&-\n" ++
  "wait $pid\n"

private def startPeer : IO Peer := do
  let tempDir ← IO.FS.createTempDir
  let root ← IO.currentDir
  let child ←
    try
      IO.Process.spawn {
        cmd := "bash"
        args := #["-c", peerScript, "_", tempDir.toString, root.toString]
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
      throw (IO.userError s!"could not start otlp peer: {error}")
  let line ←
    try withWatchdog 30000 "otlp peer ready line" (readLineFrom child.stdout 8192)
    catch error => do
      try child.kill catch _ => pure ()
      try let _ ← child.wait catch _ => pure ()
      try IO.FS.removeDirAll tempDir catch _ => pure ()
      throw error
  let text := line.trimAscii.toString
  match jsonStringField text "addr" with
  | some addr => pure { child := child, addr := addr, tempDir := tempDir }
  | none => do
      try child.kill catch _ => pure ()
      try let _ ← child.wait catch _ => pure ()
      try IO.FS.removeDirAll tempDir catch _ => pure ()
      throw (IO.userError s!"otlp peer printed no valid ready line: {reprStr text}")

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

private def withPeer (action : Peer → IO Unit) : IO Unit := do
  let peer ← startPeer
  try
    action peer
  finally
    stopPeer peer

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

private def controlState (addr : String) : IO ControlState := do
  match ← fetchControl addr with
  | .error detail => throw (IO.userError s!"control fetch failed: {detail}")
  | .ok bytes =>
      match parseControlState bytes with
      | .ok state => pure state
      | .error detail => throw (IO.userError s!"control response parse failed: {detail}")

/-! ## GRPC1 row -/

private def checkParsedConfig (peer : Peer) : IO Otel.Config := do
  let parsed := Otel.Config.parse (peerEnv peer.addr)
  let config := parsed.config
  let endpoint := s!"http://{peer.addr}"
  require "S1 traces signal enabled" config.traces.enabled
  require "S1 logs signal enabled" config.logs.enabled
  require "S1 metrics signal enabled" config.metrics.enabled
  requireEq "S1 traces protocol" config.traces.protocol .grpc
  requireEq "S1 logs protocol" config.logs.protocol .grpc
  requireEq "S1 metrics protocol" config.metrics.protocol .grpc
  requireEq "S1 traces endpoint" config.traces.endpoint (some endpoint)
  requireEq "S1 logs endpoint" config.logs.endpoint (some endpoint)
  requireEq "S1 metrics endpoint" config.metrics.endpoint (some endpoint)
  requireEq "S1 traces timeout" config.traces.timeoutMs 1200
  requireEq "S1 logs timeout" config.logs.timeoutMs 2500
  requireEq "S1 metrics timeout" config.metrics.timeoutMs 2500
  requireHeader "S1 traces" config.traces.headers "x-generic" "base"
  requireHeader "S1 traces" config.traces.headers "x-traces" "t1"
  requireEq "S1 traces has no logs header"
    (headerValue? config.traces.headers "x-logs") none
  requireEq "S1 traces has no metrics header"
    (headerValue? config.traces.headers "x-metrics") none
  requireHeader "S1 logs" config.logs.headers "x-generic" "base"
  requireHeader "S1 logs" config.logs.headers "x-logs" "l1"
  requireEq "S1 logs has no traces header"
    (headerValue? config.logs.headers "x-traces") none
  requireHeader "S1 metrics" config.metrics.headers "x-generic" "base"
  requireHeader "S1 metrics" config.metrics.headers "x-metrics" "m1"
  requireEq "S1 metrics has no logs header"
    (headerValue? config.metrics.headers "x-logs") none

  let tlsParsed := Otel.Config.parse
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "https://collector:4317")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc")
    , ("OTEL_TRACES_EXPORTER", "otlp")
    , ("OTEL_LOGS_EXPORTER", "none")
    , ("OTEL_METRICS_EXPORTER", "none")
    , ("OTEL_EXPORTER_OTLP_CERTIFICATE", "/ca.pem")
    , ("OTEL_EXPORTER_OTLP_CLIENT_CERTIFICATE", "/client.pem")
    , ("OTEL_EXPORTER_OTLP_CLIENT_KEY", "/key.pem")
    , ("OTEL_EXPORTER_OTLP_TLS_SERVER_NAME", "collector.example")
    , ("OTEL_EXPORTER_OTLP_TRACES_TLS_SERVER_NAME", "traces.example") ]
  let tlsConfig := tlsParsed.config
  requireEq "S1 TLS protocol" tlsConfig.traces.protocol .grpc
  requireEq "S1 TLS certificate" tlsConfig.traces.certificate (some "/ca.pem")
  requireEq "S1 TLS client certificate"
    tlsConfig.traces.clientCertificate (some "/client.pem")
  requireEq "S1 TLS client key" tlsConfig.traces.clientKey (some "/key.pem")
  requireEq "S1 TLS traces server name override"
    tlsConfig.traces.serverName (some "traces.example")
  pure config

private def checkConfigureRefusals : IO Unit := do
  let invalidEndpoint :=
    (Otel.Config.parse
      [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "ftp://h:4317")
      , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc")
      , ("OTEL_TRACES_EXPORTER", "otlp")
      , ("OTEL_LOGS_EXPORTER", "otlp")
      , ("OTEL_METRICS_EXPORTER", "otlp") ]).config
  let backend ←
    match Otel.Otlp.backends.find? (fun candidate => candidate.protocols.contains .grpc) with
    | some backend => pure backend
    | none => throw (IO.userError "Otel.Otlp.backends has no gRPC backend for configure refusal")
  requireConfigureStart (← backend.start invalidEndpoint)
    ["invalid endpoint", "ftp://h:4317"]

  let invalidTls :=
    (Otel.Config.parse
      [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "https://127.0.0.1:9")
      , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc")
      , ("OTEL_TRACES_EXPORTER", "otlp")
      , ("OTEL_LOGS_EXPORTER", "none")
      , ("OTEL_METRICS_EXPORTER", "none")
      , ("OTEL_EXPORTER_OTLP_TLS_SERVER_NAME", "bad name") ]).config
  requireConfigureStart (← backend.start invalidTls)
    ["invalid TLS configuration", "bad name"]

private def rowGrpc : IO Unit := withPeer fun peer => do
  let config ← checkParsedConfig peer

  let backend ←
    match Otel.Otlp.backends.find? (fun candidate => candidate.protocols.contains .grpc) with
    | some backend => pure backend
    | none => throw (IO.userError "Otel.Otlp.backends has no gRPC backend")
  require "S1 gRPC backend advertises grpc" (backend.protocols.contains .grpc)
  requireEq "S1 gRPC backend name" backend.name "otlp-grpc"

  checkConfigureRefusals

  let session ←
    match ← backend.start config with
    | .error error => throw (IO.userError s!"S1 gRPC backend start refused: {reprStr error}")
    | .ok session => pure session
  let shutdownTwice : IO Unit := do
    session.shutdown
    session.shutdown
  try
    let tracesExporter ←
      match session.tracesExporter config with
      | .ok exporter => pure exporter
      | .error error =>
          throw (IO.userError s!"S1 backend tracesExporter refused: {reprStr error}")
    let logsExporter ←
      match session.logsExporter config with
      | .ok exporter => pure exporter
      | .error error =>
          throw (IO.userError s!"S1 backend logsExporter refused: {reprStr error}")
    let metricsExporter ←
      match session.metricsExporter config with
      | .ok exporter => pure exporter
      | .error error =>
          throw (IO.userError s!"S1 backend metricsExporter refused: {reprStr error}")

    match ← tracesExporter.export [sampleSpan "s1-span"] with
    | .ok () => pure ()
    | .error error => throw (IO.userError s!"S1 traces export failed: {reprStr error}")
    match ← logsExporter.export [sampleLog "s1-log"] with
    | .ok () => pure ()
    | .error error => throw (IO.userError s!"S1 logs export failed: {reprStr error}")
    match ← metricsExporter.export [sampleMetric "s1-metric"] with
    | .ok () => pure ()
    | .error error => throw (IO.userError s!"S1 metrics export failed: {reprStr error}")

    let state ← controlState peer.addr
    requireEq "S1 reused connection count" state.connections 1
    requireEq "S1 OTLP stream count" state.streams 3
    let expected : List (String × ByteArray × String × String) :=
      [ (tracePath, Otel.Otlp.Protobuf.encodeTraces [sampleSpan "s1-span"], "x-traces", "t1")
      , (logsPath, Otel.Otlp.Protobuf.encodeLogs [sampleLog "s1-log"], "x-logs", "l1")
      , (metricsPath, Otel.Otlp.Protobuf.encodeMetrics [sampleMetric "s1-metric"],
          "x-metrics", "m1") ]
    checkRequests state.requests expected

    session.shutdown
    let postExport ← tracesExporter.export [sampleSpan "post-shutdown"]
    requireExportError "S1 post-shutdown export" postExport none "client closed"
      "otlp/grpc traces export failed: client closed"
    session.shutdown

    let afterState ← controlState peer.addr
    requireEq "S1 post-close connection count" afterState.connections 1
    requireEq "S1 post-close stream count" afterState.streams 3
    requireEq "S1 post-close request count" afterState.requests.length 3
  finally
    try shutdownTwice catch _ => pure ()

/-! ## Reporting and entry point -/

def main : IO UInt32 := do
  let outcome : Except String Unit ←
    try
      rowGrpc
      pure (.ok ())
    catch error =>
      pure (.error (toString error))
  match outcome with
  | .ok () =>
      IO.println "PASS GRPC1"
      pure 0
  | .error detail =>
      IO.println s!"FAIL GRPC1: {detail}"
      pure 1

end S1GrpcContract

def main : IO UInt32 := S1GrpcContract.main
