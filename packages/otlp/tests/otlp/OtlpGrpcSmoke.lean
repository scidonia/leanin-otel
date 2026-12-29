import Otel.Config
import Otel.Export
import Otel.Export.Backend
import Otel.Grpc.Client
import Otel.Grpc.Endpoint
import Otel.Grpc.Exporter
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
Loopback smoke check for the optional `leanin-otel-otlp` package's OTLP/gRPC exporters.

The executable starts the stdlib-only Go OTLP loopback peer under `tests/otlp-peer` per row, checks
configuration parsing and refusals (`CONFIG1`), one shared-channel export of traces, logs and
metrics over two batches each (`EXPORT1`), non-OK status mapping (`ERROR1`), deadline mapping
(`DEADLINE1`), cancellation mapping (`CANCEL1`), zero-byte/empty/missing-message responses
(`EMPTY1`), and TLS export with CA verification and configure refusal (`TLS1`), then prints
`PASS <id>` or `FAIL <id>: <detail>` and exits nonzero when a row fails. All traffic stays on
`127.0.0.1`.
-/

namespace OtlpGrpcSmoke

open Otel.Grpc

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

private def hasWarning (warnings : List Otel.Warning) (code : Otel.WarningCode)
    (varName : String) : Bool :=
  warnings.any (fun warning => warning.code == code && warning.«variable» == varName)

private def checkConfigureError (error : Otel.ExportError) (needle : String) : IO Unit := do
  requireEq "configure error operation" error.operation "configure"
  requireEq "configure error status" error.status none
  requireEq "configure error details" error.details ""
  requireSubstring "configure error message" error.message needle

private def requireConfigureExporter {α : Type}
    (result : Except Otel.ExportError α) (needle : String) : IO Unit :=
  match result with
  | .ok _ => throw (IO.userError s!"expected configure refusal containing {repr needle}, got exporter")
  | .error error => checkConfigureError error needle

private def requireExportError (label : String) (result : Except Otel.ExportError Unit)
    (expectedStatus : Option Nat) (expectedDetails expectedMessage : String) : IO Unit :=
  match result with
  | .ok () => throw (IO.userError s!"{label}: expected export error, got ok")
  | .error error => do
      requireEq s!"{label} operation" error.operation "export"
      requireEq s!"{label} status" error.status expectedStatus
      requireEq s!"{label} details" error.details expectedDetails
      requireEq s!"{label} message" error.message expectedMessage

/-! ## Config, data and encoding helpers -/

private def parseConfig (env : List (String × String)) : Otel.Config :=
  (Otel.Config.parse env).config

private def requireEndpoint (signal : String) (signalConfig : Otel.SignalConfig)
    (host : String) (port : Nat) (security : Otel.Grpc.Security) : IO Unit :=
  let expectedScheme :=
    match security with
    | .cleartext => "http"
    | .tls => "https"
  match signalConfig.endpoint with
  | none => throw (IO.userError s!"{signal}: expected endpoint, got none")
  | some raw => do
      match Otel.Grpc.Endpoint.parse raw with
      | .error detail =>
          throw (IO.userError s!"{signal}: endpoint {repr raw} failed validation: {detail}")
      | .ok endpoint => do
          requireEq s!"{signal} endpoint host" endpoint.host host
          requireEq s!"{signal} endpoint port" endpoint.port port
          requireEq s!"{signal} endpoint security" endpoint.security security
          requireEq s!"{signal} endpoint scheme" endpoint.scheme expectedScheme
          requireEq s!"{signal} endpoint authority" endpoint.authority s!"{host}:{port}"

private def peerEnv (addr : String) (extra : List (String × String)) : List (String × String) :=
  [ ("OTEL_EXPORTER_OTLP_ENDPOINT", s!"http://{addr}")
  , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc") ] ++ extra

private def tracesOnly (addr : String) (extra : List (String × String)) :
    List (String × String) :=
  peerEnv addr
    ([ ("OTEL_TRACES_EXPORTER", "otlp")
     , ("OTEL_LOGS_EXPORTER", "none")
     , ("OTEL_METRICS_EXPORTER", "none") ] ++ extra)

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
    resource := { attributes := [("service.name", Otel.Value.string "smoke")] }
    scope := { name := "smoke", version := "1" } }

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

private partial def exportBatches {α : Type} (exporter : Otel.Exporter α)
    (batches : List (List α)) : IO (Except String Unit) :=
  match batches with
  | [] => pure (.ok ())
  | batch :: rest => do
      match ← exporter.export batch with
      | .ok () => exportBatches exporter rest
      | .error error => pure (.error s!"{exporter.name}: {reprStr error}")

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
    (expected : List (String × ByteArray × String × String × String)) : IO Unit :=
  match actual, expected with
  | [], [] => pure ()
  | request :: rest, (path, payload, override, extraKey, extraValue) :: expectedRest => do
      requireEq "control request path" request.path path
      requireEq "control request payload" request.payloadHex (hexOfBytes payload)
      require "control request wireValid" request.wireValid
      requireEq "control request generic header"
        (metadataField? request.metadata "x-generic") (some "base")
      requireEq "control request override header"
        (metadataField? request.metadata "x-override") (some override)
      requireEq s!"control request {extraKey} header"
        (metadataField? request.metadata extraKey) (some extraValue)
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
  ca : String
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
  "go run -C \"$2/tests/otlp-peer\" . \"${@:3}\" < \"$fifo\" 3>&- &\n" ++
  "pid=$!\n" ++
  "exec 3>\"$fifo\"\n" ++
  "read -r _ || true\n" ++
  "exec 3>&-\n" ++
  "wait $pid\n"

private def startPeer (useTls : Bool := false) : IO Peer := do
  let tempDir ← IO.FS.createTempDir
  let root ← IO.currentDir
  let extraArgs : Array String :=
    if useTls then #["-tls", "-cert-dir", (tempDir / "certs").toString] else #[]
  let child ←
    try
      IO.Process.spawn {
        cmd := "bash"
        args := #["-c", peerScript, "_", tempDir.toString, root.toString] ++ extraArgs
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
  | some addr =>
      let ca := (jsonStringField text "ca").getD ""
      pure { child := child, addr := addr, ca := ca, tempDir := tempDir }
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

private def withTlsPeer (action : Peer → IO Unit) : IO Unit := do
  let peer ← startPeer true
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
  match ← withWatchdog 10000 "control fetch" (fetchControl addr) with
  | .error detail => throw (IO.userError s!"control fetch failed: {detail}")
  | .ok bytes =>
      match parseControlState bytes with
      | .ok state => pure state
      | .error detail => throw (IO.userError s!"control response parse failed: {detail}")

private def makeTracesClient (config : Otel.Config) :
    IO (Client × Otel.SpanExporter) := do
  require "traces signal enabled" config.traces.enabled
  let client ←
    match ← Client.new config with
    | .ok client => pure client
    | .error error => throw (IO.userError s!"Client.new refused: {reprStr error}")
  match Otel.Grpc.tracesExporter client config with
  | .ok exporter => pure (client, exporter)
  | .error error => do
      let _ ← Client.close client
      throw (IO.userError s!"tracesExporter refused: {reprStr error}")

/-! ## Rows -/

private def requireClientConfigureError (env : List (String × String)) (needle : String) : IO Unit := do
  match ← Client.new (parseConfig env) with
  | .ok client => do
      let _ ← Client.close client
      throw (IO.userError
        s!"expected configure refusal containing {repr needle}, got client")
  | .error error => checkConfigureError error needle

private def rowConfig : IO Unit := do
  let empty := Otel.Config.parse []
  require "default: traces disabled" (!empty.config.traces.enabled)
  require "default: logs disabled" (!empty.config.logs.enabled)
  require "default: metrics disabled" (!empty.config.metrics.enabled)
  requireEq "default protocol" empty.config.traces.protocol .httpJson
  requireEq "default timeout" empty.config.traces.timeoutMs 10000
  require "default endpoint none" empty.config.traces.endpoint.isNone
  requireEq "default warnings" empty.warnings.length 0

  let generic := Otel.Config.parse
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://Collector.Test")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc") ]
  require "generic endpoint enables all" (generic.config.traces.enabled &&
    generic.config.logs.enabled && generic.config.metrics.enabled)
  requireEndpoint "traces" generic.config.traces "collector.test" 4317 .cleartext
  requireEndpoint "logs" generic.config.logs "collector.test" 4317 .cleartext
  requireEndpoint "metrics" generic.config.metrics "collector.test" 4317 .cleartext
  let derivedAddress? :=
    match generic.config.traces.endpoint with
    | some raw =>
        match Otel.Grpc.Endpoint.parse raw with
        | .ok endpoint => some endpoint.authority
        | .error _ => none
    | none => none
  requireEq "derived default address" derivedAddress? (some "collector.test:4317")
  requireEq "generic warnings" generic.warnings.length 0

  let tlsDefault := parseConfig
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "https://collector.test:8443")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc") ]
  requireEndpoint "https" tlsDefault.traces "collector.test" 8443 .tls
  let httpsScheme? :=
    match tlsDefault.traces.endpoint with
    | some raw =>
        match Otel.Grpc.Endpoint.parse raw with
        | .ok endpoint => some endpoint.scheme
        | .error _ => none
    | none => none
  requireEq "https scheme" httpsScheme? (some "https")

  let parsed := Otel.Config.parse
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://h:4317")
    , ("OTEL_EXPORTER_OTLP_HEADERS", "a=one%20two,b=2,a=three,broken")
    , ("OTEL_EXPORTER_OTLP_TRACES_HEADERS", "a=5,c=4,=bad")
    , ("OTEL_EXPORTER_OTLP_TIMEOUT", "2500")
    , ("OTEL_EXPORTER_OTLP_TRACES_TIMEOUT", "0")
    , ("OTEL_EXPORTER_OTLP_LOGS_TIMEOUT", "nope") ]
  requireEq "traces header a override"
    (headerValue? parsed.config.traces.headers "a") (some "5")
  requireEq "traces header b inherited"
    (headerValue? parsed.config.traces.headers "b") (some "2")
  requireEq "traces header c"
    (headerValue? parsed.config.traces.headers "c") (some "4")
  requireEq "logs header decoded"
    (headerValue? parsed.config.logs.headers "a") (some "three")
  requireEq "traces timeout zero" parsed.config.traces.timeoutMs 0
  requireEq "logs timeout fallback" parsed.config.logs.timeoutMs 2500
  require "warning generic malformed header"
    (hasWarning parsed.warnings .invalidHeader "OTEL_EXPORTER_OTLP_HEADERS")
  require "warning traces malformed header"
    (hasWarning parsed.warnings .invalidHeader "OTEL_EXPORTER_OTLP_TRACES_HEADERS")
  require "warning logs timeout"
    (hasWarning parsed.warnings .invalidDuration "OTEL_EXPORTER_OTLP_LOGS_TIMEOUT")

  let protocolBad := Otel.Config.parse
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://h:4317")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "http/protobuf") ]
  require "shared http/protobuf enables all" (protocolBad.config.traces.enabled &&
    protocolBad.config.logs.enabled && protocolBad.config.metrics.enabled)
  requireEq "stored http/protobuf protocol"
    protocolBad.config.traces.protocol .httpProtobuf
  requireEq "http/protobuf parser warnings" protocolBad.warnings.length 0
  requireClientConfigureError
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://h:4317")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "http/protobuf") ]
    "no enabled OTLP/gRPC signal"

  let protocolUnsupported := Otel.Config.parse
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://h:4317")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "thrift") ]
  require "unsupported protocol disables all" (!protocolUnsupported.config.traces.enabled &&
    !protocolUnsupported.config.logs.enabled && !protocolUnsupported.config.metrics.enabled)
  require "warning unsupported protocol"
    (hasWarning protocolUnsupported.warnings .unsupportedProtocol
      "OTEL_EXPORTER_OTLP_PROTOCOL")
  requireEq "stored unsupported protocol"
    protocolUnsupported.config.traces.protocol (.unsupported "thrift")

  let protocolOverride := Otel.Config.parse
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://h:4317")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc")
    , ("OTEL_EXPORTER_OTLP_TRACES_PROTOCOL", "http/json") ]
  require "protocol override keeps traces enabled"
    (protocolOverride.config.traces.enabled && protocolOverride.config.logs.enabled &&
      protocolOverride.config.metrics.enabled)
  requireEq "traces protocol override" protocolOverride.config.traces.protocol .httpJson
  requireEq "logs protocol inheritance" protocolOverride.config.logs.protocol .grpc
  requireEq "protocol override parser warnings" protocolOverride.warnings.length 0

  requireClientConfigureError
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://h:4317/v1/traces")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc") ]
    "invalid endpoint"
  requireClientConfigureError
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://h:4317?x=1")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc") ]
    "invalid endpoint"
  requireClientConfigureError
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://user@h:4317")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc") ]
    "invalid endpoint"
  requireClientConfigureError
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "ftp://h:4317")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc") ]
    "invalid endpoint"

  let endpointOverride := Otel.Config.parse
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://a:4317")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc")
    , ("OTEL_EXPORTER_OTLP_TRACES_ENDPOINT", "http://b:4318")
    , ("OTEL_EXPORTER_OTLP_METRICS_ENDPOINT", "http://c:4319") ]
  requireEndpoint "traces override" endpointOverride.config.traces "b" 4318 .cleartext
  requireEndpoint "logs inherit generic" endpointOverride.config.logs "a" 4317 .cleartext
  requireEndpoint "metrics override" endpointOverride.config.metrics "c" 4319 .cleartext

  let defaultEndpoint := Otel.Config.parse
    [ ("OTEL_TRACES_EXPORTER", "otlp")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc")
    , ("OTEL_LOGS_EXPORTER", "none")
    , ("OTEL_METRICS_EXPORTER", "none") ]
  require "explicit otlp without endpoint enabled" defaultEndpoint.config.traces.enabled
  requireEndpoint "default endpoint" defaultEndpoint.config.traces "localhost" 4317 .cleartext
  require "explicit none disables logs" (!defaultEndpoint.config.logs.enabled)

  let noneConflict := Otel.Config.parse
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://h:4317")
    , ("OTEL_TRACES_EXPORTER", "none,otlp") ]
  require "none conflict disables traces" (!noneConflict.config.traces.enabled)
  require "warning none conflict"
    (hasWarning noneConflict.warnings .conflictingExporterNone "OTEL_TRACES_EXPORTER")

  let unknownExporter := Otel.Config.parse
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://h:4317")
    , ("OTEL_TRACES_EXPORTER", "zipkin") ]
  require "unknown exporter disables traces" (!unknownExporter.config.traces.enabled)
  require "warning unknown exporter"
    (hasWarning unknownExporter.warnings .unsupportedExporter "OTEL_TRACES_EXPORTER")

  let sdkDisabled := Otel.Config.parse
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://h:4317")
    , ("OTEL_SDK_DISABLED", "true") ]
  require "sdk disabled" (sdkDisabled.config.sdkDisabled &&
    !sdkDisabled.config.traces.enabled && !sdkDisabled.config.logs.enabled)
  let sdkBad := Otel.Config.parse
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://h:4317")
    , ("OTEL_SDK_DISABLED", "yes") ]
  require "invalid sdk bool falls back false" (!sdkBad.config.sdkDisabled &&
    sdkBad.config.traces.enabled)
  require "warning invalid bool"
    (hasWarning sdkBad.warnings .invalidBool "OTEL_SDK_DISABLED")

  let tlsFields := parseConfig
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "https://collector:4317")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc")
    , ("OTEL_EXPORTER_OTLP_CERTIFICATE", "/ca.pem")
    , ("OTEL_EXPORTER_OTLP_CLIENT_CERTIFICATE", "/client.pem")
    , ("OTEL_EXPORTER_OTLP_CLIENT_KEY", "/key.pem")
    , ("OTEL_EXPORTER_OTLP_TLS_SERVER_NAME", "collector.example")
    , ("OTEL_EXPORTER_OTLP_TRACES_TLS_SERVER_NAME", "traces.example") ]
  requireEq "tls generic ca" tlsFields.logs.certificate (some "/ca.pem")
  requireEq "tls generic cert"
    tlsFields.logs.clientCertificate (some "/client.pem")
  requireEq "tls generic key" tlsFields.logs.clientKey (some "/key.pem")
  requireEq "tls generic server name"
    tlsFields.logs.serverName (some "collector.example")
  requireEq "tls traces server name override"
    tlsFields.traces.serverName (some "traces.example")
  requireEq "tls traces key inherited"
    tlsFields.traces.clientKey (some "/key.pem")

  let _ ← Otel.Config.fromEnvironment

  -- Configure refusals.
  let noSignals := parseConfig
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:9")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc")
    , ("OTEL_TRACES_EXPORTER", "none")
    , ("OTEL_LOGS_EXPORTER", "none")
    , ("OTEL_METRICS_EXPORTER", "none") ]
  match ← Client.new noSignals with
  | .ok client => do
      let _ ← Client.close client
      throw (IO.userError "expected no-enabled refusal")
  | .error error => checkConfigureError error "no enabled OTLP/gRPC signal"

  let mismatch := parseConfig
    [ ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc")
    , ("OTEL_EXPORTER_OTLP_TRACES_ENDPOINT", "http://127.0.0.1:4317")
    , ("OTEL_EXPORTER_OTLP_LOGS_ENDPOINT", "http://127.0.0.1:4318")
    , ("OTEL_TRACES_EXPORTER", "otlp")
    , ("OTEL_LOGS_EXPORTER", "otlp")
    , ("OTEL_METRICS_EXPORTER", "none") ]
  match ← Client.new mismatch with
  | .ok client => do
      let _ ← Client.close client
      throw (IO.userError "expected endpoint mismatch refusal")
  | .error error => checkConfigureError error "endpoint mismatch across enabled signals"

  let badTlsName := parseConfig (tracesOnly "127.0.0.1:9"
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "https://127.0.0.1:9")
    , ("OTEL_EXPORTER_OTLP_TLS_SERVER_NAME", "bad name") ])
  match ← Client.new badTlsName with
  | .ok client => do
      let _ ← Client.close client
      throw (IO.userError "expected invalid TLS configuration refusal")
  | .error error => checkConfigureError error "invalid TLS configuration"

  let missingKey := parseConfig (tracesOnly "127.0.0.1:9"
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "https://127.0.0.1:9")
    , ("OTEL_EXPORTER_OTLP_CLIENT_CERTIFICATE", "/client.pem") ])
  match ← Client.new missingKey with
  | .ok client => do
      let _ ← Client.close client
      throw (IO.userError "expected missing client key refusal")
  | .error error => checkConfigureError error "invalid TLS configuration"

  let valid := parseConfig
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:9")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc") ]
  match ← Client.new valid with
  | .error error => throw (IO.userError s!"valid Client.new refused: {reprStr error}")
  | .ok client =>
      try
        let disabled := { valid with
          traces := { valid.traces with enabled := false } }
        requireConfigureExporter
          (Otel.Grpc.tracesExporter client disabled) "signal is disabled"

        let unsupported := { valid with
          traces := { valid.traces with protocol := .httpJson } }
        requireConfigureExporter
          (Otel.Grpc.tracesExporter client unsupported)
          "unsupported protocol 'http/json' (supported: grpc)"

        let missingEndpoint := { valid with
          traces := { valid.traces with endpoint := none } }
        requireConfigureExporter
          (Otel.Grpc.tracesExporter client missingEndpoint) "missing endpoint"

        let endpointDiffers := { valid with
          traces := { valid.traces with endpoint := some "http://127.0.0.1:10" } }
        requireConfigureExporter
          (Otel.Grpc.tracesExporter client endpointDiffers)
          "endpoint differs from shared channel"

        let badHeader := { valid with
          traces := { valid.traces with headers := [("X-Bad", "v")] } }
        requireConfigureExporter
          (Otel.Grpc.tracesExporter client badHeader)
          "invalid header 'X-Bad':"
      finally
        let _ ← Client.close client

  let tlsGood := parseConfig (tracesOnly "127.0.0.1:9"
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "https://127.0.0.1:9")
    , ("OTEL_EXPORTER_OTLP_TLS_SERVER_NAME", "good.example") ])
  match ← Client.new tlsGood with
  | .error error => throw (IO.userError s!"TLS Client.new refused: {reprStr error}")
  | .ok client =>
      try
        let badTls := { tlsGood with
          traces := { tlsGood.traces with serverName := some "bad name" } }
        requireConfigureExporter
          (Otel.Grpc.tracesExporter client badTls)
          "invalid TLS configuration"
      finally
        let _ ← Client.close client

private def rowExport : IO Unit := withPeer fun peer => do
  let config := parseConfig (peerEnv peer.addr
    [ ("OTEL_EXPORTER_OTLP_HEADERS", "x-generic=base,x-override=generic")
    , ("OTEL_EXPORTER_OTLP_TRACES_HEADERS", "x-override=traces,x-traces=1")
    , ("OTEL_EXPORTER_OTLP_LOGS_HEADERS", "x-override=logs,x-logs=1")
    , ("OTEL_EXPORTER_OTLP_METRICS_HEADERS", "x-override=metrics,x-metrics=1") ])
  let client ←
    match ← Client.new config with
    | .ok client => pure client
    | .error error => throw (IO.userError s!"Client.new refused: {reprStr error}")
  try
    let tracesExporter ←
      match Otel.Grpc.tracesExporter client config with
      | .ok exporter => pure exporter
      | .error error => throw (IO.userError s!"tracesExporter refused: {reprStr error}")
    let logsExporter ←
      match Otel.Grpc.logsExporter client config with
      | .ok exporter => pure exporter
      | .error error => throw (IO.userError s!"logsExporter refused: {reprStr error}")
    let metricsExporter ←
      match Otel.Grpc.metricsExporter client config with
      | .ok exporter => pure exporter
      | .error error => throw (IO.userError s!"metricsExporter refused: {reprStr error}")
    requireEq "traces exporter name" tracesExporter.name "otlp-grpc-traces"
    requireEq "logs exporter name" logsExporter.name "otlp-grpc-logs"
    requireEq "metrics exporter name" metricsExporter.name "otlp-grpc-metrics"
    let traceBatches : List (List Otel.SpanData) :=
      [[sampleSpan "span-1"], [sampleSpan "span-2"]]
    let logBatches : List (List Otel.LogRecord) :=
      [[sampleLog "log-1"], [sampleLog "log-2"]]
    let metricBatches : List (List Otel.MetricData) :=
      [[sampleMetric "metric-1"], [sampleMetric "metric-2"]]
    match ← exportBatches tracesExporter traceBatches with
    | .error detail => throw (IO.userError detail)
    | .ok () => pure ()
    match ← exportBatches logsExporter logBatches with
    | .error detail => throw (IO.userError detail)
    | .ok () => pure ()
    match ← exportBatches metricsExporter metricBatches with
    | .error detail => throw (IO.userError detail)
    | .ok () => pure ()
    let state ← controlState peer.addr
    requireEq "reused OTLP connection count" state.connections 1
    requireEq "OTLP stream count" state.streams 6
    let expected : List (String × ByteArray × String × String × String) :=
      [ (tracePath, Otel.Otlp.Protobuf.encodeTraces [sampleSpan "span-1"],
          "traces", "x-traces", "1")
      , (tracePath, Otel.Otlp.Protobuf.encodeTraces [sampleSpan "span-2"],
          "traces", "x-traces", "1")
      , (logsPath, Otel.Otlp.Protobuf.encodeLogs [sampleLog "log-1"],
          "logs", "x-logs", "1")
      , (logsPath, Otel.Otlp.Protobuf.encodeLogs [sampleLog "log-2"],
          "logs", "x-logs", "1")
      , (metricsPath, Otel.Otlp.Protobuf.encodeMetrics [sampleMetric "metric-1"],
          "metrics", "x-metrics", "1")
      , (metricsPath, Otel.Otlp.Protobuf.encodeMetrics [sampleMetric "metric-2"],
          "metrics", "x-metrics", "1") ]
    checkRequests state.requests expected
    match ← Client.close client with
    | none => pure ()
    | some error => throw (IO.userError s!"Client.close failed: {reprStr error}")
    match ← Client.close client with
    | none => pure ()
    | some error => throw (IO.userError s!"second Client.close failed: {reprStr error}")
    requireExportError "export after close" (← tracesExporter.export []) none "client closed"
      "otlp/grpc traces export failed: client closed"
  finally
    let _ ← Client.close client

private def rowBackend : IO Unit := withPeer fun peer => do
  let config := parseConfig (peerEnv peer.addr
    [("OTEL_EXPORTER_OTLP_HEADERS", "x-backend=1")])
  let backend ←
    match Otel.Otlp.backends.find? (fun backend => backend.protocols.contains .grpc) with
    | some backend => pure backend
    | none => throw (IO.userError "Otel.Otlp.backends has no gRPC backend")
  requireEq "grpc backend name" backend.name "otlp-grpc"
  requireEq "grpc backend protocols" backend.protocols [.grpc]
  let session ←
    match ← backend.start config with
    | .error error => throw (IO.userError s!"gRPC backend start refused: {reprStr error}")
    | .ok session => pure session
  try
    let tracesExporter ←
      match session.tracesExporter config with
      | .ok exporter => pure exporter
      | .error error => throw (IO.userError s!"backend tracesExporter refused: {reprStr error}")
    let logsExporter ←
      match session.logsExporter config with
      | .ok exporter => pure exporter
      | .error error => throw (IO.userError s!"backend logsExporter refused: {reprStr error}")
    let metricsExporter ←
      match session.metricsExporter config with
      | .ok exporter => pure exporter
      | .error error => throw (IO.userError s!"backend metricsExporter refused: {reprStr error}")
    match ← tracesExporter.export [sampleSpan "backend-span"] with
    | .ok () => pure ()
    | .error error => throw (IO.userError s!"backend traces export failed: {reprStr error}")
    match ← logsExporter.export [sampleLog "backend-log"] with
    | .ok () => pure ()
    | .error error => throw (IO.userError s!"backend logs export failed: {reprStr error}")
    match ← metricsExporter.export [sampleMetric "backend-metric"] with
    | .ok () => pure ()
    | .error error => throw (IO.userError s!"backend metrics export failed: {reprStr error}")
    let state ← controlState peer.addr
    requireEq "backend reused connection count" state.connections 1
    requireEq "backend stream count" state.streams 3
  finally
    session.shutdown
    session.shutdown

private def rowError : IO Unit := withPeer fun peer => do
  let unavailableConfig := parseConfig (tracesOnly peer.addr
    [("OTEL_EXPORTER_OTLP_TRACES_HEADERS", "x-smoke-mode=unavailable")])
  let client ←
    match ← Client.new unavailableConfig with
    | .ok client => pure client
    | .error error => throw (IO.userError s!"Client.new refused: {reprStr error}")
  try
    let unavailableExporter ←
      match Otel.Grpc.tracesExporter client unavailableConfig with
      | .ok exporter => pure exporter
      | .error error => throw (IO.userError s!"tracesExporter refused: {reprStr error}")
    requireExportError "unavailable" (← unavailableExporter.export [sampleSpan "error"])
      (some 14) "peer unavailable"
      "otlp/grpc traces export failed: gRPC status unavailable (14): peer unavailable"
    let invalidConfig := { unavailableConfig with
      traces := { unavailableConfig.traces with
        headers := [("x-smoke-mode", "invalid-argument")] } }
    let invalidExporter ←
      match Otel.Grpc.tracesExporter client invalidConfig with
      | .ok exporter => pure exporter
      | .error error => throw (IO.userError s!"tracesExporter refused: {reprStr error}")
    requireExportError "invalid-argument" (← invalidExporter.export [sampleSpan "error"])
      (some 3) "peer invalid argument"
      "otlp/grpc traces export failed: gRPC status invalidArgument (3): peer invalid argument"
  finally
    let _ ← Client.close client

private def rowDeadline : IO Unit := withPeer fun peer => do
  let config := parseConfig (tracesOnly peer.addr
    [ ("OTEL_EXPORTER_OTLP_TRACES_HEADERS", "x-smoke-mode=slow-deadline")
    , ("OTEL_EXPORTER_OTLP_TRACES_TIMEOUT", "100") ])
  let (client, exporter) ← makeTracesClient config
  try
    let result ← withWatchdog 5000 "DEADLINE1 export" (exporter.export [sampleSpan "deadline"])
    requireExportError "deadline" result (some 4) "deadline exceeded"
      "otlp/grpc traces export failed: gRPC status deadlineExceeded (4): deadline exceeded"
  finally
    let _ ← Client.close client

private def rowCancel : IO Unit := withPeer fun peer => do
  let config := parseConfig (tracesOnly peer.addr
    [("OTEL_EXPORTER_OTLP_TRACES_HEADERS", "x-smoke-mode=cancelled")])
  let (client, exporter) ← makeTracesClient config
  try
    requireExportError "cancelled" (← exporter.export [sampleSpan "cancel"])
      (some 1) "call cancelled"
      "otlp/grpc traces export failed: gRPC status cancelled (1): call cancelled"
  finally
    let _ ← Client.close client

private def rowEmpty : IO Unit := withPeer fun peer => do
  let baseConfig := parseConfig (tracesOnly peer.addr [])
  let client ←
    match ← Client.new baseConfig with
    | .ok client => pure client
    | .error error => throw (IO.userError s!"Client.new refused: {reprStr error}")
  try
    let emptyResponseConfig := { baseConfig with
      traces := { baseConfig.traces with
        headers := [("x-smoke-mode", "empty-response")] } }
    let emptyResponseExporter ←
      match Otel.Grpc.tracesExporter client emptyResponseConfig with
      | .ok exporter => pure exporter
      | .error error => throw (IO.userError s!"tracesExporter refused: {reprStr error}")
    match ← emptyResponseExporter.export [sampleSpan "empty-response"] with
    | .ok () => pure ()
    | .error error => throw (IO.userError s!"zero-byte OK response failed: {reprStr error}")

    let noMessageConfig := { baseConfig with
      traces := { baseConfig.traces with
        headers := [("x-smoke-mode", "no-message")] } }
    let noMessageExporter ←
      match Otel.Grpc.tracesExporter client noMessageConfig with
      | .ok exporter => pure exporter
      | .error error => throw (IO.userError s!"tracesExporter refused: {reprStr error}")
    requireExportError "no-message" (← noMessageExporter.export [sampleSpan "no-message"])
      (some 13) "unary response carried no message"
      "otlp/grpc traces export failed: protocol error: unary response carried no message"

    let emptyBatchExporter ←
      match Otel.Grpc.tracesExporter client baseConfig with
      | .ok exporter => pure exporter
      | .error error => throw (IO.userError s!"tracesExporter refused: {reprStr error}")
    match ← emptyBatchExporter.export [] with
    | .ok () => pure ()
    | .error error => throw (IO.userError s!"empty batch failed: {reprStr error}")
    let state ← controlState peer.addr
    match state.requests.reverse with
    | [] => throw (IO.userError "expected recorded empty-batch request")
    | last :: _ => do
        requireEq "empty batch path" last.path tracePath
        requireEq "empty batch payload" last.payloadHex ""
        require "empty batch protobuf valid" last.wireValid
  finally
    let _ ← Client.close client

private def rowTls : IO Unit := withTlsPeer fun peer => do
  require "TLS peer did not report a CA file" (!peer.ca.isEmpty)
  let config := parseConfig
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", s!"https://{peer.addr}")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc")
    , ("OTEL_EXPORTER_OTLP_CERTIFICATE", peer.ca)
    , ("OTEL_TRACES_EXPORTER", "otlp")
    , ("OTEL_LOGS_EXPORTER", "none")
    , ("OTEL_METRICS_EXPORTER", "none") ]
  require "TLS traces signal enabled" config.traces.enabled
  match config.traces.endpoint with
  | none => throw (IO.userError "TLS endpoint missing")
  | some raw =>
      match Otel.Grpc.Endpoint.parse raw with
      | .ok endpoint => requireEq "TLS endpoint security" endpoint.security .tls
      | .error detail => throw (IO.userError s!"TLS endpoint invalid: {detail}")
  let badServerConfig := { config with
    traces := { config.traces with serverName := some "bad name" } }
  match ← Client.new badServerConfig with
  | .ok badClient => do
      let _ ← Client.close badClient
      throw (IO.userError "expected invalid TLS server name refusal from Client.new")
  | .error error => checkConfigureError error "invalid TLS configuration"
  let client ←
    match ← Client.new config with
    | .ok client => pure client
    | .error error => throw (IO.userError s!"TLS Client.new refused: {reprStr error}")
  try
    requireEq "TLS client security" (Client.security client) .tls
    requireEq "TLS client authority" (Client.authority client) peer.addr
    let exporter ←
      match Otel.Grpc.tracesExporter client config with
      | .ok exporter => pure exporter
      | .error error => throw (IO.userError s!"TLS tracesExporter refused: {reprStr error}")
    match ← withWatchdog 10000 "TLS1 export"
        (exporter.export [sampleSpan "tls-verified-span"]) with
    | .ok () => pure ()
    | .error error => throw (IO.userError s!"TLS export failed: {reprStr error}")
    requireConfigureExporter
      (Otel.Grpc.tracesExporter client { config with
        traces := { config.traces with serverName := some "bad name" } })
      "invalid TLS configuration"
  finally
    let _ ← Client.close client

/-! ## Reporting and entry point -/

private def runRow (id : String) (action : IO Unit) : IO Bool := do
  let outcome : Except String Unit ←
    try
      action
      pure (.ok ())
    catch error =>
      pure (.error (toString error))
  match outcome with
  | .ok () =>
      IO.println s!"PASS {id}"
      pure true
  | .error detail =>
      IO.println s!"FAIL {id}: {detail}"
      pure false

def main : IO UInt32 := do
  let failures ← IO.mkRef (0 : Nat)
  let report (id : String) (action : IO Unit) : IO Unit := do
    let ok ← runRow id action
    if !ok then failures.modify (· + 1)
  report "CONFIG1" rowConfig
  report "EXPORT1" rowExport
  report "BACKEND1" rowBackend
  report "ERROR1" rowError
  report "DEADLINE1" rowDeadline
  report "CANCEL1" rowCancel
  report "EMPTY1" rowEmpty
  report "TLS1" rowTls
  let count ← failures.get
  pure (if count == 0 then 0 else 1)

end OtlpGrpcSmoke

def main : IO UInt32 := OtlpGrpcSmoke.main
