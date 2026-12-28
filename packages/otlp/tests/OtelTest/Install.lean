import OtelTest.Foundation
import Otel
import Otel.Install
import Otel.Export.Transport
import Otel.Export.OtlpHttpBackend
import Otel.Testing
import Lean.Data.Json

namespace OtelTest

open Otel Otel.Install Otel.Export.Transport

private abbrev HttpReq := Otel.Export.Transport.HttpRequest
private abbrev HttpResp := Otel.Export.Transport.HttpResponse
private abbrev Tr := Otel.Export.Transport.Transport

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

private def recordingTransport (requests : IO.Ref (List HttpReq)) : Tr :=
  { name := "recording"
    send := fun request => do
      requests.modify (· ++ [request])
      pure (Except.ok ({ status := 200, body := "{}" } : HttpResp)) }

private structure TestEnv where
  requests : IO.Ref (List HttpReq)
  console : IO.Ref (List String)
  warns : IO.Ref (List String)
  failures : IO.Ref (List ExportFailure)
  opts : Options

private def mkTestEnv : IO TestEnv := do
  let requests ← IO.mkRef ([] : List HttpReq)
  let console ← IO.mkRef ([] : List String)
  let warns ← IO.mkRef ([] : List String)
  let failures ← IO.mkRef ([] : List ExportFailure)
  let manualClock ← Otel.Testing.ManualClock.new 1700000000000000000 0
  let opts : Options :=
    { clock := manualClock.clock
      otlpBackends := [Otel.Export.OtlpHttpBackend.backend (recordingTransport requests)]
      consoleWrite := fun line => console.modify (· ++ [line])
      errorReporter := fun failure => failures.modify (· ++ [failure])
      newTraceId := pure fixedTraceId
      newSpanId := pure fixedSpanId
      warn := fun message => warns.modify (· ++ [message]) }
  pure
    { requests := requests
      console := console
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

private def reqByUrl? (requests : List HttpReq) (url : String) : Option HttpReq :=
  requests.find? (fun r => r.url == url)

private def payloadObj? (requests : List HttpReq) (url : String) : Option Lean.Json :=
  match reqByUrl? requests url with
  | none => none
  | some req => parseObj? req.body

private def newRequests (requests before : List HttpReq) : List HttpReq :=
  requests.drop before.length

private def checkIn1 (h : Harness) : IO Unit := do
  let te ← mkTestEnv
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let in1Env : List (String × String) :=
      [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:4318")
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse in1Env
    let bundle ← registerBundle bundles (← Otel.Install.installFromParseResult parsed te.opts)
    checkEq h "IN1 parsed env has no parse warnings" parsed.warnings ([] : List Warning)
    checkEq h "IN1 active signals are canonical order" bundle.activeSignals
      [Signal.traces, Signal.logs, Signal.metrics]
    checkEq h "IN1 bundle is active" bundle.isInert false
    checkEq h "IN1 install warnings empty" bundle.warnings ([] : List InstallWarning)
    checkEq h "IN1 warn sink receives no messages" (← te.warns.get) ([] : List String)
    checkEq h "IN1 default scope" bundle.scope
      ({ name := "leanin-otel", version := "0.1.0", attributes := [] } : Scope)
    checkEq h "IN1 resource derives from config" bundle.resource
      (Resource.build parsed.config none)
    checkEq h "IN1 tracer provider active" bundle.tracer.isInert false
    let logClockNow ← bundle.logger.clock.nowUnixNanos
    let logClockMono ← bundle.logger.clock.monoNanos
    let optsClockNow ← te.opts.clock.nowUnixNanos
    let optsClockMono ← te.opts.clock.monoNanos
    checkEq h "IN1 logger bound to bundle" true
      (bundle.logger.scope == bundle.scope &&
        bundle.logger.resource == bundle.resource &&
        logClockNow == optsClockNow && logClockMono == optsClockMono &&
        bundle.logger.queue.isSome)
    checkEq h "IN1 meter scope matches bundle" bundle.meter.scope bundle.scope
    let optsCustom := { te.opts with scopeName := "custom-scope", scopeVersion := "9.9.9" }
    let b2 ← registerBundle bundles (← Otel.Install.installFromParseResult parsed optsCustom)
    let expectedCustom : Scope :=
      { name := "custom-scope", version := "9.9.9", attributes := [] }
    checkEq h "IN1 custom scope applied" true
      (b2.scope == expectedCustom &&
        !b2.tracer.isInert &&
        b2.logger.scope == b2.scope &&
        b2.meter.scope == b2.scope)
    let beforeB2 ← te.requests.get
    let b2Span ← b2.tracer.startSpan "in1-custom-scope-span"
    b2Span.endSpan
    checkEq h "IN1 custom scope bundle flush bounded"
      ((← runBounded b2.flush) == some ()) true
    let afterB2 ← te.requests.get
    let b2Requests := newRequests afterB2 beforeB2
    let b2TraceOk :=
      match payloadObj? b2Requests "http://127.0.0.1:4318/v1/traces" with
      | some j =>
          firstSpanName? j == some "in1-custom-scope-span" &&
            resourceAttrsOk j "resourceSpans"
              (attrStringPairs (Resource.build parsed.config none).attributes) &&
            scopeOk j "resourceSpans" "scopeSpans" expectedCustom
      | none => false
    checkEq h "IN1 custom scope trace payload carries span resource and scope" b2TraceOk true
    let supplied : Resource :=
      { attributes := [("service.name", Value.string "supplied")] }
    let b3 ← registerBundle bundles
      (← Otel.Install.installWithResource parsed.config supplied te.opts)
    checkEq h "IN1 installWithResource keeps supplied resource" true
      (b3.resource == supplied &&
        !b3.tracer.isInert &&
        b3.logger.resource == supplied)
    let beforeB3 ← te.requests.get
    let b3Span ← b3.tracer.startSpan "in1-supplied-resource-span"
    b3Span.endSpan
    checkEq h "IN1 supplied resource bundle flush bounded"
      ((← runBounded b3.flush) == some ()) true
    let afterB3 ← te.requests.get
    let b3Requests := newRequests afterB3 beforeB3
    let b3TraceOk :=
      match payloadObj? b3Requests "http://127.0.0.1:4318/v1/traces" with
      | some j =>
          firstSpanName? j == some "in1-supplied-resource-span" &&
            resourceAttrsOk j "resourceSpans" (attrStringPairs supplied.attributes) &&
            scopeOk j "resourceSpans" "scopeSpans" b3.scope
      | none => false
    checkEq h "IN1 supplied resource trace payload carries span resource and scope" b3TraceOk true
    let optsProcess := { te.opts with processName := some "/usr/bin/worker" }
    let b4 ← registerBundle bundles (← Otel.Install.install parsed.config optsProcess)
    checkEq h "IN1 install derives resource with process name" true
      (b4.resource == Resource.build parsed.config (some "/usr/bin/worker") &&
        Attributes.find? b4.resource.attributes "service.name" ==
          some (Value.string "unknown_service:worker"))
    let parsed5 := Config.parse
      (in1Env ++ [("OTEL_TRACES_SAMPLER", "bogus"), ("OTEL_METRICS_EXPORTER", "none")])
    match parsed5.warnings with
    | [w] =>
        checkEq h "IN1 parse warning preserved as config entry" true
          (w.code == WarningCode.unsupportedSampler &&
            w.«variable» == "OTEL_TRACES_SAMPLER" && w.value == "bogus")
    | _ =>
        checkEq h "IN1 parse warning preserved as config entry" true false
    let b5 ← registerBundle bundles
      (← Otel.Install.installFromParseResult parsed5 te.opts)
    let expected5 : List InstallWarning :=
      parsed5.warnings.map InstallWarning.config ++
        [InstallWarning.noExporter [Signal.metrics]]
    checkEq h "IN1 config warnings precede install warnings" b5.warnings expected5
    checkEq h "IN1 warning messages emitted once in order" (← te.warns.get)
      (b5.warnings.map InstallWarning.message)
    let parsedSampler := Config.parse
      (in1Env ++ [("OTEL_TRACES_SAMPLER", "always_off")])
    checkEq h "IN1 always_off parse warnings empty" parsedSampler.warnings
      ([] : List Warning)
    let b6 ← registerBundle bundles
      (← Otel.Install.installFromParseResult parsedSampler te.opts)
    checkEq h "IN1 always_off tracer and traces active" true
      (!b6.tracer.isInert && b6.activeSignals.contains Signal.traces)
    let offSpan ← b6.tracer.startSpan "in1-always-off-span"
    checkEq h "IN1 always_off installed span is non-recording and unsampled"
      (offSpan.isRecording && offSpan.context.isSampled) false
    let beforeDefault ← te.requests.get
    let span ← bundle.tracer.startSpan "in1-span"
    check h "IN1 tracer span is recording and sampled"
      (span.isRecording && span.context.isSampled)
    span.endSpan
    Logger.info bundle.logger (Value.string "in1-log")
    let counter ← bundle.meter.counter "in1-counter" {}
    counter.addInt 2
    checkEq h "IN1 flush completes bounded" ((← runBounded bundle.flush) == some ()) true
    let requests := newRequests (← te.requests.get) beforeDefault
    checkEq h "IN1 flush requests cover three signal paths" true
      (requests.length == 3 &&
        requests.all (fun r => r.method == "POST") &&
        sortStrings (requests.map (fun r => r.url)) ==
          [ "http://127.0.0.1:4318/v1/logs"
          , "http://127.0.0.1:4318/v1/metrics"
          , "http://127.0.0.1:4318/v1/traces" ])
    let traceOk :=
      match payloadObj? requests "http://127.0.0.1:4318/v1/traces" with
      | some j =>
          firstSpanName? j == some "in1-span" && traceCounts? j == some (1, 1, 1)
      | none => false
    let traceScopeOk :=
      match payloadObj? requests "http://127.0.0.1:4318/v1/traces" with
      | some j =>
          resourceAttrsOk j "resourceSpans"
              (attrStringPairs bundle.resource.attributes) &&
            scopeOk j "resourceSpans" "scopeSpans" bundle.scope
      | none => false
    checkEq h "IN1 tracer span carries bundle resource and scope" traceScopeOk true
    let logOk :=
      match payloadObj? requests "http://127.0.0.1:4318/v1/logs" with
      | some j =>
          match firstLogRecord? j with
          | some rec =>
              bodyStringValue? rec == some "in1-log" && logCounts? j == some (1, 1, 1)
          | none => false
      | none => false
    let metricOk :=
      match payloadObj? requests "http://127.0.0.1:4318/v1/metrics" with
      | some j =>
          match firstMetric? j with
          | some metric =>
              fieldStr? metric "name" == some "in1-counter" &&
                sumAsInt? metric == some "2" &&
                metricCounts? j == some (1, 1, 1)
          | none => false
      | none => false
    checkEq h "IN1 flush payloads carry one record per signal" true
      (traceOk && logOk && metricOk)
  finally
    shutdownAll bundles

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
    checkEq h "IN2 no requests after record flush shutdown" true
      ((← te.requests.get).isEmpty && (← te.console.get).isEmpty &&
        (← te.failures.get).isEmpty)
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
      checkEq h s!"IN3 {caseLabel} no requests or console output" true
        ((← te.requests.get).isEmpty && (← te.console.get).isEmpty &&
          (← te.failures.get).isEmpty)
    finally
      shutdownAll bundles

private def checkIn4 (h : Harness) : IO Unit := do
  let teA ← mkTestEnv
  let bundlesA ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let in4aEnv : List (String × String) :=
      [ ("OTEL_EXPORTER_OTLP_TRACES_ENDPOINT",
          "http://127.0.0.1:4318/custom/traces")
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse in4aEnv
    let bundle ← registerBundle bundlesA
      (← Otel.Install.installFromParseResult parsed teA.opts)
    checkEq h "IN4A parse warnings empty" parsed.warnings ([] : List Warning)
    checkEq h "IN4A active signals traces only" bundle.activeSignals [Signal.traces]
    checkEq h "IN4A bundle is active" bundle.isInert false
    checkEq h "IN4A warnings noExporter logs metrics" true
      (bundle.warnings == [InstallWarning.noExporter [Signal.logs, Signal.metrics]] &&
        (← teA.warns.get) == bundle.warnings.map InstallWarning.message)
    checkEq h "IN4A tracer active" true
      !bundle.tracer.isInert
    checkEq h "IN4A logger inert" bundle.logger.queue.isNone true
    checkEq h "IN4A meter scope retained" bundle.meter.scope bundle.scope
    let span ← bundle.tracer.startSpan "in4-a"
    span.endSpan
    Logger.info bundle.logger (Value.string "in4-a-log")
    let counter ← bundle.meter.counter "in4-a-metric" {}
    counter.addInt 3
    checkEq h "IN4A flush bounded" ((← runBounded bundle.flush) == some ()) true
    let requests ← teA.requests.get
    checkEq h "IN4A single trace request" requests.length 1
    let singleReq? := requests[0]?
    checkEq h "IN4A request method and exact signal URL" true
      (match singleReq? with
        | some req =>
            req.method == "POST" &&
              req.url == "http://127.0.0.1:4318/custom/traces"
        | none => false)
    checkEq h "IN4A request content type" true
      (match singleReq? with
        | some req => req.headers == [("Content-Type", "application/json")]
        | none => false)
    let traceOk :=
      match singleReq? with
      | some req =>
          match parseObj? req.body with
          | some j =>
              traceCounts? j == some (1, 1, 1) &&
                firstSpanName? j == some "in4-a" &&
                resourceAttrsOk j "resourceSpans"
                  (attrStringPairs bundle.resource.attributes) &&
                scopeOk j "resourceSpans" "scopeSpans" bundle.scope
          | none => false
      | none => false
    checkEq h "IN4A trace payload carries recorded span" traceOk true
    checkEq h "IN4A logs and metrics not exported" true
      (requests.all (fun r =>
          !r.url.contains "/v1/logs" && !r.url.contains "/v1/metrics") &&
        (match requests with
        | [req] => req.url.endsWith "/custom/traces"
        | _ => false))
  finally
    shutdownAll bundlesA
  let teB ← mkTestEnv
  let bundlesB ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let in4bEnv : List (String × String) :=
      [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:4318/")
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse in4bEnv
    let bundle ← registerBundle bundlesB
      (← Otel.Install.installFromParseResult parsed teB.opts)
    checkEq h "IN4B parse warnings empty" parsed.warnings ([] : List Warning)
    checkEq h "IN4B active signals all three" bundle.activeSignals
      [Signal.traces, Signal.logs, Signal.metrics]
    checkEq h "IN4B warnings empty" true
      (bundle.warnings == ([] : List InstallWarning) &&
        (← teB.warns.get) == ([] : List String))
    checkEq h "IN4B tracer and logger active" true
      (!bundle.tracer.isInert &&
        bundle.logger.queue.isSome &&
        bundle.logger.resource == bundle.resource &&
        bundle.logger.scope == bundle.scope)
    let span ← bundle.tracer.startSpan "in4-b"
    span.endSpan
    Logger.info bundle.logger (Value.string "in4-b-log")
    let counter ← bundle.meter.counter "in4-b-metric" {}
    counter.addInt 5
    checkEq h "IN4B flush bounded" ((← runBounded bundle.flush) == some ()) true
    let requests ← teB.requests.get
    checkEq h "IN4B three requests" requests.length 3
    checkEq h "IN4B request methods are POST" true
      (requests.all (fun r => r.method == "POST"))
    checkEq h "IN4B request URLs are three signal paths"
      (sortStrings (requests.map (fun r => r.url)))
      [ "http://127.0.0.1:4318/v1/logs"
      , "http://127.0.0.1:4318/v1/metrics"
      , "http://127.0.0.1:4318/v1/traces" ]
    let traceOk :=
      match payloadObj? requests "http://127.0.0.1:4318/v1/traces" with
      | some j => firstSpanName? j == some "in4-b"
      | none => false
    checkEq h "IN4B trace payload carries span" traceOk true
    let logOk :=
      match payloadObj? requests "http://127.0.0.1:4318/v1/logs" with
      | some j =>
          match firstLogRecord? j with
          | some rec =>
              bodyStringValue? rec == some "in4-b-log" &&
                ((jObj? rec "severityNumber").bind jsonInt?) == some 9 &&
                fieldStr? rec "severityText" == some "INFO"
          | none => false
      | none => false
    checkEq h "IN4B log payload carries log body" logOk true
    let metricOk :=
      match payloadObj? requests "http://127.0.0.1:4318/v1/metrics" with
      | some j =>
          match firstMetric? j with
          | some metric =>
              fieldStr? metric "name" == some "in4-b-metric" &&
                sumAsInt? metric == some "5"
          | none => false
      | none => false
    checkEq h "IN4B metric payload carries counter value" metricOk true
  finally
    shutdownAll bundlesB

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
    checkEq h "IN5A no requests" true
      ((← teA.requests.get).isEmpty && (← teA.console.get).isEmpty &&
        (← teA.failures.get).isEmpty)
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
    checkEq h "IN5B no requests" (← teB.requests.get) ([] : List HttpReq)
  finally
    shutdownAll bundlesB

private def checkIn6 (h : Harness) : IO Unit := do
  let teA ← mkTestEnv
  let bundlesA ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let in6aEnv : List (String × String) :=
      [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:4318")
      , ("OTEL_TRACES_EXPORTER", "console,otlp")
      , ("OTEL_LOGS_EXPORTER", "flat")
      , ("OTEL_METRICS_EXPORTER", "none")
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse in6aEnv
    let bundle ← registerBundle bundlesA
      (← Otel.Install.installFromParseResult parsed teA.opts)
    checkEq h "IN6A parse warnings empty" parsed.warnings ([] : List Warning)
    checkEq h "IN6A active signals traces and logs" bundle.activeSignals
      [Signal.traces, Signal.logs]
    checkEq h "IN6A warnings noExporter metrics" true
      (bundle.warnings == [InstallWarning.noExporter [Signal.metrics]] &&
        (← teA.warns.get) == bundle.warnings.map InstallWarning.message)
    checkEq h "IN6A tracer and logger active" true
      (!bundle.tracer.isInert && bundle.logger.queue.isSome)
    let span ← bundle.tracer.startSpan "in6-a"
    span.endSpan
    Logger.info bundle.logger (Value.string "hello-in6")
    let counter ← bundle.meter.counter "in6-metric" {}
    counter.addInt 3
    checkEq h "IN6A flush bounded" ((← runBounded bundle.flush) == some ()) true
    let requests ← teA.requests.get
    checkEq h "IN6A single trace otlp request" true
      (match requests with
        | [req] =>
            req.method == "POST" &&
              req.url == "http://127.0.0.1:4318/v1/traces"
        | _ => false)
    let traceOk :=
      match payloadObj? requests "http://127.0.0.1:4318/v1/traces" with
      | some j => firstSpanName? j == some "in6-a"
      | none => false
    checkEq h "IN6A trace payload carries span" traceOk true
    let lines ← teA.console.get
    let hasTraceLine := lines.any (fun line =>
      line.startsWith "signal=trace " && line.contains "in6-a")
    let logLine? := lines.find? (fun line =>
      match parseObj? line with
      | some j => fieldStr? j "signal" == some "log"
      | none => false)
    let logOk :=
      match logLine? with
      | none => false
      | some line =>
          match parseObj? line with
          | none => false
          | some j =>
              fieldStr? j "body" == some "hello-in6" &&
                ((jObj? j "severity_number").bind jsonInt?) == some 9 &&
                fieldStr? j "severity_text" == some "INFO" &&
                nestedStr? j ["scope", "name"] == some "leanin-otel" &&
                nestedStr? j ["scope", "version"] == some "0.1.0"
    checkEq h "IN6A console sink receives trace and flat log lines" true
      (lines.length == 2 && hasTraceLine && logOk)
    checkEq h "IN6A metrics are not exported" true
      (requests.length == 1 &&
        requests.all (fun r => !r.url.contains "/v1/metrics"))
  finally
    shutdownAll bundlesA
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
    checkEq h "IN6B no transport requests" (← teB.requests.get) ([] : List HttpReq)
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
    checkEq h "IN6C no requests and no console writes" true
      ((← teC.requests.get).isEmpty && (← teC.console.get).isEmpty &&
        (← teC.failures.get).isEmpty)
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
    checkEq h "IN6D no requests" true
      ((← teD.requests.get).isEmpty && (← teD.console.get).isEmpty)
  finally
    shutdownAll bundlesD

private def checkIn7 (h : Harness) : IO Unit := do
  let teA ← mkTestEnv
  let bundlesA ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let in7aEnv : List (String × String) :=
      [ ("OTEL_SERVICE_NAME", "checkout")
      , ("OTEL_RESOURCE_ATTRIBUTES", "deployment.environment=prod,service.version=1.2.3")
      , ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:4318")
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse in7aEnv
    let expected7a : Attributes :=
      [ ("service.name", Value.string "checkout")
      , ("telemetry.sdk.name", Value.string "leanin-otel")
      , ("telemetry.sdk.language", Value.string "lean")
      , ("telemetry.sdk.version", Value.string "0.1.0")
      , ("deployment.environment", Value.string "prod")
      , ("service.version", Value.string "1.2.3") ]
    let expectedPairs := attrStringPairs expected7a
    let bundle ← registerBundle bundlesA
      (← Otel.Install.installFromParseResult parsed teA.opts)
    checkEq h "IN7A parse warnings empty" parsed.warnings ([] : List Warning)
    checkEq h "IN7A resource attributes exact" bundle.resource.attributes expected7a
    checkEq h "IN7A handles carry bundle resource and scope" true
      (!bundle.tracer.isInert &&
        bundle.logger.resource == bundle.resource &&
        bundle.logger.scope == bundle.scope &&
        bundle.meter.scope == bundle.scope)
    let span ← bundle.tracer.startSpan "in7-span"
    span.endSpan
    Logger.info bundle.logger (Value.string "in7-log")
    let counter ← bundle.meter.counter "in7-counter" {}
    counter.addInt 1
    checkEq h "IN7A flush bounded" ((← runBounded bundle.flush) == some ()) true
    let requests ← teA.requests.get
    let traceOk :=
      match payloadObj? requests "http://127.0.0.1:4318/v1/traces" with
      | some j =>
          resourceAttrsOk j "resourceSpans" expectedPairs &&
            scopeOk j "resourceSpans" "scopeSpans" bundle.scope
      | none => false
    checkEq h "IN7A trace request resource and scope match bundle" traceOk true
    let logOk :=
      match payloadObj? requests "http://127.0.0.1:4318/v1/logs" with
      | some j =>
          resourceAttrsOk j "resourceLogs" expectedPairs &&
            scopeOk j "resourceLogs" "scopeLogs" bundle.scope
      | none => false
    checkEq h "IN7A log request resource and scope match bundle" logOk true
    let metricResultOk :=
      match payloadObj? requests "http://127.0.0.1:4318/v1/metrics" with
      | some j =>
          resourceAttrsOk j "resourceMetrics" expectedPairs &&
            scopeOk j "resourceMetrics" "scopeMetrics" bundle.scope
      | none => false
    checkEq h "IN7A metric request resource and scope match bundle"
      metricResultOk true
  finally
    shutdownAll bundlesA
  let teB ← mkTestEnv
  let bundlesB ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let in7bEnv : List (String × String) :=
      [("OTEL_RESOURCE_ATTRIBUTES", "service.name=billing,user=kept")]
    let parsed := Config.parse in7bEnv
    let bundle ← registerBundle bundlesB
      (← Otel.Install.installFromParseResult parsed teB.opts)
    checkEq h "IN7B parse warnings empty" parsed.warnings ([] : List Warning)
    let expected7b : Attributes :=
      [ ("service.name", Value.string "billing")
      , ("telemetry.sdk.name", Value.string "leanin-otel")
      , ("telemetry.sdk.language", Value.string "lean")
      , ("telemetry.sdk.version", Value.string "0.1.0")
      , ("user", Value.string "kept") ]
    checkEq h "IN7B service name from resource attributes"
      bundle.resource.attributes expected7b
    checkEq h "IN7B handles inert" true
      (bundle.activeSignals == ([] : List Signal) && bundle.isInert)
  finally
    shutdownAll bundlesB
  let teC ← mkTestEnv
  let bundlesC ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let in7cEnv : List (String × String) :=
      [ ("OTEL_SERVICE_NAME", "real")
      , ("OTEL_RESOURCE_ATTRIBUTES",
          "service.name=evil,telemetry.sdk.name=fake,telemetry.sdk.language=rust,telemetry.sdk.version=9.9.9,user=kept") ]
    let parsed := Config.parse in7cEnv
    let bundle ← registerBundle bundlesC
      (← Otel.Install.installFromParseResult parsed teC.opts)
    checkEq h "IN7C parse warnings empty" parsed.warnings ([] : List Warning)
    let expected7c : Attributes :=
      [ ("service.name", Value.string "real")
      , ("telemetry.sdk.name", Value.string "leanin-otel")
      , ("telemetry.sdk.language", Value.string "lean")
      , ("telemetry.sdk.version", Value.string "0.1.0")
      , ("user", Value.string "kept") ]
    checkEq h "IN7C reserved attributes are not overridden"
      bundle.resource.attributes expected7c
  finally
    shutdownAll bundlesC

private def checkIn8 (h : Harness) : IO Unit := do
  let te ← mkTestEnv
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let in8Env : List (String × String) :=
      [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:4318")
      , ("OTEL_BSP_SCHEDULE_DELAY", "60000")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse in8Env
    let bundle ← registerBundle bundles (← Otel.Install.installFromParseResult parsed te.opts)
    checkEq h "IN8 parse warnings empty" parsed.warnings ([] : List Warning)
    checkEq h "IN8 active signals all three" true
      (bundle.activeSignals == [Signal.traces, Signal.logs, Signal.metrics] &&
        !bundle.isInert)
    checkEq h "IN8 bundle warnings empty" true
      (bundle.warnings == ([] : List InstallWarning) &&
        (← te.warns.get) == ([] : List String))
    let span ← bundle.tracer.startSpan "in8-flush-span"
    span.endSpan
    Logger.info bundle.logger (Value.string "in8-flush-log")
    let counter ← bundle.meter.counter "in8-flush-counter" {}
    counter.addInt 4
    checkEq h "IN8 batches wait for flush" (← te.requests.get) ([] : List HttpReq)
    checkEq h "IN8 flush completes bounded" ((← runBounded bundle.flush) == some ()) true
    let requests ← te.requests.get
    checkEq h "IN8 flush requests cover three signal paths" true
      (requests.length == 3 && requests.all (fun r => r.method == "POST") &&
        sortStrings (requests.map (fun r => r.url)) ==
          [ "http://127.0.0.1:4318/v1/logs"
          , "http://127.0.0.1:4318/v1/metrics"
          , "http://127.0.0.1:4318/v1/traces" ])
    let traceOk :=
      match payloadObj? requests "http://127.0.0.1:4318/v1/traces" with
      | some j => firstSpanName? j == some "in8-flush-span"
      | none => false
    checkEq h "IN8 flush trace payload carries recorded span" traceOk true
    let logOk :=
      match payloadObj? requests "http://127.0.0.1:4318/v1/logs" with
      | some j =>
          match firstLogRecord? j with
          | some rec => bodyStringValue? rec == some "in8-flush-log"
          | none => false
      | none => false
    checkEq h "IN8 flush log payload carries recorded log" logOk true
    let metricOk :=
      match payloadObj? requests "http://127.0.0.1:4318/v1/metrics" with
      | some j =>
          match firstMetric? j with
          | some metric =>
              fieldStr? metric "name" == some "in8-flush-counter" &&
                sumAsInt? metric == some "4"
          | none => false
      | none => false
    checkEq h "IN8 flush metric payload carries counter value" metricOk true
    checkEq h "IN8 flush reports no failures" (← te.failures.get)
      ([] : List ExportFailure)
    let beforeShutdown := ← te.requests.get
    let countUrl (reqs : List HttpReq) (url : String) : Nat :=
      (reqs.filter (fun r => r.url == url)).length
    let traceUrl := "http://127.0.0.1:4318/v1/traces"
    let logUrl := "http://127.0.0.1:4318/v1/logs"
    let metricUrl := "http://127.0.0.1:4318/v1/metrics"
    let traceBefore := countUrl beforeShutdown traceUrl
    let logBefore := countUrl beforeShutdown logUrl
    let metricBefore := countUrl beforeShutdown metricUrl
    let trailingSpan ← bundle.tracer.startSpan "in8-shutdown-span"
    trailingSpan.endSpan
    Logger.info bundle.logger (Value.string "in8-shutdown-log")
    counter.addInt 6
    checkEq h "IN8 shutdown completes bounded"
      ((← runBounded bundle.shutdown) == some ()) true
    let afterShutdown ← te.requests.get
    let newReqs := newRequests afterShutdown beforeShutdown
    checkEq h "IN8 shutdown exports trailing span" true
      (countUrl afterShutdown traceUrl == traceBefore + 1 &&
        (match (newReqs.find? (fun r => r.url == traceUrl)) with
        | some req =>
            match parseObj? req.body with
            | some j => firstSpanName? j == some "in8-shutdown-span"
            | none => false
        | none => false))
    checkEq h "IN8 shutdown exports trailing log" true
      (countUrl afterShutdown logUrl == logBefore + 1 &&
        (match (newReqs.find? (fun r => r.url == logUrl)) with
        | some req =>
            match parseObj? req.body with
            | some j =>
                match firstLogRecord? j with
                | some rec => bodyStringValue? rec == some "in8-shutdown-log"
                | none => false
            | none => false
        | none => false))
    checkEq h "IN8 shutdown collects trailing metric value" true
      (countUrl afterShutdown metricUrl == metricBefore + 1 &&
        (match (newReqs.find? (fun r => r.url == metricUrl)) with
        | some req =>
            match parseObj? req.body with
            | some j =>
                match firstMetric? j with
                | some metric => sumAsInt? metric == some "10"
                | none => false
            | none => false
        | none => false))
    checkEq h "IN8 shutdown reports no failures" (← te.failures.get)
      ([] : List ExportFailure)
    let snapshotShutdown := ← te.requests.get
    checkEq h "IN8 repeated shutdown completes bounded"
      ((← runBounded bundle.shutdown) == some ()) true
    checkEq h "IN8 repeated shutdown exports nothing" (← te.requests.get)
      snapshotShutdown
    let snapshotAfter := ← te.requests.get
    let afterSpan ← bundle.tracer.startSpan "in8-after-span"
    afterSpan.endSpan
    Logger.info bundle.logger (Value.string "in8-after-log")
    let afterCounter ← bundle.meter.counter "in8-after-counter" {}
    afterCounter.addInt 1
    checkEq h "IN8 flush after shutdown completes bounded"
      ((← runBounded bundle.flush) == some ()) true
    checkEq h "IN8 records after shutdown are not exported" (← te.requests.get)
      snapshotAfter
    checkEq h "IN8 post-shutdown operations report no failures"
      (← te.failures.get) ([] : List ExportFailure)
  finally
    shutdownAll bundles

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

private def statusTransport (requests : IO.Ref (List HttpReq)) (status : Nat) : Tr :=
  { name := "status"
    send := fun request => do
      requests.modify (· ++ [request])
      pure (Except.ok
        ({ status := status, body := "{\"error\":\"injected failure\"}" } : HttpResp)) }

private def checkIn10A (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-install-in10a"
  inCleanRoot root
  let requestsRef ← IO.mkRef ([] : List HttpReq)
  let stdoutRef ← IO.mkRef ([] : List String)
  let stderrRef ← IO.mkRef ([] : List String)
  let extraRecords ← IO.mkRef ([] : List LogRecord)
  let consoleRef ← IO.mkRef ([] : List String)
  let warnRef ← IO.mkRef ([] : List String)
  let failureRef ← IO.mkRef ([] : List ExportFailure)
  let manualClock ← Otel.Testing.ManualClock.new 1700000000000000000 0
  let optsBase : Options :=
    { clock := manualClock.clock
      otlpBackends := [Otel.Export.OtlpHttpBackend.backend (recordingTransport requestsRef)]
      consoleWrite := fun line => consoleRef.modify (· ++ [line])
      errorReporter := fun failure => failureRef.modify (· ++ [failure])
      newTraceId := pure fixedTraceId
      newSpanId := pure fixedSpanId
      warn := fun message => warnRef.modify (· ++ [message]) }
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let fileP : System.FilePath := root / "app.log"
    let filePath := fileP.toString
    let otlpUrl := "http://127.0.0.1:4399/v1/logs"
    let in10aEnv : List (String × String) :=
      [ ("OTEL_TRACES_EXPORTER", "none")
      , ("OTEL_LOGS_EXPORTER", "console")
      , ("OTEL_METRICS_EXPORTER", "none")
      , ("OTEL_CONSOLE_FORMAT", "flat")
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_EXPORTER_OTLP_LOGS_ENDPOINT", otlpUrl)
      , ("OTEL_FILE_PATH", filePath)
      , ("OTEL_FILE_MAX_SIZE_BYTES", "100000")
      , ("OTEL_FILE_MAX_SEGMENTS", "3")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse in10aEnv
    checkEq h "IN10A parse leaves logSinks empty" parsed.config.logSinks
      ([] : List LogSinkConfig)
    checkEq h "IN10A parse warnings empty" parsed.warnings ([] : List Warning)
    let config :=
      { parsed.config with
        logSinks :=
          [ { kind := .stdout, minSeverity := .warn
              format := some .pretty, delivery := .direct }
          , { kind := .stderr, minSeverity := .error
              format := some .flat
              delivery := .async (capacity := 16) (batchSize := 8)
                (batchDelayMillis := 0) }
          , { kind := .file, minSeverity := .info
              delivery := .async (capacity := 16) (batchSize := 8)
                (batchDelayMillis := 0) }
          , { kind := .otlp, minSeverity := .warn, delivery := .direct } ] }
    let extraSink ← LogSink.create "extra" (minSeverityNumber := Severity.debug.number)
      (delivery := .direct)
      (write := fun batch => do
        extraRecords.modify (fun rs => rs ++ batch)
        pure (Except.ok ()))
    let bOpts : Options :=
      { optsBase with
        stdoutWrite := fun chunk => stdoutRef.modify (· ++ [chunk])
        stderrWrite := fun chunk => stderrRef.modify (· ++ [chunk])
        extraLogSinks := [extraSink] }
    let bundle ← registerBundle bundles
      (← Otel.Install.installFromParseResult { parsed with config := config } bOpts)
    let logsInNoExporter := bundle.warnings.any (fun w =>
      match w with
      | .noExporter signals => signals.contains Signal.logs
      | _ => false)
    checkEq h "IN10A noExporter warning does not name active logs"
      logsInNoExporter false
    Logger.info bundle.logger (Value.string "in10-info")
    checkEq h "IN10A flush after info bounded"
      ((← runBounded bundle.flush) == some ()) true
    checkEq h "IN10A env console received info" (← consoleRef.get).length 1
    check h "IN10A env console line carries info body"
      ((← consoleRef.get).any (fun line => line.contains "in10-info"))
      "env console missing info record"
    checkEq h "IN10A stdout below threshold received nothing"
      (← stdoutRef.get) ([] : List String)
    checkEq h "IN10A stderr below threshold received nothing"
      (← stderrRef.get) ([] : List String)
    checkEq h "IN10A otlp below threshold received nothing"
      (← requestsRef.get) ([] : List HttpReq)
    check h "IN10A file sink received info with fallback path"
      (← fileP.pathExists)
      "file sink did not create fallback path"
    let infoFile ← IO.FS.readFile fileP
    check h "IN10A file sink content carries info body"
      (infoFile.contains "in10-info" && infoFile.contains "\"signal\":\"log\"")
      infoFile
    checkEq h "IN10A extra sink received info" (← extraRecords.get).length 1

    Logger.error bundle.logger (Value.string "in10-error")
    checkEq h "IN10A flush after error bounded"
      ((← runBounded bundle.flush) == some ()) true
    checkEq h "IN10A env console received error" (← consoleRef.get).length 2
    checkEq h "IN10A stdout received only error"
      (← stdoutRef.get).length 1
    check h "IN10A stdout pretty format carries error body"
      ((← stdoutRef.get).any (fun chunk =>
        chunk.contains "signal=log" && chunk.contains "severity_text=\"ERROR\"" &&
          chunk.contains "in10-error"))
      "stdout pretty output mismatch"
    checkEq h "IN10A stderr received only error"
      (← stderrRef.get).length 1
    check h "IN10A stderr flat format carries error body"
      ((← stderrRef.get).any (fun chunk =>
        chunk.contains "\"signal\":\"log\"" &&
          chunk.contains "\"severity_text\":\"ERROR\"" &&
          chunk.contains "\"body\":\"in10-error\""))
      "stderr flat output mismatch"
    let errFile ← IO.FS.readFile fileP
    let fileLines := (errFile.splitOn "\n").filter (fun line => !line.isEmpty)
    checkEq h "IN10A file sink appended error line" fileLines.length 2
    check h "IN10A file sink content has both records"
      (errFile.contains "in10-info" && errFile.contains "in10-error")
      errFile
    let reqs ← requestsRef.get
    checkEq h "IN10A otlp fallback issued one request" reqs.length 1
    check h "IN10A otlp request carries error record"
      (match reqs with
       | [req] =>
           req.method == "POST" && req.url == otlpUrl &&
             (match parseObj? req.body with
              | some j =>
                  match firstLogRecord? j with
                  | some rec => bodyStringValue? rec == some "in10-error"
                  | none => false
              | none => false)
       | _ => false)
      "otlp request payload mismatch"
    checkEq h "IN10A extra sink received both records"
      ((← extraRecords.get).map (fun r => r.severityText))
      ["INFO", "ERROR"]

    let stats ← Logger.sinkStats bundle.logger
    checkEq h "IN10A sink names in configured order"
      (stats.map (fun entry => entry.1))
      ["env-console", "stdout", "stderr", "file", "otlp", "extra"]
    let statOf (name : String) : Option SinkStats :=
      (stats.find? (fun entry => entry.1 == name)).map (fun entry => entry.2)
    checkEq h "IN10A env console stats"
      ((statOf "env-console").map (fun s => (s.accepted, s.exportedRecords)))
      (some (2, 2))
    checkEq h "IN10A stdout stats"
      ((statOf "stdout").map (fun s => (s.accepted, s.exportedRecords)))
      (some (1, 1))
    checkEq h "IN10A stderr stats"
      ((statOf "stderr").map (fun s => (s.accepted, s.exportedRecords)))
      (some (1, 1))
    checkEq h "IN10A file stats"
      ((statOf "file").map (fun s => (s.accepted, s.exportedRecords)))
      (some (2, 2))
    checkEq h "IN10A otlp stats"
      ((statOf "otlp").map (fun s => (s.accepted, s.exportedRecords)))
      (some (1, 1))
    checkEq h "IN10A extra stats"
      ((statOf "extra").map (fun s => (s.accepted, s.exportedRecords)))
      (some (2, 2))
    checkEq h "IN10A no sink reported failures"
      (← failureRef.get) ([] : List ExportFailure)
  finally
    shutdownAll bundles
    inCleanRoot root

private def checkIn10B (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-install-in10b"
  inCleanRoot root
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let filePath := (root / "disabled.log").toString
    let reads ← IO.mkRef 0
    let stdoutRef ← IO.mkRef ([] : List String)
    let stderrRef ← IO.mkRef ([] : List String)
    let requestsRef ← IO.mkRef ([] : List HttpReq)
    let warnRef ← IO.mkRef ([] : List String)
    let failureRef ← IO.mkRef ([] : List ExportFailure)
    let opts : Options :=
      { clock := countingClock reads 1234
        otlpBackends := [Otel.Export.OtlpHttpBackend.backend (recordingTransport requestsRef)]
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
    let noExporterSignals :=
      (bundle.warnings.filterMap (fun w =>
        match w with
        | .noExporter signals => some signals
        | _ => none)).flatten
    checkEq h "IN10B exactly two refused enabled config sinks"
      refusedCount 2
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
    checkEq h "IN10B disabled/invalid sinks send no requests"
      (← requestsRef.get) ([] : List HttpReq)
    checkEq h "IN10B flush bounded" ((← runBounded bundle.flush) == some ()) true
    checkEq h "IN10B shutdown bounded" ((← runBounded bundle.shutdown) == some ()) true
    checkEq h "IN10B flush/shutdown still read no clock" (← reads.get) 0
    check h "IN10B disabled file still absent after lifecycle"
      (!(← fileP.pathExists))
      "disabled file sink created a file during lifecycle"
  finally
    shutdownAll bundles
    inCleanRoot root

private def checkIn10C (h : Harness) : IO Unit := do
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  let requestsRef ← IO.mkRef ([] : List HttpReq)
  let stdoutRef ← IO.mkRef ([] : List String)
  let stderrRef ← IO.mkRef ([] : List String)
  let failureRef ← IO.mkRef ([] : List ExportFailure)
  try
    let failUrl := "http://127.0.0.1:9/v1/logs"
    let opts : Options :=
      { clock := Clock.fixed 42
        otlpBackends := [Otel.Export.OtlpHttpBackend.backend (statusTransport requestsRef 500)]
        consoleWrite := fun _ => pure ()
        errorReporter := fun failure => failureRef.modify (· ++ [failure])
        newTraceId := pure fixedTraceId
        newSpanId := pure fixedSpanId
        warn := fun _ => pure ()
        stdoutWrite := fun chunk => stdoutRef.modify (· ++ [chunk])
        stderrWrite := fun chunk => stderrRef.modify (· ++ [chunk]) }
    let parsed := Config.parse
      [ ("OTEL_TRACES_EXPORTER", "none")
      , ("OTEL_LOGS_EXPORTER", "none")
      , ("OTEL_METRICS_EXPORTER", "none")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let config :=
      { parsed.config with
        logSinks :=
          [ { kind := .stdout, delivery := .direct }
          , { kind := .otlp, minSeverity := .warn, delivery := .direct
              otlp := { endpoint := some failUrl } }
          , { kind := .stderr, format := some .flat
              delivery := .async (capacity := 0) (batchSize := 1)
                (batchDelayMillis := 0) } ] }
    let bundle ← registerBundle bundles
      (← Otel.Install.installFromParseResult { parsed with config := config } opts)
    let logsInNoExporter := bundle.warnings.any (fun w =>
      match w with
      | .noExporter signals => signals.contains Signal.logs
      | _ => false)
    checkEq h "IN10C active programmatic logs omit noExporter"
      logsInNoExporter false
    Logger.info bundle.logger (Value.string "in10c-info")
    checkEq h "IN10C info below otlp threshold has no failure"
      (← failureRef.get) ([] : List ExportFailure)
    Logger.error bundle.logger (Value.string "in10c-error")
    checkEq h "IN10C direct failing sink reports through errorReporter"
      (← failureRef.get).length 1
    let failures ← failureRef.get
    check h "IN10C failure bridge maps logs signal and export error fields"
      (match failures with
       | [failure] =>
           failure.signal == .logs &&
             failure.error.operation == "export" &&
             failure.error.status == some 500 &&
             failure.error.message.contains "HTTP 500"
       | _ => false)
      s!"failures: {repr failures}"
    check h "IN10C other sink still receives records despite failure"
      ((← stdoutRef.get).length == 2 &&
        (← stdoutRef.get).any (fun chunk => chunk.contains "in10c-info") &&
        (← stdoutRef.get).any (fun chunk => chunk.contains "in10c-error"))
      s!"stdout chunks: {repr (← stdoutRef.get)}"
    checkEq h "IN10C zero-capacity sink writes nothing"
      (← stderrRef.get) ([] : List String)
    checkEq h "IN10C failing otlp sink sent only the above-threshold record"
      (← requestsRef.get).length 1
    let stats ← Logger.sinkStats bundle.logger
    checkEq h "IN10C stats sink order"
      (stats.map (fun entry => entry.1)) ["stdout", "otlp", "stderr"]
    let statOf (name : String) : Option SinkStats :=
      (stats.find? (fun entry => entry.1 == name)).map (fun entry => entry.2)
    checkEq h "IN10C stdout stats exported both records"
      ((statOf "stdout").map (fun s => (s.accepted, s.exportedRecords, s.failedRecords)))
      (some (2, 2, 0))
    checkEq h "IN10C otlp stats count failed record and batch"
      ((statOf "otlp").map (fun s =>
        (s.accepted, s.exportedRecords, s.failedRecords, s.failedBatches)))
      (some (1, 0, 1, 1))
    checkEq h "IN10C overflow sink stats count drops"
      ((statOf "stderr").map (fun s =>
        (s.accepted, s.exportedRecords, s.overflowDrops, s.pendingRecords)))
      (some (0, 0, 2, 0))
  finally
    shutdownAll bundles

private def checkIn10D (h : Harness) : IO Unit := do
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let asyncOut ← IO.mkRef ([] : List String)
    let opts : Options :=
      { clock := Clock.fixed 7 (1000)
        otlpBackends := [Otel.Export.OtlpHttpBackend.backend (recordingTransport (← IO.mkRef ([] : List HttpReq)))]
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

private def checkLsi1 (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-install-lsi1"
  inCleanRoot root
  let requestsRef ← IO.mkRef ([] : List HttpReq)
  let stdoutRef ← IO.mkRef ([] : List String)
  let stderrRef ← IO.mkRef ([] : List String)
  let extraRecords ← IO.mkRef ([] : List LogRecord)
  let consoleRef ← IO.mkRef ([] : List String)
  let warnRef ← IO.mkRef ([] : List String)
  let failureRef ← IO.mkRef ([] : List ExportFailure)
  let manualClock ← Otel.Testing.ManualClock.new 1700000000000000000 0
  let optsBase : Options :=
    { clock := manualClock.clock
      otlpBackends := [Otel.Export.OtlpHttpBackend.backend (recordingTransport requestsRef)]
      consoleWrite := fun line => consoleRef.modify (· ++ [line])
      errorReporter := fun failure => failureRef.modify (· ++ [failure])
      newTraceId := pure fixedTraceId
      newSpanId := pure fixedSpanId
      warn := fun message => warnRef.modify (· ++ [message]) }
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let fileP : System.FilePath := root / "app.log"
    let filePath := fileP.toString
    let otlpUrl := "http://127.0.0.1:4399/v1/logs"
    let lsi1Env : List (String × String) :=
      [ ("OTEL_TRACES_EXPORTER", "none")
      , ("OTEL_LOGS_EXPORTER", "console")
      , ("OTEL_METRICS_EXPORTER", "none")
      , ("OTEL_CONSOLE_FORMAT", "flat")
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_EXPORTER_OTLP_LOGS_ENDPOINT", otlpUrl)
      , ("OTEL_FILE_PATH", filePath)
      , ("OTEL_FILE_MAX_SIZE_BYTES", "100000")
      , ("OTEL_FILE_MAX_SEGMENTS", "3")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse lsi1Env
    checkEq h "LSI1 parse leaves logSinks empty" parsed.config.logSinks
      ([] : List LogSinkConfig)
    checkEq h "LSI1 parse warnings empty" parsed.warnings ([] : List Warning)
    let config :=
      { parsed.config with
        logSinks :=
          [ { kind := .stdout, minSeverity := .warn
              format := some .pretty, delivery := .direct }
          , { kind := .stderr, minSeverity := .error
              format := some .flat
              delivery := .async (capacity := 16) (batchSize := 8)
                (batchDelayMillis := 0) }
          , { kind := .file, minSeverity := .info
              delivery := .async (capacity := 16) (batchSize := 8)
                (batchDelayMillis := 0) }
          , { kind := .otlp, minSeverity := .warn, delivery := .direct } ] }
    let extraSink ← LogSink.create "extra" (minSeverityNumber := Severity.debug.number)
      (delivery := .direct)
      (write := fun batch => do
        extraRecords.modify (fun rs => rs ++ batch)
        pure (Except.ok ()))
    let bOpts : Options :=
      { optsBase with
        stdoutWrite := fun chunk => stdoutRef.modify (· ++ [chunk])
        stderrWrite := fun chunk => stderrRef.modify (· ++ [chunk])
        extraLogSinks := [extraSink] }
    let bundle ← registerBundle bundles
      (← Otel.Install.installFromParseResult { parsed with config := config } bOpts)
    let logsInNoExporter := bundle.warnings.any (fun w =>
      match w with
      | .noExporter signals => signals.contains Signal.logs
      | _ => false)
    checkEq h "LSI1 noExporter warning does not name active logs"
      logsInNoExporter false
    check h "LSI1 logs signal active" (bundle.activeSignals.contains Signal.logs)
      s!"active signals: {repr bundle.activeSignals}"
    Logger.info bundle.logger (Value.string "lsi1-info")
    checkEq h "LSI1 flush after info bounded"
      ((← runBounded bundle.flush) == some ()) true
    checkEq h "LSI1 env console received info" (← consoleRef.get).length 1
    check h "LSI1 env console info chunk carries body"
      ((← consoleRef.get).any (fun chunk => chunk.contains "lsi1-info"))
      "env console missing info record"
    checkEq h "LSI1 stdout below threshold received nothing"
      (← stdoutRef.get) ([] : List String)
    checkEq h "LSI1 stderr below threshold received nothing"
      (← stderrRef.get) ([] : List String)
    checkEq h "LSI1 otlp below threshold sent no request"
      (← requestsRef.get) ([] : List HttpReq)
    check h "LSI1 file sink created fallback path"
      (← fileP.pathExists)
      "file sink did not create fallback path"
    let infoFile ← IO.FS.readFile fileP
    let infoLines := (infoFile.splitOn "\n").filter (fun line => !line.isEmpty)
    checkEq h "LSI1 file sink wrote one info line" infoLines.length 1
    check h "LSI1 file info line carries body and signal"
      (infoLines.all (fun line =>
        line.contains "lsi1-info" && line.contains "\"signal\":\"log\""))
      infoFile
    let infoExtra ← extraRecords.get
    checkEq h "LSI1 extra sink received info"
      (infoExtra.map (fun r => r.severityText)) ["INFO"]

    Logger.error bundle.logger (Value.string "lsi1-error")
    checkEq h "LSI1 flush after error bounded"
      ((← runBounded bundle.flush) == some ()) true
    let consoleChunks ← consoleRef.get
    checkEq h "LSI1 env console received both records" consoleChunks.length 2
    check h "LSI1 env console lines carry info then error"
      (match consoleChunks with
       | [infoChunk, errorChunk] =>
           infoChunk.contains "lsi1-info" && errorChunk.contains "lsi1-error"
       | _ => false)
      s!"env console chunks: {repr consoleChunks}"
    let stdoutChunks ← stdoutRef.get
    checkEq h "LSI1 stdout received exactly error"
      stdoutChunks.length 1
    check h "LSI1 stdout pretty chunk carries error only"
      (match stdoutChunks with
       | [chunk] =>
           chunk.contains "signal=log" &&
             chunk.contains "severity_text=\"ERROR\"" &&
             chunk.contains "lsi1-error" &&
             !chunk.contains "lsi1-info"
       | _ => false)
      s!"stdout chunks: {repr stdoutChunks}"
    let stderrChunks ← stderrRef.get
    checkEq h "LSI1 stderr received exactly error"
      stderrChunks.length 1
    check h "LSI1 stderr flat chunk carries error fields"
      (match stderrChunks with
       | [chunk] =>
           chunk.contains "\"signal\":\"log\"" &&
             chunk.contains "\"severity_text\":\"ERROR\"" &&
             chunk.contains "lsi1-error" &&
             !chunk.contains "lsi1-info"
       | _ => false)
      s!"stderr chunks: {repr stderrChunks}"
    let errFile ← IO.FS.readFile fileP
    let fileLines := (errFile.splitOn "\n").filter (fun line => !line.isEmpty)
    checkEq h "LSI1 file sink wrote two lines" fileLines.length 2
    check h "LSI1 file lines carry info then error with signal"
      (match fileLines with
       | [infoLine, errorLine] =>
           infoLine.contains "lsi1-info" &&
             errorLine.contains "lsi1-error" &&
             infoLine.contains "\"signal\":\"log\"" &&
             errorLine.contains "\"signal\":\"log\""
       | _ => false)
      errFile
    let reqs ← requestsRef.get
    checkEq h "LSI1 otlp issued one request for error" reqs.length 1
    check h "LSI1 otlp request posts error body to fallback endpoint"
      (match reqs with
       | [req] =>
           req.method == "POST" && req.url == otlpUrl &&
             (match parseObj? req.body with
              | some j =>
                  match firstLogRecord? j with
                  | some record => bodyStringValue? record == some "lsi1-error"
                  | none => false
              | none => false)
       | _ => false)
      s!"otlp requests: {repr reqs}"
    let extraAll ← extraRecords.get
    checkEq h "LSI1 extra sink received both records in order"
      (extraAll.map (fun r => r.severityText)) ["INFO", "ERROR"]

    let stats ← Logger.sinkStats bundle.logger
    checkEq h "LSI1 sink names in configured order"
      (stats.map (fun entry => entry.1))
      ["env-console", "stdout", "stderr", "file", "otlp", "extra"]
    let statOf (name : String) : Option SinkStats :=
      (stats.find? (fun entry => entry.1 == name)).map (fun entry => entry.2)
    checkEq h "LSI1 env console stats"
      ((statOf "env-console").map (fun s => (s.accepted, s.exportedRecords)))
      (some (2, 2))
    checkEq h "LSI1 stdout stats"
      ((statOf "stdout").map (fun s => (s.accepted, s.exportedRecords)))
      (some (1, 1))
    checkEq h "LSI1 stderr stats"
      ((statOf "stderr").map (fun s => (s.accepted, s.exportedRecords)))
      (some (1, 1))
    checkEq h "LSI1 file stats"
      ((statOf "file").map (fun s => (s.accepted, s.exportedRecords)))
      (some (2, 2))
    checkEq h "LSI1 otlp stats"
      ((statOf "otlp").map (fun s => (s.accepted, s.exportedRecords)))
      (some (1, 1))
    checkEq h "LSI1 extra stats"
      ((statOf "extra").map (fun s => (s.accepted, s.exportedRecords)))
      (some (2, 2))
    checkEq h "LSI1 no sink reported failures"
      (← failureRef.get) ([] : List ExportFailure)

    let resStdout ← IO.mkRef ([] : List String)
    let resWarn ← IO.mkRef ([] : List String)
    let supplied : Resource :=
      { attributes := [("service.name", Value.string "lsi1-supplied")] }
    let resConfig :=
      { parsed.config with
        logSinks := [ { kind := .stdout, delivery := .direct } ] }
    let resOpts : Options :=
      { optsBase with
        stdoutWrite := fun chunk => resStdout.modify (· ++ [chunk])
        warn := fun message => resWarn.modify (· ++ [message]) }
    let resBundle ← registerBundle bundles
      (← Otel.Install.installWithResource resConfig supplied resOpts)
    check h "LSI1 installWithResource keeps supplied resource"
      (resBundle.logger.resource == supplied)
      s!"logger resource: {repr resBundle.logger.resource}"
    let resLogsInNoExporter := resBundle.warnings.any (fun w =>
      match w with
      | .noExporter signals => signals.contains Signal.logs
      | _ => false)
    checkEq h "LSI1 installWithResource omit noExporter for logs"
      resLogsInNoExporter false
    check h "LSI1 installWithResource logs active"
      (resBundle.activeSignals.contains Signal.logs)
      s!"active signals: {repr resBundle.activeSignals}"
    Logger.info resBundle.logger (Value.string "lsi1-resource-info")
    checkEq h "LSI1 installWithResource flush bounded"
      ((← runBounded resBundle.flush) == some ()) true
    checkEq h "LSI1 installWithResource shutdown bounded"
      ((← runBounded resBundle.shutdown) == some ()) true
    let resChunks ← resStdout.get
    checkEq h "LSI1 installWithResource wrote one info chunk"
      resChunks.length 1
    check h "LSI1 installWithResource info chunk carries body"
      (resChunks.any (fun chunk => chunk.contains "lsi1-resource-info"))
      s!"resource stdout chunks: {repr resChunks}"
  finally
    shutdownAll bundles
    inCleanRoot root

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
    let requestsRef ← IO.mkRef ([] : List HttpReq)
    let warnRef ← IO.mkRef ([] : List String)
    let failureRef ← IO.mkRef ([] : List ExportFailure)
    let opts : Options :=
      { clock := countingClock reads 1234
        otlpBackends := [Otel.Export.OtlpHttpBackend.backend (recordingTransport requestsRef)]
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
    let noExporterSignals :=
      (bundle.warnings.filterMap (fun w =>
        match w with
        | .noExporter signals => some signals
        | _ => none)).flatten
    checkEq h "LSI2 exactly two refused enabled config sinks"
      refusedCount 2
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
    checkEq h "LSI2 disabled/invalid sinks send no requests"
      (← requestsRef.get) ([] : List HttpReq)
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
    let thresholdDelta ← IO.mkRef ([] : List HttpReq)
    let thresholdOpts : Options :=
      { opts with
        clock := countingClock reads2 1234
        otlpBackends := [Otel.Export.OtlpHttpBackend.backend (recordingTransport thresholdDelta)]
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

private def checkLsi3 (h : Harness) : IO Unit := do
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  let requestsRef ← IO.mkRef ([] : List HttpReq)
  let stdoutRef ← IO.mkRef ([] : List String)
  let stderrRef ← IO.mkRef ([] : List String)
  let failureRef ← IO.mkRef ([] : List ExportFailure)
  try
    let failUrl := "http://127.0.0.1:9/v1/logs"
    let opts : Options :=
      { clock := Clock.fixed 42
        otlpBackends := [Otel.Export.OtlpHttpBackend.backend (statusTransport requestsRef 500)]
        consoleWrite := fun _ => pure ()
        errorReporter := fun failure => failureRef.modify (· ++ [failure])
        newTraceId := pure fixedTraceId
        newSpanId := pure fixedSpanId
        warn := fun _ => pure ()
        stdoutWrite := fun chunk => stdoutRef.modify (· ++ [chunk])
        stderrWrite := fun chunk => stderrRef.modify (· ++ [chunk]) }
    let parsed := Config.parse
      [ ("OTEL_TRACES_EXPORTER", "none")
      , ("OTEL_LOGS_EXPORTER", "none")
      , ("OTEL_METRICS_EXPORTER", "none")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let config :=
      { parsed.config with
        logSinks :=
          [ { kind := .stdout, delivery := .direct }
          , { kind := .otlp, minSeverity := .warn, delivery := .direct
              otlp := { endpoint := some failUrl } }
          , { kind := .stderr, format := some .flat
              delivery := .async (capacity := 0) (batchSize := 1)
                (batchDelayMillis := 0) } ] }
    let bundle ← registerBundle bundles
      (← Otel.Install.installFromParseResult { parsed with config := config } opts)
    let logsInNoExporter := bundle.warnings.any (fun w =>
      match w with
      | .noExporter signals => signals.contains Signal.logs
      | _ => false)
    checkEq h "LSI3 active logs omitted from noExporter"
      logsInNoExporter false
    Logger.info bundle.logger (Value.string "lsi3-info")
    checkEq h "LSI3 info below otlp threshold reports no failure"
      (← failureRef.get) ([] : List ExportFailure)
    checkEq h "LSI3 info below otlp threshold sends no request"
      (← requestsRef.get) ([] : List HttpReq)
    Logger.error bundle.logger (Value.string "lsi3-error")
    let failures ← failureRef.get
    checkEq h "LSI3 failing otlp reports exactly one failure"
      failures.length 1
    check h "LSI3 failure bridge maps logs export error fields"
      (match failures with
       | [failure] =>
           failure.signal == .logs &&
             failure.error.operation == "export" &&
             failure.error.status == some 500 &&
             failure.error.message.contains "HTTP 500"
       | _ => false)
      s!"failures: {repr failures}"
    checkEq h "LSI3 failing otlp sent exactly one request"
      (← requestsRef.get).length 1
    check h "LSI3 failing otlp request addressed explicit endpoint"
      ((← requestsRef.get).any (fun req => req.method == "POST" && req.url == failUrl))
      s!"requests: {repr (← requestsRef.get)}"
    let stdoutChunks ← stdoutRef.get
    checkEq h "LSI3 stdout received both records despite failure"
      stdoutChunks.length 2
    check h "LSI3 stdout chunks carry info then error"
      (match stdoutChunks with
       | [infoChunk, errorChunk] =>
           infoChunk.contains "lsi3-info" && errorChunk.contains "lsi3-error"
       | _ => false)
      s!"stdout chunks: {repr stdoutChunks}"
    checkEq h "LSI3 zero-capacity sink writes nothing"
      (← stderrRef.get) ([] : List String)
    let stats ← Logger.sinkStats bundle.logger
    checkEq h "LSI3 stats sink order"
      (stats.map (fun entry => entry.1)) ["stdout", "otlp", "stderr"]
    let statOf (name : String) : Option SinkStats :=
      (stats.find? (fun entry => entry.1 == name)).map (fun entry => entry.2)
    checkEq h "LSI3 stdout stats count both exported"
      ((statOf "stdout").map (fun s =>
        (s.accepted, s.exportedRecords, s.failedRecords)))
      (some (2, 2, 0))
    checkEq h "LSI3 otlp stats count failed record and batch"
      ((statOf "otlp").map (fun s =>
        (s.accepted, s.exportedRecords, s.failedRecords, s.failedBatches)))
      (some (1, 0, 1, 1))
    checkEq h "LSI3 overflow sink stats count drops"
      ((statOf "stderr").map (fun s =>
        (s.accepted, s.exportedRecords, s.overflowDrops, s.pendingRecords)))
      (some (0, 0, 2, 0))
  finally
    shutdownAll bundles

private def checkLsi4 (h : Harness) : IO Unit := do
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let asyncOut ← IO.mkRef ([] : List String)
    let opts : Options :=
      { clock := Clock.fixed 7 (1000)
        otlpBackends := [Otel.Export.OtlpHttpBackend.backend (recordingTransport (← IO.mkRef ([] : List HttpReq)))]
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

private def checkLsi5 (h : Harness) : IO Unit := do
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  let requestsRef ← IO.mkRef ([] : List HttpReq)
  let warnRef ← IO.mkRef ([] : List String)
  let failureRef ← IO.mkRef ([] : List ExportFailure)
  try
    let lsi5Env : List (String × String) :=
      [ ("OTEL_TRACES_EXPORTER", "none")
      , ("OTEL_LOGS_EXPORTER", "none")
      , ("OTEL_METRICS_EXPORTER", "none")
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse lsi5Env
    let protoUrl := "http://127.0.0.1:4318/v1/logs"
    let unsupportedUrl := "http://127.0.0.1:9/v1/logs"
    let config :=
      { parsed.config with
        logSinks :=
          [ { kind := .otlp, delivery := .direct, format := none
              otlp :=
                { endpoint := some protoUrl
                  protocol := Protocol.httpProtobuf } }
          , { kind := .otlp, delivery := .direct
              otlp :=
                { endpoint := some unsupportedUrl
                  protocol := Protocol.unsupported "grpc" } } ] }
    let opts : Options :=
      { clock := Clock.fixed 1700000000000000000
        otlpBackends := [Otel.Export.OtlpHttpBackend.backend (recordingTransport requestsRef)]
        consoleWrite := fun _ => pure ()
        errorReporter := fun failure => failureRef.modify (· ++ [failure])
        newTraceId := pure fixedTraceId
        newSpanId := pure fixedSpanId
        warn := fun message => warnRef.modify (· ++ [message])
        stdoutWrite := fun _ => pure ()
        stderrWrite := fun _ => pure () }
    let bundle ← registerBundle bundles
      (← Otel.Install.installFromParseResult { parsed with config := config } opts)
    let unsupportedLogs :=
      bundle.warnings.filterMap (fun w =>
        match w with
        | .unsupportedProtocol .logs proto => some proto
        | _ => none)
    checkEq h "LSI5 exactly one unsupported logs protocol warning grpc"
      unsupportedLogs ["grpc"]
    let refusedLogs :=
      bundle.warnings.filter (fun w =>
        match w with
        | .exporterRefused .logs _ => true
        | _ => false)
    checkEq h "LSI5 no logs exporter refused warning for protobuf entry"
      refusedLogs ([] : List InstallWarning)
    let logsInNoExporter := bundle.warnings.any (fun w =>
      match w with
      | .noExporter signals => signals.contains Signal.logs
      | _ => false)
    checkEq h "LSI5 noExporter warning excludes active logs"
      logsInNoExporter false
    check h "LSI5 logs signal active"
      (bundle.activeSignals.contains Signal.logs)
      s!"active signals: {repr bundle.activeSignals}"
    let stats ← Logger.sinkStats bundle.logger
    check h "LSI5 sinkStats lists exactly one live otlp sink"
      (stats.length == 1 &&
        (stats[0]?.map (fun entry => entry.1)) == some "otlp" &&
        stats.all (fun entry => !entry.2.stopped))
      s!"sink stats: {repr stats}"
    let infoTime := 1700000000000000100
    let infoObserved := 1700000000000000200
    Logger.info bundle.logger (Value.string "lsi5-info")
      (timeUnixNano := some infoTime) (observedTimeUnixNano := some infoObserved)
    checkEq h "LSI5 flush bounded"
      ((← runBounded bundle.flush) == some ()) true
    let expectedRecord : LogRecord :=
      { timeUnixNano := infoTime
        observedTimeUnixNano := infoObserved
        severityNumber := Severity.info.number
        severityText := Severity.info.text
        body := Value.string "lsi5-info"
        attributes := []
        spanContext := none
        resource := Resource.build config none
        scope := { name := "leanin-otel", version := "0.1.0", attributes := [] } }
    let expectedProto := Otel.Otlp.Protobuf.encodeLogs [expectedRecord]
    let expectedJson := Otel.Otlp.encodeLogs [expectedRecord]
    let reqs ← requestsRef.get
    let requestOk :=
      match reqs with
      | [req] =>
          req.method == "POST" &&
            req.url == protoUrl &&
            req.headers == [("Content-Type", "application/x-protobuf")] &&
            req.body.toUTF8 == expectedProto &&
            req.body.toUTF8 != expectedJson.toUTF8 &&
            req.body.toUTF8.size > 0 &&
            !(req.body.startsWith "{")
      | _ => false
    check h "LSI5 sends one protobuf OTLP/HTTP request with headers and body"
      requestOk
      s!"requests: {repr reqs}"
    checkEq h "LSI5 unsupported entry sends no request"
      (reqByUrl? reqs unsupportedUrl).isNone true
    checkEq h "LSI5 sink failures empty"
      (← failureRef.get) ([] : List ExportFailure)
    checkEq h "LSI5 shutdown bounded"
      ((← runBounded bundle.shutdown) == some ()) true
  finally
    shutdownAll bundles

def checkInstall (h : Harness) : IO Unit := do
  checkIn1 h
  checkIn2 h
  checkIn3 h
  checkIn4 h
  checkIn5 h
  checkIn6 h
  checkIn7 h
  checkIn8 h
  checkIn9 h
  checkIn10A h
  checkIn10B h
  checkIn10C h
  checkIn10D h
  checkLsi1 h
  checkLsi2 h
  checkLsi3 h
  checkLsi4 h
  checkLsi5 h

end OtelTest
