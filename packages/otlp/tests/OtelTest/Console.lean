import OtelTest.Foundation
import Otel
import Otel.Json
import Otel.Otlp
import Otel.Export.Flat
import Otel.Export.Console
import Otel.Export.OtlpHttp
import Otel.Log.Provider
import Otel.Export.Transport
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

/-- Package-test OTLP log sink over the HTTP exporter with an injectable transport. -/
private def otlpHttpSink (config : Otel.Config := {})
    (minSeverityNumber : Nat := 0) (enabled : Bool := true)
    (delivery : Otel.SinkDelivery := .async)
    (transport : Otel.Export.Transport.Transport := Otel.Export.Transport.defaultTransport)
    (reporter : Otel.SinkFailureReporter := Otel.defaultSinkFailureReporter)
    (clock : Otel.Clock := Otel.Clock.system) : IO (Except Otel.ExportError Otel.LogSink) :=
  Otel.Log.otlpSinkWithExporter config (minSeverityNumber := minSeverityNumber)
    (enabled := enabled) (delivery := delivery)
    (makeExporter := fun effective =>
      pure (Otel.Export.OtlpHttp.logsExporter effective transport))
    (reporter := reporter) (clock := clock)

private def checkCn8Disabled (h : Harness) : IO Unit := do
  let writes ← IO.mkRef ([] : List String)
  let sends ← IO.mkRef (0 : Nat)
  let transport : Otel.Export.Transport.Transport :=
    { name := "disabled-recorder"
      send := fun _ => do
        sends.modify (fun n => n + 1)
        pure (Except.ok { status := 200 }) }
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
  let otlpResult ← otlpHttpSink {} (enabled := false) (transport := transport)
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

private def otlpRichLog : Otel.LogRecord :=
  { timeUnixNano := 1700000009000000000
    observedTimeUnixNano := 1700000009000000123
    severityNumber := 17
    severityText := "ERROR"
    body := Otel.Value.kvlist [
      ("s", Otel.Value.string "text"),
      ("arr", Otel.Value.array [
        Otel.Value.int 1, Otel.Value.string "two", Otel.Value.bool true,
        Otel.Value.bytes [1, 2, 3]]),
      ("bytes", Otel.Value.bytes [0, 255, 10]),
      ("i", Otel.Value.int (-42)),
      ("d", Otel.Value.double 2.25),
      ("nested", Otel.Value.kvlist [("k", Otel.Value.string "v")])
    ]
    attributes := [
      ("dup", Otel.Value.string "first"),
      ("a", Otel.Value.int 1),
      ("dup", Otel.Value.string "second"),
      ("b", Otel.Value.bytes [7, 8]),
      ("arr", Otel.Value.array [Otel.Value.string "x", Otel.Value.string "y"])
    ]
    spanContext := some
      { traceId := logTid, spanId := logSid, flags := 3, traceState := "vendor=abc" }
    resource := { attributes := [
      ("service.name", Otel.Value.string "otlp-svc"),
      ("env", Otel.Value.string "test")] }
    scope := { name := "otlp.scope"
               version := "9.9.9"
               attributes := [("scope.attr", Otel.Value.string "sv")] } }

private def otlpBuiltinConfig (enabled : Bool := false) : Otel.Config :=
  { console := { format := .otlp }
    logs := { exporters := [.otlp]
              endpoint := some "http://collector.test:4318/v1/logs"
              protocol := .httpJson
              headers := [("Authorization", "Bearer token")]
              timeoutMs := 2500
              enabled := enabled } }

private def cnbKeys? (j : Lean.Json) (steps : List CnbStep) : Option (List String) :=
  ((cnbAt? j steps).bind jArr?).bind fun xs =>
    xs.mapM (fun a => (jObj? a "key").bind jStr?)

private def checkCn9Payload (h : Harness) : IO Unit := do
  let requests ← IO.mkRef ([] : List Otel.Export.Transport.HttpRequest)
  let transport : Otel.Export.Transport.Transport :=
    { name := "recording"
      send := fun req => do
        requests.modify (fun xs => xs ++ [req])
        pure (Except.ok { status := 200 }) }
  match ← otlpHttpSink (otlpBuiltinConfig (enabled := false))
      (delivery := .direct) (transport := transport) with
  | Except.error e => check h "CN9 otlp sink constructs" false (errText e)
  | Except.ok sink =>
      checkEq h "CN9 otlp sink name" sink.name "otlp"
      check h "CN9 otlp sink enabled even when signal config starts disabled" sink.enabled
      sink.submit otlpRichLog
      let reqs ← requests.get
      checkEq h "CN9 otlp sink sends one request per record batch" reqs.length 1
      match reqs with
      | [req] =>
          checkEq h "CN9 otlp request method" req.method "POST"
          checkEq h "CN9 otlp request url" req.url "http://collector.test:4318/v1/logs"
          checkEq h "CN9 otlp request timeout" req.timeoutMs 2500
          checkEq h "CN9 otlp request headers default content type then configured"
            req.headers
            [("Content-Type", "application/json"), ("Authorization", "Bearer token")]
          checkEq h "CN9 otlp payload equals lossless encoder output"
            req.body (Otel.Otlp.encodeLogs [otlpRichLog])
          match parseObj? req.body with
          | none => check h "CN9 OTLP payload parses as JSON" false "parse failed"
          | some j =>
              let resPath : List CnbStep :=
                [.key "resourceLogs", .index 0, .key "resource", .key "attributes"]
              let scopePath : List CnbStep :=
                [.key "resourceLogs", .index 0, .key "scopeLogs", .index 0, .key "scope"]
              let recPath : List CnbStep :=
                [.key "resourceLogs", .index 0, .key "scopeLogs", .index 0,
                 .key "logRecords", .index 0]
              checkEq h "CN9 resource attribute keys preserve order"
                (cnbKeys? j resPath) (some ["service.name", "env"])
              checkEq h "CN9 resource service.name value"
                (cnbStrAt? j (resPath ++ [.index 0, .key "value", .key "stringValue"]))
                (some "otlp-svc")
              checkEq h "CN9 resource env value"
                (cnbStrAt? j (resPath ++ [.index 1, .key "value", .key "stringValue"]))
                (some "test")
              checkEq h "CN9 scope name preserved"
                (cnbStrAt? j (scopePath ++ [.key "name"])) (some "otlp.scope")
              checkEq h "CN9 scope version preserved"
                (cnbStrAt? j (scopePath ++ [.key "version"])) (some "9.9.9")
              checkEq h "CN9 scope attribute key preserved"
                (cnbKeys? j (scopePath ++ [.key "attributes"])) (some ["scope.attr"])
              checkEq h "CN9 scope attribute value preserved"
                (cnbStrAt? j (scopePath ++
                  [.key "attributes", .index 0, .key "value", .key "stringValue"]))
                (some "sv")
              checkEq h "CN9 log timeUnixNano preserved"
                (cnbStrAt? j (recPath ++ [.key "timeUnixNano"]))
                (some "1700000009000000000")
              checkEq h "CN9 log observedTimeUnixNano preserved"
                (cnbStrAt? j (recPath ++ [.key "observedTimeUnixNano"]))
                (some "1700000009000000123")
              checkEq h "CN9 log severity number preserved"
                (cnbIntAt? j (recPath ++ [.key "severityNumber"])) (some 17)
              checkEq h "CN9 log severity text preserved"
                (cnbStrAt? j (recPath ++ [.key "severityText"])) (some "ERROR")
              checkEq h "CN9 log trace id preserved"
                (cnbStrAt? j (recPath ++ [.key "traceId"])) (some logTid.toHex)
              checkEq h "CN9 log span id preserved"
                (cnbStrAt? j (recPath ++ [.key "spanId"])) (some logSid.toHex)
              checkEq h "CN9 log span flags preserved"
                (cnbIntAt? j (recPath ++ [.key "flags"])) (some 3)
              let bodyPath : List CnbStep :=
                recPath ++ [.key "body", .key "kvlistValue", .key "values"]
              checkEq h "CN9 typed kvlist body keys preserve order"
                (cnbKeys? j bodyPath) (some ["s", "arr", "bytes", "i", "d", "nested"])
              checkEq h "CN9 typed body string value preserved"
                (cnbStrAt? j (bodyPath ++ [.index 0, .key "value", .key "stringValue"]))
                (some "text")
              let arrBodyPath : List CnbStep :=
                bodyPath ++ [.index 1, .key "value", .key "arrayValue", .key "values"]
              checkEq h "CN9 typed body array int preserved"
                (cnbStrAt? j (arrBodyPath ++ [.index 0, .key "intValue"])) (some "1")
              checkEq h "CN9 typed body array string preserved"
                (cnbStrAt? j (arrBodyPath ++ [.index 1, .key "stringValue"])) (some "two")
              checkEq h "CN9 typed body array bool preserved"
                (cnbBoolAt? j (arrBodyPath ++ [.index 2, .key "boolValue"]))
                (some true)
              checkEq h "CN9 typed body array bytes preserved"
                (cnbStrAt? j (arrBodyPath ++ [.index 3, .key "bytesValue"]))
                (some "AQID")
              checkEq h "CN9 typed body bytes preserved"
                (cnbStrAt? j (bodyPath ++ [.index 2, .key "value", .key "bytesValue"]))
                (some "AP8K")
              checkEq h "CN9 typed body negative int preserved"
                (cnbStrAt? j (bodyPath ++ [.index 3, .key "value", .key "intValue"]))
                (some "-42")
              check h "CN9 typed body double preserved as JSON number"
                (cnbIsNumAt? j (bodyPath ++ [.index 4, .key "value", .key "doubleValue"]))
                "expected a JSON number"
              checkEq h "CN9 typed body nested kvlist preserved"
                (cnbStrAt? j (bodyPath ++
                  [.index 5, .key "value", .key "kvlistValue", .key "values",
                   .index 0, .key "value", .key "stringValue"]))
                (some "v")
              let attrPath : List CnbStep := recPath ++ [.key "attributes"]
              checkEq h "CN9 log attributes preserve duplicate keys and order"
                (cnbKeys? j attrPath) (some ["dup", "a", "dup", "b", "arr"])
              checkEq h "CN9 first duplicate attribute value preserved"
                (cnbStrAt? j (attrPath ++ [.index 0, .key "value", .key "stringValue"]))
                (some "first")
              checkEq h "CN9 int attribute value preserved"
                (cnbStrAt? j (attrPath ++ [.index 1, .key "value", .key "intValue"]))
                (some "1")
              checkEq h "CN9 second duplicate attribute value preserved"
                (cnbStrAt? j (attrPath ++ [.index 2, .key "value", .key "stringValue"]))
                (some "second")
              checkEq h "CN9 bytes attribute value preserved"
                (cnbStrAt? j (attrPath ++ [.index 3, .key "value", .key "bytesValue"]))
                (some "Bwg=")
              checkEq h "CN9 array attribute value preserved"
                (cnbStrAt? j (attrPath ++
                  [.index 4, .key "value", .key "arrayValue", .key "values",
                   .index 1, .key "stringValue"]))
                (some "y")
      | _ => check h "CN9 otlp sink sends one request" false

private def checkCn9Threshold (h : Harness) : IO Unit := do
  let known := 777
  let (clock, reads) ← cnbCountingClock known
  let requests ← IO.mkRef ([] : List Otel.Export.Transport.HttpRequest)
  let transport : Otel.Export.Transport.Transport :=
    { name := "threshold-recorder"
      send := fun req => do
        requests.modify (fun xs => xs ++ [req])
        pure (Except.ok { status := 200 }) }
  match ← otlpHttpSink (otlpBuiltinConfig) (minSeverityNumber := 13)
      (delivery := .direct) (transport := transport) (clock := clock) with
  | Except.error e => check h "CN9 threshold otlp sink constructs" false (errText e)
  | Except.ok sink =>
      let resource : Otel.Resource :=
        { attributes := [("service.name", Otel.Value.string "otlp-threshold")] }
      let scope : Otel.Scope := { name := "otlp.scope", version := "1.0" }
      let provider := Otel.LoggerProvider.withSinks resource [sink] clock
      let logger := provider.logger scope
      Otel.Logger.info logger (Otel.Value.string "below")
      checkEq h "CN9 below-threshold otlp entry reads no clock" (← reads.get) 0
      checkEq h "CN9 below-threshold otlp entry sends no request"
        (← requests.get).length 0
      Otel.Logger.warn logger (Otel.Value.string "warn") [("k", Otel.Value.int 2)]
      checkEq h "CN9 at-threshold otlp entry reads clock once" (← reads.get) 1
      let reqs ← requests.get
      checkEq h "CN9 at-threshold otlp entry sends one request" reqs.length 1
      let expectedRecord : Otel.LogRecord :=
        { timeUnixNano := known
          observedTimeUnixNano := known
          severityNumber := 13
          severityText := "WARN"
          body := Otel.Value.string "warn"
          attributes := [("k", Otel.Value.int 2)]
          resource := resource
          scope := scope }
      checkEq h "CN9 threshold otlp request carries the logger record losslessly"
        (reqs.map (fun r => r.body)) [Otel.Otlp.encodeLogs [expectedRecord]]

private def checkCn9Refusals (h : Harness) : IO Unit := do
  let sends ← IO.mkRef (0 : Nat)
  let transport : Otel.Export.Transport.Transport :=
    { name := "refusal-recorder"
      send := fun _ => do
        sends.modify (fun n => n + 1)
        pure (Except.ok { status := 200 }) }
  let checkRefusal (label : String) (cfg : Otel.Config) : IO Unit := do
    match ← otlpHttpSink cfg (delivery := .direct) (transport := transport) with
    | Except.ok _ => check h label false "construction returned Ok"
    | Except.error e =>
        checkEq h s!"{label} operation is configure" e.operation "configure"
        checkEq h s!"{label} status is none" e.status (none : Option Nat)
        checkEq h s!"{label} details are empty" e.details ""
        check h s!"{label} message names refusal"
          (e.message.contains "refused") s!"message was '{e.message}'"
  checkRefusal "CN9 otlp refuses pretty format"
    { otlpBuiltinConfig with console := { format := .pretty } }
  checkRefusal "CN9 otlp refuses flat format"
    { otlpBuiltinConfig with console := { format := .flat } }
  checkRefusal "CN9 otlp refuses missing endpoint"
    { console := { format := .otlp }
      logs := { exporters := [.otlp], endpoint := none, enabled := true } }
  checkRefusal "CN9 otlp refuses unsupported protocol"
    { console := { format := .otlp }
      logs := { exporters := [.otlp], endpoint := some "http://collector.test/v1/logs",
                protocol := .unsupported "grpc", enabled := true } }
  checkEq h "CN9 otlp refusals perform no transport send" (← sends.get) 0

private def checkCn9Failure (h : Harness) : IO Unit := do
  let failures ← IO.mkRef ([] : List Otel.SinkFailure)
  let transport : Otel.Export.Transport.Transport :=
    { name := "failing-otlp"
      send := fun _ => pure (Except.ok { status := 503, body := "upstream down" }) }
  match ← otlpHttpSink (otlpBuiltinConfig) (delivery := .direct)
      (transport := transport)
      (reporter := fun f => failures.modify (fun xs => xs ++ [f])) with
  | Except.error e => check h "CN9 failing transport otlp sink constructs" false (errText e)
  | Except.ok sink =>
      sink.submit otlpRichLog
      let fs ← failures.get
      checkEq h "CN9 otlp non-2xx reports one SinkFailure" fs.length 1
      match fs with
      | [failure] =>
          checkEq h "CN9 otlp failure names otlp sink" failure.sink "otlp"
          checkEq h "CN9 otlp failure operation is export" failure.error.operation "export"
          checkEq h "CN9 otlp failure preserves HTTP status" failure.error.status (some 503)
          check h "CN9 otlp failure message names HTTP 503"
            (failure.error.message.contains "HTTP 503")
            s!"message was '{failure.error.message}'"
          check h "CN9 otlp failure details carry response body"
            (failure.error.details.contains "upstream down")
            s!"details was '{failure.error.details}'"
      | _ => pure ()
      let st ← sink.stats
      checkEq h "CN9 otlp failure stats count accepted and failed records"
        (st.accepted, st.exportedRecords, st.failedRecords, st.failedBatches)
        (1, 0, 1, 1)

private def checkCn9 (h : Harness) : IO Unit := do
  checkCn9Payload h
  checkCn9Threshold h
  checkCn9Refusals h
  checkCn9Failure h

private def checkCn10FourSinkFanout (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-console-cn10"
  cnbCleanRoot root
  try
    let active := root / "fan.log"
    let stdoutWrites ← IO.mkRef ([] : List String)
    let stderrWrites ← IO.mkRef ([] : List String)
    let requests ← IO.mkRef ([] : List Otel.Export.Transport.HttpRequest)
    let disabledWrites ← IO.mkRef ([] : List String)
    let transport : Otel.Export.Transport.Transport :=
      { name := "fanout-recorder"
        send := fun req => do
          requests.modify (fun xs => xs ++ [req])
          pure (Except.ok { status := 200 }) }
    let fileCfg : Otel.Config :=
      { console := { format := .flat }
        file := { path := active.toString, maxSizeBytes := 100000, maxSegments := 3 } }
    let otlpCfg : Otel.Config :=
      { console := { format := .otlp }
        logs := { endpoint := some "http://collector.test/v1/logs", enabled := false } }
    let stdoutRes ← Otel.Log.stdoutSink (formatConfig .pretty) (minSeverityNumber := 13)
      (delivery := .direct) (write := cnbWriter stdoutWrites)
    let stderrRes ← Otel.Log.stderrSink (formatConfig .flat) (minSeverityNumber := 0)
      (delivery := .async (capacity := 16) (batchSize := 8) (batchDelayMillis := 0))
      (write := cnbWriter stderrWrites)
    let fileRes ← Otel.Log.fileSink fileCfg (minSeverityNumber := 9)
      (delivery := .async (capacity := 16) (batchSize := 8) (batchDelayMillis := 0))
    let otlpRes ← otlpHttpSink otlpCfg (minSeverityNumber := 13)
      (delivery := .direct) (transport := transport)
    let disabledRes ← Otel.Log.stdoutSink (formatConfig .pretty) (enabled := false)
      (write := cnbWriter disabledWrites)
    match stdoutRes, stderrRes, fileRes, otlpRes, disabledRes with
    | Except.ok stdoutSink, Except.ok stderrSink, Except.ok fileSink,
      Except.ok otlpSinkOk, Except.ok disabledSink =>
        let resource : Otel.Resource :=
          { attributes := [("service.name", Otel.Value.string "fanout-svc")] }
        let scope : Otel.Scope := { name := "fanout-scope", version := "1.0" }
        let provider := Otel.LoggerProvider.withSinks resource
          [stdoutSink, stderrSink, fileSink, otlpSinkOk, disabledSink] (Otel.Clock.fixed 1234)
        let logger := provider.logger scope
        let attrs : Otel.Attributes :=
          [("user", Otel.Value.string "u1"), ("dup", Otel.Value.int 1),
           ("dup", Otel.Value.int 2)]
        let infoBody :=
          Otel.Value.kvlist [("msg", Otel.Value.string "hello"), ("n", Otel.Value.int 1)]
        let warnBody := Otel.Value.string "warn"
        try
          Otel.Logger.info logger infoBody attrs
          Otel.Logger.warn logger warnBody attrs
          let flushed ← cnbRunBounded (Otel.Logger.flush logger) 3000
          check h "CN10 flush drains async sinks within timeout" flushed.isSome
          let infoRec : Otel.LogRecord :=
            { timeUnixNano := 1234
              observedTimeUnixNano := 1234
              severityNumber := 9
              severityText := "INFO"
              body := infoBody
              attributes := attrs
              resource := resource
              scope := scope }
          let warnRec : Otel.LogRecord :=
            { timeUnixNano := 1234
              observedTimeUnixNano := 1234
              severityNumber := 13
              severityText := "WARN"
              body := warnBody
              attributes := attrs
              resource := resource
              scope := scope }
          let expectedStdout ← cnbExpectedChunks (formatConfig .pretty) [warnRec]
          checkEq h "CN10 stdout receives only at-threshold warn in pretty format"
            (← stdoutWrites.get) expectedStdout
          let expectedStderr ← cnbExpectedChunks (formatConfig .flat) [infoRec, warnRec]
          checkEq h "CN10 stderr receives info then warn in flat format"
            (← stderrWrites.get) expectedStderr
          let expectedFile := String.join
            ((Otel.Export.Flat.logRows [infoRec, warnRec]).map (fun l => l ++ "\n"))
          let fileContent ←
            if ← active.pathExists then
              pure (some (← IO.FS.readFile active))
            else
              pure none
          checkEq h "CN10 file sink receives info then warn as flat JSONL"
            fileContent (some expectedFile)
          let reqs ← requests.get
          checkEq h "CN10 otlp receives only at-threshold warn request"
            (reqs.map (fun r => r.body)) [Otel.Otlp.encodeLogs [warnRec]]
          checkEq h "CN10 disabled sink receives no writer calls"
            (← disabledWrites.get) ([] : List String)
          let stats ← Otel.Logger.sinkStats logger
          checkEq h "CN10 per-sink stats report accepted and exported counts in order"
            (stats.map
              (fun e => (e.1, e.2.accepted, e.2.exportedRecords, e.2.failedRecords)))
            [("stdout", 1, 1, 0), ("stderr", 2, 2, 0), ("file", 2, 2, 0),
             ("otlp", 1, 1, 0), ("stdout", 0, 0, 0)]
        finally
          let _ ← cnbRunBounded (Otel.Logger.shutdown logger) 3000
          pure ()
    | _, _, _, _, _ =>
        check h "CN10 all built-in sinks construct" false "one or more constructors failed"
  finally
    cnbCleanRoot root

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

private def checkLsb1Fanout (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-console-lsb1-fanout"
  cnbCleanRoot root
  try
    let active := root / "fan.log"
    let stdoutWrites ← IO.mkRef ([] : List String)
    let stderrWrites ← IO.mkRef ([] : List String)
    let disabledWrites ← IO.mkRef ([] : List String)
    let requests ← IO.mkRef ([] : List Otel.Export.Transport.HttpRequest)
    let failures ← IO.mkRef ([] : List Otel.SinkFailure)
    let transport : Otel.Export.Transport.Transport :=
      { name := "lsb1-fanout-transport"
        send := fun req => do
          requests.modify (fun xs => xs ++ [req])
          pure (Except.ok { status := 200 }) }
    let fileCfg : Otel.Config :=
      { console := { format := .flat }
        file := { path := active.toString, maxSizeBytes := 100000, maxSegments := 3 } }
    let otlpCfg : Otel.Config :=
      { console := { format := .otlp }
        logs := { exporters := [.otlp]
                  endpoint := some "http://collector.test/v1/logs"
                  protocol := .httpJson
                  headers := [("Authorization", "Bearer token")]
                  timeoutMs := 1500
                  enabled := false } }
    let stdoutRes ← Otel.Log.stdoutSink (formatConfig .pretty)
      (minSeverityNumber := 13) (delivery := .direct)
      (write := cnbWriter stdoutWrites) (reporter := lsb1Report failures)
      (clock := Otel.Clock.fixed 1234)
    let stderrRes ← Otel.Log.stderrSink (formatConfig .flat)
      (minSeverityNumber := 0)
      (delivery := .async (capacity := 16) (batchSize := 8) (batchDelayMillis := 0))
      (write := cnbWriter stderrWrites) (reporter := lsb1Report failures)
      (clock := Otel.Clock.fixed 1234)
    let fileRes ← Otel.Log.fileSink fileCfg (minSeverityNumber := 9)
      (delivery := .async (capacity := 16) (batchSize := 8) (batchDelayMillis := 0))
      (reporter := lsb1Report failures) (clock := Otel.Clock.fixed 1234)
    let otlpRes ← otlpHttpSink otlpCfg (minSeverityNumber := 13)
      (delivery := .direct) (transport := transport)
      (reporter := lsb1Report failures) (clock := Otel.Clock.fixed 1234)
    let disabledRes ← Otel.Log.stdoutSink (formatConfig .pretty) (enabled := false)
      (write := cnbWriter disabledWrites) (reporter := lsb1Report failures)
    match stdoutRes, stderrRes, fileRes, otlpRes, disabledRes with
    | Except.ok stdoutSink, Except.ok stderrSink, Except.ok fileSink,
      Except.ok otlpSinkOk, Except.ok disabledSink =>
        let resource : Otel.Resource :=
          { attributes := [("service.name", Otel.Value.string "lsb1-fanout")] }
        let scope : Otel.Scope := { name := "lsb1.scope", version := "1.0" }
        let provider := Otel.LoggerProvider.withSinks resource
          [stdoutSink, stderrSink, fileSink, otlpSinkOk, disabledSink]
          (Otel.Clock.fixed 1234)
        let logger := provider.logger scope
        let attrs : Otel.Attributes :=
          [("user", Otel.Value.string "u1"), ("dup", Otel.Value.int 1),
           ("dup", Otel.Value.int 2)]
        let infoBody :=
          Otel.Value.kvlist [("msg", Otel.Value.string "hello"), ("n", Otel.Value.int 1)]
        let warnBody := Otel.Value.string "warn"
        try
          Otel.Logger.info logger infoBody attrs
          Otel.Logger.warn logger warnBody attrs
          let flushed ← cnbRunBounded (Otel.Logger.flush logger) 3000
          check h "LSB1 fanout flush drains async sinks within bound" flushed.isSome
          let infoRec : Otel.LogRecord :=
            { timeUnixNano := 1234
              observedTimeUnixNano := 1234
              severityNumber := 9
              severityText := "INFO"
              body := infoBody
              attributes := attrs
              resource := resource
              scope := scope }
          let warnRec : Otel.LogRecord :=
            { timeUnixNano := 1234
              observedTimeUnixNano := 1234
              severityNumber := 13
              severityText := "WARN"
              body := warnBody
              attributes := attrs
              resource := resource
              scope := scope }
          let expectedStdout ← cnbExpectedChunks (formatConfig .pretty) [warnRec]
          checkEq h "LSB1 stdout gets only at-threshold warn in pretty format"
            (← stdoutWrites.get) expectedStdout
          let expectedStderr ← cnbExpectedChunks (formatConfig .flat) [infoRec, warnRec]
          checkEq h "LSB1 stderr gets info then warn in flat format"
            (← stderrWrites.get) expectedStderr
          let expectedFile := String.join
            ((Otel.Export.Flat.logRows [infoRec, warnRec]).map (fun l => l ++ "\n"))
          let fileContent ←
            if ← active.pathExists then
              pure (some (← IO.FS.readFile active))
            else
              pure none
          checkEq h "LSB1 file gets info then warn as flat JSONL"
            fileContent (some expectedFile)
          let reqs ← requests.get
          checkEq h "LSB1 otlp sends exactly one at-threshold request" reqs.length 1
          match reqs with
          | [req] =>
              checkEq h "LSB1 otlp request method" req.method "POST"
              checkEq h "LSB1 otlp request url" req.url "http://collector.test/v1/logs"
              checkEq h "LSB1 otlp request timeout" req.timeoutMs 1500
              checkEq h "LSB1 otlp request headers"
                req.headers
                [("Content-Type", "application/json"), ("Authorization", "Bearer token")]
              checkEq h "LSB1 otlp request body equals encoder output for warn only"
                req.body (Otel.Otlp.encodeLogs [warnRec])
          | _ => pure ()
          checkEq h "LSB1 disabled sink receives no writer calls"
            (← disabledWrites.get) ([] : List String)
          let stats ← Otel.Logger.sinkStats logger
          checkEq h "LSB1 sink stats preserve names, order and exact counters"
            (stats.map (fun e => (e.1, e.2.accepted, e.2.exportedRecords,
              e.2.failedRecords, e.2.pendingRecords)))
            [("stdout", 1, 1, 0, 0), ("stderr", 2, 2, 0, 0), ("file", 2, 2, 0, 0),
             ("otlp", 1, 1, 0, 0), ("stdout", 0, 0, 0, 0)]
          checkEq h "LSB1 fanout reports no SinkFailures"
            (← failures.get).length 0
        finally
          let _ ← cnbRunBounded (Otel.Logger.shutdown logger) 3000
          pure ()
    | _, _, _, _, _ =>
        check h "LSB1 fanout built-in sinks construct" false "one or more failed"
  finally
    cnbCleanRoot root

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

private def checkLsb1NoWork (h : Harness) : IO Unit := do
  let known := 4444
  let (clock, reads) ← cnbCountingClock known
  let writes ← IO.mkRef ([] : List String)
  match ← Otel.Log.stdoutSink (formatConfig .pretty) (minSeverityNumber := 13)
      (delivery := .direct) (write := cnbWriter writes) (clock := clock) with
  | Except.error e => check h "LSB1 below-threshold stdout constructs" false (errText e)
  | Except.ok sink =>
      let provider := Otel.LoggerProvider.withSinks {} [sink] clock
      let logger := provider.logger {}
      Otel.Logger.info logger (Otel.Value.string "below")
      checkEq h "LSB1 below-threshold info reads no clock" (← reads.get) 0
      checkEq h "LSB1 below-threshold info writes nothing"
        (← writes.get) ([] : List String)
      let stats ← Otel.Logger.sinkStats logger
      checkEq h "LSB1 below-threshold info leaves all sink stats zero"
        (stats.map (fun e => (e.1, e.2.accepted, e.2.exportedRecords,
          e.2.failedRecords, e.2.pendingRecords)))
        [("stdout", 0, 0, 0, 0)]
  let rootDis : System.FilePath := ".tmp-console-lsb1-disabled"
  cnbCleanRoot rootDis
  try
    let disPath := rootDis / "never.log"
    let disWrites ← IO.mkRef ([] : List String)
    let disSends ← IO.mkRef (0 : Nat)
    let disTransport : Otel.Export.Transport.Transport :=
      { name := "lsb1-disabled-transport"
        send := fun _ => do
          disSends.modify (fun n => n + 1)
          pure (Except.ok { status := 200 }) }
    let (disClock, disReads) ← cnbCountingClock 999
    let stdoutRes ← Otel.Log.stdoutSink (formatConfig .pretty) (enabled := false)
      (write := cnbWriter disWrites)
    let stderrRes ← Otel.Log.stderrSink (formatConfig .flat) (enabled := false)
      (write := cnbWriter disWrites)
    let fileRes ← Otel.Log.fileSink
      { console := { format := .pretty }
        file := { path := disPath.toString, maxSizeBytes := 0, maxSegments := 0 } }
      (enabled := false)
    let otlpRes ← otlpHttpSink
      { console := { format := .pretty }
        logs := { endpoint := none, enabled := false } }
      (enabled := false) (transport := disTransport)
    match stdoutRes, stderrRes, fileRes, otlpRes with
    | Except.ok stdoutSinkOk, Except.ok stderrSinkOk, Except.ok fileSinkOk,
      Except.ok otlpSinkOk =>
        let checkDisabled (label name : String) (sink : Otel.LogSink) : IO Unit := do
          check h s!"LSB1 {label} disabled handle is disabled" (!sink.enabled)
          checkEq h s!"LSB1 {label} keeps deterministic name" sink.name name
          check h s!"LSB1 {label} accepts no severity 0..24"
            ((List.range 25).all (fun n => !(sink.accepts n)))
            "a disabled sink accepted a severity"
          sink.submit richLog
          sink.submitSync richLog
          sink.flush
          sink.shutdown
          let st ← sink.stats
          checkEq h s!"LSB1 {label} leaves all stats zero"
            (st.accepted, st.exportedRecords, st.failedRecords, st.pendingRecords,
              st.failedBatches, st.overflowDrops, st.shutdownDrops,
              st.shutdownRequested, st.stopped)
            (0, 0, 0, 0, 0, 0, 0, false, false)
        checkDisabled "stdout" "stdout" stdoutSinkOk
        checkDisabled "stderr" "stderr" stderrSinkOk
        checkDisabled "file" "file" fileSinkOk
        checkDisabled "otlp" "otlp" otlpSinkOk
        let provider := Otel.LoggerProvider.withSinks {}
          [stdoutSinkOk, stderrSinkOk, fileSinkOk, otlpSinkOk] disClock
        let logger := provider.logger {}
        Otel.Logger.info logger (Otel.Value.string "disabled-logger")
        checkEq h "LSB1 disabled logger emits read no clock" (← disReads.get) 0
        let stats ← Otel.Logger.sinkStats logger
        checkEq h "LSB1 disabled logger leaves stats zero in order"
          (stats.map (fun e => (e.1, e.2.accepted, e.2.exportedRecords,
            e.2.failedRecords)))
          [("stdout", 0, 0, 0), ("stderr", 0, 0, 0), ("file", 0, 0, 0),
           ("otlp", 0, 0, 0)]
        checkEq h "LSB1 disabled stdout/stderr writers receive zero calls"
          (← disWrites.get) ([] : List String)
        checkEq h "LSB1 disabled otlp transport receives zero requests"
          (← disSends.get) 0
        check h "LSB1 disabled file sink creates no path" !(← disPath.pathExists)
        check h "LSB1 disabled file sink creates no parent" !(← rootDis.pathExists)
    | _, _, _, _ =>
        check h "LSB1 disabled built-in sinks construct" false "one or more failed"
  finally
    cnbCleanRoot rootDis

private def checkLsb1Refusals (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-console-lsb1-refuse"
  cnbCleanRoot root
  try
    let active := root / "nested" / "refuse.log"
    let sends ← IO.mkRef (0 : Nat)
    let transport : Otel.Export.Transport.Transport :=
      { name := "lsb1-refusal-transport"
        send := fun _ => do
          sends.modify (fun n => n + 1)
          pure (Except.ok { status := 200 }) }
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
    checkRefusal "LSB1 otlp refuses pretty format" "pretty"
      (← otlpHttpSink
        { console := { format := .pretty }
          logs := { endpoint := some "http://collector.test/v1/logs", enabled := true } }
        (delivery := .direct) (transport := transport))
    checkRefusal "LSB1 otlp refuses flat format" "flat"
      (← otlpHttpSink
        { console := { format := .flat }
          logs := { endpoint := some "http://collector.test/v1/logs", enabled := true } }
        (delivery := .direct) (transport := transport))
    checkRefusal "LSB1 otlp refuses missing endpoint" "endpoint"
      (← otlpHttpSink
        { console := { format := .otlp }
          logs := { endpoint := none, enabled := true } }
        (delivery := .direct) (transport := transport))
    checkRefusal "LSB1 otlp refuses unsupported protocol" "protocol"
      (← otlpHttpSink
        { console := { format := .otlp }
          logs := { endpoint := some "http://collector.test/v1/logs"
                    protocol := .unsupported "grpc", enabled := true } }
        (delivery := .direct) (transport := transport))
    check h "LSB1 refusals create no path" !(← active.pathExists)
    check h "LSB1 refusals create no parent" !(← (root / "nested").pathExists)
    checkEq h "LSB1 refusals perform no transport send" (← sends.get) 0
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

private def checkLsb1OtlpFailure (h : Harness) : IO Unit := do
  let failures ← IO.mkRef ([] : List Otel.SinkFailure)
  let transport : Otel.Export.Transport.Transport :=
    { name := "lsb1-otlp-503"
      send := fun _ => pure (Except.ok { status := 503, body := "upstream down" }) }
  match ← otlpHttpSink (otlpBuiltinConfig) (delivery := .direct)
      (transport := transport) (reporter := lsb1Report failures) with
  | Except.error e => check h "LSB1 503 otlp sink constructs" false (errText e)
  | Except.ok sink =>
      sink.submit otlpRichLog
      let fs ← failures.get
      checkEq h "LSB1 503 otlp reports one SinkFailure" fs.length 1
      match fs with
      | [failure] =>
          checkEq h "LSB1 503 failure names otlp sink" failure.sink "otlp"
          checkEq h "LSB1 503 failure operation is export" failure.error.operation "export"
          checkEq h "LSB1 503 failure status is 503" failure.error.status (some 503)
          check h "LSB1 503 failure message names HTTP 503"
            (failure.error.message.contains "HTTP 503")
            s!"message was '{failure.error.message}'"
          check h "LSB1 503 failure details carry response body"
            (failure.error.details.contains "upstream down")
            s!"details was '{failure.error.details}'"
      | _ => pure ()
      let st ← sink.stats
      checkEq h "LSB1 503 failure stats count failed record and batch"
        (st.accepted, st.exportedRecords, st.failedRecords, st.failedBatches)
        (1, 0, 1, 1)

private def checkLsb1 (h : Harness) : IO Unit := do
  checkLsb1Fanout h
  checkLsb1Formats h
  checkLsb1NoWork h
  checkLsb1Refusals h
  checkLsb1FailureIsolation h
  checkLsb1OtlpFailure h

private def checkLso1Payload (h : Harness) : IO Unit := do
  let requests ← IO.mkRef ([] : List Otel.Export.Transport.HttpRequest)
  let transport : Otel.Export.Transport.Transport :=
    { name := "lso1-recording"
      send := fun req => do
        requests.modify (fun xs => xs ++ [req])
        pure (Except.ok { status := 200 }) }
  match ← otlpHttpSink (otlpBuiltinConfig (enabled := false))
      (delivery := .direct) (transport := transport) with
  | Except.error e => check h "LSO1 otlp sink constructs" false (errText e)
  | Except.ok sink =>
      checkEq h "LSO1 otlp sink name" sink.name "otlp"
      check h "LSO1 otlp sink enabled even when config logs starts disabled" sink.enabled
      sink.submit otlpRichLog
      let reqs ← requests.get
      checkEq h "LSO1 otlp sink records exactly one request" reqs.length 1
      match reqs with
      | [req] =>
          checkEq h "LSO1 request method" req.method "POST"
          checkEq h "LSO1 request url" req.url "http://collector.test:4318/v1/logs"
          checkEq h "LSO1 request timeout" req.timeoutMs 2500
          checkEq h "LSO1 request headers default content type then configured"
            req.headers
            [("Content-Type", "application/json"), ("Authorization", "Bearer token")]
          checkEq h "LSO1 request body byte-equal to lossless encoder"
            req.body (Otel.Otlp.encodeLogs [otlpRichLog])
          match parseObj? req.body with
          | none => check h "LSO1 request body parses as JSON" false "parse failed"
          | some j =>
              let resPath : List CnbStep :=
                [.key "resourceLogs", .index 0, .key "resource", .key "attributes"]
              let scopePath : List CnbStep :=
                [.key "resourceLogs", .index 0, .key "scopeLogs", .index 0, .key "scope"]
              let recPath : List CnbStep :=
                [.key "resourceLogs", .index 0, .key "scopeLogs", .index 0,
                 .key "logRecords", .index 0]
              checkEq h "LSO1 resource attribute keys preserve order"
                (cnbKeys? j resPath) (some ["service.name", "env"])
              checkEq h "LSO1 resource service.name value"
                (cnbStrAt? j (resPath ++ [.index 0, .key "value", .key "stringValue"]))
                (some "otlp-svc")
              checkEq h "LSO1 resource env value"
                (cnbStrAt? j (resPath ++ [.index 1, .key "value", .key "stringValue"]))
                (some "test")
              checkEq h "LSO1 scope name preserved"
                (cnbStrAt? j (scopePath ++ [.key "name"])) (some "otlp.scope")
              checkEq h "LSO1 scope version preserved"
                (cnbStrAt? j (scopePath ++ [.key "version"])) (some "9.9.9")
              checkEq h "LSO1 scope attribute key preserved"
                (cnbKeys? j (scopePath ++ [.key "attributes"])) (some ["scope.attr"])
              checkEq h "LSO1 scope attribute value preserved"
                (cnbStrAt? j (scopePath ++
                  [.key "attributes", .index 0, .key "value", .key "stringValue"]))
                (some "sv")
              checkEq h "LSO1 timeUnixNano decimal string preserved"
                (cnbStrAt? j (recPath ++ [.key "timeUnixNano"]))
                (some "1700000009000000000")
              checkEq h "LSO1 observedTimeUnixNano decimal string preserved"
                (cnbStrAt? j (recPath ++ [.key "observedTimeUnixNano"]))
                (some "1700000009000000123")
              checkEq h "LSO1 severity number preserved"
                (cnbIntAt? j (recPath ++ [.key "severityNumber"])) (some 17)
              checkEq h "LSO1 severity text preserved"
                (cnbStrAt? j (recPath ++ [.key "severityText"])) (some "ERROR")
              checkEq h "LSO1 trace id hex preserved"
                (cnbStrAt? j (recPath ++ [.key "traceId"])) (some logTid.toHex)
              checkEq h "LSO1 span id hex preserved"
                (cnbStrAt? j (recPath ++ [.key "spanId"])) (some logSid.toHex)
              checkEq h "LSO1 span flags int preserved"
                (cnbIntAt? j (recPath ++ [.key "flags"])) (some 3)
              let bodyPath : List CnbStep :=
                recPath ++ [.key "body", .key "kvlistValue", .key "values"]
              checkEq h "LSO1 typed kvlist body keys preserve order"
                (cnbKeys? j bodyPath) (some ["s", "arr", "bytes", "i", "d", "nested"])
              checkEq h "LSO1 typed body string value preserved"
                (cnbStrAt? j (bodyPath ++ [.index 0, .key "value", .key "stringValue"]))
                (some "text")
              let arrBodyPath : List CnbStep :=
                bodyPath ++ [.index 1, .key "value", .key "arrayValue", .key "values"]
              checkEq h "LSO1 typed body array int preserved"
                (cnbStrAt? j (arrBodyPath ++ [.index 0, .key "intValue"])) (some "1")
              checkEq h "LSO1 typed body array string preserved"
                (cnbStrAt? j (arrBodyPath ++ [.index 1, .key "stringValue"])) (some "two")
              checkEq h "LSO1 typed body array bool preserved"
                (cnbBoolAt? j (arrBodyPath ++ [.index 2, .key "boolValue"]))
                (some true)
              checkEq h "LSO1 typed body array bytes preserved"
                (cnbStrAt? j (arrBodyPath ++ [.index 3, .key "bytesValue"]))
                (some "AQID")
              checkEq h "LSO1 typed body bytes preserved"
                (cnbStrAt? j (bodyPath ++ [.index 2, .key "value", .key "bytesValue"]))
                (some "AP8K")
              checkEq h "LSO1 typed body negative int preserved"
                (cnbStrAt? j (bodyPath ++ [.index 3, .key "value", .key "intValue"]))
                (some "-42")
              check h "LSO1 typed body double preserved as JSON number"
                (cnbIsNumAt? j (bodyPath ++ [.index 4, .key "value", .key "doubleValue"]))
                "expected a JSON number"
              checkEq h "LSO1 typed body nested kvlist preserved"
                (cnbStrAt? j (bodyPath ++
                  [.index 5, .key "value", .key "kvlistValue", .key "values",
                   .index 0, .key "value", .key "stringValue"]))
                (some "v")
              let attrPath : List CnbStep := recPath ++ [.key "attributes"]
              checkEq h "LSO1 attributes preserve duplicate keys and order"
                (cnbKeys? j attrPath) (some ["dup", "a", "dup", "b", "arr"])
              checkEq h "LSO1 first duplicate attribute value preserved"
                (cnbStrAt? j (attrPath ++ [.index 0, .key "value", .key "stringValue"]))
                (some "first")
              checkEq h "LSO1 int attribute value preserved"
                (cnbStrAt? j (attrPath ++ [.index 1, .key "value", .key "intValue"]))
                (some "1")
              checkEq h "LSO1 second duplicate attribute value preserved"
                (cnbStrAt? j (attrPath ++ [.index 2, .key "value", .key "stringValue"]))
                (some "second")
              checkEq h "LSO1 bytes attribute value preserved"
                (cnbStrAt? j (attrPath ++ [.index 3, .key "value", .key "bytesValue"]))
                (some "Bwg=")
              checkEq h "LSO1 array attribute value preserved"
                (cnbStrAt? j (attrPath ++
                  [.index 4, .key "value", .key "arrayValue", .key "values",
                   .index 1, .key "stringValue"]))
                (some "y")
      | _ => check h "LSO1 otlp sink sends one request" false

private def checkLso1Threshold (h : Harness) : IO Unit := do
  let known := 777
  let (clock, reads) ← cnbCountingClock known
  let requests ← IO.mkRef ([] : List Otel.Export.Transport.HttpRequest)
  let transport : Otel.Export.Transport.Transport :=
    { name := "lso1-threshold-recorder"
      send := fun req => do
        requests.modify (fun xs => xs ++ [req])
        pure (Except.ok { status := 200 }) }
  match ← otlpHttpSink (otlpBuiltinConfig) (minSeverityNumber := 13)
      (delivery := .direct) (transport := transport) (clock := clock) with
  | Except.error e => check h "LSO1 threshold otlp sink constructs" false (errText e)
  | Except.ok sink =>
      let resource : Otel.Resource :=
        { attributes := [("service.name", Otel.Value.string "lso1-threshold")] }
      let scope : Otel.Scope := { name := "lso1.scope", version := "1.0" }
      let provider := Otel.LoggerProvider.withSinks resource [sink] clock
      let logger := provider.logger scope
      Otel.Logger.info logger (Otel.Value.string "below")
      checkEq h "LSO1 below-threshold info reads no clock" (← reads.get) 0
      checkEq h "LSO1 below-threshold info sends no request"
        (← requests.get).length 0
      Otel.Logger.warn logger (Otel.Value.string "warn") [("k", Otel.Value.int 2)]
      checkEq h "LSO1 at-threshold warn reads clock once" (← reads.get) 1
      let reqs ← requests.get
      checkEq h "LSO1 at-threshold warn sends one request" reqs.length 1
      let expectedRecord : Otel.LogRecord :=
        { timeUnixNano := known
          observedTimeUnixNano := known
          severityNumber := 13
          severityText := "WARN"
          body := Otel.Value.string "warn"
          attributes := [("k", Otel.Value.int 2)]
          resource := resource
          scope := scope }
      checkEq h "LSO1 threshold request body equals encoder output for logger record"
        (reqs.map (fun r => r.body)) [Otel.Otlp.encodeLogs [expectedRecord]]

private def checkLso1Refusals (h : Harness) : IO Unit := do
  let sends ← IO.mkRef (0 : Nat)
  let transport : Otel.Export.Transport.Transport :=
    { name := "lso1-refusal-recorder"
      send := fun _ => do
        sends.modify (fun n => n + 1)
        pure (Except.ok { status := 200 }) }
  let checkRefusal (label : String)
      (result : IO (Except Otel.ExportError Otel.LogSink)) : IO Unit := do
    match ← result with
    | Except.ok _ => check h label false "construction returned Ok"
    | Except.error e =>
        checkEq h s!"{label} operation is configure" e.operation "configure"
        checkEq h s!"{label} status is none" e.status (none : Option Nat)
        checkEq h s!"{label} details are empty" e.details ""
        check h s!"{label} message names refusal"
          (e.message.contains "refused") s!"message was '{e.message}'"
  checkRefusal "LSO1 otlp refuses pretty format"
    (otlpHttpSink
      { otlpBuiltinConfig with console := { format := .pretty } }
      (delivery := .direct) (transport := transport))
  checkRefusal "LSO1 otlp refuses flat format"
    (otlpHttpSink
      { otlpBuiltinConfig with console := { format := .flat } }
      (delivery := .direct) (transport := transport))
  checkRefusal "LSO1 otlp refuses missing endpoint"
    (otlpHttpSink
      { console := { format := .otlp }
        logs := { exporters := [.otlp], endpoint := none, enabled := true } }
      (delivery := .direct) (transport := transport))
  checkRefusal "LSO1 otlp refuses unsupported protocol"
    (otlpHttpSink
      { console := { format := .otlp }
        logs := { exporters := [.otlp], endpoint := some "http://collector.test/v1/logs"
                  protocol := .unsupported "grpc", enabled := true } }
      (delivery := .direct) (transport := transport))
  checkEq h "LSO1 refusals perform no transport send" (← sends.get) 0

private def checkLso1Failure (h : Harness) : IO Unit := do
  let failures ← IO.mkRef ([] : List Otel.SinkFailure)
  let transport : Otel.Export.Transport.Transport :=
    { name := "lso1-failing-otlp"
      send := fun _ => pure (Except.ok { status := 503, body := "upstream down" }) }
  match ← otlpHttpSink (otlpBuiltinConfig) (delivery := .direct)
      (transport := transport) (reporter := lsb1Report failures) with
  | Except.error e => check h "LSO1 503 otlp sink constructs" false (errText e)
  | Except.ok sink =>
      sink.submit otlpRichLog
      let fs ← failures.get
      checkEq h "LSO1 503 otlp reports one SinkFailure" fs.length 1
      match fs with
      | [failure] =>
          checkEq h "LSO1 503 failure names otlp sink" failure.sink "otlp"
          checkEq h "LSO1 503 failure operation is export" failure.error.operation "export"
          checkEq h "LSO1 503 failure status is 503" failure.error.status (some 503)
          check h "LSO1 503 failure message names HTTP 503"
            (failure.error.message.contains "HTTP 503")
            s!"message was '{failure.error.message}'"
          check h "LSO1 503 failure details carry response body"
            (failure.error.details.contains "upstream down")
            s!"details was '{failure.error.details}'"
      | _ => pure ()
      let st ← sink.stats
      checkEq h "LSO1 503 failure stats count failed record and batch"
        (st.accepted, st.exportedRecords, st.failedRecords, st.failedBatches)
        (1, 0, 1, 1)

private def checkLso1 (h : Harness) : IO Unit := do
  checkLso1Payload h
  checkLso1Threshold h
  checkLso1Refusals h
  checkLso1Failure h

def checkConsole (h : Harness) : IO Unit := do
  checkCn1 h
  checkCn2 h
  checkCn3 h
  checkCn4 h
  checkCn5 h
  checkCn6 h
  checkCn7 h
  checkCn8 h
  checkCn9 h
  checkCn10FourSinkFanout h
  checkLsb1 h
  checkLso1 h


end OtelTest
