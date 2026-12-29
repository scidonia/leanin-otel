import OtelTest.Foundation
import Otel
import Otel.Install
import Otel.Testing
import Lean.Data.Json

namespace OtelTest

open Otel Otel.Install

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

private def runBounded {α : Type} (act : IO α) (timeoutMs : Nat := 3000) : IO (Option α) := do
  let t ← IO.asTask act
  match ← awaitTask t timeoutMs with
  | some (Except.ok a) => pure (some a)
  | some (Except.error _) => pure none
  | none => pure none

private structure TestEnv where
  console : IO.Ref (List String)
  warns : IO.Ref (List String)
  failures : IO.Ref (List ExportFailure)
  opts : Options

private def mkTestEnv : IO TestEnv := do
  let console ← IO.mkRef ([] : List String)
  let warns ← IO.mkRef ([] : List String)
  let failures ← IO.mkRef ([] : List ExportFailure)
  let manualClock ← Otel.Testing.ManualClock.new 1700000000000000000 0
  let opts : Options :=
    { clock := manualClock.clock
      consoleWrite := fun line => console.modify (· ++ [line])
      errorReporter := fun failure => failures.modify (· ++ [failure])
      newTraceId := pure fixedTraceId
      newSpanId := pure fixedSpanId
      warn := fun message => warns.modify (· ++ [message]) }
  pure
    { console := console
      warns := warns
      failures := failures
      opts := opts }

private def registerBundle (bundles : IO.Ref (List Otel.Install.Telemetry))
    (bundle : Otel.Install.Telemetry) : IO Otel.Install.Telemetry := do
  bundles.modify (· ++ [bundle])
  pure bundle

private def shutdownAll (bundles : IO.Ref (List Otel.Install.Telemetry)) : IO Unit := do
  let bs ← bundles.get
  for b in bs do
    let _ ← runBounded b.shutdown

private def insertString (s : String) : List String → List String
  | [] => [s]
  | x :: xs =>
      if (compare s x) != .gt then s :: x :: xs
      else x :: insertString s xs

private def sortStrings (xs : List String) : List String :=
  xs.foldl (fun acc s => insertString s acc) []

private def jObj? (j : Lean.Json) (k : String) : Option Lean.Json :=
  match j.getObjVal? k with
  | .ok v => some v
  | .error _ => none

private def jStr? (j : Lean.Json) : Option String :=
  match j.getStr? with
  | .ok s => some s
  | .error _ => none

private def jArr? (j : Lean.Json) : Option (List Lean.Json) :=
  match j.getArr? with
  | .ok a => some a.toList
  | .error _ => none

private def jsonInt? (j : Lean.Json) : Option Int :=
  match j.getInt? with
  | .ok n => some n
  | .error _ => none

private def parseObj? (s : String) : Option Lean.Json :=
  match Lean.Json.parse s with
  | .ok j => some j
  | .error _ => none

private def fieldStr? (j : Lean.Json) (k : String) : Option String :=
  (jObj? j k).bind jStr?

private def nestedStr? (j : Lean.Json) (path : List String) : Option String :=
  match path with
  | [] => jStr? j
  | k :: rest => (jObj? j k).bind (fun v => nestedStr? v rest)

private def firstGroup? (j : Lean.Json) (root child : String) : Option Lean.Json := do
  let groups ← (jObj? j root).bind jArr?
  let group ← groups[0]?
  let inner ← (jObj? group child).bind jArr?
  inner[0]?

private def firstSpanName? (j : Lean.Json) : Option String := do
  let scopeSpan ← firstGroup? j "resourceSpans" "scopeSpans"
  let spans ← (jObj? scopeSpan "spans").bind jArr?
  let span ← spans[0]?
  fieldStr? span "name"

private def traceCounts? (j : Lean.Json) : Option (Nat × Nat × Nat) := do
  let groups ← (jObj? j "resourceSpans").bind jArr?
  let group ← groups[0]?
  let scopes ← (jObj? group "scopeSpans").bind jArr?
  let scopeGroup ← scopes[0]?
  let spans ← (jObj? scopeGroup "spans").bind jArr?
  pure (groups.length, scopes.length, spans.length)

private def firstLogRecord? (j : Lean.Json) : Option Lean.Json := do
  let scopeLog ← firstGroup? j "resourceLogs" "scopeLogs"
  let records ← (jObj? scopeLog "logRecords").bind jArr?
  records[0]?

private def logCounts? (j : Lean.Json) : Option (Nat × Nat × Nat) := do
  let groups ← (jObj? j "resourceLogs").bind jArr?
  let group ← groups[0]?
  let scopes ← (jObj? group "scopeLogs").bind jArr?
  let scopeGroup ← scopes[0]?
  let records ← (jObj? scopeGroup "logRecords").bind jArr?
  pure (groups.length, scopes.length, records.length)

private def bodyStringValue? (record : Lean.Json) : Option String :=
  (jObj? record "body").bind (fun body => fieldStr? body "stringValue")

private def firstMetric? (j : Lean.Json) : Option Lean.Json := do
  let scopeMetric ← firstGroup? j "resourceMetrics" "scopeMetrics"
  let metrics ← (jObj? scopeMetric "metrics").bind jArr?
  metrics[0]?

private def metricCounts? (j : Lean.Json) : Option (Nat × Nat × Nat) := do
  let groups ← (jObj? j "resourceMetrics").bind jArr?
  let group ← groups[0]?
  let scopes ← (jObj? group "scopeMetrics").bind jArr?
  let scopeGroup ← scopes[0]?
  let metrics ← (jObj? scopeGroup "metrics").bind jArr?
  pure (groups.length, scopes.length, metrics.length)

private def sumAsInt? (metric : Lean.Json) : Option String := do
  let sum ← jObj? metric "sum"
  let points ← (jObj? sum "dataPoints").bind jArr?
  let point ← points[0]?
  fieldStr? point "asInt"

private def resourceAttrsJson? (j : Lean.Json) (root : String) : Option Lean.Json := do
  let groups ← (jObj? j root).bind jArr?
  let group ← groups[0]?
  let resource ← jObj? group "resource"
  jObj? resource "attributes"

private def otlpAttrPairs? (j : Lean.Json) : Option (List (String × String)) := do
  let items ← jArr? j
  items.mapM fun item => do
    let key ← fieldStr? item "key"
    let value ← jObj? item "value"
    let text ← fieldStr? value "stringValue"
    pure (key, text)

private def attrStringPairs (attrs : Attributes) : List (String × String) :=
  attrs.map fun (key, value) =>
    match value with
    | .string s => (key, s)
    | _ => (key, "")

private def resourceAttrsOk (j : Lean.Json) (root : String)
    (expected : List (String × String)) : Bool :=
  match resourceAttrsJson? j root with
  | some attrs => otlpAttrPairs? attrs == some expected
  | none => false

private def scopeOk (j : Lean.Json) (root child : String) (scope : Scope) : Bool :=
  match (firstGroup? j root child).bind (fun s => jObj? s "scope") with
  | some sc =>
      fieldStr? sc "name" == some scope.name &&
        fieldStr? sc "version" == some scope.version
  | none => false
private def checkIn2 (h : Harness) : IO Unit := do
  let te ← mkTestEnv
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let in2Env : List (String × String) :=
      [ ("OTEL_SDK_DISABLED", "true")
      , ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:4318")
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse in2Env
    let bundle ← registerBundle bundles (← Otel.Install.installFromParseResult parsed te.opts)
    checkEq h "IN2 sdkDisabled parse has no warnings" parsed.warnings ([] : List Warning)
    checkEq h "IN2 active signals empty" bundle.activeSignals ([] : List Signal)
    checkEq h "IN2 bundle is inert" bundle.isInert true
    checkEq h "IN2 warnings are exactly sdkDisabled" bundle.warnings
      [InstallWarning.sdkDisabled]
    checkEq h "IN2 warn emitted sdkDisabled once" (← te.warns.get)
      [InstallWarning.sdkDisabled.message]
    checkEq h "IN2 tracer inert" bundle.tracer.isInert true
    checkEq h "IN2 logger inert" bundle.logger.queue.isNone true
    checkEq h "IN2 meter scope retained" bundle.meter.scope bundle.scope
    let span ← bundle.tracer.startSpan "in2-span"
    checkEq h "IN2 tracer span is non-recording" span.isRecording false
    Logger.info bundle.logger (Value.string "in2-log")
    let counter ← bundle.meter.counter "in2-counter" {}
    counter.addInt 1
    checkEq h "IN2 flush bounded" ((← runBounded bundle.flush) == some ()) true
    checkEq h "IN2 shutdown bounded" ((← runBounded bundle.shutdown) == some ()) true
    checkEq h "IN2 repeated shutdown bounded"
      ((← runBounded bundle.shutdown) == some ()) true
    checkEq h "IN2 no console output or failures after record flush shutdown" true
      ((← te.console.get).isEmpty && (← te.failures.get).isEmpty)
  finally
    shutdownAll bundles

private def checkIn3 (h : Harness) : IO Unit := do
  let cases : List (String × List (String × String)) :=
    [ ("empty endpoint", [("OTEL_EXPORTER_OTLP_ENDPOINT", "")])
    , ("unset endpoint", []) ]
  for (caseLabel, env) in cases do
    let te ← mkTestEnv
    let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
    try
      let parsed := Config.parse env
      let bundle ← registerBundle bundles
        (← Otel.Install.installFromParseResult parsed te.opts)
      checkEq h s!"IN3 {caseLabel} parse warnings empty" parsed.warnings
        ([] : List Warning)
      checkEq h s!"IN3 {caseLabel} active signals empty" bundle.activeSignals
        ([] : List Signal)
      checkEq h s!"IN3 {caseLabel} bundle is inert" bundle.isInert true
      checkEq h s!"IN3 {caseLabel} warnings single grouped noExporter" bundle.warnings
        [InstallWarning.noExporter [Signal.traces, Signal.logs, Signal.metrics]]
      checkEq h s!"IN3 {caseLabel} warn emitted once with matching message"
        (← te.warns.get)
        [(InstallWarning.noExporter [Signal.traces, Signal.logs, Signal.metrics]).message]
      checkEq h s!"IN3 {caseLabel} inert handles" true
        (bundle.tracer.isInert && bundle.logger.queue.isNone &&
          bundle.meter.scope == bundle.scope)
      let span ← bundle.tracer.startSpan "in3-span"
      span.endSpan
      Logger.info bundle.logger (Value.string "in3-log")
      let counter ← bundle.meter.counter "in3-counter" {}
      counter.addInt 1
      let flushOk ← runBounded bundle.flush
      let shutdownOk ← runBounded bundle.shutdown
      checkEq h s!"IN3 {caseLabel} flush bounded" (flushOk == some ()) true
      checkEq h s!"IN3 {caseLabel} shutdown bounded" (shutdownOk == some ()) true
      checkEq h s!"IN3 {caseLabel} no console output or failures" true
        ((← te.console.get).isEmpty && (← te.failures.get).isEmpty)
    finally
      shutdownAll bundles

private def checkIn5 (h : Harness) : IO Unit := do
  let teA ← mkTestEnv
  let bundlesA ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let in5aEnv : List (String × String) :=
      [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:4318")
      , ("OTEL_EXPORTER_OTLP_PROTOCOL", "bogus")
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse in5aEnv
    let w : Warning := (parsed.warnings[0]?).getD
      { code := WarningCode.invalidBool, «variable» := "", value := "", message := "" }
    checkEq h "IN5A config warning unsupported protocol" true
      (parsed.warnings.length == 1 &&
        w.code == WarningCode.unsupportedProtocol &&
        w.«variable» == "OTEL_EXPORTER_OTLP_PROTOCOL" &&
        w.value == "bogus" &&
        w.message.contains "unsupported protocol" &&
        w.message.contains "bogus")
    let bundle ← registerBundle bundlesA
      (← Otel.Install.installFromParseResult parsed teA.opts)
    checkEq h "IN5A warnings preserve config then noExporter" bundle.warnings
      [ InstallWarning.config w
      , InstallWarning.noExporter [Signal.traces, Signal.logs, Signal.metrics] ]
    checkEq h "IN5A warn emits each warning once in order" true
      ((← teA.warns.get) == bundle.warnings.map InstallWarning.message &&
        (← teA.warns.get).length == 2)
    checkEq h "IN5A active signals empty and inert" true
      (bundle.activeSignals == ([] : List Signal) && bundle.isInert &&
        bundle.tracer.isInert && bundle.logger.queue.isNone &&
        bundle.meter.scope == bundle.scope)
    let span ← bundle.tracer.startSpan "in5-a"
    span.endSpan
    Logger.info bundle.logger (Value.string "in5-a-log")
    let counter ← bundle.meter.counter "in5-a-metric" {}
    counter.addInt 1
    let flushOk ← runBounded bundle.flush
    let shutdownOk ← runBounded bundle.shutdown
    checkEq h "IN5A flush and shutdown bounded" true
      (flushOk == some () && shutdownOk == some ())
    checkEq h "IN5A no console output or failures" true
      ((← teA.console.get).isEmpty && (← teA.failures.get).isEmpty)
  finally
    shutdownAll bundlesA
  let teB ← mkTestEnv
  let bundlesB ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let in5bConfig : Config :=
      { traces :=
          { exporters := [ExporterKind.otlp]
            endpoint := some "http://127.0.0.1:4318/v1/traces"
            protocol := Protocol.unsupported "grpc"
            enabled := true }
        logs := { exporters := [] }
        metrics := { exporters := [] }
        batch := { scheduleDelayMs := 0 }
        metricExportIntervalMs := 0 }
    let bundle ← registerBundle bundlesB (← Otel.Install.install in5bConfig teB.opts)
    checkEq h "IN5B install warning unsupportedProtocol" bundle.warnings
      [ InstallWarning.unsupportedProtocol Signal.traces "grpc"
      , InstallWarning.noExporter [Signal.traces, Signal.logs, Signal.metrics] ]
    checkEq h "IN5B warn emits both messages in order" (← teB.warns.get)
      (bundle.warnings.map InstallWarning.message)
    checkEq h "IN5B handles inert" true
      (bundle.activeSignals == ([] : List Signal) && bundle.isInert &&
        bundle.tracer.isInert && bundle.logger.queue.isNone &&
        bundle.meter.scope == bundle.scope)
    let span ← bundle.tracer.startSpan "in5-b"
    span.endSpan
    Logger.info bundle.logger (Value.string "in5-b-log")
    let counter ← bundle.meter.counter "in5-b-metric" {}
    counter.addInt 1
    let flushOk ← runBounded bundle.flush
    let shutdownOk ← runBounded bundle.shutdown
    checkEq h "IN5B flush and shutdown bounded" true
      (flushOk == some () && shutdownOk == some ())
  finally
    shutdownAll bundlesB

private def checkIn6 (h : Harness) : IO Unit := do
  let teB ← mkTestEnv
  let bundlesB ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let in6bEnv : List (String × String) :=
      [ ("OTEL_TRACES_EXPORTER", "console")
      , ("OTEL_LOGS_EXPORTER", "none")
      , ("OTEL_METRICS_EXPORTER", "none")
      , ("OTEL_CONSOLE_FORMAT", "otlp")
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse in6bEnv
    let bundle ← registerBundle bundlesB
      (← Otel.Install.installFromParseResult parsed teB.opts)
    checkEq h "IN6B parse warnings empty" parsed.warnings ([] : List Warning)
    checkEq h "IN6B active signals traces only" true
      (bundle.activeSignals == [Signal.traces] && !bundle.isInert)
    checkEq h "IN6B warnings noExporter logs metrics" bundle.warnings
      [InstallWarning.noExporter [Signal.logs, Signal.metrics]]
    let span ← bundle.tracer.startSpan "in6-b"
    span.endSpan
    checkEq h "IN6B flush bounded" ((← runBounded bundle.flush) == some ()) true
    let lines ← teB.console.get
    checkEq h "IN6B console writes one OTLP payload line" lines.length 1
    let payloadOk :=
      match lines with
      | [line] =>
          match parseObj? (line.trimAscii.toString) with
          | some j =>
              traceCounts? j == some (1, 1, 1) &&
                firstSpanName? j == some "in6-b"
          | none => false
      | _ => false
    checkEq h "IN6B OTLP payload parsed with one span" payloadOk true
  finally
    shutdownAll bundlesB
  let teC ← mkTestEnv
  let bundlesC ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let in6cEnv : List (String × String) :=
      [ ("OTEL_TRACES_EXPORTER", "file")
      , ("OTEL_LOGS_EXPORTER", "none")
      , ("OTEL_METRICS_EXPORTER", "none") ]
    let parsed := Config.parse in6cEnv
    let bundle ← registerBundle bundlesC
      (← Otel.Install.installFromParseResult parsed teC.opts)
    let warningsOk :=
      match bundle.warnings with
      | [InstallWarning.exporterRefused signal err, InstallWarning.noExporter signals] =>
          signal == Signal.traces &&
            signals == [Signal.traces, Signal.logs, Signal.metrics] &&
            err.operation == "configure" &&
            err.message.contains "file traces exporter refused" &&
            err.message.contains "path is empty" &&
            err.details == "" && err.status == none
      | _ => false
    checkEq h "IN6C warnings refused file then noExporter" warningsOk true
    checkEq h "IN6C warn emits refused and noExporter once in order"
      (← teC.warns.get) (bundle.warnings.map InstallWarning.message)
    checkEq h "IN6C handles inert" true
      (bundle.activeSignals == ([] : List Signal) && bundle.isInert &&
        bundle.tracer.isInert && bundle.logger.queue.isNone &&
        bundle.meter.scope == bundle.scope)
    let span ← bundle.tracer.startSpan "in6-c"
    span.endSpan
    Logger.info bundle.logger (Value.string "in6-c-log")
    let counter ← bundle.meter.counter "in6-c-metric" {}
    counter.addInt 1
    let flushOk ← runBounded bundle.flush
    let shutdownOk ← runBounded bundle.shutdown
    checkEq h "IN6C flush and shutdown bounded" true
      (flushOk == some () && shutdownOk == some ())
    checkEq h "IN6C no console writes or failures" true
      ((← teC.console.get).isEmpty && (← teC.failures.get).isEmpty)
  finally
    shutdownAll bundlesC
  let teD ← mkTestEnv
  let bundlesD ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let in6dEnv : List (String × String) :=
      [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:4318")
      , ("OTEL_TRACES_EXPORTER", "none")
      , ("OTEL_LOGS_EXPORTER", "none")
      , ("OTEL_METRICS_EXPORTER", "none")
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse in6dEnv
    let bundle ← registerBundle bundlesD
      (← Otel.Install.installFromParseResult parsed teD.opts)
    checkEq h "IN6D parse warnings empty" parsed.warnings ([] : List Warning)
    checkEq h "IN6D active signals empty" true
      (bundle.activeSignals == ([] : List Signal) && bundle.isInert)
    checkEq h "IN6D warnings one grouped noExporter" true
      (bundle.warnings ==
          [InstallWarning.noExporter [Signal.traces, Signal.logs, Signal.metrics]] &&
        (← teD.warns.get) == bundle.warnings.map InstallWarning.message)
    checkEq h "IN6D handles inert" true
      (bundle.tracer.isInert && bundle.logger.queue.isNone &&
        bundle.meter.scope == bundle.scope)
    let span ← bundle.tracer.startSpan "in6-d"
    span.endSpan
    Logger.info bundle.logger (Value.string "in6-d-log")
    let counter ← bundle.meter.counter "in6-d-metric" {}
    counter.addInt 1
    let flushOk ← runBounded bundle.flush
    let shutdownOk ← runBounded bundle.shutdown
    checkEq h "IN6D flush bounded" (flushOk == some ()) true
    checkEq h "IN6D shutdown bounded" (shutdownOk == some ()) true
    checkEq h "IN6D no console output" (← teD.console.get) ([] : List String)
  finally
    shutdownAll bundlesD

private def checkIn9 (h : Harness) : IO Unit := do
  let in9Env : List (String × String) :=
    [ ("OTEL_TRACES_EXPORTER", "none")
    , ("OTEL_LOGS_EXPORTER", "console")
    , ("OTEL_METRICS_EXPORTER", "none")
    , ("OTEL_CONSOLE_FORMAT", "flat")
    , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
  let parsed := Config.parse in9Env
  Otel.Global.clearTelemetry
  let teA ← mkTestEnv
  let teB ← mkTestEnv
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    check h "IN9 global slot is empty before install"
      (← Otel.Global.currentTelemetry).isNone
    let bundleA ← registerBundle bundles
      (← Otel.Install.installFromParseResult parsed teA.opts)
    check h "IN9 install populates global slot"
      (← Otel.Global.currentTelemetry).isSome
    Logger.info Otel.Global.logger (Value.string "in9-a-log")
    checkEq h "IN9 bundle A flush bounded" ((← runBounded bundleA.flush) == some ()) true
    checkEq h "IN9 global logger resolves bundle A" (← teA.console.get).length 1
    checkEq h "IN9 bundle B console untouched" (← teB.console.get) ([] : List String)

    let bundleB ← registerBundle bundles
      (← Otel.Install.installFromParseResult parsed teB.opts)
    check h "IN9 second install replaces global slot"
      (← Otel.Global.currentTelemetry).isSome
    Logger.info Otel.Global.logger (Value.string "in9-b-log")
    checkEq h "IN9 bundle B flush bounded" ((← runBounded bundleB.flush) == some ()) true
    checkEq h "IN9 global logger resolves bundle B" (← teB.console.get).length 1
    checkEq h "IN9 bundle A console unchanged by B" (← teA.console.get).length 1

    Logger.info bundleA.logger (Value.string "in9-a-explicit-log")
    checkEq h "IN9 explicit bundle A flush bounded"
      ((← runBounded bundleA.flush) == some ()) true
    checkEq h "IN9 explicit bundle A exports to own provider while slot holds bundle B"
      (← teA.console.get).length 2
    checkEq h "IN9 explicit bundle A does not write through slot bundle B"
      (← teB.console.get).length 1

    checkEq h "IN9 older bundle shutdown bounded"
      ((← runBounded bundleA.shutdown) == some ()) true
    check h "IN9 older bundle shutdown leaves newer slot installed"
      (← Otel.Global.currentTelemetry).isSome
    Logger.info Otel.Global.logger (Value.string "in9-b-log-2")
    checkEq h "IN9 bundle B flush after older shutdown bounded"
      ((← runBounded bundleB.flush) == some ()) true
    checkEq h "IN9 global logger still resolves bundle B" (← teB.console.get).length 2

    checkEq h "IN9 matching bundle shutdown bounded"
      ((← runBounded bundleB.shutdown) == some ()) true
    check h "IN9 matching shutdown clears global slot"
      (← Otel.Global.currentTelemetry).isNone
    checkEq h "IN9 repeated shutdown bounded"
      ((← runBounded bundleB.shutdown) == some ()) true
    check h "IN9 repeated shutdown keeps slot clear"
      (← Otel.Global.currentTelemetry).isNone

    let bundleC ← registerBundle bundles
      (← Otel.Install.installFromParseResult parsed teA.opts)
    Otel.Global.clearTelemetry
    check h "IN9 clearTelemetry clears global slot"
      (← Otel.Global.currentTelemetry).isNone
    let bundleD ← registerBundle bundles
      (← Otel.Install.installFromParseResult parsed teB.opts)
    check h "IN9 install after clearTelemetry populates global slot"
      (← Otel.Global.currentTelemetry).isSome
    checkEq h "IN9 pre-clear bundle shutdown bounded"
      ((← runBounded bundleC.shutdown) == some ()) true
    check h "IN9 pre-clear bundle shutdown cannot clear newer generation"
      (← Otel.Global.currentTelemetry).isSome
    checkEq h "IN9 newest bundle shutdown bounded"
      ((← runBounded bundleD.shutdown) == some ()) true
    check h "IN9 newest bundle shutdown clears global slot"
      (← Otel.Global.currentTelemetry).isNone

    let disabledParsed := Config.parse [("OTEL_SDK_DISABLED", "true")]
    let teDisabled ← mkTestEnv
    let disabledBundle ← registerBundle bundles
      (← Otel.Install.installFromParseResult disabledParsed teDisabled.opts)
    check h "IN9 disabled install populates global slot"
      (← Otel.Global.currentTelemetry).isSome
    check h "IN9 disabled install bundle is inert" disabledBundle.isInert
    let disabledSpan ← Otel.Global.tracer.startSpan "in9-disabled-span"
    check h "IN9 disabled slot tracer is non-recording" (!disabledSpan.isRecording)
    checkEq h "IN9 disabled bundle shutdown bounded"
      ((← runBounded disabledBundle.shutdown) == some ()) true
    check h "IN9 disabled bundle shutdown clears global slot"
      (← Otel.Global.currentTelemetry).isNone
  finally
    shutdownAll bundles
    Otel.Global.clearTelemetry

private def inCleanRoot (root : System.FilePath) : IO Unit := do
  if ← root.pathExists then
    IO.FS.removeDirAll root

private def countingClock (reads : IO.Ref Nat) (unixNanos : Nat) : Clock :=
  { nowUnixNanos := do
      reads.modify (fun n => n + 1)
      pure unixNanos
    monoNanos := do
      reads.modify (fun n => n + 1)
      pure 0 }

private def checkIn10B (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-install-in10b"
  inCleanRoot root
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let filePath := (root / "disabled.log").toString
    let reads ← IO.mkRef 0
    let stdoutRef ← IO.mkRef ([] : List String)
    let stderrRef ← IO.mkRef ([] : List String)
    let warnRef ← IO.mkRef ([] : List String)
    let failureRef ← IO.mkRef ([] : List ExportFailure)
    let opts : Options :=
      { clock := countingClock reads 1234
        consoleWrite := fun _ => pure ()
        errorReporter := fun failure => failureRef.modify (· ++ [failure])
        newTraceId := pure fixedTraceId
        newSpanId := pure fixedSpanId
        warn := fun message => warnRef.modify (· ++ [message])
        stdoutWrite := fun chunk => stdoutRef.modify (· ++ [chunk])
        stderrWrite := fun chunk => stderrRef.modify (· ++ [chunk]) }
    let in10bEnv : List (String × String) :=
      [ ("OTEL_TRACES_EXPORTER", "none")
      , ("OTEL_LOGS_EXPORTER", "none")
      , ("OTEL_METRICS_EXPORTER", "none")
      , ("OTEL_FILE_PATH", filePath)
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse in10bEnv
    let config :=
      { parsed.config with
        logSinks :=
          [ { kind := .stdout, enabled := false, delivery := .direct }
          , { kind := .file, enabled := false }
          , { kind := .otlp, enabled := false }
          , { kind := .file, format := some .pretty }
          , { kind := .otlp }
          , { kind := .otlp
              otlp :=
                { endpoint := some "http://127.0.0.1:9/v1/logs"
                  protocol := .unsupported "grpc" } } ] }
    let bundle ← registerBundle bundles
      (← Otel.Install.installFromParseResult { parsed with config := config } opts)
    let refusedCount :=
      (bundle.warnings.filter (fun w =>
        match w with
        | .exporterRefused .logs _ => true
        | _ => false)).length
    let unsupportedCount :=
      (bundle.warnings.filter (fun w =>
        match w with
        | .unsupportedProtocol .logs _ => true
        | _ => false)).length
    let unlinkedCount :=
      (bundle.warnings.filter (fun w =>
        match w with
        | .unlinkedProtocol .logs _ => true
        | _ => false)).length
    let noExporterSignals :=
      (bundle.warnings.filterMap (fun w =>
        match w with
        | .noExporter signals => some signals
        | _ => none)).flatten
    checkEq h "IN10B exactly one refused enabled config sink"
      refusedCount 1
    checkEq h "IN10B exactly one unlinked protocol warning"
      unlinkedCount 1
    checkEq h "IN10B exactly one unsupported protocol warning"
      unsupportedCount 1
    check h
      "IN10B no warnings from disabled entries"
      (bundle.warnings.length == 4)
      s!"warnings: {repr bundle.warnings}"
    check h "IN10B inert logs named in noExporter"
      (noExporterSignals.contains Signal.logs &&
        noExporterSignals.contains Signal.traces &&
        noExporterSignals.contains Signal.metrics)
      s!"noExporter signals: {repr noExporterSignals}"
    checkEq h "IN10B logs signal inert" bundle.isInert true
    checkEq h "IN10B active signals empty" bundle.activeSignals ([] : List Signal)
    let fileP : System.FilePath := root / "disabled.log"
    check h "IN10B disabled file creates no file"
      (!(← fileP.pathExists))
      "disabled file sink created a file"
    Logger.info bundle.logger (Value.string "in10b-no-work")
    Logger.error bundle.logger (Value.string "in10b-no-work")
    checkEq h "IN10B disabled sinks read no clock" (← reads.get) 0
    checkEq h "IN10B disabled sinks write no stdout"
      (← stdoutRef.get) ([] : List String)
    checkEq h "IN10B disabled sinks write no stderr"
      (← stderrRef.get) ([] : List String)
    checkEq h "IN10B flush bounded" ((← runBounded bundle.flush) == some ()) true
    checkEq h "IN10B shutdown bounded" ((← runBounded bundle.shutdown) == some ()) true
    checkEq h "IN10B flush/shutdown still read no clock" (← reads.get) 0
    check h "IN10B disabled file still absent after lifecycle"
      (!(← fileP.pathExists))
      "disabled file sink created a file during lifecycle"
  finally
    shutdownAll bundles
    inCleanRoot root

private def checkIn10D (h : Harness) : IO Unit := do
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let asyncOut ← IO.mkRef ([] : List String)
    let opts : Options :=
      { clock := Clock.fixed 7 (1000)
        consoleWrite := fun _ => pure ()
        errorReporter := fun _ => pure ()
        newTraceId := pure fixedTraceId
        newSpanId := pure fixedSpanId
        warn := fun _ => pure ()
        stdoutWrite := fun chunk => asyncOut.modify (· ++ [chunk]) }
    let config :=
      { (Config.parse []).config with
        logSinks :=
          [ { kind := .stdout
              delivery := .async (capacity := 8) (batchSize := 4)
                (batchDelayMillis := 60000) } ] }
    let bundle ← registerBundle bundles (← Otel.Install.install config opts)
    Logger.info bundle.logger (Value.string "in10d-info")
    checkEq h "IN10D async sink holds record before flush"
      (← asyncOut.get) ([] : List String)
    checkEq h "IN10D flush drains async config sink"
      ((← runBounded bundle.flush) == some ()) true
    let flushedOut ← asyncOut.get
    check h "IN10D flushed sink wrote info record"
      (flushedOut.length == 1 &&
        flushedOut.any (fun chunk => chunk.contains "in10d-info"))
      s!"async out: {repr flushedOut}"
    Logger.warn bundle.logger (Value.string "in10d-warn")
    checkEq h "IN10D warning queued until flush/shutdown"
      (← asyncOut.get).length 1
    checkEq h "IN10D shutdown drains pending async sink"
      ((← runBounded bundle.shutdown) == some ()) true
    let shutdownOut ← asyncOut.get
    check h "IN10D shutdown wrote pending warn record"
      (shutdownOut.length == 2 &&
        shutdownOut.any (fun chunk => chunk.contains "in10d-warn"))
      s!"async out: {repr shutdownOut}"
    let afterShutdown := ← asyncOut.get
    checkEq h "IN10D repeated shutdown bounded"
      ((← runBounded bundle.shutdown) == some ()) true
    checkEq h "IN10D repeated shutdown writes nothing"
      (← asyncOut.get) afterShutdown
    Logger.error bundle.logger (Value.string "in10d-after-shutdown")
    let stats ← Logger.sinkStats bundle.logger
    let stdoutStats :=
      (stats.find? (fun entry => entry.1 == "stdout")).map (fun entry => entry.2)
    checkEq h "IN10D post-shutdown record counted as shutdown drop"
      (stdoutStats.map (fun s =>
        (s.accepted, s.exportedRecords, s.shutdownDrops, s.stopped)))
      (some (2, 2, 1, true))
    checkEq h "IN10D post-shutdown record not written"
      (← asyncOut.get) afterShutdown

    let teLegacy ← mkTestEnv
    let legacyEnv : List (String × String) :=
      [ ("OTEL_TRACES_EXPORTER", "none")
      , ("OTEL_LOGS_EXPORTER", "console")
      , ("OTEL_METRICS_EXPORTER", "none")
      , ("OTEL_CONSOLE_FORMAT", "flat")
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let legacyParsed := Config.parse legacyEnv
    checkEq h "IN10D legacy parsed config has empty logSinks"
      legacyParsed.config.logSinks ([] : List LogSinkConfig)
    let legacyBundle ← registerBundle bundles
      (← Otel.Install.installFromParseResult legacyParsed teLegacy.opts)
    check h "IN10D legacy path keeps single export queue"
      legacyBundle.logger.queue.isSome
      "legacy logger has no queue"
    check h "IN10D legacy logger has no sinks"
      legacyBundle.logger.sinks.isEmpty
      "legacy logger unexpectedly has sinks"
    checkEq h "IN10D legacy sink stats empty"
      (← Logger.sinkStats legacyBundle.logger) ([] : List (String × SinkStats))
    Logger.info legacyBundle.logger (Value.string "in10d-legacy")
    checkEq h "IN10D legacy flush bounded"
      ((← runBounded legacyBundle.flush) == some ()) true
    checkEq h "IN10D legacy console delivers record"
      (← teLegacy.console.get).length 1
  finally
    shutdownAll bundles

private def checkLsi2 (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-install-lsi2"
  inCleanRoot root
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let fileP : System.FilePath := root / "disabled.log"
    let filePath := fileP.toString
    let reads ← IO.mkRef 0
    let stdoutRef ← IO.mkRef ([] : List String)
    let stderrRef ← IO.mkRef ([] : List String)
    let warnRef ← IO.mkRef ([] : List String)
    let failureRef ← IO.mkRef ([] : List ExportFailure)
    let opts : Options :=
      { clock := countingClock reads 1234
        consoleWrite := fun _ => pure ()
        errorReporter := fun failure => failureRef.modify (· ++ [failure])
        newTraceId := pure fixedTraceId
        newSpanId := pure fixedSpanId
        warn := fun message => warnRef.modify (· ++ [message])
        stdoutWrite := fun chunk => stdoutRef.modify (· ++ [chunk])
        stderrWrite := fun chunk => stderrRef.modify (· ++ [chunk]) }
    let lsi2Env : List (String × String) :=
      [ ("OTEL_TRACES_EXPORTER", "none")
      , ("OTEL_LOGS_EXPORTER", "none")
      , ("OTEL_METRICS_EXPORTER", "none")
      , ("OTEL_FILE_PATH", filePath)
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse lsi2Env
    let config :=
      { parsed.config with
        logSinks :=
          [ { kind := .stdout, enabled := false, delivery := .direct }
          , { kind := .file, enabled := false, format := some .pretty
              file := { path := "" } }
          , { kind := .otlp, enabled := false
              otlp :=
                { endpoint := some "http://127.0.0.1:9/v1/logs"
                  protocol := .unsupported "grpc" } }
          , { kind := .file, format := some .pretty }
          , { kind := .otlp }
          , { kind := .otlp
              otlp :=
                { endpoint := some "http://127.0.0.1:9/v1/logs"
                  protocol := .unsupported "grpc" } } ] }
    let bundle ← registerBundle bundles
      (← Otel.Install.installFromParseResult { parsed with config := config } opts)
    let refusedCount :=
      (bundle.warnings.filter (fun w =>
        match w with
        | .exporterRefused .logs _ => true
        | _ => false)).length
    let unsupportedCount :=
      (bundle.warnings.filter (fun w =>
        match w with
        | .unsupportedProtocol .logs _ => true
        | _ => false)).length
    let unlinkedCount :=
      (bundle.warnings.filter (fun w =>
        match w with
        | .unlinkedProtocol .logs _ => true
        | _ => false)).length
    let noExporterSignals :=
      (bundle.warnings.filterMap (fun w =>
        match w with
        | .noExporter signals => some signals
        | _ => none)).flatten
    checkEq h "LSI2 exactly one refused enabled config sink"
      refusedCount 1
    checkEq h "LSI2 exactly one unlinked protocol warning"
      unlinkedCount 1
    checkEq h "LSI2 exactly one unsupported protocol warning"
      unsupportedCount 1
    checkEq h "LSI2 warnings exclude disabled entries"
      bundle.warnings.length 4
    check h "LSI2 noExporter warning names logs traces metrics"
      (noExporterSignals.contains Signal.logs &&
        noExporterSignals.contains Signal.traces &&
        noExporterSignals.contains Signal.metrics)
      s!"noExporter signals: {repr noExporterSignals}"
    checkEq h "LSI2 logs signal inert" bundle.isInert true
    checkEq h "LSI2 active signals empty" bundle.activeSignals ([] : List Signal)
    check h "LSI2 disabled file creates no file"
      (!(← fileP.pathExists))
      "disabled file sink created a file"
    Logger.info bundle.logger (Value.string "lsi2-no-work-info")
    Logger.error bundle.logger (Value.string "lsi2-no-work-error")
    checkEq h "LSI2 disabled/invalid sinks read no clock" (← reads.get) 0
    checkEq h "LSI2 disabled/invalid sinks write no stdout"
      (← stdoutRef.get) ([] : List String)
    checkEq h "LSI2 disabled/invalid sinks write no stderr"
      (← stderrRef.get) ([] : List String)
    let disabledStats ← Logger.sinkStats bundle.logger
    checkEq h "LSI2 disabled handles present three"
      disabledStats.length 3
    check h "LSI2 disabled handles have zero stats"
      (disabledStats.all (fun entry =>
        let s := entry.2
        s.accepted == 0 && s.exportedRecords == 0 && s.failedRecords == 0 &&
          s.failedBatches == 0 && s.overflowDrops == 0 && s.shutdownDrops == 0 &&
          s.pendingRecords == 0 && s.inFlightRecords == 0 && !s.stopped))
      s!"disabled stats: {repr disabledStats}"
    checkEq h "LSI2 flush bounded" ((← runBounded bundle.flush) == some ()) true
    checkEq h "LSI2 shutdown bounded" ((← runBounded bundle.shutdown) == some ()) true
    checkEq h "LSI2 flush/shutdown still read no clock" (← reads.get) 0
    check h "LSI2 disabled file still absent after lifecycle"
      (!(← fileP.pathExists))
      "disabled file sink created a file during lifecycle"

    let reads2 ← IO.mkRef 0
    let thresholdOut ← IO.mkRef ([] : List String)
    let thresholdOpts : Options :=
      { opts with
        clock := countingClock reads2 1234
        stdoutWrite := fun chunk => thresholdOut.modify (· ++ [chunk]) }
    let thresholdConfig :=
      { parsed.config with
        logSinks :=
          [ { kind := .stdout, minSeverity := .error, delivery := .direct } ] }
    let thresholdBundle ← registerBundle bundles
      (← Otel.Install.install thresholdConfig thresholdOpts)
    let readsBefore := ← reads2.get
    Logger.info thresholdBundle.logger (Value.string "lsi2-below")
    checkEq h "LSI2 below-threshold info read no clock"
      ((← reads2.get) - readsBefore) 0
    checkEq h "LSI2 below-threshold info wrote nothing"
      (← thresholdOut.get) ([] : List String)
    let belowStatsList ← Logger.sinkStats thresholdBundle.logger
    let belowStats :=
      (belowStatsList.find? (fun entry => entry.1 == "stdout")).map (fun entry => entry.2)
    checkEq h "LSI2 below-threshold info has zero stats"
      (belowStats.map (fun s =>
        (s.accepted, s.exportedRecords, s.failedRecords, s.pendingRecords)))
      (some (0, 0, 0, 0))
    Logger.error thresholdBundle.logger (Value.string "lsi2-at-threshold")
    checkEq h "LSI2 at-threshold error reads clock once"
      ((← reads2.get) - readsBefore) 1
    let thresholdChunks ← thresholdOut.get
    checkEq h "LSI2 at-threshold error wrote one chunk" thresholdChunks.length 1
    check h "LSI2 at-threshold pretty chunk carries error body"
      (thresholdChunks.any (fun chunk => chunk.contains "lsi2-at-threshold"))
      s!"threshold chunks: {repr thresholdChunks}"
    let afterStatsList ← Logger.sinkStats thresholdBundle.logger
    let afterStats :=
      (afterStatsList.find? (fun entry => entry.1 == "stdout")).map (fun entry => entry.2)
    checkEq h "LSI2 at-threshold stats"
      (afterStats.map (fun s =>
        (s.accepted, s.exportedRecords, s.failedRecords, s.pendingRecords)))
      (some (1, 1, 0, 0))
  finally
    shutdownAll bundles
    inCleanRoot root

private def checkLsi4 (h : Harness) : IO Unit := do
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let asyncOut ← IO.mkRef ([] : List String)
    let opts : Options :=
      { clock := Clock.fixed 7 (1000)
        consoleWrite := fun _ => pure ()
        errorReporter := fun _ => pure ()
        newTraceId := pure fixedTraceId
        newSpanId := pure fixedSpanId
        warn := fun _ => pure ()
        stdoutWrite := fun chunk => asyncOut.modify (· ++ [chunk]) }
    let config :=
      { (Config.parse []).config with
        logSinks :=
          [ { kind := .stdout
              delivery := .async (capacity := 8) (batchSize := 4)
                (batchDelayMillis := 60000) } ] }
    let bundle ← registerBundle bundles (← Otel.Install.install config opts)
    Logger.info bundle.logger (Value.string "lsi4-info")
    checkEq h "LSI4 async sink holds info before flush"
      (← asyncOut.get) ([] : List String)
    checkEq h "LSI4 flush drains async sink"
      ((← runBounded bundle.flush) == some ()) true
    let flushedOut ← asyncOut.get
    checkEq h "LSI4 flush wrote exactly info record" flushedOut.length 1
    check h "LSI4 flushed record carries info body"
      (flushedOut.any (fun chunk => chunk.contains "lsi4-info"))
      s!"async out: {repr flushedOut}"
    Logger.warn bundle.logger (Value.string "lsi4-warn")
    checkEq h "LSI4 warning queued without writing"
      (← asyncOut.get).length 1
    checkEq h "LSI4 shutdown drains pending warn"
      ((← runBounded bundle.shutdown) == some ()) true
    let shutdownOut ← asyncOut.get
    check h "LSI4 shutdown wrote pending warn once"
      (shutdownOut.length == 2 &&
        shutdownOut.any (fun chunk => chunk.contains "lsi4-warn"))
      s!"async out: {repr shutdownOut}"
    let afterShutdown := ← asyncOut.get
    checkEq h "LSI4 repeated shutdown bounded"
      ((← runBounded bundle.shutdown) == some ()) true
    checkEq h "LSI4 repeated shutdown writes nothing new"
      (← asyncOut.get) afterShutdown
    Logger.error bundle.logger (Value.string "lsi4-after-shutdown")
    checkEq h "LSI4 post-shutdown record not written"
      (← asyncOut.get) afterShutdown
    let stats ← Logger.sinkStats bundle.logger
    let stdoutStats :=
      (stats.find? (fun entry => entry.1 == "stdout")).map (fun entry => entry.2)
    checkEq h "LSI4 post-shutdown stats count shutdown drop"
      (stdoutStats.map (fun s =>
        (s.accepted, s.exportedRecords, s.shutdownDrops, s.stopped)))
      (some (2, 2, 1, true))

    let teLegacy ← mkTestEnv
    let legacyEnv : List (String × String) :=
      [ ("OTEL_TRACES_EXPORTER", "none")
      , ("OTEL_LOGS_EXPORTER", "console")
      , ("OTEL_METRICS_EXPORTER", "none")
      , ("OTEL_CONSOLE_FORMAT", "flat")
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let legacyParsed := Config.parse legacyEnv
    checkEq h "LSI4 legacy parsed config has empty logSinks"
      legacyParsed.config.logSinks ([] : List LogSinkConfig)
    let legacyBundle ← registerBundle bundles
      (← Otel.Install.installFromParseResult legacyParsed teLegacy.opts)
    check h "LSI4 legacy path keeps single export queue"
      legacyBundle.logger.queue.isSome
      "legacy logger has no queue"
    check h "LSI4 legacy logger has no sinks"
      legacyBundle.logger.sinks.isEmpty
      "legacy logger unexpectedly has sinks"
    checkEq h "LSI4 legacy sink stats empty"
      (← Logger.sinkStats legacyBundle.logger) ([] : List (String × SinkStats))
    Logger.info legacyBundle.logger (Value.string "lsi4-legacy")
    checkEq h "LSI4 legacy flush bounded"
      ((← runBounded legacyBundle.flush) == some ()) true
    let legacyConsole ← teLegacy.console.get
    checkEq h "LSI4 legacy console delivers one record" legacyConsole.length 1
    check h "LSI4 legacy console line carries info body"
      (legacyConsole.any (fun chunk => chunk.contains "lsi4-legacy"))
      s!"legacy console: {repr legacyConsole}"
  finally
    shutdownAll bundles


private def checkInDefaultNoBackend (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-install-no-backend"
  inCleanRoot root
  let te ← mkTestEnv
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let fileP : System.FilePath := root / "app.log"
    let env : List (String × String) :=
      [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:4318")
      , ("OTEL_TRACES_EXPORTER", "console,otlp")
      , ("OTEL_LOGS_EXPORTER", "file,otlp")
      , ("OTEL_METRICS_EXPORTER", "none")
      , ("OTEL_CONSOLE_FORMAT", "flat")
      , ("OTEL_FILE_PATH", fileP.toString)
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse env
    checkEq h "IN11 parse warnings empty" parsed.warnings ([] : List Warning)
    check h "IN11 default options link no OTLP backend"
      (({} : Options).otlpBackends).isEmpty
    let bundle ← registerBundle bundles
      (← Otel.Install.installFromParseResult parsed te.opts)
    checkEq h "IN11 unlinked warnings explicit and noExporter metrics"
      bundle.warnings
      ([ InstallWarning.unlinkedProtocol Signal.traces "http/json"
       , InstallWarning.unlinkedProtocol Signal.logs "http/json"
       , InstallWarning.noExporter [Signal.metrics] ]
        : List InstallWarning)
    checkEq h "IN11 warn sink receives exact warning messages"
      (← te.warns.get) (bundle.warnings.map InstallWarning.message)
    check h "IN11 unlinked message names protocol and omission"
      (bundle.warnings.any (fun w =>
        InstallWarning.message w ==
          "traces: requested OTLP protocol 'http/json' has no linked backend; exporter omitted"))
      s!"warnings: {repr bundle.warnings}"
    checkEq h "IN11 console and file signals remain active"
      bundle.activeSignals [Signal.traces, Signal.logs]
    let span ← bundle.tracer.startSpan "in11-span"
    span.endSpan
    Logger.info bundle.logger (Value.string "in11-log")
    checkEq h "IN11 flush bounded" ((← runBounded bundle.flush) == some ()) true
    let lines ← te.console.get
    check h "IN11 console output written despite unlinked OTLP"
      (lines.length == 1 && (lines.headD "").contains "in11-span")
      s!"console lines: {repr lines}"
    let fileContent ← IO.FS.readFile fileP
    check h "IN11 file output written despite unlinked OTLP"
      (fileContent.contains "in11-log" && fileContent.contains "\"signal\":\"log\"")
      fileContent
    checkEq h "IN11 no failures" (← te.failures.get) ([] : List ExportFailure)
  finally
    shutdownAll bundles
    inCleanRoot root

def checkInstall (h : Harness) : IO Unit := do
  checkIn2 h
  checkIn3 h
  checkIn5 h
  checkIn6 h
  checkIn9 h
  checkIn10B h
  checkIn10D h
  checkInDefaultNoBackend h
  checkLsi2 h
  checkLsi4 h

end OtelTest
