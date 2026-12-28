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

end OtelTest
