import OtelTest.Foundation
import Otel
import Otel.Json
import Otel.Otlp
import Otel.Export.Flat
import Otel.Export.Console
import Otel.Log.Provider
import Lean.Data.Json

namespace OtelTest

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

private def logTid : Otel.TraceId := ⟨0x0101010101010101, 0x0202020202020202⟩
private def logSid : Otel.SpanId := ⟨0x0303030303030303⟩

private def richLog : Otel.LogRecord :=
  { timeUnixNano := 1700000001000000000
    observedTimeUnixNano := 1700000001000000123
    severityNumber := 17
    severityText := "ERROR"
    body := Otel.Value.string "log body"
    attributes := [
      ("str", Otel.Value.string "hi"),
      ("bool", Otel.Value.bool false),
      ("int", Otel.Value.int (-3)),
      ("double", Otel.Value.double 0.5),
      ("bin", Otel.Value.bytes [10, 255]) ]
    spanContext := some
      { traceId := logTid, spanId := logSid, flags := 3, traceState := "vendor=abc" }
    resource := { attributes := [("service.name", Otel.Value.string "checkout")] }
    scope := { name := "demo.logger", version := "1.2.3" } }

private def plainLog : Otel.LogRecord :=
  { timeUnixNano := 1700000002000000000
    observedTimeUnixNano := 1700000002000000001
    severityNumber := 9
    severityText := "INFO"
    body := Otel.Value.kvlist [("msg", Otel.Value.string "failed"), ("code", Otel.Value.int 500)] }

private def formatConfig (format : Otel.ConsoleFormat) : Otel.Config :=
  { console := { format := format } }

private def errText (e : Otel.ExportError) : String :=
  s!"{e.operation}: {e.message} ({e.details})"

private def cnbInt? (j : Lean.Json) : Option Int :=
  match j.getInt? with
  | .ok n => some n
  | .error _ => none

private inductive CnbStep where
  | key (name : String)
  | index (i : Nat)

private def cnbAt? (j : Lean.Json) : List CnbStep → Option Lean.Json
  | [] => some j
  | .key name :: rest => (jObj? j name).bind (fun v => cnbAt? v rest)
  | .index i :: rest => (jArr? j).bind (fun xs => xs[i]?.bind (fun v => cnbAt? v rest))

private def cnbStrAt? (j : Lean.Json) (steps : List CnbStep) : Option String :=
  (cnbAt? j steps).bind jStr?

private def cnbIntAt? (j : Lean.Json) (steps : List CnbStep) : Option Int :=
  (cnbAt? j steps).bind cnbInt?

private def cnbIsNumAt? (j : Lean.Json) (steps : List CnbStep) : Bool :=
  match cnbAt? j steps with
  | some (.num _) => true
  | _ => false

private def cnbBoolAt? (j : Lean.Json) (steps : List CnbStep) : Option Bool :=
  match cnbAt? j steps with
  | some (.bool b) => some b
  | _ => none

private def cnbWriter (writes : IO.Ref (List String)) : String → IO Unit :=
  fun chunk => writes.modify (fun xs => xs ++ [chunk])

private def cnbAwait {α : Type} (t : Task α) (timeoutMs : Nat := 3000) : IO (Option α) := do
  let mut waited := 0
  while !(← IO.hasFinished t) && waited < timeoutMs do
    IO.sleep 5
    waited := waited + 5
  if ← IO.hasFinished t then
    pure (some t.get)
  else
    pure none

private def cnbRunBounded {α : Type} (act : IO α) (timeoutMs : Nat := 3000) :
    IO (Option α) := do
  let t ← IO.asTask act
  match ← cnbAwait t timeoutMs with
  | some (Except.ok a) => pure (some a)
  | some (Except.error _) => pure none
  | none => pure none

private def cnbCountingClock (known : Nat) : IO (Otel.Clock × IO.Ref Nat) := do
  let reads ← IO.mkRef (0 : Nat)
  let clock : Otel.Clock := {
    nowUnixNanos := do
      reads.modify (fun n => n + 1)
      pure known
    monoNanos := pure 0 }
  pure (clock, reads)

private def cnbCleanRoot (root : System.FilePath) : IO Unit := do
  if ← root.pathExists then
    IO.FS.removeDirAll root

private def cnbExpectedChunks (cfg : Otel.Config) (records : List Otel.LogRecord) :
    IO (List String) := do
  let writes ← IO.mkRef ([] : List String)
  let exporter := Otel.Export.Console.logsExporter cfg (cnbWriter writes)
  for record in records do
    let _ ← exporter.export [record]
  writes.get

private def checkCn8Formats (h : Harness) : IO Unit := do
  let formats : List (Otel.ConsoleFormat × String) :=
    [(.pretty, "pretty"), (.otlp, "otlp"), (.flat, "flat")]
  for (format, formatName) in formats do
    let cfg := formatConfig format
    let expected ← cnbExpectedChunks cfg [richLog, plainLog]
    let checkSink (name : String)
        (build : (String → IO Unit) → IO (Except Otel.ExportError Otel.LogSink)) : IO Unit := do
      let writes ← IO.mkRef ([] : List String)
      match ← build (cnbWriter writes) with
      | Except.error e =>
          check h s!"CN8 {name} {formatName} constructs" false (errText e)
      | Except.ok sink =>
          checkEq h s!"CN8 {name} {formatName} sink name" sink.name name
          check h s!"CN8 {name} {formatName} sink enabled" sink.enabled
          sink.submit richLog
          sink.submit plainLog
          checkEq h
            s!"CN8 {name} {formatName} chunks match console exporter without extra newline"
            (← writes.get) expected
          let st ← sink.stats
          checkEq h s!"CN8 {name} {formatName} direct sink counts exported records"
            (st.accepted, st.exportedRecords, st.failedRecords) (2, 2, 0)
    checkSink "stdout"
      (fun write => Otel.Log.stdoutSink cfg (delivery := .direct) (write := write))
    checkSink "stderr"
      (fun write => Otel.Log.stderrSink cfg (delivery := .direct) (write := write))
  let writes ← IO.mkRef ([] : List String)
  match ← Otel.Log.stdoutSink (formatConfig .pretty)
      (delivery := .async (capacity := 16) (batchSize := 8) (batchDelayMillis := 5000))
      (write := cnbWriter writes) (clock := Otel.Clock.fixed 77) with
  | Except.error e => check h "CN8 async stdout constructs" false (errText e)
  | Except.ok sink =>
      let resource : Otel.Resource :=
        { attributes := [("service.name", Otel.Value.string "async-stdout")] }
      let scope : Otel.Scope := { name := "async-scope", version := "1.0" }
      let provider := Otel.LoggerProvider.withSinks resource [sink] (Otel.Clock.fixed 77)
      let logger := provider.logger scope
      try
        Otel.Logger.info logger (Otel.Value.string "buffered") [("k", Otel.Value.int 1)]
        checkEq h "CN8 async stdout writes nothing before flush"
          (← writes.get) ([] : List String)
        let flushed ← cnbRunBounded (Otel.Logger.flush logger) 3000
        check h "CN8 async stdout flush completes within timeout" flushed.isSome
        let expectedRecord : Otel.LogRecord :=
          { timeUnixNano := 77
            observedTimeUnixNano := 77
            severityNumber := 9
            severityText := "INFO"
            body := Otel.Value.string "buffered"
            attributes := [("k", Otel.Value.int 1)]
            resource := resource
            scope := scope }
        let expected ← cnbExpectedChunks (formatConfig .pretty) [expectedRecord]
        checkEq h "CN8 async stdout flushed output matches console pretty exporter"
          (← writes.get) expected
      finally
        let _ ← cnbRunBounded (Otel.Logger.shutdown logger) 3000
        pure ()

private def checkCn8Threshold (h : Harness) : IO Unit := do
  let known := 4444
  let (clock, reads) ← cnbCountingClock known
  let writes ← IO.mkRef ([] : List String)
  match ← Otel.Log.stdoutSink (formatConfig .pretty) (minSeverityNumber := 13)
      (delivery := .direct) (write := cnbWriter writes) (clock := clock) with
  | Except.error e => check h "CN8 threshold stdout constructs" false (errText e)
  | Except.ok sink =>
      let provider := Otel.LoggerProvider.withSinks {} [sink] clock
      let logger := provider.logger {}
      Otel.Logger.info logger (Otel.Value.string "below")
      checkEq h "CN8 below-threshold entry reads no clock" (← reads.get) 0
      checkEq h "CN8 below-threshold entry writes nothing"
        (← writes.get) ([] : List String)
      let statsBelow ← Otel.Logger.sinkStats logger
      checkEq h "CN8 below-threshold entry leaves sink stats zero"
        (statsBelow.map (fun e => (e.1, e.2.accepted, e.2.exportedRecords)))
        [("stdout", 0, 0)]
      Otel.Logger.warn logger (Otel.Value.string "at-threshold")
      checkEq h "CN8 at-threshold entry reads clock once" (← reads.get) 1
      checkEq h "CN8 at-threshold entry writes one pretty chunk"
        (← writes.get).length 1
      let statsAfter ← Otel.Logger.sinkStats logger
      checkEq h "CN8 at-threshold entry counts accepted and exported once"
        (statsAfter.map (fun e => (e.1, e.2.accepted, e.2.exportedRecords)))
        [("stdout", 1, 1)]

private def checkCn8Disabled (h : Harness) : IO Unit := do
  let writes ← IO.mkRef ([] : List String)
  let sends ← IO.mkRef (0 : Nat)
  let checkDisabled (label : String) (result : Except Otel.ExportError Otel.LogSink)
      (name : String) : IO Unit := do
    match result with
    | Except.error e => check h label false (errText e)
    | Except.ok sink =>
        check h s!"{label} returns disabled sink" (!sink.enabled)
        checkEq h s!"{label} keeps deterministic name" sink.name name
        checkEq h s!"{label} rejects every severity"
          (sink.accepts 0, sink.accepts 24) (false, false)
        sink.submit richLog
        sink.submitSync richLog
        sink.flush
        sink.shutdown
        let st ← sink.stats
        checkEq h s!"{label} leaves stats zero"
          (st.accepted, st.exportedRecords, st.failedRecords, st.pendingRecords,
            st.shutdownRequested, st.stopped)
          (0, 0, 0, 0, false, false)
  let stdoutResult ← Otel.Log.stdoutSink (formatConfig .pretty) (enabled := false)
    (write := cnbWriter writes)
  checkDisabled "CN8 disabled stdout" stdoutResult "stdout"
  let stderrResult ← Otel.Log.stderrSink (formatConfig .flat) (enabled := false)
    (write := cnbWriter writes)
  checkDisabled "CN8 disabled stderr" stderrResult "stderr"
  let otlpResult ← Otel.Log.otlpSinkWithExporter {} (enabled := false)
    (makeExporter := fun _ => do
      sends.modify (fun n => n + 1)
      pure (Except.ok (Otel.Exporter.noop (α := Otel.LogRecord) "disabled")))
  checkDisabled "CN8 disabled otlp with invalid config" otlpResult "otlp"
  checkEq h "CN8 disabled stdout and stderr write nothing"
    (← writes.get) ([] : List String)
  checkEq h "CN8 disabled otlp sends no request" (← sends.get) 0

private def checkCn8FailureIsolation (h : Harness) : IO Unit := do
  let failures ← IO.mkRef ([] : List Otel.SinkFailure)
  let failCalls ← IO.mkRef (0 : Nat)
  let failingWrite : String → IO Unit := fun _ => do
    failCalls.modify (fun n => n + 1)
    throw (IO.userError "stdout boom")
  match ← Otel.Log.stdoutSink (formatConfig .pretty)
      (delivery := .direct) (write := failingWrite)
      (reporter := fun f => failures.modify (fun xs => xs ++ [f])) with
  | Except.error e => check h "CN8 failing stdout constructs" false (errText e)
  | Except.ok badSink =>
      let okWrites ← IO.mkRef ([] : List String)
      match ← Otel.Log.stderrSink (formatConfig .flat) (delivery := .direct)
          (write := cnbWriter okWrites) with
      | Except.error e => check h "CN8 healthy stderr constructs" false (errText e)
      | Except.ok goodSink =>
          let resource : Otel.Resource :=
            { attributes := [("service.name", Otel.Value.string "isolation-svc")] }
          let scope : Otel.Scope := { name := "isolation-scope", version := "1.0" }
          let provider :=
            Otel.LoggerProvider.withSinks resource [badSink, goodSink] (Otel.Clock.fixed 99)
          let logger := provider.logger scope
          try
            Otel.Logger.error logger (Otel.Value.string "isolated") [("n", Otel.Value.int 5)]
            checkEq h "CN8 failing stdout writer was called" (← failCalls.get) 1
            let fs ← failures.get
            checkEq h "CN8 failing stdout reports exactly one SinkFailure" fs.length 1
            match fs with
            | [failure] =>
                checkEq h "CN8 failure names stdout sink" failure.sink "stdout"
                checkEq h "CN8 failure maps ExportError operation"
                  failure.error.operation "export"
                check h "CN8 failure message names console failure"
                  (failure.error.message.contains "console" &&
                    failure.error.message.contains "failed")
                  s!"message was '{failure.error.message}'"
                check h "CN8 failure details keep writer exception"
                  (failure.error.details.contains "stdout boom")
                  s!"details was '{failure.error.details}'"
            | _ => pure ()
            let expectedRecord : Otel.LogRecord :=
              { timeUnixNano := 99
                observedTimeUnixNano := 99
                severityNumber := 17
                severityText := "ERROR"
                body := Otel.Value.string "isolated"
                attributes := [("n", Otel.Value.int 5)]
                resource := resource
                scope := scope }
            let expected ← cnbExpectedChunks (formatConfig .flat) [expectedRecord]
            checkEq h "CN8 healthy stderr sink still receives the record after stdout fails"
              (← okWrites.get) expected
            let stats ← Otel.Logger.sinkStats logger
            checkEq h "CN8 failure and success stats are isolated per sink"
              (stats.map (fun e => (e.1, e.2.accepted, e.2.exportedRecords, e.2.failedRecords)))
              [("stdout", 1, 0, 1), ("stderr", 1, 1, 0)]
          finally
            let _ ← cnbRunBounded (Otel.Logger.shutdown logger) 3000
            pure ()

private def checkCn8 (h : Harness) : IO Unit := do
  checkCn8Formats h
  checkCn8Threshold h
  checkCn8Disabled h
  checkCn8FailureIsolation h

private def tid : Otel.TraceId := ⟨0x0102030405060708, 0x090a0b0c0d0e0f10⟩
private def sid : Otel.SpanId := ⟨0x0001020304050607⟩
private def parentId : Otel.SpanId := ⟨0x00000000000000aa⟩
private def linkTid : Otel.TraceId := ⟨0x1112131415161718, 0x191a1b1c1d1e1f20⟩
private def linkSid : Otel.SpanId := ⟨0x2122232425262728⟩
private def richSpan : Otel.SpanData :=
  { ctx := { traceId := tid, spanId := sid, flags := 1, traceState := "vendor=abc" }
    name := "GET /cart"
    startUnixNano := 1700000000000000000
    endUnixNano := 1700000000000000999
    parentSpanId := some parentId
    kind := .server
    attributes := [
      ("str", Otel.Value.string "hi there"),
      ("bool", Otel.Value.bool true),
      ("neg", Otel.Value.int (-7)),
      ("dbl", Otel.Value.double 1.5),
      ("nan", Otel.Value.double (0.0 / 0.0)),
      ("inf", Otel.Value.double (1.0 / 0.0)),
      ("ninf", Otel.Value.double ((0.0 - 1.0) / 0.0)),
      ("bin", Otel.Value.bytes [1, 2, 255]),
      ("arr", Otel.Value.array
        [Otel.Value.string "a", Otel.Value.int 2, Otel.Value.bool true,
         Otel.Value.bytes [1, 2]]),
      ("kv", Otel.Value.kvlist [("k", Otel.Value.string "v"), ("n", Otel.Value.int 3)]),
      ("dup", Otel.Value.string "first"),
      ("dup", Otel.Value.string "second")
    ]
    events := [
      { name := "evt"
        timeUnixNano := 1700000000000000100
        attributes := [("attempt", Otel.Value.int 1)] }
    ]
    links := [
      { traceId := linkTid
        spanId := linkSid
        flags := 3
        traceState := "vendor=abc"
        attributes := [("rel", Otel.Value.string "follows")] }
    ]
    status := { code := .error, message := "failed" }
    resource := { attributes :=
      [("service.name", Otel.Value.string "checkout"), ("env", Otel.Value.string "prod")] }
    scope := { name := "demo.tracer", version := "1.2.3" } }

private def plainSpan : Otel.SpanData :=
  { ctx := { traceId := tid, spanId := sid }
    name := "plain"
    startUnixNano := 5
    endUnixNano := 6 }

private def escapedSpan : Otel.SpanData :=
  { ctx := { traceId := tid, spanId := sid }
    name := "a\\b\"c\nd\re\tf"
    startUnixNano := 10
    endUnixNano := 20
    attributes := [
      ("esc", Otel.Value.string "x\\y\"z\nq\rr\tt"),
      ("arr", Otel.Value.array [Otel.Value.string "a\"b", Otel.Value.bytes [10]]) ]
    resource := { attributes := [("note", Otel.Value.string "line\nnext")] } }

private def sumData : Otel.SumData :=
  { name := "requests"
    points := [
      { timeUnixNano := 1700000003000000000
        startUnixNano := 1700000002000000000
        value := .int 42
        attributes := [("route", Otel.Value.string "/checkout")] },
      { timeUnixNano := 1700000003000000001
        value := .double 1.5
        attributes := [] }
    ]
    description := "request count"
    unit := "1"
    temporality := .delta
    monotonic := false
    resource := { attributes := [("service.name", Otel.Value.string "checkout")] }
    scope := { name := "demo.meter", version := "1.2.3" } }

private def gaugeData : Otel.GaugeData :=
  { name := "temperature"
    points := [
      { timeUnixNano := 1700000004000000000
        startUnixNano := 1700000003000000000
        value := .double 2.5
        attributes := [("room", Otel.Value.string "a")] }
    ]
    description := "gauge"
    unit := "C"
    resource := { attributes := [("service.name", Otel.Value.string "checkout")] }
    scope := { name := "demo.meter", version := "1.2.3" } }

private def histData : Otel.HistogramData :=
  { name := "latency"
    points := [
      { timeUnixNano := 1700000005000000000
        startUnixNano := 1700000004000000000
        count := 5
        explicitBounds := [10.5, 100.25]
        bucketCounts := [1, 2, 2]
        attributes := [("route", Otel.Value.string "/checkout")]
        sum := some 123.5
        min := some 0.5
        max := some 50.25 },
      { timeUnixNano := 1700000005000000001
        startUnixNano := 1700000004000000001
        count := 3
        explicitBounds := [10.5]
        bucketCounts := [3]
        attributes := [] }
    ]
    description := "request latency"
    unit := "ms"
    temporality := .cumulative
    resource := { attributes := [("service.name", Otel.Value.string "checkout")] }
    scope := { name := "demo.meter", version := "1.2.3" } }

private def sumMetric : Otel.MetricData := .sum sumData
private def gaugeMetric : Otel.MetricData := .gauge gaugeData
private def histMetric : Otel.MetricData := .histogram histData

private def flatTraceGolden : String :=
  "{\"signal\":\"trace\",\"timestamp_unix_nano\":\"1700000000000000000\",\"name\":\"GET /cart\",\"trace_id\":\"0102030405060708090a0b0c0d0e0f10\",\"span_id\":\"0001020304050607\",\"parent_span_id\":\"00000000000000aa\",\"start_unix_nano\":\"1700000000000000000\",\"end_unix_nano\":\"1700000000000000999\",\"kind\":\"server\",\"status_code\":\"error\",\"status_message\":\"failed\",\"events\":[{\"name\":\"evt\",\"time_unix_nano\":\"1700000000000000100\",\"attributes\":{\"attempt\":\"1\"}}],\"links\":[{\"trace_id\":\"1112131415161718191a1b1c1d1e1f20\",\"span_id\":\"2122232425262728\",\"flags\":3,\"trace_state\":\"vendor=abc\",\"attributes\":{\"rel\":\"follows\"}}],\"resource\":{\"service.name\":\"checkout\",\"env\":\"prod\"},\"scope\":{\"name\":\"demo.tracer\",\"version\":\"1.2.3\"},\"attributes\":{\"str\":\"hi there\",\"bool\":\"true\",\"neg\":\"-7\",\"dbl\":\"1.500000\",\"nan\":\"NaN\",\"inf\":\"Infinity\",\"ninf\":\"-Infinity\",\"bin\":\"0102ff\",\"arr\":\"[\\\"a\\\",2,true,\\\"0102\\\"]\",\"kv\":\"{\\\"k\\\":\\\"v\\\",\\\"n\\\":3}\",\"dup\":\"first\",\"dup\":\"second\"}}"

private def flatPlainSpanGolden : String :=
  "{\"signal\":\"trace\",\"timestamp_unix_nano\":\"5\",\"name\":\"plain\",\"trace_id\":\"0102030405060708090a0b0c0d0e0f10\",\"span_id\":\"0001020304050607\",\"start_unix_nano\":\"5\",\"end_unix_nano\":\"6\",\"kind\":\"internal\",\"status_code\":\"unset\",\"status_message\":\"\",\"events\":[],\"links\":[],\"resource\":{},\"scope\":{\"name\":\"\",\"version\":\"\"},\"attributes\":{}}"

private def flatLogGolden : String :=
  "{\"signal\":\"log\",\"timestamp_unix_nano\":\"1700000001000000000\",\"time_unix_nano\":\"1700000001000000000\",\"observed_time_unix_nano\":\"1700000001000000123\",\"severity_number\":17,\"severity_text\":\"ERROR\",\"body\":\"log body\",\"trace_id\":\"01010101010101010202020202020202\",\"span_id\":\"0303030303030303\",\"flags\":3,\"resource\":{\"service.name\":\"checkout\"},\"scope\":{\"name\":\"demo.logger\",\"version\":\"1.2.3\"},\"attributes\":{\"str\":\"hi\",\"bool\":\"false\",\"int\":\"-3\",\"double\":\"0.500000\",\"bin\":\"0aff\"}}"

private def flatPlainLogGolden : String :=
  "{\"signal\":\"log\",\"timestamp_unix_nano\":\"1700000002000000000\",\"time_unix_nano\":\"1700000002000000000\",\"observed_time_unix_nano\":\"1700000002000000001\",\"severity_number\":9,\"severity_text\":\"INFO\",\"body\":\"{\\\"msg\\\":\\\"failed\\\",\\\"code\\\":500}\",\"resource\":{},\"scope\":{\"name\":\"\",\"version\":\"\"},\"attributes\":{}}"

private def flatSumP0Golden : String :=
  "{\"signal\":\"metric\",\"metric_kind\":\"sum\",\"name\":\"requests\",\"description\":\"request count\",\"unit\":\"1\",\"timestamp_unix_nano\":\"1700000003000000000\",\"start_unix_nano\":\"1700000002000000000\",\"time_unix_nano\":\"1700000003000000000\",\"attributes\":{\"route\":\"/checkout\"},\"value\":\"42\",\"temporality\":\"delta\",\"monotonic\":false,\"resource\":{\"service.name\":\"checkout\"},\"scope\":{\"name\":\"demo.meter\",\"version\":\"1.2.3\"}}"

private def flatSumP1Golden : String :=
  "{\"signal\":\"metric\",\"metric_kind\":\"sum\",\"name\":\"requests\",\"description\":\"request count\",\"unit\":\"1\",\"timestamp_unix_nano\":\"1700000003000000001\",\"start_unix_nano\":\"0\",\"time_unix_nano\":\"1700000003000000001\",\"attributes\":{},\"value\":1.500000,\"temporality\":\"delta\",\"monotonic\":false,\"resource\":{\"service.name\":\"checkout\"},\"scope\":{\"name\":\"demo.meter\",\"version\":\"1.2.3\"}}"

private def flatGaugeGolden : String :=
  "{\"signal\":\"metric\",\"metric_kind\":\"gauge\",\"name\":\"temperature\",\"description\":\"gauge\",\"unit\":\"C\",\"timestamp_unix_nano\":\"1700000004000000000\",\"start_unix_nano\":\"1700000003000000000\",\"time_unix_nano\":\"1700000004000000000\",\"attributes\":{\"room\":\"a\"},\"value\":2.500000,\"resource\":{\"service.name\":\"checkout\"},\"scope\":{\"name\":\"demo.meter\",\"version\":\"1.2.3\"}}"

private def flatHistP0Golden : String :=
  "{\"signal\":\"metric\",\"metric_kind\":\"histogram\",\"name\":\"latency\",\"description\":\"request latency\",\"unit\":\"ms\",\"timestamp_unix_nano\":\"1700000005000000000\",\"start_unix_nano\":\"1700000004000000000\",\"time_unix_nano\":\"1700000005000000000\",\"attributes\":{\"route\":\"/checkout\"},\"count\":\"5\",\"bucket_counts\":[\"1\",\"2\",\"2\"],\"explicit_bounds\":[10.500000,100.250000],\"sum\":123.500000,\"min\":0.500000,\"max\":50.250000,\"temporality\":\"cumulative\",\"resource\":{\"service.name\":\"checkout\"},\"scope\":{\"name\":\"demo.meter\",\"version\":\"1.2.3\"}}"

private def flatHistP1Golden : String :=
  "{\"signal\":\"metric\",\"metric_kind\":\"histogram\",\"name\":\"latency\",\"description\":\"request latency\",\"unit\":\"ms\",\"timestamp_unix_nano\":\"1700000005000000001\",\"start_unix_nano\":\"1700000004000000001\",\"time_unix_nano\":\"1700000005000000001\",\"attributes\":{},\"count\":\"3\",\"bucket_counts\":[\"3\"],\"explicit_bounds\":[10.500000],\"temporality\":\"cumulative\",\"resource\":{\"service.name\":\"checkout\"},\"scope\":{\"name\":\"demo.meter\",\"version\":\"1.2.3\"}}"

private def prettyTraceGolden : String :=
  "signal=trace timestamp_unix_nano=1700000000000000000 name=\"GET /cart\" trace_id=0102030405060708090a0b0c0d0e0f10 span_id=0001020304050607 parent_span_id=00000000000000aa start_unix_nano=1700000000000000000 end_unix_nano=1700000000000000999 kind=server status_code=error status_message=\"failed\" resource=[service.name=\"checkout\",env=\"prod\"] scope_name=\"demo.tracer\" scope_version=\"1.2.3\" attributes=[str=\"hi there\",bool=true,neg=-7,dbl=1.500000,nan=NaN,inf=Infinity,ninf=-Infinity,bin=\"0102ff\",arr=[\"a\",2,true,\"0102\"],kv={k=\"v\",n=3},dup=\"first\",dup=\"second\"] events=[name=\"evt\",time_unix_nano=1700000000000000100,attributes=[attempt=1]] links=[trace_id=1112131415161718191a1b1c1d1e1f20,span_id=2122232425262728,flags=3,trace_state=\"vendor=abc\",attributes=[rel=\"follows\"]]"

private def prettyEscapedGolden : String :=
  "signal=trace timestamp_unix_nano=10 name=\"a\\\\b\\\"c\\nd\\re\\tf\" trace_id=0102030405060708090a0b0c0d0e0f10 span_id=0001020304050607 start_unix_nano=10 end_unix_nano=20 kind=internal status_code=unset status_message=\"\" resource=[note=\"line\\nnext\"] scope_name=\"\" scope_version=\"\" attributes=[esc=\"x\\\\y\\\"z\\nq\\rr\\tt\",arr=[\"a\\\"b\",\"0a\"]] events=[] links=[]"
private def cn4Span : Otel.SpanData :=
  { ctx := { traceId := tid, spanId := sid }
    name := "two-each"
    startUnixNano := 30
    endUnixNano := 40
    events := [
      { name := "e1"
        timeUnixNano := 31
        attributes := [("a", Otel.Value.int 1)] },
      { name := "e2"
        timeUnixNano := 32
        attributes := [] } ]
    links := [
      { traceId := linkTid
        spanId := linkSid
        flags := 1
        traceState := "s1"
        attributes := [("rel", Otel.Value.string "first")] },
      { traceId := tid
        spanId := parentId
        flags := 0
        traceState := ""
        attributes := [] } ] }

private def prettyCn4Golden : String :=
  "signal=trace timestamp_unix_nano=30 name=\"two-each\" trace_id=0102030405060708090a0b0c0d0e0f10 span_id=0001020304050607 start_unix_nano=30 end_unix_nano=40 kind=internal status_code=unset status_message=\"\" resource=[] scope_name=\"\" scope_version=\"\" attributes=[] events=[name=\"e1\",time_unix_nano=31,attributes=[a=1]|name=\"e2\",time_unix_nano=32,attributes=[]] links=[trace_id=1112131415161718191a1b1c1d1e1f20,span_id=2122232425262728,flags=1,trace_state=\"s1\",attributes=[rel=\"first\"]|trace_id=0102030405060708090a0b0c0d0e0f10,span_id=00000000000000aa,flags=0,trace_state=\"\",attributes=[]]"

private def prettyRichLogGolden : String :=
  "signal=log timestamp_unix_nano=1700000001000000000 time_unix_nano=1700000001000000000 observed_time_unix_nano=1700000001000000123 severity_number=17 severity_text=\"ERROR\" body=\"log body\" trace_id=01010101010101010202020202020202 span_id=0303030303030303 flags=3 resource=[service.name=\"checkout\"] scope_name=\"demo.logger\" scope_version=\"1.2.3\" attributes=[str=\"hi\",bool=false,int=-3,double=0.500000,bin=\"0aff\"]"

private def prettyPlainLogGolden : String :=
  "signal=log timestamp_unix_nano=1700000002000000000 time_unix_nano=1700000002000000000 observed_time_unix_nano=1700000002000000001 severity_number=9 severity_text=\"INFO\" body={msg=\"failed\",code=500} resource=[] scope_name=\"\" scope_version=\"\" attributes=[]"

private def prettySumP0Golden : String :=
  "signal=metric metric_kind=sum name=\"requests\" description=\"request count\" unit=\"1\" timestamp_unix_nano=1700000003000000000 start_unix_nano=1700000002000000000 time_unix_nano=1700000003000000000 attributes=[route=\"/checkout\"] value=42 temporality=delta monotonic=false resource=[service.name=\"checkout\"] scope_name=\"demo.meter\" scope_version=\"1.2.3\""

private def prettySumP1Golden : String :=
  "signal=metric metric_kind=sum name=\"requests\" description=\"request count\" unit=\"1\" timestamp_unix_nano=1700000003000000001 start_unix_nano=0 time_unix_nano=1700000003000000001 attributes=[] value=1.500000 temporality=delta monotonic=false resource=[service.name=\"checkout\"] scope_name=\"demo.meter\" scope_version=\"1.2.3\""

private def prettyGaugeGolden : String :=
  "signal=metric metric_kind=gauge name=\"temperature\" description=\"gauge\" unit=\"C\" timestamp_unix_nano=1700000004000000000 start_unix_nano=1700000003000000000 time_unix_nano=1700000004000000000 attributes=[room=\"a\"] value=2.500000 resource=[service.name=\"checkout\"] scope_name=\"demo.meter\" scope_version=\"1.2.3\""

private def prettyHistP0Golden : String :=
  "signal=metric metric_kind=histogram name=\"latency\" description=\"request latency\" unit=\"ms\" timestamp_unix_nano=1700000005000000000 start_unix_nano=1700000004000000000 time_unix_nano=1700000005000000000 attributes=[route=\"/checkout\"] count=5 bucket_counts=[1,2,2] explicit_bounds=[10.500000,100.250000] sum=123.500000 min=0.500000 max=50.250000 temporality=cumulative resource=[service.name=\"checkout\"] scope_name=\"demo.meter\" scope_version=\"1.2.3\""

private def prettyHistP1Golden : String :=
  "signal=metric metric_kind=histogram name=\"latency\" description=\"request latency\" unit=\"ms\" timestamp_unix_nano=1700000005000000001 start_unix_nano=1700000004000000001 time_unix_nano=1700000005000000001 attributes=[] count=3 bucket_counts=[3] explicit_bounds=[10.500000] temporality=cumulative resource=[service.name=\"checkout\"] scope_name=\"demo.meter\" scope_version=\"1.2.3\""

private def captureExport {α : Type} (mkExporter : (String → IO Unit) → Otel.Exporter α)
    (records : List α) : IO (Except Otel.ExportError Unit × List String) := do
  let writes ← IO.mkRef ([] : List String)
  let exporter := mkExporter (fun s => writes.modify (· ++ [s]))
  let result ← exporter.export records
  pure (result, ← writes.get)

private def checkExportOk (h : Harness) (label : String)
    (r : Except Otel.ExportError Unit) : IO Unit :=
  match r with
  | Except.ok () => check h label true
  | Except.error e => check h label false (errText e)

private def checkCn1 (h : Harness) : IO Unit := do
  let rows := Otel.Export.Flat.traceRows [richSpan]
  checkEq h "CN1 rich span renders one row" rows.length 1
  match rows with
  | [row] =>
      checkEq h "CN1 rich trace row golden" row flatTraceGolden
      match parseObj? row with
      | none => check h "CN1 rich trace row parses as JSON" false "parse failed"
      | some j =>
          checkEq h "CN1 trace_id binds to fixture trace id"
            (fieldStr? j "trace_id") (some tid.toHex)
          checkEq h "CN1 span_id binds to fixture span id"
            (fieldStr? j "span_id") (some sid.toHex)
          checkEq h "CN1 parent_span_id binds to fixture parent id"
            (fieldStr? j "parent_span_id") (some parentId.toHex)
          checkEq h "CN1 attributes neg value binds to fixture int"
            (nestedStr? j ["attributes", "neg"]) (some "-7")
          checkEq h "CN1 attributes nan value binds to fixture double"
            (nestedStr? j ["attributes", "nan"]) (some "NaN")
          checkEq h "CN1 attributes bytes value binds to fixture bytes"
            (nestedStr? j ["attributes", "bin"]) (some "0102ff")
          checkEq h "CN1 event name binds to fixture event"
            (((jObj? j "events").bind jArr?).bind
              (fun es => es[0]?.bind (fun e => fieldStr? e "name")))
            (some "evt")
          checkEq h "CN1 link trace_id binds to fixture link"
            (((jObj? j "links").bind jArr?).bind
              (fun ls => ls[0]?.bind (fun l => fieldStr? l "trace_id")))
            (some linkTid.toHex)
  | _ => pure ()
  let plainRows := Otel.Export.Flat.traceRows [plainSpan]
  checkEq h "CN1 parentless span golden" plainRows [flatPlainSpanGolden]
  match plainRows with
  | [row] =>
      match parseObj? row with
      | some j =>
          checkEq h "CN1 parent_span_id absent when no parent" (jObj? j "parent_span_id").isNone true
      | none => check h "CN1 parentless row parses as JSON" false "parse failed"
  | _ => pure ()

private def checkCn2 (h : Harness) : IO Unit := do
  let rows := Otel.Export.Flat.logRows [richLog]
  checkEq h "CN2 rich log renders one row" rows.length 1
  match rows with
  | [row] =>
      checkEq h "CN2 rich log row golden" row flatLogGolden
      match parseObj? row with
      | none => check h "CN2 rich log row parses as JSON" false "parse failed"
      | some j =>
          checkEq h "CN2 log time binds to fixture"
            (fieldStr? j "time_unix_nano") (some "1700000001000000000")
          match jObj? j "severity_number" with
          | some v =>
              match v.getInt? with
              | .ok n => checkEq h "CN2 log severity_number binds to fixture" n 17
              | .error _ => check h "CN2 log severity_number binds to fixture" false "not an integer"
          | none => check h "CN2 log severity_number binds to fixture" false "missing"
          checkEq h "CN2 log trace_id binds to span context"
            (fieldStr? j "trace_id") (some logTid.toHex)
          checkEq h "CN2 log span_id binds to span context"
            (fieldStr? j "span_id") (some logSid.toHex)
          checkEq h "CN2 log body binds to fixture"
            (fieldStr? j "body") (some "log body")
          checkEq h "CN2 log attribute double binds to fixture"
            (nestedStr? j ["attributes", "double"]) (some "0.500000")
  | _ => pure ()
  let plainRows := Otel.Export.Flat.logRows [plainLog]
  checkEq h "CN2 plain log row golden" plainRows [flatPlainLogGolden]
  match plainRows with
  | [row] =>
      match parseObj? row with
      | some j =>
          checkEq h "CN2 trace_id absent without span context" (jObj? j "trace_id").isNone true
          checkEq h "CN2 span_id absent without span context" (jObj? j "span_id").isNone true
          checkEq h "CN2 flags absent without span context" (jObj? j "flags").isNone true
          checkEq h "CN2 non-string body binds to canonical value text"
            (fieldStr? j "body") (some "{\"msg\":\"failed\",\"code\":500}")
      | none => check h "CN2 plain log row parses as JSON" false "parse failed"
  | _ => pure ()

private def checkCn3 (h : Harness) : IO Unit := do
  let sumRows := Otel.Export.Flat.metricRows [sumMetric]
  checkEq h "CN3 sum expands to one row per point" sumRows.length 2
  checkEq h "CN3 sum rows golden" sumRows [flatSumP0Golden, flatSumP1Golden]
  let gaugeRows := Otel.Export.Flat.metricRows [gaugeMetric]
  checkEq h "CN3 gauge renders one row" gaugeRows [flatGaugeGolden]
  let histRows := Otel.Export.Flat.metricRows [histMetric]
  checkEq h "CN3 histogram expands to one row per point" histRows.length 2
  checkEq h "CN3 histogram rows golden" histRows [flatHistP0Golden, flatHistP1Golden]
  checkEq h "CN3 metric with no points produces no rows"
    (Otel.Export.Flat.metricRows [.sum { name := "empty", points := [] }]) ([] : List String)
  match sumRows with
  | [row0, row1] =>
      match parseObj? row0, parseObj? row1 with
      | some j0, some j1 =>
          checkEq h "CN3 int sum point value binds to fixture"
            (nestedStr? j0 ["value"]) (some "42")
          checkEq h "CN3 sum temporality binds to fixture"
            (fieldStr? j0 "temporality") (some "delta")
          match jObj? j0 "monotonic" with
          | some (.bool b) => checkEq h "CN3 sum monotonic binds to fixture" b false
          | _ => check h "CN3 sum monotonic binds to fixture" false "not a boolean"
          match jObj? j1 "value" with
          | some (.num _) => check h "CN3 double sum point value is a JSON number" true
          | _ => check h "CN3 double sum point value is a JSON number" false "not a number"
      | _, _ => check h "CN3 sum rows parse as JSON" false "parse failed"
  | _ => pure ()
  match gaugeRows with
  | [row] =>
      match parseObj? row with
      | some j =>
          checkEq h "CN3 gauge metric_kind binds to fixture"
            (fieldStr? j "metric_kind") (some "gauge")
          checkEq h "CN3 gauge name binds to fixture"
            (fieldStr? j "name") (some "temperature")
          match jObj? j "value" with
          | some (.num _) => check h "CN3 gauge value is a JSON number" true
          | _ => check h "CN3 gauge value is a JSON number" false "not a number"
      | none => check h "CN3 gauge row parses as JSON" false "parse failed"
  | _ => pure ()
  match histRows with
  | [row0, row1] =>
      match parseObj? row0, parseObj? row1 with
      | some j0, some j1 =>
          checkEq h "CN3 histogram point 0 metric_kind binds to fixture"
            (fieldStr? j0 "metric_kind") (some "histogram")
          checkEq h "CN3 histogram point 0 name binds to fixture"
            (fieldStr? j0 "name") (some "latency")
          checkEq h "CN3 histogram point 0 count binds to fixture"
            (fieldStr? j0 "count") (some "5")
          checkEq h "CN3 histogram point 0 bucket_counts bind to fixture"
            (((jObj? j0 "bucket_counts").bind jArr?).bind (fun arr => arr.mapM jStr?))
            (some ["1", "2", "2"])
          check h "CN3 histogram point 0 explicit_bounds match fixture length"
            (((jObj? j0 "explicit_bounds").bind jArr?).map List.length == some 2)
            "bounds were missing or wrong length"
          check h "CN3 histogram point 0 explicit_bounds are JSON numbers"
            (match (jObj? j0 "explicit_bounds").bind jArr? with
             | some arr => arr.all (fun v => match v with | .num _ => true | _ => false)
             | none => false)
            "explicit_bounds were missing or non-numeric"
          check h "CN3 histogram point 0 sum is present" ((jObj? j0 "sum").isSome)
          check h "CN3 histogram point 0 min is present" ((jObj? j0 "min").isSome)
          check h "CN3 histogram point 0 max is present" ((jObj? j0 "max").isSome)
          checkEq h "CN3 histogram point 1 metric_kind binds to fixture"
            (fieldStr? j1 "metric_kind") (some "histogram")
          checkEq h "CN3 histogram point 1 name binds to fixture"
            (fieldStr? j1 "name") (some "latency")
          checkEq h "CN3 histogram point 1 count binds to fixture"
            (fieldStr? j1 "count") (some "3")
          checkEq h "CN3 histogram point 1 bucket_counts bind to fixture"
            (((jObj? j1 "bucket_counts").bind jArr?).bind (fun arr => arr.mapM jStr?))
            (some ["3"])
          check h "CN3 histogram point 1 explicit_bounds match fixture length"
            (((jObj? j1 "explicit_bounds").bind jArr?).map List.length == some 1)
            "bounds were missing or wrong length"
          check h "CN3 histogram point 1 explicit_bounds are JSON numbers"
            (match (jObj? j1 "explicit_bounds").bind jArr? with
             | some arr => arr.all (fun v => match v with | .num _ => true | _ => false)
             | none => false)
            "explicit_bounds were missing or non-numeric"
          check h "CN3 histogram point 1 sum is absent" ((jObj? j1 "sum").isNone)
          check h "CN3 histogram point 1 min is absent" ((jObj? j1 "min").isNone)
          check h "CN3 histogram point 1 max is absent" ((jObj? j1 "max").isNone)
      | _, _ => check h "CN3 histogram rows parse as JSON" false "parse failed"
  | _ => pure ()

private def checkCn4 (h : Harness) : IO Unit := do
  let cfg := formatConfig .pretty
  let traceResult ← captureExport
    (fun write => Otel.Export.Console.tracesExporter cfg write)
    [richSpan, escapedSpan]
  match traceResult.1 with
  | Except.error e => check h "CN4 pretty trace export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN4 pretty traces emit one write per record"
    traceResult.2.length 2
  checkEq h "CN4 pretty trace golden"
    traceResult.2 [prettyTraceGolden ++ "\n", prettyEscapedGolden ++ "\n"]
  let multiEventResult ← captureExport
    (fun write => Otel.Export.Console.tracesExporter cfg write) [cn4Span]
  match multiEventResult.1 with
  | Except.error e =>
      check h "CN4 pretty trace multi-event export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN4 pretty trace multiple events and links use pipe separators"
    multiEventResult.2 [prettyCn4Golden ++ "\n"]
  let traceExporter := Otel.Export.Console.tracesExporter cfg (fun _ => pure ())
  checkEq h "CN4 pretty traces exporter name" traceExporter.name "console-pretty"
  let emptyTrace ← captureExport
    (fun write => Otel.Export.Console.tracesExporter cfg write) ([] : List Otel.SpanData)
  checkEq h "CN4 pretty traces empty batch writes nothing" emptyTrace.2 ([] : List String)
  checkExportOk h "CN4 pretty traces empty batch returns ok" emptyTrace.1
  let logResult ← captureExport
    (fun write => Otel.Export.Console.logsExporter cfg write)
    [richLog, plainLog]
  match logResult.1 with
  | Except.error e => check h "CN4 pretty log export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN4 pretty logs emit one write per record" logResult.2.length 2
  checkEq h "CN4 pretty log golden"
    logResult.2 [prettyRichLogGolden ++ "\n", prettyPlainLogGolden ++ "\n"]
  checkEq h "CN4 pretty logs exporter name"
    (Otel.Export.Console.logsExporter cfg (fun _ => pure ())).name "console-pretty"
  let emptyLog ← captureExport
    (fun write => Otel.Export.Console.logsExporter cfg write) ([] : List Otel.LogRecord)
  checkEq h "CN4 pretty logs empty batch writes nothing" emptyLog.2 ([] : List String)
  checkExportOk h "CN4 pretty logs empty batch returns ok" emptyLog.1
  let metricResult ← captureExport
    (fun write => Otel.Export.Console.metricsExporter cfg write)
    [sumMetric, gaugeMetric, histMetric]
  match metricResult.1 with
  | Except.error e => check h "CN4 pretty metric export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN4 pretty metrics emit one write per point"
    metricResult.2.length 5
  checkEq h "CN4 pretty metric golden"
    metricResult.2 [
      prettySumP0Golden ++ "\n",
      prettySumP1Golden ++ "\n",
      prettyGaugeGolden ++ "\n",
      prettyHistP0Golden ++ "\n",
      prettyHistP1Golden ++ "\n" ]
  checkEq h "CN4 pretty metrics exporter name"
    (Otel.Export.Console.metricsExporter cfg (fun _ => pure ())).name "console-pretty"
  let emptyMetric ← captureExport
    (fun write => Otel.Export.Console.metricsExporter cfg write) ([] : List Otel.MetricData)
  checkEq h "CN4 pretty metrics empty batch writes nothing" emptyMetric.2 ([] : List String)
  checkExportOk h "CN4 pretty metrics empty batch returns ok" emptyMetric.1

private def checkCn5 (h : Harness) : IO Unit := do
  let cfg := formatConfig .otlp
  let traceResult ← captureExport
    (fun write => Otel.Export.Console.tracesExporter cfg write) [richSpan]
  match traceResult.1 with
  | Except.error e => check h "CN5 otlp trace export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN5 otlp traces write one payload"
    traceResult.2 [Otel.Otlp.encodeTraces [richSpan] ++ "\n"]
  checkEq h "CN5 otlp traces exporter name"
    (Otel.Export.Console.tracesExporter cfg (fun _ => pure ())).name "console-otlp"
  let emptyTrace ← captureExport
    (fun write => Otel.Export.Console.tracesExporter cfg write) ([] : List Otel.SpanData)
  checkEq h "CN5 otlp traces empty batch writes nothing" emptyTrace.2 ([] : List String)
  checkExportOk h "CN5 otlp traces empty batch returns ok" emptyTrace.1
  let logResult ← captureExport
    (fun write => Otel.Export.Console.logsExporter cfg write) [richLog, plainLog]
  match logResult.1 with
  | Except.error e => check h "CN5 otlp log export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN5 otlp logs write one payload"
    logResult.2 [Otel.Otlp.encodeLogs [richLog, plainLog] ++ "\n"]
  checkEq h "CN5 otlp logs exporter name"
    (Otel.Export.Console.logsExporter cfg (fun _ => pure ())).name "console-otlp"
  let emptyLog ← captureExport
    (fun write => Otel.Export.Console.logsExporter cfg write) ([] : List Otel.LogRecord)
  checkEq h "CN5 otlp logs empty batch writes nothing" emptyLog.2 ([] : List String)
  checkExportOk h "CN5 otlp logs empty batch returns ok" emptyLog.1
  let metricResult ← captureExport
    (fun write => Otel.Export.Console.metricsExporter cfg write)
    [sumMetric, gaugeMetric, histMetric]
  match metricResult.1 with
  | Except.error e => check h "CN5 otlp metric export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN5 otlp metrics write one payload"
    metricResult.2 [Otel.Otlp.encodeMetrics [sumMetric, gaugeMetric, histMetric] ++ "\n"]
  checkEq h "CN5 otlp metrics exporter name"
    (Otel.Export.Console.metricsExporter cfg (fun _ => pure ())).name "console-otlp"
  let emptyMetric ← captureExport
    (fun write => Otel.Export.Console.metricsExporter cfg write) ([] : List Otel.MetricData)
  checkEq h "CN5 otlp metrics empty batch writes nothing" emptyMetric.2 ([] : List String)
  checkExportOk h "CN5 otlp metrics empty batch returns ok" emptyMetric.1

private def checkCn6 (h : Harness) : IO Unit := do
  let cfg := formatConfig .flat
  let traceResult ← captureExport
    (fun write => Otel.Export.Console.tracesExporter cfg write) [richSpan, plainSpan]
  match traceResult.1 with
  | Except.error e => check h "CN6 flat trace export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN6 flat traces emit one write per row"
    traceResult.2 [flatTraceGolden ++ "\n", flatPlainSpanGolden ++ "\n"]
  checkEq h "CN6 flat traces exporter name"
    (Otel.Export.Console.tracesExporter cfg (fun _ => pure ())).name "console-flat"
  let emptyTrace ← captureExport
    (fun write => Otel.Export.Console.tracesExporter cfg write) ([] : List Otel.SpanData)
  checkEq h "CN6 flat traces empty batch writes nothing" emptyTrace.2 ([] : List String)
  checkExportOk h "CN6 flat traces empty batch returns ok" emptyTrace.1
  let logResult ← captureExport
    (fun write => Otel.Export.Console.logsExporter cfg write) [richLog, plainLog]
  match logResult.1 with
  | Except.error e => check h "CN6 flat log export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN6 flat logs emit one write per row"
    logResult.2 [flatLogGolden ++ "\n", flatPlainLogGolden ++ "\n"]
  checkEq h "CN6 flat logs exporter name"
    (Otel.Export.Console.logsExporter cfg (fun _ => pure ())).name "console-flat"
  let emptyLog ← captureExport
    (fun write => Otel.Export.Console.logsExporter cfg write) ([] : List Otel.LogRecord)
  checkEq h "CN6 flat logs empty batch writes nothing" emptyLog.2 ([] : List String)
  checkExportOk h "CN6 flat logs empty batch returns ok" emptyLog.1
  let metricResult ← captureExport
    (fun write => Otel.Export.Console.metricsExporter cfg write)
    [sumMetric, gaugeMetric, histMetric]
  match metricResult.1 with
  | Except.error e => check h "CN6 flat metric export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN6 flat metrics emit one write per point"
    metricResult.2 [
      flatSumP0Golden ++ "\n",
      flatSumP1Golden ++ "\n",
      flatGaugeGolden ++ "\n",
      flatHistP0Golden ++ "\n",
      flatHistP1Golden ++ "\n" ]
  checkEq h "CN6 flat metrics exporter name"
    (Otel.Export.Console.metricsExporter cfg (fun _ => pure ())).name "console-flat"
  let emptyMetric ← captureExport
    (fun write => Otel.Export.Console.metricsExporter cfg write) ([] : List Otel.MetricData)
  checkEq h "CN6 flat metrics empty batch writes nothing" emptyMetric.2 ([] : List String)
  checkExportOk h "CN6 flat metrics empty batch returns ok" emptyMetric.1

private def checkCn7 (h : Harness) : IO Unit := do
  let throwing : String → IO Unit := fun _ => throw (IO.userError "sink failed")
  for format in [Otel.ConsoleFormat.pretty, .otlp, .flat] do
    let cfg := formatConfig format
    let formatName :=
      match format with
      | .pretty => "pretty"
      | .otlp => "otlp"
      | .flat => "flat"
    let traceResults ← (Otel.Export.Console.tracesExporter cfg throwing).export [richSpan]
    match traceResults with
    | Except.ok () =>
        check h s!"CN7 {formatName} traces sink failure surfaces" false "returned ok"
    | Except.error e =>
        checkEq h s!"CN7 {formatName} traces operation is export" e.operation "export"
        checkEq h s!"CN7 {formatName} traces status is none" e.status (none : Option Nat)
        check h s!"CN7 {formatName} traces message names console failure"
          (e.message.contains "console" && e.message.contains "failed")
          s!"message was '{e.message}'"
        check h s!"CN7 {formatName} traces details include sink error"
          (e.details.contains "sink failed") s!"details was '{e.details}'"
    let logResults ← (Otel.Export.Console.logsExporter cfg throwing).export [richLog]
    match logResults with
    | Except.ok () =>
        check h s!"CN7 {formatName} logs sink failure surfaces" false "returned ok"
    | Except.error e =>
        checkEq h s!"CN7 {formatName} logs operation is export" e.operation "export"
        checkEq h s!"CN7 {formatName} logs status is none" e.status (none : Option Nat)
        check h s!"CN7 {formatName} logs message names console failure"
          (e.message.contains "console" && e.message.contains "failed")
          s!"message was '{e.message}'"
        check h s!"CN7 {formatName} logs details include sink error"
          (e.details.contains "sink failed") s!"details was '{e.details}'"
    let metricResults ←
      (Otel.Export.Console.metricsExporter cfg throwing).export [sumMetric]
    match metricResults with
    | Except.ok () =>
        check h s!"CN7 {formatName} metrics sink failure surfaces" false "returned ok"
    | Except.error e =>
        checkEq h s!"CN7 {formatName} metrics operation is export" e.operation "export"
        checkEq h s!"CN7 {formatName} metrics status is none" e.status (none : Option Nat)
        check h s!"CN7 {formatName} metrics message names console failure"
          (e.message.contains "console" && e.message.contains "failed")
          s!"message was '{e.message}'"
        check h s!"CN7 {formatName} metrics details include sink error"
          (e.details.contains "sink failed") s!"details was '{e.details}'"

private def lsb1Report (failures : IO.Ref (List Otel.SinkFailure)) :
    Otel.SinkFailure → IO Unit :=
  fun f => failures.modify (fun xs => xs ++ [f])

private def checkLsb1Formats (h : Harness) : IO Unit := do
  let formats : List (Otel.ConsoleFormat × String) :=
    [(.pretty, "pretty"), (.flat, "flat"), (.otlp, "otlp")]
  for (format, formatName) in formats do
    let cfg := formatConfig format
    let expected ← cnbExpectedChunks cfg [richLog, plainLog]
    let checkSink (name : String)
        (build : (String → IO Unit) → IO (Except Otel.ExportError Otel.LogSink)) : IO Unit := do
      let writes ← IO.mkRef ([] : List String)
      match ← build (cnbWriter writes) with
      | Except.error e =>
          check h s!"LSB1 {name} {formatName} constructs" false (errText e)
      | Except.ok sink =>
          sink.submit richLog
          sink.submit plainLog
          checkEq h
            s!"LSB1 {name} {formatName} chunks byte-equal console exporter without extra newline"
            (← writes.get) expected
    checkSink "stdout"
      (fun write => Otel.Log.stdoutSink cfg (delivery := .direct) (write := write))
    checkSink "stderr"
      (fun write => Otel.Log.stderrSink cfg (delivery := .direct) (write := write))

private def checkLsb1Refusals (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-console-lsb1-refuse"
  cnbCleanRoot root
  try
    let active := root / "nested" / "refuse.log"
    let checkRefusal (label expectedFragment : String)
        (result : Except Otel.ExportError Otel.LogSink) : IO Unit := do
      match result with
      | Except.ok _ => check h label false "construction returned Ok"
      | Except.error e =>
          checkEq h s!"{label} operation is configure" e.operation "configure"
          checkEq h s!"{label} status is none" e.status (none : Option Nat)
          checkEq h s!"{label} details are empty" e.details ""
          check h s!"{label} message names refusal"
            (e.message.contains "refused") s!"message was '{e.message}'"
          check h s!"{label} message names {expectedFragment}"
            (e.message.contains expectedFragment) s!"message was '{e.message}'"
    checkRefusal "LSB1 file refuses pretty format" "pretty"
      (← Otel.Log.fileSink
        { console := { format := .pretty }
          file := { path := active.toString, maxSizeBytes := 1000, maxSegments := 3 } }
        (delivery := .direct))
    checkRefusal "LSB1 file refuses otlp format" "otlp"
      (← Otel.Log.fileSink
        { console := { format := .otlp }
          file := { path := active.toString, maxSizeBytes := 1000, maxSegments := 3 } }
        (delivery := .direct))
    check h "LSB1 refusals create no path" !(← active.pathExists)
    check h "LSB1 refusals create no parent" !(← (root / "nested").pathExists)
  finally
    cnbCleanRoot root

private def checkLsb1FailureIsolation (h : Harness) : IO Unit := do
  let failures ← IO.mkRef ([] : List Otel.SinkFailure)
  let failCalls ← IO.mkRef (0 : Nat)
  let failingWrite : String → IO Unit := fun _ => do
    failCalls.modify (fun n => n + 1)
    throw (IO.userError "stdout boom")
  match ← Otel.Log.stdoutSink (formatConfig .pretty) (delivery := .direct)
      (write := failingWrite) (reporter := lsb1Report failures) with
  | Except.error e => check h "LSB1 failing stdout constructs" false (errText e)
  | Except.ok badSink =>
      let okWrites ← IO.mkRef ([] : List String)
      match ← Otel.Log.stderrSink (formatConfig .flat) (delivery := .direct)
          (write := cnbWriter okWrites) (reporter := lsb1Report failures) with
      | Except.error e => check h "LSB1 healthy stderr constructs" false (errText e)
      | Except.ok goodSink =>
          let resource : Otel.Resource :=
            { attributes := [("service.name", Otel.Value.string "lsb1-isolation")] }
          let scope : Otel.Scope := { name := "lsb1.scope", version := "1.0" }
          let provider :=
            Otel.LoggerProvider.withSinks resource [badSink, goodSink] (Otel.Clock.fixed 99)
          let logger := provider.logger scope
          try
            let bounded ← cnbRunBounded
              (Otel.Logger.error logger (Otel.Value.string "isolated")
                [("n", Otel.Value.int 5)]) 3000
            check h "LSB1 failing stdout logger.error returns within bound" bounded.isSome
            checkEq h "LSB1 failing stdout writer was called once" (← failCalls.get) 1
            let fs ← failures.get
            checkEq h "LSB1 failing stdout reports exactly one SinkFailure" fs.length 1
            match fs with
            | [failure] =>
                checkEq h "LSB1 failure names stdout sink" failure.sink "stdout"
                checkEq h "LSB1 failure maps ExportError operation"
                  failure.error.operation "export"
                check h "LSB1 failure message names console failure"
                  (failure.error.message.contains "console" &&
                    failure.error.message.contains "failed")
                  s!"message was '{failure.error.message}'"
                check h "LSB1 failure details keep writer exception"
                  (failure.error.details.contains "stdout boom")
                  s!"details was '{failure.error.details}'"
            | _ => pure ()
            let expectedRecord : Otel.LogRecord :=
              { timeUnixNano := 99
                observedTimeUnixNano := 99
                severityNumber := 17
                severityText := "ERROR"
                body := Otel.Value.string "isolated"
                attributes := [("n", Otel.Value.int 5)]
                resource := resource
                scope := scope }
            let expected ← cnbExpectedChunks (formatConfig .flat) [expectedRecord]
            checkEq h "LSB1 healthy stderr receives exact flat output after stdout fails"
              (← okWrites.get) expected
            let stats ← Otel.Logger.sinkStats logger
            checkEq h "LSB1 failure and success stats isolate per sink"
              (stats.map (fun e => (e.1, e.2.accepted, e.2.exportedRecords,
                e.2.failedRecords)))
              [("stdout", 1, 0, 1), ("stderr", 1, 1, 0)]
          finally
            let _ ← cnbRunBounded (Otel.Logger.shutdown logger) 3000
            pure ()

private def checkLsb1 (h : Harness) : IO Unit := do
  checkLsb1Formats h
  checkLsb1Refusals h
  checkLsb1FailureIsolation h

def checkConsole (h : Harness) : IO Unit := do
  checkCn1 h
  checkCn2 h
  checkCn3 h
  checkCn4 h
  checkCn5 h
  checkCn6 h
  checkCn7 h
  checkCn8 h
  checkLsb1 h


end OtelTest
