import OtelTest.Foundation
import Otel.Log
import Otel.Log.Provider
import Otel.Testing

namespace OtelTest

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

private def promiseResolved (p : IO.Promise Unit) (timeoutMs : Nat := 3000) : IO Bool := do
  match ← awaitTask p.result? timeoutMs with
  | some (some ()) => pure true
  | _ => pure false

private def shutdownBounded {α : Type} (queue : Otel.ExportQueue α) : IO Unit := do
  let _ ← runBounded queue.shutdown 3000
  pure ()

private def finishQueue {α : Type} (release : IO.Promise Unit)
    (queue : Otel.ExportQueue α) : IO Unit := do
  release.resolve ()
  shutdownBounded queue

private def countingClock (known : Nat) : IO (Otel.Clock × IO.Ref Nat) := do
  let reads ← IO.mkRef (0 : Nat)
  let clock : Otel.Clock := {
    nowUnixNanos := do
      reads.modify (fun n => n + 1)
      pure known
    monoNanos := pure 0
  }
  pure (clock, reads)

private def logNoopMethods (logger : Otel.Logger) : IO Unit := do
  Otel.Logger.log logger .info (Otel.Value.string "log")
  Otel.Logger.trace logger (Otel.Value.string "trace")
  Otel.Logger.debug logger (Otel.Value.string "debug")
  Otel.Logger.info logger (Otel.Value.string "info")
  Otel.Logger.warn logger (Otel.Value.string "warn")
  Otel.Logger.error logger (Otel.Value.string "error")
  Otel.Logger.fatal logger (Otel.Value.string "fatal")

private def checkSeverityMapping (h : Harness) : IO Unit := do
  let checkPair (sev : Otel.Severity) (number : Nat) (text : String) : IO Unit := do
    checkEq h s!"LOG1 {text} severity number" (Otel.Severity.number sev) number
    checkEq h s!"LOG1 {text} severity text" (Otel.Severity.text sev) text
  checkPair .unspecified 0 "UNSPECIFIED"
  checkPair .trace 1 "TRACE"
  checkPair .trace2 2 "TRACE2"
  checkPair .trace3 3 "TRACE3"
  checkPair .trace4 4 "TRACE4"
  checkPair .debug 5 "DEBUG"
  checkPair .debug2 6 "DEBUG2"
  checkPair .debug3 7 "DEBUG3"
  checkPair .debug4 8 "DEBUG4"
  checkPair .info 9 "INFO"
  checkPair .info2 10 "INFO2"
  checkPair .info3 11 "INFO3"
  checkPair .info4 12 "INFO4"
  checkPair .warn 13 "WARN"
  checkPair .warn2 14 "WARN2"
  checkPair .warn3 15 "WARN3"
  checkPair .warn4 16 "WARN4"
  checkPair .error 17 "ERROR"
  checkPair .error2 18 "ERROR2"
  checkPair .error3 19 "ERROR3"
  checkPair .error4 20 "ERROR4"
  checkPair .fatal 21 "FATAL"
  checkPair .fatal2 22 "FATAL2"
  checkPair .fatal3 23 "FATAL3"
  checkPair .fatal4 24 "FATAL4"

  let sink ← Otel.Testing.InMemoryExporter.new (α := Otel.LogRecord) "severity"
  let queue ← Otel.ExportQueue.create .logs sink.exporter
    { capacity := 16, batchSize := 1, batchDelayMillis := 0 } (clock := Otel.Clock.fixed 500)
  let resource : Otel.Resource :=
    { attributes := [("service.name", Otel.Value.string "severity-svc")] }
  let scope : Otel.Scope := { name := "severity-scope", version := "1.0.0" }
  let provider := Otel.LoggerProvider.new resource queue (Otel.Clock.fixed 500)
  let logger := provider.logger scope
  try
    Otel.Logger.trace logger (Otel.Value.string "trace")
    Otel.Logger.debug logger (Otel.Value.string "debug")
    Otel.Logger.info logger (Otel.Value.string "info")
    Otel.Logger.warn logger (Otel.Value.string "warn")
    Otel.Logger.error logger (Otel.Value.string "error")
    Otel.Logger.fatal logger (Otel.Value.string "fatal")
    let flushed ← runBounded queue.flush 3000
    check h "LOG1 flush completes after base helper logs" flushed.isSome
    let stopped ← runBounded queue.shutdown 3000
    check h "LOG1 shutdown completes after base helper logs" stopped.isSome
    let recs ← sink.records
    checkEq h "LOG1 base helpers emit one record each" recs.length 6
    checkEq h "LOG1 base helpers emit expected severities"
      (recs.map (fun r => (r.severityNumber, r.severityText)))
      [(1, "TRACE"), (5, "DEBUG"), (9, "INFO"), (13, "WARN"), (17, "ERROR"), (21, "FATAL")]
    checkEq h "LOG1 base helpers preserve expected bodies"
      (recs.map (fun r => r.body))
      [Otel.Value.string "trace", Otel.Value.string "debug", Otel.Value.string "info",
        Otel.Value.string "warn", Otel.Value.string "error", Otel.Value.string "fatal"]
  finally
    shutdownBounded queue

private def checkStructuredRecord (h : Harness) : IO Unit := do
  let resource : Otel.Resource := {
    attributes := [
      ("service.name", Otel.Value.string "checkout"),
      ("deployment.environment", Otel.Value.string "test")
    ]
  }
  let scope : Otel.Scope := {
    name := "orders"
    version := "1.2.3"
    attributes := [("scope.kind", Otel.Value.string "worker")]
  }
  let body : Otel.Value := Otel.Value.kvlist [
    ("items", Otel.Value.array [Otel.Value.string "a", Otel.Value.int 2]),
    ("nested", Otel.Value.kvlist [("ok", Otel.Value.bool true)])
  ]
  let attrs : Otel.Attributes := [
    ("user.id", Otel.Value.string "u1"),
    ("event", Otel.Value.string "start"),
    ("user.id", Otel.Value.string "u2"),
    ("count", Otel.Value.int 3)
  ]
  let sink ← Otel.Testing.InMemoryExporter.new (α := Otel.LogRecord) "structured"
  let queue ← Otel.ExportQueue.create .logs sink.exporter
    { capacity := 8, batchSize := 1, batchDelayMillis := 0 } (clock := Otel.Clock.fixed 1000)
  let provider := Otel.LoggerProvider.new resource queue (Otel.Clock.fixed 1000)
  let logger := provider.logger scope
  try
    Otel.Logger.log logger .info body attrs
    let flushed ← runBounded queue.flush 3000
    check h "LOG2 flush completes after logging a structured record" flushed.isSome
    let stopped ← runBounded queue.shutdown 3000
    check h "LOG2 shutdown completes after logging a structured record" stopped.isSome
    let recs ← sink.records
    checkEq h "LOG2 one record exported" recs.length 1
    match recs with
    | [rec] =>
        checkEq h "LOG2 body preserved exactly" rec.body body
        checkEq h "LOG2 attributes preserve order and duplicate keys" rec.attributes attrs
        checkEq h "LOG2 resource copied from provider" rec.resource resource
        checkEq h "LOG2 scope copied from logger" rec.scope scope
        checkEq h "LOG2 severity number follows info" rec.severityNumber 9
        checkEq h "LOG2 severity text follows info" rec.severityText "INFO"
    | _ =>
        check h "LOG2 one record present for field assertions" false
  finally
    shutdownBounded queue

private def checkTimestamps (h : Harness) : IO Unit := do
  let known := 1234567890123
  let (clock, reads) ← countingClock known
  let sink ← Otel.Testing.InMemoryExporter.new (α := Otel.LogRecord) "timestamps"
  let queue ← Otel.ExportQueue.create .logs sink.exporter
    { capacity := 16, batchSize := 1, batchDelayMillis := 0 } (clock := clock)
  let resource : Otel.Resource :=
    { attributes := [("service.name", Otel.Value.string "clock-svc")] }
  let scope : Otel.Scope := { name := "clock-scope" }
  let provider := Otel.LoggerProvider.new resource queue clock
  let logger := provider.logger scope
  try
    checkEq h "LOG3 initial clock read count" (← reads.get) 0
    Otel.Logger.info logger (Otel.Value.string "both-explicit")
      (attributes := []) (timeUnixNano := some 1001) (observedTimeUnixNano := some 1002)
    checkEq h "LOG3 explicit timestamps do not read the clock" (← reads.get) 0
    Otel.Logger.info logger (Otel.Value.string "both-omitted")
    checkEq h "LOG3 omitted timestamps read the clock once" (← reads.get) 1
    Otel.Logger.info logger (Otel.Value.string "time-explicit")
      (timeUnixNano := some 2001) (observedTimeUnixNano := none)
    checkEq h "LOG3 observed omission reads the clock once" (← reads.get) 2
    Otel.Logger.info logger (Otel.Value.string "observed-explicit")
      (timeUnixNano := none) (observedTimeUnixNano := some 2002)
    checkEq h "LOG3 time omission reads the clock once" (← reads.get) 3
    let flushed ← runBounded queue.flush 3000
    check h "LOG3 flush completes after timestamp logs" flushed.isSome
    let stopped ← runBounded queue.shutdown 3000
    check h "LOG3 shutdown completes after timestamp logs" stopped.isSome
    let recs ← sink.records
    checkEq h "LOG3 four records exported" recs.length 4
    checkEq h "LOG3 record timestamps follow supplied and clock semantics"
      (recs.map (fun r => (r.timeUnixNano, r.observedTimeUnixNano)))
      [(1001, 1002), (known, known), (2001, known), (known, 2002)]
  finally
    shutdownBounded queue

  let (noopClock, noopReads) ← countingClock known
  let noopLogger : Otel.Logger := { Otel.Logger.noop with clock := noopClock }
  Otel.Logger.log noopLogger .info (Otel.Value.string "noop-clock") [] none none none
  Otel.Logger.trace noopLogger (Otel.Value.string "noop-trace")
  checkEq h "LOG3 noop logging performs zero clock reads" (← noopReads.get) 0

private def checkSpanContext (h : Harness) : IO Unit := do
  let tid : Otel.TraceId := ⟨0x0102030405060708, 0x090a0b0c0d0e0f10⟩
  let sid : Otel.SpanId := ⟨0x0001020304050607⟩
  let ctx : Otel.SpanContext :=
    { traceId := tid, spanId := sid, flags := 0x03, traceState := "vendor=abc,other=def" }
  let sink ← Otel.Testing.InMemoryExporter.new (α := Otel.LogRecord) "span-context"
  let queue ← Otel.ExportQueue.create .logs sink.exporter
    { capacity := 8, batchSize := 1, batchDelayMillis := 0 } (clock := Otel.Clock.fixed 900)
  let resource : Otel.Resource :=
    { attributes := [("service.name", Otel.Value.string "context-svc")] }
  let scope : Otel.Scope := { name := "context-scope" }
  let provider := Otel.LoggerProvider.new resource queue (Otel.Clock.fixed 900)
  let logger := provider.logger scope
  try
    Otel.Logger.info logger (Otel.Value.string "with-context")
      (timeUnixNano := none) (observedTimeUnixNano := none) (spanContext := some ctx)
    Otel.Logger.info logger (Otel.Value.string "without-context")
    let flushed ← runBounded queue.flush 3000
    check h "LOG4 flush completes after span-context logs" flushed.isSome
    let stopped ← runBounded queue.shutdown 3000
    check h "LOG4 shutdown completes after span-context logs" stopped.isSome
    let recs ← sink.records
    checkEq h "LOG4 two records exported" recs.length 2
    match recs with
    | [withCtx, withoutCtx] =>
        checkEq h "LOG4 span context preserved exactly" withCtx.spanContext (some ctx)
        match withCtx.spanContext with
        | some got =>
            checkEq h "LOG4 traceId preserved" got.traceId tid
            checkEq h "LOG4 spanId preserved" got.spanId sid
            checkEq h "LOG4 flags preserved" got.flags 0x03
            checkEq h "LOG4 traceState preserved" got.traceState "vendor=abc,other=def"
        | none =>
            check h "LOG4 span context present for field assertions" false
        checkEq h "LOG4 omitted span context is none"
          withoutCtx.spanContext (none : Option Otel.SpanContext)
    | _ =>
        check h "LOG4 two records present for field assertions" false
  finally
    shutdownBounded queue

private def checkNoop (h : Harness) : IO Unit := do
  let known := 5678
  let scope : Otel.Scope := {
    name := "noop-scope"
    version := "0.1"
    attributes := [("scope.flag", Otel.Value.bool true)]
  }
  checkEq h "LOG5 Logger.noop default scope is empty"
    (Otel.Logger.noop).scope ({} : Otel.Scope)
  let (noopClock, noopReads) ← countingClock known
  let noopLogger : Otel.Logger := { Otel.Logger.noop scope with clock := noopClock }
  check h "LOG5 Logger.noop has no queue" noopLogger.queue.isNone
  checkEq h "LOG5 Logger.noop keeps supplied scope" noopLogger.scope scope
  logNoopMethods noopLogger
  checkEq h "LOG5 Logger.noop methods perform zero clock reads" (← noopReads.get) 0

  let resource : Otel.Resource :=
    { attributes := [("service.name", Otel.Value.string "noop-svc")] }
  let provider := Otel.LoggerProvider.noop
  check h "LOG5 LoggerProvider.noop has no queue" provider.queue.isNone
  checkEq h "LOG5 LoggerProvider.noop default resource is empty"
    provider.resource ({} : Otel.Resource)
  let providerLogger := (Otel.LoggerProvider.noop resource).logger scope
  check h "LOG5 provider noop logger has no queue" providerLogger.queue.isNone
  checkEq h "LOG5 provider noop logger copies resource" providerLogger.resource resource
  checkEq h "LOG5 provider noop logger uses supplied scope" providerLogger.scope scope
  let (providerClock, providerReads) ← countingClock known
  let trackedProviderLogger : Otel.Logger := { providerLogger with clock := providerClock }
  logNoopMethods trackedProviderLogger
  checkEq h "LOG5 provider noop logger methods perform zero clock reads"
    (← providerReads.get) 0

  let (newClock, _) ← countingClock known
  let sink ← Otel.Testing.InMemoryExporter.new (α := Otel.LogRecord) "noop-control"
  let queue ← Otel.ExportQueue.create .logs sink.exporter
    { capacity := 4, batchSize := 1, batchDelayMillis := 0 } (clock := newClock)
  try
    let built := Otel.LoggerProvider.new resource queue newClock
    check h "LOG5 LoggerProvider.new stores a queue" built.queue.isSome
    checkEq h "LOG5 LoggerProvider.new stores the resource" built.resource resource
    let builtLogger := built.logger scope
    check h "LOG5 logger from new provider carries a queue" builtLogger.queue.isSome
    checkEq h "LOG5 logger from new provider copies resource"
      builtLogger.resource resource
    checkEq h "LOG5 logger from new provider uses supplied scope" builtLogger.scope scope
  finally
    shutdownBounded queue

private def valueText : Otel.Value → String
  | .string s => s
  | _ => "<non-string>"

private def formattedWriter (label : String)
    (batches : IO.Ref (List (List String))) :
    List Otel.LogRecord → IO (Except Otel.SinkError Unit) := fun batch => do
  batches.modify fun xs =>
    xs ++ [batch.map (fun r => s!"{label}:{r.severityText}:{valueText r.body}")]
  pure (Except.ok ())

private def checkSinkFanout (h : Harness) : IO Unit := do
  let asyncBatches ← IO.mkRef ([] : List (List String))
  let directBatches ← IO.mkRef ([] : List (List String))
  let failures ← IO.mkRef ([] : List Otel.SinkFailure)
  let reporter : Otel.SinkFailureReporter := fun f => failures.modify (· ++ [f])
  let asyncSink ← Otel.LogSink.create "async-info" (minSeverityNumber := 9)
    (delivery := .async (capacity := 16) (batchSize := 1) (batchDelayMillis := 0))
    (write := formattedWriter "async" asyncBatches) (reporter := reporter)
    (clock := Otel.Clock.fixed 100)
  let directSink ← Otel.LogSink.create "direct-warn" (minSeverityNumber := 13)
    (delivery := .direct) (write := formattedWriter "direct" directBatches)
    (reporter := reporter) (clock := Otel.Clock.fixed 100)
  let (clock, reads) ← countingClock 100
  let resource : Otel.Resource :=
    { attributes := [("service.name", Otel.Value.string "fanout-svc")] }
  let scope : Otel.Scope := { name := "fanout-scope", version := "1.0" }
  let provider := Otel.LoggerProvider.withSinks resource [asyncSink, directSink] clock
  let logger := provider.logger scope
  check h "LOG8 withSinks provider has no legacy queue" provider.queue.isNone
  checkEq h "LOG8 provider copies configured sink order" (logger.sinks.map (·.name))
    ["async-info", "direct-warn"]
  try
    Otel.Logger.info logger (Otel.Value.string "info-only")
    checkEq h "LOG8 direct sink does not receive below-threshold info" (← directBatches.get) []
    checkEq h "LOG8 accepted info log reads the clock once" (← reads.get) 1
    let flushedInfo ← runBounded (Otel.Logger.flush logger) 3000
    check h "LOG8 flush after info completes" flushedInfo.isSome
    checkEq h "LOG8 async sink formats and receives info record"
      (← asyncBatches.get) [["async:INFO:info-only"]]
    Otel.Logger.warn logger (Otel.Value.string "warn-both")
    checkEq h "LOG8 warn log reads the clock once more" (← reads.get) 2
    checkEq h "LOG8 direct sink writes warn record synchronously before flush"
      (← directBatches.get) [["direct:WARN:warn-both"]]
    let flushedWarn ← runBounded (Otel.Logger.flush logger) 3000
    check h "LOG8 flush after warn completes" flushedWarn.isSome
    checkEq h "LOG8 async sink formats and receives warn record in order"
      (← asyncBatches.get)
      [["async:INFO:info-only"], ["async:WARN:warn-both"]]
    let stats ← Otel.Logger.sinkStats logger
    checkEq h "LOG8 sinkStats keeps configured names and order"
      (stats.map (·.1)) ["async-info", "direct-warn"]
    checkEq h "LOG8 per-sink stats count accepted and exported records"
      (stats.map (fun e => (e.2.accepted, e.2.exportedRecords)))
      [(2, 2), (1, 1)]
    checkEq h "LOG8 successful sinks report no failures" (← failures.get)
      ([] : List Otel.SinkFailure)
  finally
    let _ ← runBounded (Otel.Logger.shutdown logger) 3000
    pure ()

private def checkSinkFiltering (h : Harness) : IO Unit := do
  let known := 4321
  let (clock, reads) ← countingClock known
  let disabledWrites ← IO.mkRef (0 : Nat)
  let disabledWriter : List Otel.LogRecord → IO (Except Otel.SinkError Unit) := fun _ => do
    disabledWrites.modify (· + 1)
    pure (Except.ok ())
  let createdDisabled ← Otel.LogSink.create "created-disabled" (enabled := false)
    (delivery := .async (capacity := 1) (batchSize := 1) (batchDelayMillis := 0))
    (write := disabledWriter)
  check h "LOG9 create with enabled false returns a disabled sink"
    (!createdDisabled.enabled)
  checkEq h "LOG9 disabled sink starts with zero stats"
    (← createdDisabled.stats) ({} : Otel.SinkStats)
  let sample : Otel.LogRecord :=
    { timeUnixNano := 1, observedTimeUnixNano := 1, severityNumber := 9,
      severityText := "INFO", body := Otel.Value.string "sample" }
  createdDisabled.submit sample
  createdDisabled.submitSync sample
  createdDisabled.flush
  createdDisabled.shutdown
  checkEq h "LOG9 disabled sink calls do not invoke the writer"
    (← disabledWrites.get) 0
  checkEq h "LOG9 disabled sink stats stay zero after calls"
    (← createdDisabled.stats) ({} : Otel.SinkStats)
  let off := Otel.LogSink.disabled "off"
  check h "LOG9 disabled sink rejects even the highest severity"
    (!off.accepts 24)

  let highBatches ← IO.mkRef ([] : List (List String))
  let highSink ← Otel.LogSink.create "high" (minSeverityNumber := 13)
    (delivery := .direct) (write := formattedWriter "high" highBatches)
    (clock := clock)
  check h "LOG9 threshold rejects below-minimum severity" (!highSink.accepts 12)
  check h "LOG9 threshold accepts equal severity" (highSink.accepts 13)
  let provider := Otel.LoggerProvider.withSinks {} [off, highSink] clock
  let logger := provider.logger { name := "filter-scope" }
  try
    Otel.Logger.debug logger (Otel.Value.string "below-all")
    checkEq h "LOG9 below-all-threshold log performs zero clock reads"
      (← reads.get) 0
    checkEq h "LOG9 below-all-threshold log writes nothing"
      (← highBatches.get) []
    let offStats ← off.stats
    let highStats ← highSink.stats
    checkEq h "LOG9 below-all-threshold leaves disabled sink stats zero"
      offStats ({} : Otel.SinkStats)
    checkEq h "LOG9 below-all-threshold leaves enabled sink stats zero"
      highStats ({} : Otel.SinkStats)
    Otel.Logger.info logger (Otel.Value.string "still-below")
    checkEq h "LOG9 info below threshold reads no clock and writes nothing"
      ((← reads.get), (← highBatches.get)) (0, ([] : List (List String)))
    Otel.Logger.warn logger (Otel.Value.string "accepted")
    checkEq h "LOG9 accepted warn log reads clock once and writes record"
      ((← reads.get), (← highBatches.get)) (1, [["high:WARN:accepted"]])
    let st ← highSink.stats
    checkEq h "LOG9 accepted sink stats count one exported record"
      (st.accepted, st.exportedRecords, st.failedRecords) (1, 1, 0)
  finally
    let _ ← runBounded (Otel.Logger.shutdown logger) 3000
    pure ()

private def checkSinkFailureIsolation (h : Harness) : IO Unit := do
  let failures ← IO.mkRef ([] : List Otel.SinkFailure)
  let reporter : Otel.SinkFailureReporter := fun f => failures.modify (· ++ [f])
  let goodBodies ← IO.mkRef ([] : List String)
  let asyncFailWriter : List Otel.LogRecord → IO (Except Otel.SinkError Unit) := fun _ => do
    pure (Except.error { operation := "flush", message := "async failed" })
  let throwingWriter : List Otel.LogRecord → IO (Except Otel.SinkError Unit) := fun _ => do
    throw (IO.userError "sink exploded")
  let errorWriter : List Otel.LogRecord → IO (Except Otel.SinkError Unit) := fun _ => do
    pure (Except.error { operation := "write", message := "rejected" })
  let goodWriter : List Otel.LogRecord → IO (Except Otel.SinkError Unit) := fun batch => do
    goodBodies.modify (fun xs => xs ++ batch.map (fun r => valueText r.body))
    pure (Except.ok ())
  let asyncFail ← Otel.LogSink.create "async-fail"
    (delivery := .async (capacity := 4) (batchSize := 1) (batchDelayMillis := 0))
    (write := asyncFailWriter) (reporter := reporter) (clock := Otel.Clock.fixed 3)
  let throwingSink ← Otel.LogSink.create "throwing" (delivery := .direct)
    (write := throwingWriter) (reporter := reporter)
  let errorSink ← Otel.LogSink.create "erroring" (delivery := .direct)
    (write := errorWriter) (reporter := reporter)
  let goodSink ← Otel.LogSink.create "good" (delivery := .direct)
    (write := goodWriter) (reporter := reporter)
  let customThrows : Otel.LogSink :=
    { name := "custom-throws", enabled := true, minSeverityNumber := 0,
      delivery := .direct, submit := fun _ => throw (IO.userError "custom failed") }
  let provider := Otel.LoggerProvider.withSinks {}
    [asyncFail, throwingSink, customThrows, errorSink, goodSink] (Otel.Clock.fixed 3)
  let logger := provider.logger { name := "isolation-scope" }
  try
    let logged ← runBounded (Otel.Logger.info logger (Otel.Value.string "survivor")) 3000
    check h "LOG10 failing sinks do not throw out of logger submit" logged.isSome
    let flushed ← runBounded (Otel.Logger.flush logger) 3000
    check h "LOG10 flush completes after failing async sink" flushed.isSome
    checkEq h "LOG10 later sink receives the record after failing sinks"
      (← goodBodies.get) ["survivor"]
    let fs ← failures.get
    checkEq h "LOG10 each normalized sink failure is reported" fs.length 3
    let reported (sink : String) (op : String) : Bool :=
      fs.any (fun f => f.sink == sink && f.error.operation == op)
    check h "LOG10 async sink failure reported with its operation"
      (reported "async-fail" "flush")
    check h "LOG10 thrown writer failure normalized and reported"
      (reported "throwing" "export")
    check h "LOG10 returned sink error reported with its operation"
      (reported "erroring" "write")
    let asyncSt ← asyncFail.stats
    checkEq h "LOG10 async failing sink counts accepted, failed record and failed batch"
      (asyncSt.accepted, asyncSt.failedRecords, asyncSt.failedBatches,
        asyncSt.exportedRecords, asyncSt.pendingRecords)
      (1, 1, 1, 0, 0)
    let throwSt ← throwingSink.stats
    checkEq h "LOG10 throwing direct sink counts failed record and batch"
      (throwSt.accepted, throwSt.failedRecords, throwSt.failedBatches,
        throwSt.exportedRecords) (1, 1, 1, 0)
    let errorSt ← errorSink.stats
    checkEq h "LOG10 error direct sink counts failed record and batch"
      (errorSt.accepted, errorSt.failedRecords, errorSt.failedBatches,
        errorSt.exportedRecords) (1, 1, 1, 0)
    let goodSt ← goodSink.stats
    checkEq h "LOG10 good sink counts its accepted exported record"
      (goodSt.accepted, goodSt.exportedRecords, goodSt.failedRecords) (1, 1, 0)
  finally
    let _ ← runBounded (Otel.Logger.shutdown logger) 3000
    pure ()

private def checkSinkSyncAndFlush (h : Harness) : IO Unit := do
  let directBatches ← IO.mkRef ([] : List (List String))
  let asyncBatches ← IO.mkRef ([] : List (List String))
  let directSink ← Otel.LogSink.create "direct" (delivery := .direct)
    (write := formattedWriter "direct" directBatches)
  let asyncSink ← Otel.LogSink.create "async"
    (delivery := .async (capacity := 8) (batchSize := 100) (batchDelayMillis := 5000))
    (write := formattedWriter "async" asyncBatches)
    (clock := Otel.Clock.fixed 0)
  let provider := Otel.LoggerProvider.withSinks {} [asyncSink, directSink]
    (Otel.Clock.fixed 55)
  let logger := provider.logger { name := "sync-scope" }
  try
    Otel.Logger.info logger (Otel.Value.string "queued")
    checkEq h "LOG11 direct sink writes synchronously before any flush"
      (← directBatches.get) [["direct:INFO:queued"]]
    let pendingSt ← asyncSink.stats
    checkEq h "LOG11 async sink holds the queued record pending"
      (pendingSt.pendingRecords, pendingSt.exportedRecords) (1, 0)
    let fatalDone ← runBounded (Otel.Logger.fatal logger (Otel.Value.string "fatal-now")) 3000
    check h "LOG11 fatal returns within timeout" fatalDone.isSome
    checkEq h "LOG11 fatal flushes pending async record then writes fatal in order"
      (← asyncBatches.get) [["async:INFO:queued"], ["async:FATAL:fatal-now"]]
    checkEq h "LOG11 direct sink receives queued info then fatal record"
      (← directBatches.get) [["direct:INFO:queued"], ["direct:FATAL:fatal-now"]]
    let finalSt ← asyncSink.stats
    checkEq h "LOG11 async sink combines flushed and direct fatal records in stats"
      (finalSt.accepted, finalSt.exportedRecords, finalSt.pendingRecords) (2, 2, 0)
  finally
    let _ ← runBounded (Otel.Logger.shutdown logger) 3000
    pure ()

private def checkSinkShutdownAndStats (h : Harness) : IO Unit := do
  let asyncBatches ← IO.mkRef ([] : List (List String))
  let directBatches ← IO.mkRef ([] : List (List String))
  let asyncSink ← Otel.LogSink.create "async"
    (delivery := .async (capacity := 4) (batchSize := 1) (batchDelayMillis := 0))
    (write := formattedWriter "async" asyncBatches) (clock := Otel.Clock.fixed 5)
  let directSink ← Otel.LogSink.create "direct" (delivery := .direct)
    (write := formattedWriter "direct" directBatches)
  let provider := Otel.LoggerProvider.withSinks {} [asyncSink, directSink]
    (Otel.Clock.fixed 5)
  let logger := provider.logger { name := "shutdown-scope" }
  let dynamic := Otel.Logger.dynamicWith (pure (some logger))
  let initialStats ← Otel.Logger.sinkStats dynamic
  checkEq h "LOG12 sinkStats lists configured sink names in order"
    (initialStats.map (·.1)) ["async", "direct"]
  check h "LOG12 sinkStats starts with zero counters"
    (initialStats.all (fun e =>
      e.2.accepted == 0 && e.2.exportedRecords == 0 && !e.2.stopped))
  Otel.Logger.info dynamic (Otel.Value.string "before-shutdown")
  let flushed ← runBounded (Otel.Logger.flush dynamic) 3000
  check h "LOG12 dynamic logger flush completes" flushed.isSome
  let ranStats ← Otel.Logger.sinkStats dynamic
  checkEq h "LOG12 per-sink stats report accepted and exported records"
    (ranStats.map (fun e => (e.1, e.2.accepted, e.2.exportedRecords)))
    [("async", 1, 1), ("direct", 1, 1)]
  let firstShutdown ← runBounded (Otel.Logger.shutdown dynamic) 3000
  check h "LOG12 logger shutdown completes" firstShutdown.isSome
  let statsAfterFirst ← Otel.Logger.sinkStats dynamic
  let secondShutdown ← runBounded (Otel.Logger.shutdown dynamic) 3000
  check h "LOG12 repeated shutdown completes idempotently" secondShutdown.isSome
  let statsAfterSecond ← Otel.Logger.sinkStats dynamic
  checkEq h "LOG12 repeated shutdown leaves stats unchanged"
    statsAfterSecond statsAfterFirst
  check h "LOG12 both sinks report shutdown requested and stopped"
    (statsAfterFirst.all (fun e => e.2.stopped && e.2.shutdownRequested))
  let flushedAfter ← runBounded (Otel.Logger.flush dynamic) 3000
  check h "LOG12 flush after shutdown completes idempotently" flushedAfter.isSome
  let beforeAsync ← asyncBatches.get
  let beforeDirect ← directBatches.get
  Otel.Logger.warn dynamic (Otel.Value.string "after-shutdown")
  let afterDropStats ← Otel.Logger.sinkStats dynamic
  checkEq h "LOG12 later logs are counted as shutdown drops on every sink"
    (afterDropStats.map (fun e => (e.1, e.2.shutdownDrops, e.2.accepted)))
    [("async", 1, 1), ("direct", 1, 1)]
  checkEq h "LOG12 shutdown drops do not reach async writer"
    (← asyncBatches.get) beforeAsync
  checkEq h "LOG12 shutdown drops do not reach direct writer"
    (← directBatches.get) beforeDirect

private def lsc1BatchWriter (label : String)
    (batches : IO.Ref (List (String × List Otel.LogRecord))) :
    List Otel.LogRecord → IO (Except Otel.SinkError Unit) := fun batch => do
  batches.modify fun xs => xs ++ [(label, batch)]
  pure (Except.ok ())

private def lsc1FlatRecords (batches : List (String × List Otel.LogRecord)) :
    List Otel.LogRecord :=
  batches.flatMap fun (_, batch) => batch

private def lsc1SinkStat? (stats : List (String × Otel.SinkStats)) (name : String) :
    Option Otel.SinkStats :=
  (stats.find? (fun e => e.1 == name)).map (fun e => e.2)

private def checkLsc1FanoutFiltering (h : Harness) : IO Unit := do
  let known := 9876543210
  let (clock, reads) ← countingClock known
  let asyncBatches ← IO.mkRef ([] : List (String × List Otel.LogRecord))
  let directBatches ← IO.mkRef ([] : List (String × List Otel.LogRecord))
  let failures ← IO.mkRef ([] : List Otel.SinkFailure)
  let reporter : Otel.SinkFailureReporter := fun f => failures.modify (· ++ [f])
  let asyncSink ← Otel.LogSink.create "lsc1-async" (minSeverityNumber := 9)
    (delivery := .async (capacity := 16) (batchSize := 4) (batchDelayMillis := 5000))
    (write := lsc1BatchWriter "async-format" asyncBatches)
    (reporter := reporter) (clock := Otel.Clock.fixed 0)
  let directSink ← Otel.LogSink.create "lsc1-direct" (minSeverityNumber := 13)
    (delivery := .direct) (write := lsc1BatchWriter "direct-format" directBatches)
    (reporter := reporter) (clock := Otel.Clock.fixed 0)
  let resource : Otel.Resource :=
    { attributes := [
        ("service.name", Otel.Value.string "lsc1-fanout-svc"),
        ("deployment.environment", Otel.Value.string "contract")
      ] }
  let scope : Otel.Scope :=
    { name := "lsc1-fanout-scope", version := "1.0.0",
      attributes := [("scope.kind", Otel.Value.string "worker")] }
  let provider := Otel.LoggerProvider.withSinks resource [asyncSink, directSink] clock
  let logger := provider.logger scope
  let body : Otel.Value := Otel.Value.kvlist [
    ("items", Otel.Value.array [Otel.Value.string "a", Otel.Value.int 2]),
    ("nested", Otel.Value.kvlist [("ok", Otel.Value.bool true)])
  ]
  let attrs : Otel.Attributes := [
    ("user.id", Otel.Value.string "u1"),
    ("event", Otel.Value.string "start"),
    ("user.id", Otel.Value.string "u2"),
    ("count", Otel.Value.int 3)
  ]
  try
    Otel.Logger.log logger .info body attrs
    checkEq h "LSC1 info event reads the clock exactly once across both sinks"
      (← reads.get) 1
    checkEq h "LSC1 info event is not delivered by the async sink before flush"
      ((← asyncBatches.get), (← directBatches.get))
      (([] : List (String × List Otel.LogRecord)),
        ([] : List (String × List Otel.LogRecord)))
    let pendingInfo ← asyncSink.stats
    checkEq h "LSC1 async sink holds accepted info record pending before flush"
      (pendingInfo.accepted, pendingInfo.pendingRecords, pendingInfo.exportedRecords)
      (1, 1, 0)
    let flushedInfo ← runBounded (Otel.Logger.flush logger) 3000
    check h "LSC1 flush after info completes within timeout" flushedInfo.isSome
    checkEq h "LSC1 direct sink below threshold receives zero writer calls"
      (← directBatches.get) ([] : List (String × List Otel.LogRecord))
    checkEq h "LSC1 info event reads no additional clock during flush"
      (← reads.get) 1
    let asyncAfterInfo ← asyncBatches.get
    checkEq h "LSC1 async sink receives exactly one info batch from its own writer"
      (asyncAfterInfo.map (fun e => (e.1, e.2.length))) [("async-format", 1)]
    match asyncAfterInfo with
    | [(label, batch)] =>
        checkEq h "LSC1 info batch carries the async sink format label"
          label "async-format"
        match batch with
        | [rec] =>
            checkEq h "LSC1 info record severity number" rec.severityNumber 9
            checkEq h "LSC1 info record severity text" rec.severityText "INFO"
            checkEq h "LSC1 info record body preserved exactly" rec.body body
            checkEq h "LSC1 info record attributes preserve order and duplicates"
              rec.attributes attrs
            checkEq h "LSC1 info record resource is the provider resource"
              rec.resource resource
            checkEq h "LSC1 info record scope is the logger scope" rec.scope scope
            checkEq h "LSC1 info record timeUnixNano is the counting clock value"
              rec.timeUnixNano known
            checkEq h "LSC1 info record observedTimeUnixNano is the counting clock value"
              rec.observedTimeUnixNano known
            checkEq h "LSC1 info record span context omitted is none"
              rec.spanContext (none : Option Otel.SpanContext)
        | _ => check h "LSC1 async info batch has exactly one record" false
    | _ => check h "LSC1 async info batch present for field assertions" false

    let warnBody : Otel.Value := Otel.Value.string "warn-both"
    let warnAttrs : Otel.Attributes := [
      ("phase", Otel.Value.string "warn"),
      ("attempt", Otel.Value.int 2),
      ("phase", Otel.Value.string "retry")
    ]
    Otel.Logger.warn logger warnBody warnAttrs
    checkEq h "LSC1 warn event reads the clock exactly once" (← reads.get) 2
    let directAfterWarn ← directBatches.get
    checkEq h "LSC1 direct sink receives warn record synchronously with own format label"
      (directAfterWarn.map (fun e => (e.1, e.2.length))) [("direct-format", 1)]
    checkEq h "LSC1 async sink still holds warn record pending before flush"
      (← asyncBatches.get) asyncAfterInfo
    match directAfterWarn with
    | [(label, batch)] =>
        checkEq h "LSC1 direct warn batch carries the direct sink format label"
          label "direct-format"
        match batch with
        | [rec] =>
            checkEq h "LSC1 direct warn record severity number" rec.severityNumber 13
            checkEq h "LSC1 direct warn record severity text" rec.severityText "WARN"
            checkEq h "LSC1 direct warn record body preserved exactly" rec.body warnBody
            checkEq h "LSC1 direct warn record attributes preserve order and duplicates"
              rec.attributes warnAttrs
            checkEq h "LSC1 direct warn record resource is the provider resource"
              rec.resource resource
            checkEq h "LSC1 direct warn record scope is the logger scope" rec.scope scope
            checkEq h "LSC1 direct warn record timeUnixNano is the counting clock value"
              rec.timeUnixNano known
            checkEq h "LSC1 direct warn record observedTimeUnixNano is the counting clock value"
              rec.observedTimeUnixNano known
        | _ => check h "LSC1 direct warn batch has exactly one record" false
    | _ => check h "LSC1 direct warn batch present for field assertions" false

    let flushedWarn ← runBounded (Otel.Logger.flush logger) 3000
    check h "LSC1 flush after warn completes within timeout" flushedWarn.isSome
    let asyncAfterWarn ← asyncBatches.get
    checkEq h "LSC1 async sink writer receives info then warn in emission order"
      (asyncAfterWarn.map (fun e => (e.1, e.2.length)))
      [("async-format", 1), ("async-format", 1)]
    let asyncRecs := lsc1FlatRecords asyncAfterWarn
    let directRecs := lsc1FlatRecords directAfterWarn
    checkEq h "LSC1 async sink writer record bodies are info then warn"
      (asyncRecs.map (fun r => r.body)) [body, warnBody]
    checkEq h "LSC1 async sink writer severities are info then warn"
      (asyncRecs.map (fun r => (r.severityNumber, r.severityText)))
      [(9, "INFO"), (13, "WARN")]
    match asyncRecs, directRecs with
    | [_, asyncWarn], [directWarn] =>
        checkEq h "LSC1 sinks observe identical record fields for the same warn event"
          asyncWarn directWarn
    | _, _ => check h "LSC1 matching warn records present for fan-out equality" false

    let stats ← Otel.Logger.sinkStats logger
    checkEq h "LSC1 sinkStats preserves configured sink names and order"
      (stats.map (·.1)) ["lsc1-async", "lsc1-direct"]
    checkEq h "LSC1 fan-out stats count accepted and exported records per sink"
      (stats.map (fun e => (e.1, e.2.accepted, e.2.exportedRecords, e.2.pendingRecords)))
      [("lsc1-async", 2, 2, 0), ("lsc1-direct", 1, 1, 0)]
    checkEq h "LSC1 successful fan-out reports no sink failures"
      (← failures.get) ([] : List Otel.SinkFailure)
  finally
    let _ ← runBounded (Otel.Logger.shutdown logger) 3000
    pure ()

private def checkLsc1NoWorkFiltering (h : Harness) : IO Unit := do
  let known := 2222
  let (clock, reads) ← countingClock known
  let disabledWrites ← IO.mkRef (0 : Nat)
  let disabledWriter : List Otel.LogRecord → IO (Except Otel.SinkError Unit) := fun _ => do
    disabledWrites.modify (· + 1)
    pure (Except.ok ())
  let createdDisabled ← Otel.LogSink.create "lsc1-disabled-created" (enabled := false)
    (delivery := .async (capacity := 1) (batchSize := 1) (batchDelayMillis := 0))
    (write := disabledWriter)
  check h "LSC1 create with enabled false yields a disabled sink"
    (!createdDisabled.enabled)
  check h "LSC1 disabled sink rejects every severity including 0 and 24"
    (!createdDisabled.accepts 0 && !createdDisabled.accepts 9 &&
      !createdDisabled.accepts 24)
  let off := Otel.LogSink.disabled "lsc1-disabled-inert" 0
  check h "LSC1 LogSink.disabled rejects every severity including 24"
    (!off.accepts 0 && !off.accepts 9 && !off.accepts 24)
  checkEq h "LSC1 disabled sinks start with zero stats"
    ((← createdDisabled.stats), (← off.stats))
    (({} : Otel.SinkStats), ({} : Otel.SinkStats))
  let sample : Otel.LogRecord := {
    timeUnixNano := 1, observedTimeUnixNano := 1, severityNumber := 9,
    severityText := "INFO", body := Otel.Value.string "sample" }
  createdDisabled.submit sample
  createdDisabled.submitSync sample
  createdDisabled.flush
  createdDisabled.shutdown
  off.submit sample
  off.submitSync sample
  off.flush
  off.shutdown
  checkEq h "LSC1 disabled sink operations never invoke writer"
    (← disabledWrites.get) 0
  checkEq h "LSC1 disabled sink stats stay zero after all operations"
    ((← createdDisabled.stats), (← off.stats))
    (({} : Otel.SinkStats), ({} : Otel.SinkStats))

  let asyncBatches ← IO.mkRef ([] : List (String × List Otel.LogRecord))
  let directBatches ← IO.mkRef ([] : List (String × List Otel.LogRecord))
  let asyncSink ← Otel.LogSink.create "lsc1-threshold-async" (minSeverityNumber := 9)
    (delivery := .async (capacity := 4) (batchSize := 8) (batchDelayMillis := 5000))
    (write := lsc1BatchWriter "threshold-async" asyncBatches)
    (clock := Otel.Clock.fixed 0)
  let directSink ← Otel.LogSink.create "lsc1-threshold-direct" (minSeverityNumber := 13)
    (delivery := .direct) (write := lsc1BatchWriter "threshold-direct" directBatches)
  let resource : Otel.Resource :=
    { attributes := [("service.name", Otel.Value.string "lsc1-filter-svc")] }
  let scope : Otel.Scope := { name := "lsc1-filter-scope" }
  let provider := Otel.LoggerProvider.withSinks resource
    [createdDisabled, off, asyncSink, directSink] clock
  let logger := provider.logger scope
  try
    Otel.Logger.debug logger (Otel.Value.string "debug-below-all")
      [("k", Otel.Value.int 1)]
    Otel.Logger.trace logger (Otel.Value.string "trace-below-all")
    checkEq h "LSC1 below-threshold entries perform zero clock reads" (← reads.get) 0
    checkEq h "LSC1 below-threshold entries invoke no writer"
      ((← asyncBatches.get), (← directBatches.get), (← disabledWrites.get))
      (([] : List (String × List Otel.LogRecord)),
        ([] : List (String × List Otel.LogRecord)), 0)
    let statsAfterBelow ← Otel.Logger.sinkStats logger
    check h "LSC1 below-threshold entries leave every sink stats at zero"
      (statsAfterBelow.all (fun e =>
        e.2.accepted == 0 && e.2.exportedRecords == 0 && e.2.pendingRecords == 0 &&
          e.2.overflowDrops == 0 && e.2.shutdownDrops == 0))
    checkEq h "LSC1 below-threshold stats are full zero snapshots"
      (statsAfterBelow.map (fun e => e.2))
      ([({} : Otel.SinkStats), ({} : Otel.SinkStats), ({} : Otel.SinkStats),
        ({} : Otel.SinkStats)])
  finally
    let _ ← runBounded (Otel.Logger.shutdown logger) 3000
    pure ()

  let (disabledClock, disabledReads) ← countingClock known
  let disabledProvider := Otel.LoggerProvider.withSinks resource
    [createdDisabled, off] disabledClock
  let disabledLogger := disabledProvider.logger scope
  try
    Otel.Logger.info disabledLogger (Otel.Value.string "only-disabled")
    Otel.Logger.log disabledLogger .fatal (Otel.Value.string "only-disabled-fatal")
    checkEq h "LSC1 disabled-only logger performs zero clock reads and writer calls"
      ((← disabledReads.get), (← disabledWrites.get)) (0, 0)
    let st ← Otel.Logger.sinkStats disabledLogger
    check h "LSC1 disabled-only logger leaves sink stats zero"
      (st.all (fun e => e.2 == ({} : Otel.SinkStats)))
  finally
    let _ ← runBounded (Otel.Logger.shutdown disabledLogger) 3000
    pure ()

  let mixedBatches ← IO.mkRef ([] : List (String × List Otel.LogRecord))
  let companionSink ← Otel.LogSink.create "lsc1-disabled-companion"
    (minSeverityNumber := 13) (delivery := .direct)
    (write := lsc1BatchWriter "companion" mixedBatches)
  let (mixedClock, mixedReads) ← countingClock known
  let mixedProvider := Otel.LoggerProvider.withSinks resource
    [createdDisabled, off, companionSink] mixedClock
  let mixedLogger := mixedProvider.logger scope
  try
    Otel.Logger.info mixedLogger (Otel.Value.string "below-companion")
    checkEq h "LSC1 disabled and below-threshold sinks do no work"
      ((← mixedReads.get), (← mixedBatches.get), (← disabledWrites.get))
      (0, ([] : List (String × List Otel.LogRecord)), 0)
    Otel.Logger.warn mixedLogger (Otel.Value.string "accepted-drops-disabled")
    checkEq h "LSC1 disabled sinks stay unwritten when companion sink accepts"
      ((← mixedReads.get), (← disabledWrites.get),
        (← createdDisabled.stats), (← off.stats))
      (1, 0, ({} : Otel.SinkStats), ({} : Otel.SinkStats))
    checkEq h "LSC1 companion sink receives accepted warn with only its own format"
      (((lsc1FlatRecords (← mixedBatches.get)).map
        (fun r => (r.severityNumber, r.severityText))),
        ((← mixedBatches.get).map (·.1)))
      ([(13, "WARN")], ["companion"])
  finally
    let _ ← runBounded (Otel.Logger.shutdown mixedLogger) 3000
    pure ()

private def checkLsc1FailureIsolation (h : Harness) : IO Unit := do
  let known := 3333
  let (clock, reads) ← countingClock known
  let failures ← IO.mkRef ([] : List Otel.SinkFailure)
  let reporter : Otel.SinkFailureReporter := fun f => failures.modify (· ++ [f])
  let goodBatches ← IO.mkRef ([] : List (String × List Otel.LogRecord))
  let asyncFailWriter : List Otel.LogRecord → IO (Except Otel.SinkError Unit) :=
    fun _ => pure (Except.error { operation := "flush", message := "async failed" })
  let throwingWriter : List Otel.LogRecord → IO (Except Otel.SinkError Unit) :=
    fun _ => throw (IO.userError "sink exploded")
  let errorWriter : List Otel.LogRecord → IO (Except Otel.SinkError Unit) :=
    fun _ => pure (Except.error { operation := "write", message := "rejected" })
  let asyncFail ← Otel.LogSink.create "lsc1-async-fail"
    (delivery := .async (capacity := 4) (batchSize := 1) (batchDelayMillis := 0))
    (write := asyncFailWriter) (reporter := reporter)
    (clock := Otel.Clock.fixed 3)
  let throwingSink ← Otel.LogSink.create "lsc1-throwing" (delivery := .direct)
    (write := throwingWriter) (reporter := reporter)
  let errorSink ← Otel.LogSink.create "lsc1-erroring" (delivery := .direct)
    (write := errorWriter) (reporter := reporter)
  let goodSink ← Otel.LogSink.create "lsc1-good" (delivery := .direct)
    (write := lsc1BatchWriter "good-format" goodBatches) (reporter := reporter)
  let customThrows : Otel.LogSink :=
    { name := "lsc1-custom-throws", enabled := true, minSeverityNumber := 0,
      delivery := .direct, submit := fun _ => throw (IO.userError "custom failed") }
  let resource : Otel.Resource :=
    { attributes := [("service.name", Otel.Value.string "lsc1-isolation-svc")] }
  let scope : Otel.Scope := { name := "lsc1-isolation-scope", version := "2.0" }
  let attrs : Otel.Attributes := [
    ("component", Otel.Value.string "isolated"),
    ("attempt", Otel.Value.int 1)
  ]
  let provider := Otel.LoggerProvider.withSinks resource
    [asyncFail, throwingSink, customThrows, errorSink, goodSink] clock
  let logger := provider.logger scope
  try
    let body := Otel.Value.string "survivor"
    let logged ← runBounded (Otel.Logger.log logger .info body attrs) 3000
    check h "LSC1 failing sinks do not throw out of Logger.log" logged.isSome
    let flushed ← runBounded (Otel.Logger.flush logger) 3000
    check h "LSC1 flush completes after failing async sink" flushed.isSome
    checkEq h "LSC1 accepted event reads the clock once despite failing sinks"
      (← reads.get) 1
    let goodRecs := lsc1FlatRecords (← goodBatches.get)
    checkEq h "LSC1 good sink last receives the record after earlier failing sinks"
      ((← goodBatches.get).map (fun e => (e.1, e.2.length)))
      [("good-format", 1)]
    match goodRecs with
    | [rec] =>
        checkEq h "LSC1 good sink record body equals emitted body" rec.body body
        checkEq h "LSC1 good sink record attributes equal emitted attributes"
          rec.attributes attrs
        checkEq h "LSC1 good sink record severity number" rec.severityNumber 9
        checkEq h "LSC1 good sink record severity text" rec.severityText "INFO"
        checkEq h "LSC1 good sink record timestamps equal counting clock"
          (rec.timeUnixNano, rec.observedTimeUnixNano) (known, known)
        checkEq h "LSC1 good sink record resource equals provider resource"
          rec.resource resource
        checkEq h "LSC1 good sink record scope equals logger scope"
          rec.scope scope
    | _ => check h "LSC1 good sink received exactly one record" false

    let fs ← failures.get
    let failuresFor (sink : String) : List Otel.SinkFailure :=
      fs.filter (fun f => f.sink == sink)
    checkEq h "LSC1 one reporter call per normalized failing sink" fs.length 3
    checkEq h "LSC1 async sink failure reported exactly once"
      (failuresFor "lsc1-async-fail").length 1
    match failuresFor "lsc1-async-fail" with
    | [f] =>
        checkEq h "LSC1 async failure preserves operation" f.error.operation "flush"
        checkEq h "LSC1 async failure preserves message" f.error.message "async failed"
    | _ => check h "LSC1 async failure details available" false
    checkEq h "LSC1 thrown writer failure reported exactly once"
      (failuresFor "lsc1-throwing").length 1
    match failuresFor "lsc1-throwing" with
    | [f] =>
        checkEq h "LSC1 thrown writer failure normalized to export operation"
          f.error.operation "export"
        check h "LSC1 thrown writer failure carries non-empty error text"
          (!f.error.message.isEmpty)
    | _ => check h "LSC1 thrown writer failure details available" false
    checkEq h "LSC1 returned sink error reported exactly once"
      (failuresFor "lsc1-erroring").length 1
    match failuresFor "lsc1-erroring" with
    | [f] =>
        checkEq h "LSC1 returned sink error preserves operation"
          f.error.operation "write"
        checkEq h "LSC1 returned sink error preserves message"
          f.error.message "rejected"
    | _ => check h "LSC1 returned sink error details available" false
    checkEq h "LSC1 custom throwing sink is isolated without reporter entry"
      (failuresFor "lsc1-custom-throws").length 0

    let stats ← Otel.Logger.sinkStats logger
    checkEq h "LSC1 sinkStats preserves configured sink names and order"
      (stats.map (·.1))
      ["lsc1-async-fail", "lsc1-throwing", "lsc1-custom-throws",
        "lsc1-erroring", "lsc1-good"]
    match lsc1SinkStat? stats "lsc1-async-fail" with
    | some st =>
        checkEq h "LSC1 async failing sink stats count failed record and batch"
          (st.accepted, st.failedRecords, st.failedBatches, st.exportedRecords,
            st.pendingRecords, st.inFlightRecords)
          (1, 1, 1, 0, 0, 0)
    | none => check h "LSC1 async failing sink stats present in sinkStats" false
    match lsc1SinkStat? stats "lsc1-throwing" with
    | some st =>
        checkEq h "LSC1 throwing direct sink stats count failed record and batch"
          (st.accepted, st.failedRecords, st.failedBatches, st.exportedRecords)
          (1, 1, 1, 0)
    | none => check h "LSC1 throwing sink stats present in sinkStats" false
    match lsc1SinkStat? stats "lsc1-erroring" with
    | some st =>
        checkEq h "LSC1 error direct sink stats count failed record and batch"
          (st.accepted, st.failedRecords, st.failedBatches, st.exportedRecords)
          (1, 1, 1, 0)
    | none => check h "LSC1 erroring sink stats present in sinkStats" false
    match lsc1SinkStat? stats "lsc1-good" with
    | some st =>
        checkEq h "LSC1 good direct sink stats count accepted and exported record"
          (st.accepted, st.exportedRecords, st.failedRecords, st.failedBatches)
          (1, 1, 0, 0)
    | none => check h "LSC1 good sink stats present in sinkStats" false
  finally
    let _ ← runBounded (Otel.Logger.shutdown logger) 3000
    pure ()

private def checkLsc1DropStats (h : Harness) : IO Unit := do
  let batches ← IO.mkRef ([] : List (String × List Otel.LogRecord))
  let failures ← IO.mkRef ([] : List Otel.SinkFailure)
  let reporter : Otel.SinkFailureReporter := fun f => failures.modify (· ++ [f])
  let sink ← Otel.LogSink.create "lsc1-bounded" (minSeverityNumber := 9)
    (delivery := .async (capacity := 1) (batchSize := 16) (batchDelayMillis := 5000))
    (write := lsc1BatchWriter "bounded-format" batches) (reporter := reporter)
    (clock := Otel.Clock.fixed 0)
  let provider := Otel.LoggerProvider.withSinks
    { attributes := [("service.name", Otel.Value.string "lsc1-drop-svc")] } [sink]
    (Otel.Clock.fixed 33)
  let logger := provider.logger { name := "lsc1-drop-scope" }
  try
    Otel.Logger.info logger (Otel.Value.string "first-kept")
    Otel.Logger.info logger (Otel.Value.string "second-dropped")
    let held ← Otel.Logger.sinkStats logger
    checkEq h "LSC1 bounded async sink holds first record and drops second on overflow"
      (held.map (fun e =>
        (e.2.accepted, e.2.pendingRecords, e.2.overflowDrops, e.2.exportedRecords)))
      [(1, 1, 1, 0)]
    checkEq h "LSC1 overflow-dropped record is not written before flush"
      (← batches.get) ([] : List (String × List Otel.LogRecord))
    let flushed ← runBounded (Otel.Logger.flush logger) 3000
    check h "LSC1 flush after overflow completes within timeout" flushed.isSome
    let afterFlush ← Otel.Logger.sinkStats logger
    checkEq h "LSC1 flush exports the first record once and keeps overflow stats"
      (afterFlush.map (fun e =>
        (e.2.accepted, e.2.pendingRecords, e.2.inFlightRecords,
          e.2.overflowDrops, e.2.exportedRecords)))
      [(1, 0, 0, 1, 1)]
    let written := lsc1FlatRecords (← batches.get)
    checkEq h "LSC1 only the first record reaches writer after flush"
      (written.map (fun r => r.body)) [Otel.Value.string "first-kept"]
    checkEq h "LSC1 overflow-dropped record is not written after flush either"
      ((← batches.get).map (·.1)) ["bounded-format"]
  finally
    let _ ← runBounded (Otel.Logger.shutdown logger) 3000
    pure ()

private def checkLsc1FatalSync (h : Harness) : IO Unit := do
  let asyncBatches ← IO.mkRef ([] : List (String × List Otel.LogRecord))
  let directBatches ← IO.mkRef ([] : List (String × List Otel.LogRecord))
  let asyncSink ← Otel.LogSink.create "lsc1-fatal-async"
    (delivery := .async (capacity := 8) (batchSize := 16) (batchDelayMillis := 5000))
    (write := lsc1BatchWriter "async-format" asyncBatches)
    (clock := Otel.Clock.fixed 0)
  let directSink ← Otel.LogSink.create "lsc1-fatal-direct" (delivery := .direct)
    (write := lsc1BatchWriter "direct-format" directBatches)
  let resource : Otel.Resource :=
    { attributes := [("service.name", Otel.Value.string "lsc1-fatal-svc")] }
  let scope : Otel.Scope := { name := "lsc1-fatal-scope" }
  let provider := Otel.LoggerProvider.withSinks resource [asyncSink, directSink]
    (Otel.Clock.fixed 55)
  let logger := provider.logger scope
  try
    Otel.Logger.info logger (Otel.Value.string "queued")
    let directNow := lsc1FlatRecords (← directBatches.get)
    checkEq h "LSC1 direct sink writes synchronously on log before flush"
      ((directNow.map (fun r => (r.severityNumber, r.severityText))),
        (directNow.map (fun r => r.body)))
      ([(9, "INFO")], [Otel.Value.string "queued"])
    checkEq h "LSC1 async sink holds queued record pending before flush"
      ((← asyncBatches.get), (← asyncSink.stats).pendingRecords)
      (([] : List (String × List Otel.LogRecord)), 1)
    let fatalDone ← runBounded
      (Otel.Logger.fatal logger (Otel.Value.string "fatal-now")) 3000
    check h "LSC1 fatal returns within bounded timeout" fatalDone.isSome
    let asyncRecs := lsc1FlatRecords (← asyncBatches.get)
    let directRecs := lsc1FlatRecords (← directBatches.get)
    checkEq h "LSC1 fatal drains queued async record then writes fatal in order"
      ((asyncRecs.map (fun r => r.body)),
        (asyncRecs.map (fun r => (r.severityNumber, r.severityText))))
      ([Otel.Value.string "queued", Otel.Value.string "fatal-now"],
        [(9, "INFO"), (21, "FATAL")])
    checkEq h "LSC1 fatal direct writer sees earlier direct record then fatal in order"
      ((directRecs.map (fun r => r.body)),
        (directRecs.map (fun r => (r.severityNumber, r.severityText))))
      ([Otel.Value.string "queued", Otel.Value.string "fatal-now"],
        [(9, "INFO"), (21, "FATAL")])
    let stats ← Otel.Logger.sinkStats logger
    checkEq h "LSC1 fatal stats match accepted and exported records with zero pending"
      (stats.map (fun e =>
        (e.1, e.2.accepted, e.2.exportedRecords, e.2.pendingRecords,
          e.2.inFlightRecords)))
      [("lsc1-fatal-async", 2, 2, 0, 0), ("lsc1-fatal-direct", 2, 2, 0, 0)]
  finally
    let _ ← runBounded (Otel.Logger.shutdown logger) 3000
    pure ()

private def checkLsc1FlushAndLifecycle (h : Harness) : IO Unit := do
  let flushBatches ← IO.mkRef ([] : List (String × List Otel.LogRecord))
  let flushSink ← Otel.LogSink.create "lsc1-flush-async"
    (delivery := .async (capacity := 8) (batchSize := 16) (batchDelayMillis := 5000))
    (write := lsc1BatchWriter "flush-format" flushBatches)
    (clock := Otel.Clock.fixed 0)
  let flushProvider := Otel.LoggerProvider.withSinks {} [flushSink]
    (Otel.Clock.fixed 60)
  let flushLogger := flushProvider.logger { name := "lsc1-flush-scope" }
  try
    Otel.Logger.info flushLogger (Otel.Value.string "flush-pending")
    checkEq h "LSC1 async record remains pending before Logger.flush"
      ((← flushBatches.get), (← flushSink.stats).pendingRecords)
      (([] : List (String × List Otel.LogRecord)), 1)
    let flushed ← runBounded (Otel.Logger.flush flushLogger) 3000
    check h "LSC1 Logger.flush completes within bounded timeout" flushed.isSome
    let recs := lsc1FlatRecords (← flushBatches.get)
    checkEq h "LSC1 Logger.flush delivers pending async record without fatal entry"
      ((recs.map (fun r => r.body)),
        (recs.map (fun r => (r.severityNumber, r.severityText))))
      ([Otel.Value.string "flush-pending"], [(9, "INFO")])
    let st ← flushSink.stats
    checkEq h "LSC1 Logger.flush drains pending stats"
      (st.accepted, st.exportedRecords, st.pendingRecords) (1, 1, 0)
  finally
    let _ ← runBounded (Otel.Logger.shutdown flushLogger) 3000
    pure ()

  let asyncBatches ← IO.mkRef ([] : List (String × List Otel.LogRecord))
  let directBatches ← IO.mkRef ([] : List (String × List Otel.LogRecord))
  let asyncSink ← Otel.LogSink.create "lsc1-lifecycle-async"
    (delivery := .async (capacity := 8) (batchSize := 16) (batchDelayMillis := 5000))
    (write := lsc1BatchWriter "lifecycle-async" asyncBatches)
    (clock := Otel.Clock.fixed 0)
  let directSink ← Otel.LogSink.create "lsc1-lifecycle-direct" (delivery := .direct)
    (write := lsc1BatchWriter "lifecycle-direct" directBatches)
  let provider := Otel.LoggerProvider.withSinks
    { attributes := [("service.name", Otel.Value.string "lsc1-life-svc")] }
    [asyncSink, directSink] (Otel.Clock.fixed 70)
  let logger := provider.logger { name := "lsc1-life-scope" }
  let dynamic := Otel.Logger.dynamicWith (pure (some logger))
  try
    let initialDynamic ← Otel.Logger.sinkStats dynamic
    let initialStatic ← Otel.Logger.sinkStats logger
    checkEq h "LSC1 dynamicWith resolves same sink names, order and stats as static logger"
      initialDynamic initialStatic
    checkEq h "LSC1 sinkStats preserves configured sink names and order"
      (initialDynamic.map (·.1)) ["lsc1-lifecycle-async", "lsc1-lifecycle-direct"]
    Otel.Logger.info dynamic (Otel.Value.string "drained-at-shutdown")
    checkEq h "LSC1 shutdown test holds async pending while direct wrote synchronously"
      ((← asyncBatches.get),
        (lsc1FlatRecords (← directBatches.get)).map (fun r => r.body))
      (([] : List (String × List Otel.LogRecord)),
        [Otel.Value.string "drained-at-shutdown"])
    let dynamicBefore ← Otel.Logger.sinkStats dynamic
    let staticBefore ← Otel.Logger.sinkStats logger
    checkEq h "LSC1 dynamic resolution reports same live stats as static logger"
      dynamicBefore staticBefore
    let firstShutdown ← runBounded (Otel.Logger.shutdown dynamic) 3000
    check h "LSC1 Logger.shutdown completes within bounded timeout" firstShutdown.isSome
    let afterFirst ← Otel.Logger.sinkStats dynamic
    checkEq h "LSC1 shutdown drains pending async record to writer"
      ((lsc1FlatRecords (← asyncBatches.get)).map (fun r => r.body))
      [Otel.Value.string "drained-at-shutdown"]
    checkEq h "LSC1 shutdown marks lifecycle flags and drains pending counters"
      (afterFirst.map (fun e =>
        (e.1, e.2.accepted, e.2.exportedRecords, e.2.pendingRecords,
          e.2.shutdownRequested, e.2.stopped)))
      [("lsc1-lifecycle-async", 1, 1, 0, true, true),
        ("lsc1-lifecycle-direct", 1, 1, 0, true, true)]
    let secondShutdown ← runBounded (Otel.Logger.shutdown dynamic) 3000
    check h "LSC1 repeated shutdown completes idempotently within timeout"
      secondShutdown.isSome
    let afterSecond ← Otel.Logger.sinkStats dynamic
    checkEq h "LSC1 repeated shutdown leaves stats unchanged" afterSecond afterFirst
    let flushAfterShutdown ← runBounded (Otel.Logger.flush dynamic) 3000
    check h "LSC1 flush after shutdown returns idempotently" flushAfterShutdown.isSome
    let asyncBeforeDrop := ← asyncBatches.get
    let directBeforeDrop := ← directBatches.get
    Otel.Logger.info dynamic (Otel.Value.string "after-shutdown")
    let afterDrop ← Otel.Logger.sinkStats dynamic
    checkEq h "LSC1 post-shutdown emit increments shutdownDrops on every sink only"
      (afterDrop.map (fun e => (e.1, e.2.shutdownDrops, e.2.accepted)))
      [("lsc1-lifecycle-async", 1, 1), ("lsc1-lifecycle-direct", 1, 1)]
    checkEq h "LSC1 post-shutdown emit never reaches async writer"
      (← asyncBatches.get) asyncBeforeDrop
    checkEq h "LSC1 post-shutdown emit never reaches direct writer"
      (← directBatches.get) directBeforeDrop
  finally
    let _ ← runBounded (Otel.Logger.shutdown dynamic) 3000
    pure ()

private def checkConcurrentLogging (h : Harness) : IO Unit := do
  let batches ← IO.mkRef ([] : List (List Otel.LogRecord))
  let exporter : Otel.LogExporter := {
    name := "concurrent-logs"
    «export» := fun batch => do
      batches.modify (· ++ [batch])
      pure (Except.ok ())
  }
  let queue ← Otel.ExportQueue.create .logs exporter
    { capacity := 1024, batchSize := 4, batchDelayMillis := 0 } (clock := Otel.Clock.fixed 42)
  let resource : Otel.Resource :=
    { attributes := [("service.name", Otel.Value.string "concurrent-svc")] }
  let scope : Otel.Scope := { name := "concurrent-scope", version := "1.0" }
  let provider := Otel.LoggerProvider.new resource queue (Otel.Clock.fixed 42)
  let logger := provider.logger scope
  try
    let producers ← (List.range 4).mapM fun p =>
      IO.asTask (do
        for j in List.range 25 do
          let seq := p * 25 + j
          let body := Otel.Value.string s!"task-{p}-item-{j}"
          let attrs : Otel.Attributes := [
            ("producer", Otel.Value.int (Int.ofNat p)),
            ("item", Otel.Value.int (Int.ofNat j)),
            ("seq", Otel.Value.int (Int.ofNat seq))
          ]
          Otel.Logger.info logger body attrs
            (timeUnixNano := some seq) (observedTimeUnixNano := some seq)
        pure true)
    let results ← producers.mapM (fun t => awaitTask t 5000)
    let allProduced := results.all (fun r =>
      match r with
      | some (Except.ok true) => true
      | _ => false)
    check h "LOG6 every concurrent producer completed its 25 logs" allProduced
    let flushed ← runBounded queue.flush 5000
    check h "LOG6 flush completes after producers join" flushed.isSome
    let stopped ← runBounded queue.shutdown 5000
    check h "LOG6 shutdown completes after producers join" stopped.isSome
    let st ← queue.stats
    checkEq h "LOG6 accepted count matches produced records" st.accepted 100
    checkEq h "LOG6 exported count matches accepted records" st.exportedRecords 100
    checkEq h "LOG6 no overflow drops" st.overflowDrops 0
    checkEq h "LOG6 no shutdown drops" st.shutdownDrops 0
    checkEq h "LOG6 no failed records" st.failedRecords 0
    let bs ← batches.get
    let flat := bs.flatten
    checkEq h "LOG6 exported record count is 100" flat.length 100
    checkEq h "LOG6 exported records are distinct" flat.eraseDups.length 100
    let mut allExpected := true
    for p in List.range 4 do
      for j in List.range 25 do
        let seq := p * 25 + j
        let body := Otel.Value.string s!"task-{p}-item-{j}"
        let attrs : Otel.Attributes := [
          ("producer", Otel.Value.int (Int.ofNat p)),
          ("item", Otel.Value.int (Int.ofNat j)),
          ("seq", Otel.Value.int (Int.ofNat seq))
        ]
        let matched := flat.filter (fun r => r.body == body)
        match matched with
        | [r] =>
            if r.attributes != attrs || r.timeUnixNano != seq ||
                r.observedTimeUnixNano != seq then
              allExpected := false
        | _ => allExpected := false
    check h "LOG6 every expected body appears once with its own attributes" allExpected
  finally
    shutdownBounded queue

private def checkBlockedLogging (h : Harness) : IO Unit := do
  let started ← IO.Promise.new
  let release ← IO.Promise.new
  let batches ← IO.mkRef ([] : List (List Otel.LogRecord))
  let exporter : Otel.LogExporter := {
    name := "blocked-logs"
    «export» := fun batch => do
      batches.modify (· ++ [batch])
      started.resolve ()
      let _ ← IO.wait release.result?
      pure (Except.ok ())
  }
  let queue ← Otel.ExportQueue.create .logs exporter
    { capacity := 8, batchSize := 1, batchDelayMillis := 0 } (clock := Otel.Clock.fixed 777)
  let resource : Otel.Resource := {
    attributes := [
      ("service.name", Otel.Value.string "blocked-svc"),
      ("deployment.environment", Otel.Value.string "test")
    ]
  }
  let scope : Otel.Scope := { name := "blocked-scope", version := "2.0" }
  let provider := Otel.LoggerProvider.new resource queue (Otel.Clock.fixed 777)
  let logger := provider.logger scope
  let recordFor (seq : Nat) (bodyText : String) : Otel.LogRecord := {
    timeUnixNano := 777
    observedTimeUnixNano := 777
    severityNumber := 9
    severityText := "INFO"
    body := Otel.Value.string bodyText
    attributes := [("seq", Otel.Value.int (Int.ofNat seq))]
    spanContext := none
    resource := resource
    scope := scope
  }
  try
    Otel.Logger.info logger (Otel.Value.string "first")
      [("seq", Otel.Value.int 1)]
    let startedOk ← promiseResolved started 3000
    check h "LOG7 worker entered the blocked exporter" startedOk
    if startedOk then
      let pendingLogs : List (Nat × String) :=
        [(2, "second"), (3, "third"), (4, "fourth"), (5, "fifth")]
      let mut loggedQuickly := true
      for entry in pendingLogs do
        let seq := entry.1
        let bodyText := entry.2
        let res ← runBounded
          (Otel.Logger.info logger (Otel.Value.string bodyText)
            [("seq", Otel.Value.int (Int.ofNat seq))]) 3000
        if res.isNone then loggedQuickly := false
      check h "LOG7 logging while worker is blocked returns within timeout" loggedQuickly
      let st ← queue.stats
      checkEq h "LOG7 blocked batch is tracked in flight" st.inFlightRecords 1
      checkEq h "LOG7 queued records remain pending" st.pendingRecords 4
      checkEq h "LOG7 accepted count includes every log" st.accepted 5
      checkEq h "LOG7 no overflow occurred" st.overflowDrops 0
      release.resolve ()
      let flushed ← runBounded queue.flush 3000
      check h "LOG7 flush completes after release" flushed.isSome
      let stopped ← runBounded queue.shutdown 3000
      check h "LOG7 shutdown completes after release" stopped.isSome
      let records ← batches.get
      checkEq h "LOG7 exporter received records in order with expected contents"
        records.flatten
        [recordFor 1 "first", recordFor 2 "second", recordFor 3 "third",
          recordFor 4 "fourth", recordFor 5 "fifth"]
      let stFinal ← queue.stats
      checkEq h "LOG7 accepted records all exported" stFinal.exportedRecords 5
      checkEq h "LOG7 in-flight records drained" stFinal.inFlightRecords 0
      checkEq h "LOG7 pending records drained" stFinal.pendingRecords 0
  finally
    finishQueue release queue

def checkLog (h : Harness) : IO Unit := do
  checkSeverityMapping h
  checkStructuredRecord h
  checkTimestamps h
  checkSpanContext h
  checkNoop h
  checkConcurrentLogging h
  checkBlockedLogging h
  checkSinkFanout h
  checkSinkFiltering h
  checkSinkFailureIsolation h
  checkSinkSyncAndFlush h
  checkSinkShutdownAndStats h
  checkLsc1FanoutFiltering h
  checkLsc1NoWorkFiltering h
  checkLsc1FailureIsolation h
  checkLsc1DropStats h
  checkLsc1FatalSync h
  checkLsc1FlushAndLifecycle h

end OtelTest
