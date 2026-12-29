import OtelTest.Foundation
import Otel
import Otel.Install
import Otel.Export
import Otel.Export.Backend
import Otel.Export.OtlpHttpBackend
import Otel.Export.Transport
import Otel.Otlp.Backends
import Otel.Testing

namespace OtelTest

open Otel Otel.Install Otel.Export.Backend Otel.Export.Transport

private abbrev HttpReq := Otel.Export.Transport.HttpRequest
private abbrev HttpResp := Otel.Export.Transport.HttpResponse

private def fixedTraceId : TraceId := ⟨0x0102030405060708, 0x090a0b0c0d0e0f10⟩
private def fixedSpanId : SpanId := ⟨0x1112131415161718⟩

private def awaitTask {α : Type} (t : Task α) (timeoutMs : Nat := 3000) : IO (Option α) := do
  let mut waited := 0
  while !(← IO.hasFinished t) && waited < timeoutMs do
    IO.sleep 5
    waited := waited + 5
  if ← IO.hasFinished t then
    pure (some t.get)
  else
    pure none

private def runBounded {α : Type} (act : IO α) (timeoutMs : Nat := 3000) :
    IO (Option α) := do
  let t ← IO.asTask act
  match ← awaitTask t timeoutMs with
  | some (Except.ok a) => pure (some a)
  | some (Except.error _) => pure none
  | none => pure none

private def recordingTransport (requests : IO.Ref (List HttpReq)) : Transport :=
  { name := "recording"
    send := fun request => do
      requests.modify (· ++ [request])
      pure (Except.ok ({ status := 200, body := "{}" } : HttpResp)) }

private structure TestEnv where
  requests : IO.Ref (List HttpReq)
  console : IO.Ref (List String)
  warns : IO.Ref (List String)
  failures : IO.Ref (List ExportFailure)

private def mkTestEnv : IO TestEnv := do
  pure
    { requests := ← IO.mkRef ([] : List HttpReq)
      console := ← IO.mkRef ([] : List String)
      warns := ← IO.mkRef ([] : List String)
      failures := ← IO.mkRef ([] : List ExportFailure) }

private def optionsFor (te : TestEnv)
    (backends : List OtlpBackend :=
      [Otel.Export.OtlpHttpBackend.backend (recordingTransport te.requests)]) : Options :=
  { clock := Clock.fixed 1700000000000000000
    consoleWrite := fun line => te.console.modify (· ++ [line])
    errorReporter := fun failure => te.failures.modify (· ++ [failure])
    newTraceId := pure fixedTraceId
    newSpanId := pure fixedSpanId
    warn := fun message => te.warns.modify (· ++ [message])
    otlpBackends := backends }

private structure ObservedExport where
  backend : String
  exporterName : String
  protocol : Protocol
  endpoint : Option String
  enabled : Bool
  timeoutMs : Nat
  certificate : Option String
  headers : List (String × String)
  deriving Repr, BEq

private structure FakeRecords where
  trace : IO.Ref (List ObservedExport)
  log : IO.Ref (List ObservedExport)
  metric : IO.Ref (List ObservedExport)
  shutdowns : IO.Ref Nat

private def newFakeRecords : IO FakeRecords := do
  pure
    { trace := ← IO.mkRef ([] : List ObservedExport)
      log := ← IO.mkRef ([] : List ObservedExport)
      metric := ← IO.mkRef ([] : List ObservedExport)
      shutdowns := ← IO.mkRef 0 }

private def makeFakeExporter {α : Type} (backendName signalName : String)
    (configOf : Config → SignalConfig)
    (records : IO.Ref (List ObservedExport)) :
    Config → Except ExportError (Exporter α) :=
  fun config =>
    let sc := configOf config
    Except.ok
      { name := s!"{backendName}-{signalName}"
        «export» := fun _ => do
          records.modify (fun xs => xs ++
            [{ backend := backendName
               exporterName := s!"{backendName}-{signalName}"
               protocol := sc.protocol
               endpoint := sc.endpoint
               enabled := sc.enabled
               timeoutMs := sc.timeoutMs
               certificate := sc.certificate
               headers := sc.headers }])
          pure (Except.ok ()) }

private def mkFakeBackend (backendName : String) (protocols : List Protocol)
    (rec : FakeRecords) : OtlpBackend :=
  { name := backendName
    protocols := protocols
    start := fun _ => pure (Except.ok
        { tracesExporter := makeFakeExporter backendName "traces"
            (fun c => c.traces) rec.trace
          logsExporter := makeFakeExporter backendName "logs"
            (fun c => c.logs) rec.log
          metricsExporter := makeFakeExporter backendName "metrics"
            (fun c => c.metrics) rec.metric
          shutdown := rec.shutdowns.modify (fun n => n + 1) }) }

private def allFakeRecords (rec : FakeRecords) : IO (List ObservedExport) := do
  pure ((← rec.trace.get) ++ (← rec.log.get) ++ (← rec.metric.get))

private def reqByUrl? (requests : List HttpReq) (url : String) : Option HttpReq :=
  requests.find? (fun r => r.url == url)

private def checkBackendSelection (h : Harness) : IO Unit := do
  let te ← mkTestEnv
  let recJson ← newFakeRecords
  let recProto ← newFakeRecords
  let recGrpc ← newFakeRecords
  let recDecoy ← newFakeRecords
  let jsonBackend := mkFakeBackend "json" [.httpJson] recJson
  let protoBackend := mkFakeBackend "proto" [.httpProtobuf] recProto
  let grpcBackend := mkFakeBackend "grpc" [.grpc] recGrpc
  let decoyBackend := mkFakeBackend "decoy" [.httpJson, .httpProtobuf, .grpc] recDecoy
  let env : List (String × String) :=
    [ ("OTEL_EXPORTER_OTLP_TRACES_ENDPOINT", "http://traces.example:1/v1/traces")
    , ("OTEL_EXPORTER_OTLP_TRACES_PROTOCOL", "http/json")
    , ("OTEL_EXPORTER_OTLP_TRACES_TIMEOUT", "1234")
    , ("OTEL_EXPORTER_OTLP_TRACES_HEADERS", "x-trace=abc")
    , ("OTEL_EXPORTER_OTLP_TRACES_CERTIFICATE", " /ca.pem ")
    , ("OTEL_EXPORTER_OTLP_LOGS_ENDPOINT", "http://logs.example:2/v1/logs")
    , ("OTEL_EXPORTER_OTLP_LOGS_PROTOCOL", "http/protobuf")
    , ("OTEL_EXPORTER_OTLP_METRICS_ENDPOINT", "http://metrics.example:3")
    , ("OTEL_EXPORTER_OTLP_METRICS_PROTOCOL", "grpc")
    , ("OTEL_BSP_SCHEDULE_DELAY", "0")
    , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
  let parsed := Config.parse env
  checkEq h "B1 parse warnings empty" parsed.warnings ([] : List Warning)
  let config :=
    { parsed.config with
      traces := { parsed.config.traces with enabled := false }
      logs := { parsed.config.logs with enabled := false }
      metrics := { parsed.config.metrics with enabled := false } }
  let opts := optionsFor te [jsonBackend, protoBackend, grpcBackend, decoyBackend]
  let bundle ← Otel.Install.install config opts
  try
    checkEq h "B1 install warnings empty" bundle.warnings ([] : List InstallWarning)
    checkEq h "B1 active signals canonical" bundle.activeSignals
      [Signal.traces, Signal.logs, Signal.metrics]
    let span ← bundle.tracer.startSpan "b1-span"
    span.endSpan
    Logger.info bundle.logger (Value.string "b1-log")
    let counter ← bundle.meter.counter "b1-metric" {}
    counter.addInt 2
    checkEq h "B1 flush bounded" ((← runBounded bundle.flush) == some ()) true
    checkEq h "B1 transport untouched" (← te.requests.get) ([] : List HttpReq)
    checkEq h "B1 traces select json backend with effective config"
      (← recJson.trace.get)
      ([ { backend := "json", exporterName := "json-traces"
           protocol := .httpJson
           endpoint := some "http://traces.example:1/v1/traces"
           enabled := true, timeoutMs := 1234, certificate := some "/ca.pem"
           headers := [("x-trace", "abc")] } ] : List ObservedExport)
    checkEq h "B1 logs select protobuf backend with effective config"
      (← recProto.log.get)
      ([ { backend := "proto", exporterName := "proto-logs"
           protocol := .httpProtobuf
           endpoint := some "http://logs.example:2/v1/logs"
           enabled := true, timeoutMs := 10000, certificate := none
           headers := [] } ] : List ObservedExport)
    checkEq h "B1 metrics select grpc backend with effective config"
      (← recGrpc.metric.get)
      ([ { backend := "grpc", exporterName := "grpc-metrics"
           protocol := .grpc
           endpoint := some "http://metrics.example:3"
           enabled := true, timeoutMs := 10000, certificate := none
           headers := [] } ] : List ObservedExport)
    checkEq h "B1 json backend serves only traces"
      ((← recJson.log.get) ++ (← recJson.metric.get))
      ([] : List ObservedExport)
    checkEq h "B1 protobuf backend serves only logs"
      ((← recProto.trace.get) ++ (← recProto.metric.get))
      ([] : List ObservedExport)
    checkEq h "B1 grpc backend serves only metrics"
      ((← recGrpc.trace.get) ++ (← recGrpc.log.get))
      ([] : List ObservedExport)
    checkEq h "B1 later matching backend not selected"
      (← allFakeRecords recDecoy) ([] : List ObservedExport)
    checkEq h "B1 flush does not shut down sessions"
      ((← recJson.shutdowns.get, ← recProto.shutdowns.get,
        ← recGrpc.shutdowns.get, ← recDecoy.shutdowns.get))
      (0, 0, 0, 0)
    checkEq h "B1 shutdown bounded" ((← runBounded bundle.shutdown) == some ()) true
    checkEq h "B1 shutdown closes each started session once"
      ((← recJson.shutdowns.get, ← recProto.shutdowns.get,
        ← recGrpc.shutdowns.get, ← recDecoy.shutdowns.get))
      (1, 1, 1, 0)
    checkEq h "B1 repeated shutdown bounded"
      ((← runBounded bundle.shutdown) == some ()) true
    checkEq h "B1 repeated shutdown does not close sessions again"
      ((← recJson.shutdowns.get, ← recProto.shutdowns.get,
        ← recGrpc.shutdowns.get, ← recDecoy.shutdowns.get))
      (1, 1, 1, 0)
    checkEq h "B1 warn sink empty" (← te.warns.get) ([] : List String)
    checkEq h "B1 no export failures" (← te.failures.get) ([] : List ExportFailure)
  finally
    let _ ← runBounded bundle.shutdown

private def checkBackendFirstMatchSharedSession (h : Harness) : IO Unit := do
  let te ← mkTestEnv
  let recShared ← newFakeRecords
  let recSecond ← newFakeRecords
  let sharedBackend := mkFakeBackend "shared" [.httpJson, .httpProtobuf, .grpc] recShared
  let secondBackend := mkFakeBackend "second" [.httpJson, .httpProtobuf, .grpc] recSecond
  let env : List (String × String) :=
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://collector.example:4318/")
    , ("OTEL_EXPORTER_OTLP_TRACES_PROTOCOL", "http/json")
    , ("OTEL_EXPORTER_OTLP_LOGS_PROTOCOL", "http/protobuf")
    , ("OTEL_EXPORTER_OTLP_METRICS_PROTOCOL", "grpc")
    , ("OTEL_BSP_SCHEDULE_DELAY", "0")
    , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
  let parsed := Config.parse env
  checkEq h "B2 parse warnings empty" parsed.warnings ([] : List Warning)
  let opts := optionsFor te [sharedBackend, secondBackend]
  let bundle ← Otel.Install.install parsed.config opts
  try
    checkEq h "B2 install warnings empty" bundle.warnings ([] : List InstallWarning)
    checkEq h "B2 active signals canonical" bundle.activeSignals
      [Signal.traces, Signal.logs, Signal.metrics]
    let span ← bundle.tracer.startSpan "b2-span"
    span.endSpan
    Logger.info bundle.logger (Value.string "b2-log")
    let counter ← bundle.meter.counter "b2-metric" {}
    counter.addInt 1
    checkEq h "B2 flush bounded" ((← runBounded bundle.flush) == some ()) true
    checkEq h "B2 first backend selected for all signals"
      ((← recShared.trace.get).map (fun r => (r.backend, r.protocol)) ++
        (← recShared.log.get).map (fun r => (r.backend, r.protocol)) ++
        (← recShared.metric.get).map (fun r => (r.backend, r.protocol)))
      ([ ("shared", Protocol.httpJson)
       , ("shared", Protocol.httpProtobuf)
       , ("shared", Protocol.grpc) ] : List (String × Protocol))
    checkEq h "B2 resolved endpoints per protocol"
      ((← recShared.trace.get).map (fun r => r.endpoint) ++
        (← recShared.log.get).map (fun r => r.endpoint) ++
        (← recShared.metric.get).map (fun r => r.endpoint))
      ([ some "http://collector.example:4318/v1/traces"
       , some "http://collector.example:4318/v1/logs"
       , some "http://collector.example:4318" ] : List (Option String))
    checkEq h "B2 second matching backend unused"
      (← allFakeRecords recSecond) ([] : List ObservedExport)
    checkEq h "B2 flush leaves sessions open"
      ((← recShared.shutdowns.get), (← recSecond.shutdowns.get)) (0, 0)
    checkEq h "B2 shutdown bounded" ((← runBounded bundle.shutdown) == some ()) true
    checkEq h "B2 one shared session shut down once"
      ((← recShared.shutdowns.get), (← recSecond.shutdowns.get)) (1, 0)
    checkEq h "B2 repeated shutdown bounded"
      ((← runBounded bundle.shutdown) == some ()) true
    checkEq h "B2 repeated shutdown keeps count one"
      ((← recShared.shutdowns.get), (← recSecond.shutdowns.get)) (1, 0)
    checkEq h "B2 transport untouched" (← te.requests.get) ([] : List HttpReq)
  finally
    let _ ← runBounded bundle.shutdown

private def checkBackendUnlinked (h : Harness) : IO Unit := do
  let te ← mkTestEnv
  let recJson ← newFakeRecords
  let jsonBackend := mkFakeBackend "json" [.httpJson] recJson
  let env : List (String × String) :=
    [ ("OTEL_TRACES_EXPORTER", "otlp")
    , ("OTEL_LOGS_EXPORTER", "none")
    , ("OTEL_METRICS_EXPORTER", "none")
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", "grpc")
    , ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://collector.example:4317")
    , ("OTEL_BSP_SCHEDULE_DELAY", "0")
    , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
  let parsed := Config.parse env
  checkEq h "B3 parse warnings empty" parsed.warnings ([] : List Warning)
  let opts := optionsFor te [jsonBackend]
  let bundle ← Otel.Install.install parsed.config opts
  try
    checkEq h "B3 unlinked protocol warning emitted"
      bundle.warnings
      ([ InstallWarning.unlinkedProtocol Signal.traces "grpc"
       , InstallWarning.noExporter [Signal.traces, Signal.logs, Signal.metrics] ]
        : List InstallWarning)
    checkEq h "B3 unlinked warning exact message"
      (InstallWarning.message (.unlinkedProtocol .traces "grpc"))
      "traces: requested OTLP protocol 'grpc' has no linked backend; exporter omitted"
    checkEq h "B3 warn sink emits exact messages in order"
      (← te.warns.get)
      (bundle.warnings.map InstallWarning.message)
    checkEq h "B3 bundle inert" true
      (bundle.activeSignals == ([] : List Signal) && bundle.isInert)
    checkEq h "B3 no OTLP exporter built or started" true
      ((← allFakeRecords recJson).isEmpty && (← recJson.shutdowns.get) == 0)
    checkEq h "B3 flush bounded" ((← runBounded bundle.flush) == some ()) true
    checkEq h "B3 shutdown bounded" ((← runBounded bundle.shutdown) == some ()) true
    checkEq h "B3 unstarted session never shut down" (← recJson.shutdowns.get) 0
    checkEq h "B3 no transport requests" (← te.requests.get) ([] : List HttpReq)
  finally
    let _ ← runBounded bundle.shutdown

  let teEmpty ← mkTestEnv
  let envEmpty : List (String × String) :=
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://collector.example:4318")
    , ("OTEL_BSP_SCHEDULE_DELAY", "0")
    , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
  let parsedEmpty := Config.parse envEmpty
  let bundleEmpty ← Otel.Install.install parsedEmpty.config
    (optionsFor teEmpty ([] : List OtlpBackend))
  try
    checkEq h "B3 some [] links no backend and omits all OTLP exporters"
      bundleEmpty.warnings
      ([ InstallWarning.unlinkedProtocol Signal.traces "http/json"
       , InstallWarning.unlinkedProtocol Signal.logs "http/json"
       , InstallWarning.unlinkedProtocol Signal.metrics "http/json"
       , InstallWarning.noExporter [Signal.traces, Signal.logs, Signal.metrics] ]
        : List InstallWarning)
    checkEq h "B3 some [] warning message names http/json"
      (InstallWarning.message (.unlinkedProtocol .logs "http/json"))
      "logs: requested OTLP protocol 'http/json' has no linked backend; exporter omitted"
    checkEq h "B3 some [] warn sink emits in order"
      (← teEmpty.warns.get)
      (bundleEmpty.warnings.map InstallWarning.message)
    checkEq h "B3 some [] bundle inert" true
      (bundleEmpty.activeSignals == ([] : List Signal) && bundleEmpty.isInert)
    checkEq h "B3 some [] flush bounded"
      ((← runBounded bundleEmpty.flush) == some ()) true
    checkEq h "B3 some [] shutdown bounded"
      ((← runBounded bundleEmpty.shutdown) == some ()) true
    checkEq h "B3 some [] no transport requests"
      (← teEmpty.requests.get) ([] : List HttpReq)
  finally
    let _ ← runBounded bundleEmpty.shutdown

  let teUnsupported ← mkTestEnv
  let configUnsupported : Config :=
    { traces :=
        { exporters := [ExporterKind.otlp]
          endpoint := some "http://collector.example:4317"
          protocol := Protocol.unsupported "grpc"
          enabled := true }
      logs := { exporters := [] }
      metrics := { exporters := [] } }
  let bundleUnsupported ← Otel.Install.install configUnsupported
    (optionsFor teUnsupported [jsonBackend])
  try
    checkEq h "B3 unsupported protocol remains distinct from unlinked"
      bundleUnsupported.warnings
      ([ InstallWarning.unsupportedProtocol Signal.traces "grpc"
       , InstallWarning.noExporter [Signal.traces, Signal.logs, Signal.metrics] ]
        : List InstallWarning)
    checkEq h "B3 unsupported protocol does not start backend"
      ((← allFakeRecords recJson).isEmpty && (← recJson.shutdowns.get) == 0) true
    checkEq h "B3 unsupported flush bounded"
      ((← runBounded bundleUnsupported.flush) == some ()) true
    checkEq h "B3 unsupported shutdown bounded"
      ((← runBounded bundleUnsupported.shutdown) == some ()) true
    checkEq h "B3 unsupported protocol never starts or runs backend" true
      ((← allFakeRecords recJson).isEmpty && (← recJson.shutdowns.get) == 0)
  finally
    let _ ← runBounded bundleUnsupported.shutdown

private def checkDefaultHttpAdapter (h : Harness) : IO Unit := do
  let te ← mkTestEnv
  let env : List (String × String) :=
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:4318")
    , ("OTEL_TRACES_EXPORTER", "otlp")
    , ("OTEL_LOGS_EXPORTER", "otlp")
    , ("OTEL_METRICS_EXPORTER", "none")
    , ("OTEL_BSP_SCHEDULE_DELAY", "0")
    , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
  let parsed := Config.parse env
  checkEq h "B4 parse warnings empty" parsed.warnings ([] : List Warning)
  let opts := optionsFor te
  let bundle ← Otel.Install.install parsed.config opts
  try
    checkEq h "B4 default backend warnings only inert metrics"
      bundle.warnings
      ([ InstallWarning.noExporter [Signal.metrics]] : List InstallWarning)
    checkEq h "B4 active traces and logs" bundle.activeSignals
      [Signal.traces, Signal.logs]
    let span ← bundle.tracer.startSpan "b4-span"
    span.endSpan
    Logger.info bundle.logger (Value.string "b4-log")
    checkEq h "B4 flush bounded" ((← runBounded bundle.flush) == some ()) true
    let requests := ← te.requests.get
    checkEq h "B4 default HTTP adapter sends both requests"
      (requests.length, (requests.map (fun r => r.url)).eraseDups.length) (2, 2)
    let traceReq := reqByUrl? requests "http://127.0.0.1:4318/v1/traces"
    let logReq := reqByUrl? requests "http://127.0.0.1:4318/v1/logs"
    check h "B4 trace request carries span JSON and content type"
      (match traceReq with
       | some req =>
           req.method == "POST" &&
             req.headers.contains ("Content-Type", "application/json") &&
             req.body.contains "b4-span"
       | none => false)
      "missing or malformed trace request"
    check h "B4 log request carries log JSON and content type"
      (match logReq with
       | some req =>
           req.method == "POST" &&
             req.headers.contains ("Content-Type", "application/json") &&
             req.body.contains "b4-log"
       | none => false)
      "missing or malformed log request"
    checkEq h "B4 no export failures" (← te.failures.get) ([] : List ExportFailure)
    checkEq h "B4 shutdown bounded" ((← runBounded bundle.shutdown) == some ()) true
    checkEq h "B4 repeated shutdown bounded"
      ((← runBounded bundle.shutdown) == some ()) true
    let directBackend := Otel.Export.OtlpHttpBackend.backend (recordingTransport te.requests)
    checkEq h "B4 default HTTP backend name" directBackend.name "otlp-http"
    checkEq h "B4 default HTTP backend advertises both HTTP protocols"
      directBackend.protocols [Protocol.httpJson, Protocol.httpProtobuf]
    match ← directBackend.start parsed.config with
    | Except.ok session =>
        session.shutdown
        check h "B4 default HTTP session starts and shuts down" true
    | Except.error _ =>
        check h "B4 default HTTP session starts and shuts down" false
  finally
    let _ ← runBounded bundle.shutdown

private def checkBackendLogSinks (h : Harness) : IO Unit := do
  let te ← mkTestEnv
  let recEnv ← newFakeRecords
  let envBackend := mkFakeBackend "grpc-env" [.grpc] recEnv
  let env : List (String × String) :=
    [ ("OTEL_TRACES_EXPORTER", "none")
    , ("OTEL_METRICS_EXPORTER", "none")
    , ("OTEL_LOGS_EXPORTER", "otlp")
    , ("OTEL_EXPORTER_OTLP_LOGS_ENDPOINT", "http://logs.example:4317")
    , ("OTEL_EXPORTER_OTLP_LOGS_PROTOCOL", "grpc")
    , ("OTEL_BSP_SCHEDULE_DELAY", "0")
    , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
  let parsed := Config.parse env
  checkEq h "B5 env parse warnings empty" parsed.warnings ([] : List Warning)
  let config :=
    { parsed.config with logSinks := [{ kind := .stdout, enabled := false }] }
  let bundle ← Otel.Install.install config (optionsFor te [envBackend])
  try
    checkEq h "B5 env log sink uses linked backend and warns only inert signals"
      bundle.warnings
      ([ InstallWarning.noExporter [Signal.traces, Signal.metrics]] : List InstallWarning)
    checkEq h "B5 env logs active" bundle.activeSignals [Signal.logs]
    Logger.info bundle.logger (Value.string "b5-env-log")
    checkEq h "B5 env flush bounded" ((← runBounded bundle.flush) == some ()) true
    checkEq h "B5 env fake backend received log with effective config"
      (← recEnv.log.get)
      ([ { backend := "grpc-env", exporterName := "grpc-env-logs"
           protocol := .grpc
           endpoint := some "http://logs.example:4317"
           enabled := true, timeoutMs := 10000, certificate := none
           headers := [] } ] : List ObservedExport)
    checkEq h "B5 env transport untouched" (← te.requests.get) ([] : List HttpReq)
    checkEq h "B5 env flush does not shut down session" (← recEnv.shutdowns.get) 0
    checkEq h "B5 env shutdown bounded" ((← runBounded bundle.shutdown) == some ()) true
    checkEq h "B5 env session shut down once" (← recEnv.shutdowns.get) 1
    checkEq h "B5 env repeated shutdown bounded"
      ((← runBounded bundle.shutdown) == some ()) true
    checkEq h "B5 env repeated shutdown keeps count one"
      (← recEnv.shutdowns.get) 1
  finally
    let _ ← runBounded bundle.shutdown

  let teProg ← mkTestEnv
  let recProg ← newFakeRecords
  let progBackend := mkFakeBackend "grpc-prog" [.grpc] recProg
  let baseParsed := Config.parse
    [ ("OTEL_TRACES_EXPORTER", "none")
    , ("OTEL_LOGS_EXPORTER", "none")
    , ("OTEL_METRICS_EXPORTER", "none")
    , ("OTEL_BSP_SCHEDULE_DELAY", "0")
    , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
  let progConfig :=
    { baseParsed.config with
      logSinks :=
        [ { kind := .otlp, delivery := .direct
            otlp :=
              { endpoint := some "http://prog.example:4317"
                protocol := Protocol.grpc } } ] }
  let progBundle ← Otel.Install.install progConfig (optionsFor teProg [progBackend])
  try
    checkEq h "B5 programmatic log sink uses linked backend"
      progBundle.warnings
      ([ InstallWarning.noExporter [Signal.traces, Signal.metrics]] : List InstallWarning)
    checkEq h "B5 programmatic logs active" progBundle.activeSignals [Signal.logs]
    Logger.info progBundle.logger (Value.string "b5-prog-log")
    checkEq h "B5 programmatic flush bounded"
      ((← runBounded progBundle.flush) == some ()) true
    checkEq h "B5 programmatic fake backend received log with effective config"
      (← recProg.log.get)
      ([ { backend := "grpc-prog", exporterName := "grpc-prog-logs"
           protocol := .grpc
           endpoint := some "http://prog.example:4317"
           enabled := true, timeoutMs := 10000, certificate := none
           headers := [] } ] : List ObservedExport)
    checkEq h "B5 programmatic transport untouched"
      (← teProg.requests.get) ([] : List HttpReq)
    checkEq h "B5 programmatic flush does not shut down session"
      (← recProg.shutdowns.get) 0
    checkEq h "B5 programmatic shutdown bounded"
      ((← runBounded progBundle.shutdown) == some ()) true
    checkEq h "B5 programmatic session shut down once" (← recProg.shutdowns.get) 1
    let _ ← runBounded progBundle.shutdown
    checkEq h "B5 programmatic repeated shutdown keeps count one"
      (← recProg.shutdowns.get) 1
  finally
    let _ ← runBounded progBundle.shutdown

  let teUnlinked ← mkTestEnv
  let unlinkedConfig :=
    { baseParsed.config with
      logSinks :=
        [ { kind := .otlp, delivery := .direct
            otlp :=
              { endpoint := some "http://prog.example:4317"
                protocol := Protocol.grpc } } ] }
  let unlinkedBundle ← Otel.Install.install unlinkedConfig
    (optionsFor teUnlinked ([] : List OtlpBackend))
  try
    checkEq h "B5 programmatic unlinked protocol warns explicitly"
      unlinkedBundle.warnings
      ([ InstallWarning.unlinkedProtocol Signal.logs "grpc"
       , InstallWarning.noExporter [Signal.traces, Signal.logs, Signal.metrics] ]
        : List InstallWarning)
    checkEq h "B5 programmatic unlinked warning exact message"
      (InstallWarning.message (.unlinkedProtocol .logs "grpc"))
      "logs: requested OTLP protocol 'grpc' has no linked backend; exporter omitted"
    checkEq h "B5 programmatic unlinked bundle inert" true
      (unlinkedBundle.activeSignals == ([] : List Signal) && unlinkedBundle.isInert)
    checkEq h "B5 programmatic unlinked warn sink matches"
      (← teUnlinked.warns.get)
      (unlinkedBundle.warnings.map InstallWarning.message)
    checkEq h "B5 programmatic unlinked flush bounded"
      ((← runBounded unlinkedBundle.flush) == some ()) true
    checkEq h "B5 programmatic unlinked shutdown bounded"
      ((← runBounded unlinkedBundle.shutdown) == some ()) true
    checkEq h "B5 programmatic unlinked no transport requests"
      (← teUnlinked.requests.get) ([] : List HttpReq)
  finally
    let _ ← runBounded unlinkedBundle.shutdown

  let teEnvUnlinked ← mkTestEnv
  let envUnlinkedConfig :=
    { parsed.config with logSinks := [{ kind := .stdout, enabled := false }] }
  let envUnlinkedBundle ← Otel.Install.install envUnlinkedConfig
    (optionsFor teEnvUnlinked ([] : List OtlpBackend))
  try
    checkEq h "B5 env unlinked protocol warns explicitly"
      envUnlinkedBundle.warnings
      ([ InstallWarning.unlinkedProtocol Signal.logs "grpc"
       , InstallWarning.noExporter [Signal.traces, Signal.logs, Signal.metrics] ]
        : List InstallWarning)
    checkEq h "B5 env unlinked warn sink matches"
      (← teEnvUnlinked.warns.get)
      (envUnlinkedBundle.warnings.map InstallWarning.message)
    checkEq h "B5 env unlinked bundle inert" true
      (envUnlinkedBundle.activeSignals == ([] : List Signal) &&
        envUnlinkedBundle.isInert)
    checkEq h "B5 env unlinked flush bounded"
      ((← runBounded envUnlinkedBundle.flush) == some ()) true
    checkEq h "B5 env unlinked shutdown bounded"
      ((← runBounded envUnlinkedBundle.shutdown) == some ()) true
    checkEq h "B5 env unlinked no transport requests"
      (← teEnvUnlinked.requests.get) ([] : List HttpReq)
  finally
    let _ ← runBounded envUnlinkedBundle.shutdown

private def checkOtlpBackendsList (h : Harness) : IO Unit := do
  let names := Otel.Otlp.backends.map (fun backend => backend.name)
  checkEq h "B6 Otel.Otlp.backends names" names ["otlp-http", "otlp-grpc"]
  let protocols := Otel.Otlp.backends.flatMap (fun backend => backend.protocols)
  check h "B6 backends list covers http/json"
    (protocols.contains Protocol.httpJson)
  check h "B6 backends list covers http/protobuf"
    (protocols.contains Protocol.httpProtobuf)
  check h "B6 backends list covers grpc"
    (protocols.contains Protocol.grpc)
  checkEq h "B6 backends list protocol count" protocols.length 3

def checkBackend (h : Harness) : IO Unit := do
  checkBackendSelection h
  checkBackendFirstMatchSharedSession h
  checkBackendUnlinked h
  checkDefaultHttpAdapter h
  checkBackendLogSinks h
  checkOtlpBackendsList h

end OtelTest
