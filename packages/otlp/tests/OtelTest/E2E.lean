import OtelTest.Foundation
import OtelTest.Collector
import OtelTest.LeanIn.Harness
import Otel
import Otel.Install
import Otel.Export.OtlpHttpBackend
import Otel.Testing
import LeanIn.Task.Basic
import LeanIn.Task.Error
import Lean.Data.Json

namespace OtelTest

open Otel Otel.Install

private def fixedTraceId : TraceId := ⟨0x0102030405060708, 0x090a0b0c0d0e0f10⟩
private def fixedSpanId : SpanId := ⟨0x1112131415161718⟩
private def t0 : Nat := 1700000000000000000

private def e2eResourceAttrs : Attributes :=
  [ ("service.name", Value.string "e2e-service")
  , ("telemetry.sdk.name", Value.string "leanin-otel")
  , ("telemetry.sdk.language", Value.string "lean")
  , ("telemetry.sdk.version", Value.string "0.1.0")
  , ("deployment.environment", Value.string "test") ]

private def e2eResourceJsonPairs : List (String × String) :=
  [ ("service.name", "e2e-service")
  , ("telemetry.sdk.name", "leanin-otel")
  , ("telemetry.sdk.language", "lean")
  , ("telemetry.sdk.version", "0.1.0")
  , ("deployment.environment", "test") ]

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

private def insertSorted (s : String) : List String → List String
  | [] => [s]
  | x :: rest =>
      if (compare s x) != .gt then s :: x :: rest
      else x :: insertSorted s rest

private def sortStrings (xs : List String) : List String :=
  xs.foldl (fun acc s => insertSorted s acc) []

private def hasLine (head line : String) : Bool :=
  (head.splitOn "\r\n").any (fun l => l == line)

private def field? (j : Lean.Json) (k : String) : Option Lean.Json :=
  match j.getObjVal? k with
  | .ok v => some v
  | .error _ => none

private def jObj? (j : Lean.Json) : Option (Std.TreeMap.Raw String Lean.Json compare) :=
  match j.getObj? with
  | .ok m => some m
  | .error _ => none

private def isObj (j : Lean.Json) : Bool :=
  match j with
  | .obj _ => true
  | _ => false

private def jStr? (j : Lean.Json) : Option String :=
  match j.getStr? with
  | .ok s => some s
  | .error _ => none

private def jArr? (j : Lean.Json) : Option (List Lean.Json) :=
  match j.getArr? with
  | .ok a => some a.toList
  | .error _ => none

private def jInt? (j : Lean.Json) : Option Int :=
  match j.getInt? with
  | .ok n => some n
  | .error _ => none

private def jBool? (j : Lean.Json) : Option Bool :=
  match j.getBool? with
  | .ok b => some b
  | .error _ => none

private def fieldStr? (j : Lean.Json) (k : String) : Option String :=
  (field? j k).bind jStr?

private def fieldArr? (j : Lean.Json) (k : String) : Option (List Lean.Json) :=
  (field? j k).bind jArr?

private def fieldInt? (j : Lean.Json) (k : String) : Option Int :=
  (field? j k).bind jInt?

private def fieldBool? (j : Lean.Json) (k : String) : Option Bool :=
  (field? j k).bind jBool?

private def parseObj? (s : String) : Option Lean.Json :=
  match Lean.Json.parse s with
  | .ok j@(.obj _) => some j
  | _ => none

private def isAsciiDigit (c : Char) : Bool :=
  '0' <= c && c <= '9'

private def isLowerHex (c : Char) : Bool :=
  ('0' <= c && c <= '9') || ('a' <= c && c <= 'f')

private def int64Field? (j : Lean.Json) (k : String) : Option (String × Nat) :=
  match field? j k with
  | some (.str s) =>
      if !s.isEmpty && s.toList.all isAsciiDigit then
        match s.toNat? with
        | some n => some (s, n)
        | none => none
      else none
  | _ => none

private def firstGroup? (j : Lean.Json) (root child : String) : Option Lean.Json := do
  let groups ← fieldArr? j root
  let group ← groups[0]?
  let inner ← fieldArr? group child
  inner[0]?

private def rootLength? (j : Lean.Json) (root : String) : Option Nat :=
  (fieldArr? j root).map List.length

private def resourceAttrsJson? (j : Lean.Json) (root : String) : Option Lean.Json := do
  let groups ← fieldArr? j root
  let group ← groups[0]?
  let resource ← field? group "resource"
  field? resource "attributes"

private def otlpAttrPairs? (j : Lean.Json) : Option (List (String × String)) := do
  let items ← jArr? j
  items.mapM fun item => do
    let key ← fieldStr? item "key"
    let value ← field? item "value"
    let text ← fieldStr? value "stringValue"
    pure (key, text)

private def resourceAttrsOk (j : Lean.Json) (root : String)
    (expected : List (String × String)) : Bool :=
  match resourceAttrsJson? j root with
  | some attrs => otlpAttrPairs? attrs == some expected
  | none => false

private def scopeContainerLength? (j : Lean.Json) (root child : String) : Option Nat := do
  let groups ← fieldArr? j root
  let group ← groups[0]?
  (fieldArr? group child).map List.length

private def scopeOk (j : Lean.Json) (root child : String) : Bool :=
  scopeContainerLength? j root child == some 1 &&
    match (firstGroup? j root child).bind (fun s => field? s "scope") with
    | some scope =>
        fieldStr? scope "name" == some "leanin-otel" &&
          fieldStr? scope "version" == some "0.1.0" &&
          (match field? scope "attributes" with
           | some a =>
               match jArr? a with
               | some [] => true
               | _ => false
           | none => false)
    | none => false

private def firstSpan? (j : Lean.Json) : Option Lean.Json := do
  let scopeSpan ← firstGroup? j "resourceSpans" "scopeSpans"
  let spans ← fieldArr? scopeSpan "spans"
  spans[0]?

private def firstLogRecord? (j : Lean.Json) : Option Lean.Json := do
  let scopeLog ← firstGroup? j "resourceLogs" "scopeLogs"
  let records ← fieldArr? scopeLog "logRecords"
  records[0]?

private def firstMetric? (j : Lean.Json) : Option Lean.Json := do
  let scopeMetric ← firstGroup? j "resourceMetrics" "scopeMetrics"
  let metrics ← fieldArr? scopeMetric "metrics"
  metrics[0]?

private def firstDataPoint? (j : Lean.Json) : Option Lean.Json := do
  let sum ← field? j "sum"
  let points ← fieldArr? sum "dataPoints"
  points[0]?

private def bodyStringOnlyOk (record? : Option Lean.Json) (expected : String) : Bool :=
  match record?.bind (fun r => field? r "body") with
  | some (.obj fields) =>
      fields.size == 1 && fields.get? "stringValue" == some (Lean.Json.str expected)
  | _ => false

private def e2eProgram (bundle : Otel.Install.Telemetry) (clock : Otel.Testing.ManualClock)
    (observed : IO.Ref (Option (Option SpanContext))) : LeanIn.Task.Async Unit :=
  Otel.LeanIn.inSpan bundle.tracer "e2e-span" (fun _span => do
    let ctxOpt ← Otel.LeanIn.activeSpanContext
    LeanIn.Task.Async.ofIO (observed.set (some ctxOpt))
    LeanIn.Task.Async.ofIO
      (Logger.info bundle.logger (Value.string "order processed") [] none none ctxOpt)
    LeanIn.Task.Async.ofIO do
      let counter ← bundle.meter.counter "requests" {}
      counter.addInt 7 [("route", Value.string "/orders")]
    LeanIn.Task.Async.ofIO (clock.advanceUnixNanos 1000))

def checkE2E (h : Harness) : IO Unit := do
  let c ← OtelTest.Collector.Collector.start
  let bundles ← IO.mkRef ([] : List Otel.Install.Telemetry)
  try
    let e2eEnv : List (String × String) :=
      [ ("OTEL_EXPORTER_OTLP_ENDPOINT", s!"http://127.0.0.1:{c.port.toNat}")
      , ("OTEL_SERVICE_NAME", "e2e-service")
      , ("OTEL_RESOURCE_ATTRIBUTES", "deployment.environment=test")
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let parsed := Config.parse e2eEnv
    let failures ← IO.mkRef ([] : List ExportFailure)
    let warns ← IO.mkRef ([] : List String)
    let manualClock ← Otel.Testing.ManualClock.new t0 0
    let opts : Options :=
      { clock := manualClock.clock
        otlpBackends := [Otel.Export.OtlpHttpBackend.backend]
        errorReporter := fun failure => failures.modify (· ++ [failure])
        newTraceId := pure fixedTraceId
        newSpanId := pure fixedSpanId
        warn := fun message => warns.modify (· ++ [message]) }
    let bundle ← Otel.Install.installFromParseResult parsed opts
    bundles.modify (· ++ [bundle])
    checkEq h "AE1 parse warnings empty" parsed.warnings ([] : List Warning)
    check h "AE1 active signals all three"
      (bundle.activeSignals == [Signal.traces, Signal.logs, Signal.metrics] &&
        bundle.isInert == false &&
        bundle.warnings == ([] : List InstallWarning))
    checkEq h "AE1 resource attributes exact" bundle.resource.attributes e2eResourceAttrs
    checkEq h "AE1 no install warnings emitted" (← warns.get) ([] : List String)

    let observed ← IO.mkRef (none : Option (Option SpanContext))
    let program := e2eProgram bundle manualClock observed
    let result ← runBounded
      (OtelTest.LeanInHarness.runAsync ({} : LeanIn.Task.Local) program) 5000
    check h "AE1 LeanIn program settles bounded"
      (result == some (some ()))
      s!"result {reprStr result}"
    let observedValue ← observed.get
    let expectedObserved : Option (Option SpanContext) :=
      some (some { traceId := fixedTraceId, spanId := fixedSpanId, flags := 1, traceState := "" })
    checkEq h "AE1 activeSpanContext observed inside program is fixed span context"
      observedValue expectedObserved
    checkEq h "AE1 program advanced manual clock for span end"
      (← manualClock.nowUnixNanos) (t0 + 1000)

    let drained ← runBounded bundle.shutdown 5000
    check h "AE1 shutdown completes bounded" (drained.isSome)
    let awaited ← runBounded (c.awaitRequests 3 5000) 5000
    let reqs := match awaited with
      | some rs => rs
      | none => []
    check h "AE1 collector received exactly three requests"
      (awaited.isSome && reqs.length == 3)
      s!"awaited settled: {awaited.isSome}, captured: {reqs.length}"
    check h "AE1 every request method is POST"
      (reqs.all (fun req => req.method == "POST"))
    checkEq h "AE1 request paths are exactly traces logs metrics"
      (sortStrings (reqs.map (·.path)))
      ["/v1/logs", "/v1/metrics", "/v1/traces"]
    check h "AE1 request heads use HTTP/1.1 loopback Host and JSON content type"
      (reqs.all fun req =>
        req.head.startsWith s!"POST {req.path} HTTP/1.1\r\n" &&
          hasLine req.head s!"Host: 127.0.0.1:{c.port.toNat}" &&
          hasLine req.head "Content-Type: application/json" &&
          hasLine req.head s!"Content-Length: {req.body.toUTF8.size}" &&
          hasLine req.head "Connection: close" &&
          req.head.endsWith "\r\n\r\n")

    let traceReq? := reqs.find? (fun r => r.path == "/v1/traces")
    let logReq? := reqs.find? (fun r => r.path == "/v1/logs")
    let metricReq? := reqs.find? (fun r => r.path == "/v1/metrics")
    let traceJson := traceReq?.bind (fun r => parseObj? r.body)
    let logJson := logReq?.bind (fun r => parseObj? r.body)
    let metricJson := metricReq?.bind (fun r => parseObj? r.body)
    check h "AE1 trace request body parses as JSON" traceJson.isSome
    check h "AE1 log request body parses as JSON" logJson.isSome
    check h "AE1 metric request body parses as JSON" metricJson.isSome

    -- Trace payload assertions.
    check h "AE1 trace payload has one resource group"
      (traceJson.bind (fun j => rootLength? j "resourceSpans") == some 1)
    check h "AE1 trace resource attributes encode service and sdk identity"
      (match traceJson with
       | some j => resourceAttrsOk j "resourceSpans" e2eResourceJsonPairs
       | none => false)
    check h "AE1 trace scope is leanin-otel 0.1.0 with no attributes"
      (match traceJson with
       | some j => scopeOk j "resourceSpans" "scopeSpans"
       | none => false)
    let span? := traceJson.bind firstSpan?
    let scopeSpan? := traceJson.bind (fun j => firstGroup? j "resourceSpans" "scopeSpans")
    check h "AE1 trace payload has exactly one span"
      (scopeSpan?.bind (fun s => (fieldArr? s "spans").map List.length) == some 1)
    check h "AE1 span name is e2e-span"
      (span?.bind (fun s => fieldStr? s "name") == some "e2e-span")
    let status? := span?.bind (fun s => field? s "status")
    check h "AE1 span kind and status code"
      (span?.bind (fun s => fieldStr? s "kind") == some "SPAN_KIND_INTERNAL" &&
        status?.bind (fun s => fieldStr? s "code") == some "STATUS_CODE_UNSET" &&
        status?.bind (fun s => fieldStr? s "message") == some "" &&
        span?.bind (fun s => field? s "parentSpanId") == (none : Option Lean.Json))
    let spanTraceId? := span?.bind (fun s => fieldStr? s "traceId")
    check h "AE1 span traceId is lowercase 32 hex parseable by TraceId"
      (match spanTraceId? with
       | some s =>
           s.length == 32 && s.toList.all isLowerHex &&
             s == "0102030405060708090a0b0c0d0e0f10" &&
             TraceId.ofHex? s == some fixedTraceId
       | none => false)
    let spanSpanId? := span?.bind (fun s => fieldStr? s "spanId")
    check h "AE1 span spanId is lowercase 16 hex parseable by SpanId"
      (match spanSpanId? with
       | some s =>
           s.length == 16 && s.toList.all isLowerHex &&
             s == "1112131415161718" &&
             SpanId.ofHex? s == some fixedSpanId
       | none => false)
    check h "AE1 span flags match sampled context"
      (span?.bind (fun s => fieldInt? s "flags") == some (1 : Int) &&
        span?.bind (fun s => fieldStr? s "traceState") == some "")
    check h "AE1 span startTimeUnixNano is int64 decimal JSON string at T0"
      (span?.bind (fun s => int64Field? s "startTimeUnixNano") == some (toString t0, t0))
    check h "AE1 span endTimeUnixNano is int64 decimal JSON string at T0 plus 1000"
      (span?.bind (fun s => int64Field? s "endTimeUnixNano") ==
        some (toString (t0 + 1000), t0 + 1000))

    -- Log payload assertions.
    check h "AE1 log payload has one resource group"
      (logJson.bind (fun j => rootLength? j "resourceLogs") == some 1)
    check h "AE1 log resource attributes encode service and sdk identity"
      (match logJson with
       | some j => resourceAttrsOk j "resourceLogs" e2eResourceJsonPairs
       | none => false)
    check h "AE1 log scope is leanin-otel 0.1.0 with no attributes"
      (match logJson with
       | some j => scopeOk j "resourceLogs" "scopeLogs"
       | none => false)
    let logRecord? := logJson.bind firstLogRecord?
    let scopeLog? := logJson.bind (fun j => firstGroup? j "resourceLogs" "scopeLogs")
    check h "AE1 log payload has exactly one log record"
      (scopeLog?.bind (fun s => (fieldArr? s "logRecords").map List.length) == some 1)
    check h "AE1 log body is order processed"
      (bodyStringOnlyOk logRecord? "order processed")
    check h "AE1 log severity is 9 INFO"
      (logRecord?.bind (fun r => fieldInt? r "severityNumber") == some (9 : Int) &&
        logRecord?.bind (fun r => fieldStr? r "severityText") == some "INFO")
    check h "AE1 log timeUnixNano is int64 decimal JSON string at T0"
      (logRecord?.bind (fun r => int64Field? r "timeUnixNano") == some (toString t0, t0))
    check h "AE1 log observedTimeUnixNano is int64 decimal JSON string at T0"
      (logRecord?.bind (fun r => int64Field? r "observedTimeUnixNano") ==
        some (toString t0, t0))
    let logTraceId? := logRecord?.bind (fun r => fieldStr? r "traceId")
    let logSpanId? := logRecord?.bind (fun r => fieldStr? r "spanId")
    check h "AE1 log traceId and spanId match span ids"
      (logTraceId? == spanTraceId? &&
        logTraceId? == some "0102030405060708090a0b0c0d0e0f10" &&
        (match logTraceId? with
         | some s => TraceId.ofHex? s == some fixedTraceId
         | none => false) &&
        logSpanId? == spanSpanId? &&
        logSpanId? == some "1112131415161718" &&
        (match logSpanId? with
         | some s => SpanId.ofHex? s == some fixedSpanId
         | none => false))
    check h "AE1 log flags match span flags"
      (logRecord?.bind (fun r => fieldInt? r "flags") ==
          span?.bind (fun s => fieldInt? s "flags") &&
        logRecord?.bind (fun r => fieldInt? r "flags") == some (1 : Int))
    let observedCtx? : Option SpanContext :=
      match observedValue with
      | some (some ctx) => some ctx
      | _ => none
    check h "AE1 log correlation matches activeSpanContext"
      (logTraceId? == observedCtx?.map (fun ctx => ctx.traceId.toHex) &&
        logSpanId? == observedCtx?.map (fun ctx => ctx.spanId.toHex) &&
        logRecord?.bind (fun r => fieldInt? r "flags") ==
          observedCtx?.map (fun ctx => Int.ofNat ctx.flags.toNat))

    -- Metric payload assertions.
    check h "AE1 metric payload has one resource group"
      (metricJson.bind (fun j => rootLength? j "resourceMetrics") == some 1)
    check h "AE1 metric resource attributes encode service and sdk identity"
      (match metricJson with
       | some j => resourceAttrsOk j "resourceMetrics" e2eResourceJsonPairs
       | none => false)
    check h "AE1 metric scope is leanin-otel 0.1.0 with no attributes"
      (match metricJson with
       | some j => scopeOk j "resourceMetrics" "scopeMetrics"
       | none => false)
    let metric? := metricJson.bind firstMetric?
    let scopeMetric? := metricJson.bind (fun j => firstGroup? j "resourceMetrics" "scopeMetrics")
    check h "AE1 metric payload has exactly one metric"
      (scopeMetric?.bind (fun s => (fieldArr? s "metrics").map List.length) == some 1)
    let sum? := metric?.bind (fun m => field? m "sum")
    check h "AE1 metric name is requests sum metric"
      (metric?.bind (fun m => fieldStr? m "name") == some "requests" &&
        metric?.bind (fun m => fieldStr? m "description") == some "" &&
        metric?.bind (fun m => fieldStr? m "unit") == some "" &&
        (sum?.map isObj == some true) &&
        metric?.bind (fun m => field? m "gauge") == (none : Option Lean.Json) &&
        metric?.bind (fun m => field? m "histogram") == (none : Option Lean.Json))
    check h "AE1 metric temporality is cumulative"
      (sum?.bind (fun s => fieldStr? s "aggregationTemporality") ==
        some "AGGREGATION_TEMPORALITY_CUMULATIVE")
    check h "AE1 metric is monotonic"
      (sum?.bind (fun s => fieldBool? s "isMonotonic") == some true)
    check h "AE1 metric has one data point"
      (sum?.bind (fun s => (fieldArr? s "dataPoints").map List.length) == some 1)
    let point? := metric?.bind firstDataPoint?
    check h "AE1 metric point attributes are route /orders"
      (((point?.bind (fun p => field? p "attributes")).bind otlpAttrPairs?) ==
        some [("route", "/orders")])
    check h "AE1 metric point asInt is int64 decimal JSON string 7"
      (point?.bind (fun p => field? p "asDouble") == (none : Option Lean.Json) &&
        point?.bind (fun p => int64Field? p "asInt") == some ("7", 7))
    check h "AE1 metric point startTimeUnixNano is int64 decimal JSON string at T0"
      (point?.bind (fun p => int64Field? p "startTimeUnixNano") == some (toString t0, t0))
    check h "AE1 metric point timeUnixNano is int64 decimal JSON string at T0 plus 1000"
      (point?.bind (fun p => int64Field? p "timeUnixNano") ==
        some (toString (t0 + 1000), t0 + 1000))

    checkEq h "AE1 shutdown reports no export failures" (← failures.get)
      ([] : List ExportFailure)
    let shut2 ← runBounded bundle.shutdown 5000
    check h "AE1 repeated shutdown completes bounded" (shut2.isSome)
    let after1 ← c.requests.get
    check h "AE1 repeated shutdown sends no additional requests"
      (after1.length == 3 &&
        sortStrings (after1.map (·.path)) == ["/v1/logs", "/v1/metrics", "/v1/traces"])
      s!"after repeated shutdown captured {after1.length} requests at {reprStr (sortStrings (after1.map (·.path)))}"
    let flushedAfter ← runBounded bundle.flush 5000
    check h "AE1 flush after shutdown completes bounded" (flushedAfter.isSome)
    let after2 ← c.requests.get
    check h "AE1 flush after shutdown sends no additional requests"
      (after2.length == 3 &&
        sortStrings (after2.map (·.path)) == ["/v1/logs", "/v1/metrics", "/v1/traces"])
      s!"after post-shutdown flush captured {after2.length} requests at {reprStr (sortStrings (after2.map (·.path)))}"
  finally
    let bs ← bundles.get
    for b in bs do
      let _ ← runBounded b.shutdown 5000
    let _ ← runBounded c.stop 3000

end OtelTest
