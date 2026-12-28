import OtelTest.Foundation
import Otel
import Otel.Install
import Lean.Data.Json

namespace OtelTest

private def trimStr (s : String) : String :=
  (s.trimAscii).toString

private def jObj? (j : Lean.Json) (k : String) : Option Lean.Json :=
  match j.getObjVal? k with
  | .ok v => some v
  | .error _ => none

private def jStr? (j : Lean.Json) : Option String :=
  match j.getStr? with
  | .ok s => some s
  | .error _ => none

private def parseObj? (s : String) : Option Lean.Json :=
  match Lean.Json.parse s with
  | .ok j => some j
  | .error _ => none

private def fieldStr? (j : Lean.Json) (k : String) : Option String :=
  (jObj? j k).bind jStr?

private def countingClock (known : Nat) : IO (Otel.Clock × IO.Ref Nat) := do
  let reads ← IO.mkRef (0 : Nat)
  let clock : Otel.Clock := {
    nowUnixNanos := do
      reads.modify (fun n => n + 1)
      pure known
    monoNanos := pure 0
  }
  pure (clock, reads)

private def logAllSeverities (logger : Otel.Logger) : IO Unit := do
  Otel.Logger.log logger .info (Otel.Value.string "log")
  Otel.Logger.trace logger (Otel.Value.string "trace")
  Otel.Logger.debug logger (Otel.Value.string "debug")
  Otel.Logger.info logger (Otel.Value.string "info")
  Otel.Logger.warn logger (Otel.Value.string "warn")
  Otel.Logger.error logger (Otel.Value.string "error")
  Otel.Logger.fatal logger (Otel.Value.string "fatal")

private def countingQueue (enqueues : IO.Ref Nat) : Otel.ExportQueue Otel.LogRecord :=
  { enqueue := fun _ => do
      enqueues.modify (fun n => n + 1)
      pure true
    flush := pure ()
    shutdown := pure ()
    stats := pure ({} : Otel.ExportQueueStats) }

private structure Probe where
  telemetry : Otel.Telemetry
  spanStarts : IO.Ref Nat
  logEnqueues : IO.Ref Nat
  meterFactories : IO.Ref Nat
  metricRecords : IO.Ref Nat

private def mkProbe : IO Probe := do
  let spanStarts ← IO.mkRef (0 : Nat)
  let logEnqueues ← IO.mkRef (0 : Nat)
  let meterFactories ← IO.mkRef (0 : Nat)
  let metricRecords ← IO.mkRef (0 : Nat)
  let tracer : Otel.Tracer :=
    { isInert := false
      startSpanImpl := fun _ _ _ _ _ => do
        spanStarts.modify (fun n => n + 1)
        pure Otel.Span.inert }
  let logger : Otel.Logger :=
    { scope := { name := "probe-logger" }
      resource := {}
      clock := Otel.Clock.fixed 0
      queue := some (countingQueue logEnqueues) }
  let counter : Otel.Counter :=
    { record := fun _ _ => metricRecords.modify (fun n => n + 1) }
  let meter : Otel.Meter :=
    { scope := { name := "probe-meter" }
      counter := fun _ _ => do
        meterFactories.modify (fun n => n + 1)
        pure counter
      upDownCounter := fun _ _ => do
        meterFactories.modify (fun n => n + 1)
        pure Otel.UpDownCounter.inert
      gauge := fun _ _ => do
        meterFactories.modify (fun n => n + 1)
        pure Otel.Gauge.inert
      histogram := fun _ _ => do
        meterFactories.modify (fun n => n + 1)
        pure Otel.Histogram.inert }
  pure
    { telemetry := { tracer := tracer, logger := logger, meter := meter }
      spanStarts := spanStarts
      logEnqueues := logEnqueues
      meterFactories := meterFactories
      metricRecords := metricRecords }

private def checkS1Direct (h : Harness) : IO Unit := do
  let probe ← mkProbe
  Otel.Global.clearTelemetry
  try
    let capturedTelemetry := Otel.Global.telemetry
    let capturedTracer := Otel.Global.tracer
    let capturedLogger := Otel.Global.logger
    let capturedMeter := Otel.Global.meter
    check h "S1 slot starts empty before setTelemetry"
      (← Otel.Global.currentTelemetry).isNone
    let beforeSpan ← capturedTelemetry.tracer.startSpan "before-set"
    check h "S1 pre-set captured telemetry span is non-recording"
      (!beforeSpan.isRecording)
    checkEq h "S1 pre-set captured telemetry span context is invalid"
      beforeSpan.context Otel.SpanContext.invalid
    Otel.Logger.info capturedTelemetry.logger (Otel.Value.string "before-set-log")
    let beforeCounter ← capturedTelemetry.meter.counter "before-set-counter" {}
    beforeCounter.addInt 1
    checkEq h "S1 pre-set captured handles perform no probe work"
      ((← probe.spanStarts.get) + (← probe.logEnqueues.get) +
        (← probe.meterFactories.get) + (← probe.metricRecords.get)) 0

    let _ ← Otel.Global.setTelemetry probe.telemetry
    check h "S1 currentTelemetry is some after setTelemetry"
      (← Otel.Global.currentTelemetry).isSome
    let _ ← capturedTelemetry.tracer.startSpan "captured-telemetry"
    let _ ← capturedTracer.startSpan "captured-tracer"
    checkEq h "S1 captured tracer values resolve the slot after setTelemetry"
      (← probe.spanStarts.get) 2
    Otel.Logger.info capturedTelemetry.logger
      (Otel.Value.string "captured-telemetry-log")
    Otel.Logger.info capturedLogger (Otel.Value.string "captured-logger-log")
    checkEq h "S1 captured logger values enqueue through the slot after setTelemetry"
      (← probe.logEnqueues.get) 2
    let telemetryCounter ← capturedTelemetry.meter.counter "captured-telemetry-counter" {}
    telemetryCounter.addInt 1
    let meterCounter ← capturedMeter.counter "captured-meter-counter" {}
    meterCounter.addInt 2
    checkEq h "S1 captured meter values resolve instruments from the slot after setTelemetry"
      (← probe.meterFactories.get) 2
    checkEq h "S1 captured meter instruments record into the slot after setTelemetry"
      (← probe.metricRecords.get) 2

    Otel.Global.clearTelemetry
    check h "S1 clearTelemetry clears the slot"
      (← Otel.Global.currentTelemetry).isNone
    let afterClear ← capturedTelemetry.tracer.startSpan "after-clear"
    check h "S1 captured tracer handle is inert after clearTelemetry"
      (!afterClear.isRecording)
    checkEq h "S1 captured tracer handle context returns invalid after clearTelemetry"
      afterClear.context Otel.SpanContext.invalid
    Otel.Logger.info capturedLogger (Otel.Value.string "after-clear-log")
    let afterCounter ← capturedMeter.counter "after-clear-counter" {}
    afterCounter.addInt 1
    checkEq h "S1 captured handles perform no probe work after clearTelemetry"
      ((← probe.spanStarts.get) + (← probe.logEnqueues.get) +
        (← probe.meterFactories.get) + (← probe.metricRecords.get)) 8
  finally
    Otel.Global.clearTelemetry

private def checkS2 (h : Harness) : IO Unit := do
  let probeA ← mkProbe
  let probeB ← mkProbe
  Otel.Global.clearTelemetry
  try
    let _ ← Otel.Global.setTelemetry probeA.telemetry
    check h "S2 setTelemetry populates the global slot"
      (← Otel.Global.currentTelemetry).isSome

    let _ ← Otel.Global.tracer.startSpan "global-span"
    checkEq h "S2 dynamic tracer resolves installed slot probe"
      (← probeA.spanStarts.get) 1
    checkEq h "S2 dynamic tracer leaves explicit probe B untouched"
      (← probeB.spanStarts.get) 0
    Otel.Logger.info Otel.Global.logger (Otel.Value.string "global-log")
    checkEq h "S2 dynamic logger enqueues through slot probe"
      (← probeA.logEnqueues.get) 1
    checkEq h "S2 dynamic logger leaves probe B untouched"
      (← probeB.logEnqueues.get) 0
    let globalCounter ← Otel.Global.meter.counter "global-counter" {}
    globalCounter.addInt 1
    checkEq h "S2 dynamic meter creates instrument through slot probe"
      (← probeA.meterFactories.get) 1
    checkEq h "S2 dynamic meter records through slot probe"
      (← probeA.metricRecords.get) 1
    checkEq h "S2 dynamic meter leaves probe B untouched"
      ((← probeB.meterFactories.get) + (← probeB.metricRecords.get)) 0

    let _ ← probeB.telemetry.tracer.startSpan "explicit-b-span"
    checkEq h "S2 explicit tracer uses only its own callback"
      (← probeB.spanStarts.get) 1
    checkEq h "S2 explicit tracer leaves global probe A unchanged"
      (← probeA.spanStarts.get) 1
    Otel.Logger.info probeB.telemetry.logger (Otel.Value.string "explicit-b-log")
    checkEq h "S2 explicit logger enqueues exactly one record on its own queue"
      (← probeB.logEnqueues.get) 1
    checkEq h "S2 explicit logger leaves global probe A queue unchanged"
      (← probeA.logEnqueues.get) 1
    let bCounter ← probeB.telemetry.meter.counter "explicit-b-counter" {}
    bCounter.addInt 1
    checkEq h "S2 explicit meter records on its own meter"
      (← probeB.metricRecords.get) 1
    checkEq h "S2 explicit metric leaves global probe A records unchanged"
      (← probeA.metricRecords.get) 1

    Otel.Global.clearTelemetry
    check h "S2 clearTelemetry empties the slot"
      (← Otel.Global.currentTelemetry).isNone
    let afterClearSpan ← Otel.Global.tracer.startSpan "after-clear"
    check h "S2 cleared slot dynamic tracer returns non-recording span"
      (!afterClearSpan.isRecording)
    checkEq h "S2 cleared slot dynamic tracer returns invalid context"
      afterClearSpan.context Otel.SpanContext.invalid
    Otel.Logger.info Otel.Global.logger (Otel.Value.string "after-clear-log")
    let afterCounter ← Otel.Global.meter.counter "after-clear-counter" {}
    afterCounter.addInt 1
    checkEq h "S2 cleared slot dynamic tracer and logger do not touch probe A"
      ((← probeA.spanStarts.get) + (← probeA.logEnqueues.get)) 2
    checkEq h "S2 cleared slot dynamic meter does not touch probe A"
      ((← probeA.meterFactories.get) + (← probeA.metricRecords.get)) 2
  finally
    Otel.Global.clearTelemetry

private def checkS1Install (h : Harness) : IO Unit := do
  let console ← IO.mkRef ([] : List String)
  let warns ← IO.mkRef ([] : List String)
  Otel.Global.clearTelemetry
  try
    check h "S1 slot starts empty before install"
      (← Otel.Global.currentTelemetry).isNone
    let capturedTelemetry := Otel.Global.telemetry
    let capturedTracer := Otel.Global.tracer
    let capturedLogger := Otel.Global.logger
    let preSpan ← capturedTelemetry.tracer.startSpan "s1-pre-install"
    check h "S1 pre-install captured span is non-recording"
      (!preSpan.isRecording)
    checkEq h "S1 pre-install captured span context is invalid"
      preSpan.context Otel.SpanContext.invalid
    Otel.Logger.info capturedLogger (Otel.Value.string "s1-pre-install-log")
    checkEq h "S1 pre-install captured log writes no console output"
      (← console.get) ([] : List String)

    let parsed := Otel.Config.parse
      [ ("OTEL_TRACES_EXPORTER", "console")
      , ("OTEL_LOGS_EXPORTER", "console")
      , ("OTEL_METRICS_EXPORTER", "none")
      , ("OTEL_CONSOLE_FORMAT", "flat")
      , ("OTEL_BSP_SCHEDULE_DELAY", "0")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let options : Otel.Install.Options :=
      { clock := Otel.Clock.fixed 1700000000000000000
        consoleWrite := fun line => console.modify (· ++ [line])
        warn := fun message => warns.modify (· ++ [message]) }
    let bundle ← Otel.Install.install parsed.config options
    try
      check h "S1 install populates global slot"
        (← Otel.Global.currentTelemetry).isSome
      checkEq h "S1 install activates traces and logs"
        bundle.activeSignals [Otel.Signal.traces, Otel.Signal.logs]
      let lateSpan ← capturedTracer.startSpan "s1-late-bound-span"
      lateSpan.endSpan
      Otel.Logger.info capturedTelemetry.logger
        (Otel.Value.string "s1-late-bound-log")
      bundle.flush
      let lines ← console.get
      checkEq h "S1 late-bound export writes exactly two flat console rows"
        lines.length 2
      let rows := lines.filterMap fun line =>
        let trimmed := trimStr line
        if trimmed.isEmpty then none else some (parseObj? trimmed)
      checkEq h "S1 late-bound flat console rows all parse as JSON" true
        (rows.length == 2 && rows.all (fun row => row.isSome))
      let parsedRows := rows.filterMap id
      let traceRow := parsedRows.find?
        (fun j => fieldStr? j "signal" == some "trace")
      let logRow := parsedRows.find?
        (fun j => fieldStr? j "signal" == some "log")
      checkEq h "S1 late-bound span row name matches captured span"
        (traceRow.bind fun j => fieldStr? j "name")
        (some "s1-late-bound-span")
      checkEq h "S1 late-bound log row body matches captured log"
        (logRow.bind fun j => fieldStr? j "body")
        (some "s1-late-bound-log")
      bundle.shutdown
      check h "S1 install shutdown clears global slot"
        (← Otel.Global.currentTelemetry).isNone
    finally
      bundle.shutdown
  finally
    Otel.Global.clearTelemetry

private def checkS3 (h : Harness) : IO Unit := do
  let console ← IO.mkRef ([] : List String)
  let warns ← IO.mkRef ([] : List String)
  Otel.Global.clearTelemetry
  try
    let capturedMeter := Otel.Global.meter
    let early ← capturedMeter.counter "early" {}
    early.addInt 1
    checkEq h "S3 early inert instrument created in empty slot writes no console output"
      (← console.get) ([] : List String)
    let parsed := Otel.Config.parse
      [ ("OTEL_TRACES_EXPORTER", "none")
      , ("OTEL_LOGS_EXPORTER", "none")
      , ("OTEL_METRICS_EXPORTER", "console")
      , ("OTEL_CONSOLE_FORMAT", "flat")
      , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]
    let options : Otel.Install.Options :=
      { clock := Otel.Clock.fixed 1700000000000000000
        consoleWrite := fun line => console.modify (· ++ [line])
        warn := fun message => warns.modify (· ++ [message]) }
    let bundle ← Otel.Install.install parsed.config options
    try
      checkEq h "S3 real install activates the metrics signal"
        bundle.activeSignals [Otel.Signal.metrics]
      check h "S3 real install populates global slot"
        (← Otel.Global.currentTelemetry).isSome
      early.addInt 1
      bundle.flush
      checkEq h "S3 early instrument stays inert after provider installation"
        (← console.get) ([] : List String)
      let late ← capturedMeter.counter "late" {}
      late.addInt 2
      bundle.flush
      let lines ← console.get
      checkEq h "S3 post-install instrument writes exactly one late metric row"
        lines.length 1
      match lines with
      | [line] =>
          match parseObj? (trimStr line) with
          | none => check h "S3 late metric row parses as JSON" false "parse failed"
          | some j =>
              checkEq h "S3 late metric row signal binds to metric"
                (fieldStr? j "signal") (some "metric")
              checkEq h "S3 late metric row metric_kind binds to sum"
                (fieldStr? j "metric_kind") (some "sum")
              checkEq h "S3 late metric row name binds to late instrument"
                (fieldStr? j "name") (some "late")
              checkEq h "S3 late metric row value binds to recorded total"
                (fieldStr? j "value") (some "2")
              check h "S3 late metric row contains no early point"
                (fieldStr? j "name" != some "early")
      | _ => pure ()
    finally
      bundle.shutdown
  finally
    Otel.Global.clearTelemetry

private def checkS4 (h : Harness) : IO Unit := do
  let (noopClock, noopReads) ← countingClock 1234
  let noopLogger : Otel.Logger := { Otel.Logger.noop with clock := noopClock }
  check h "S4 explicit Logger.noop has no queue" noopLogger.queue.isNone
  logAllSeverities noopLogger
  checkEq h "S4 explicit Logger.noop performs zero clock reads across severities"
    (← noopReads.get) 0

  let probe ← mkProbe
  Otel.Global.clearTelemetry
  try
    let _ ← Otel.Global.setTelemetry probe.telemetry
    let _ ← Otel.Tracer.inert.startSpan "explicit-inert-span"
    checkEq h "S4 explicit inert tracer does not fall back to installed slot"
      (← probe.spanStarts.get) 0
    let (explicitClock, explicitReads) ← countingClock 4321
    let explicitNoop : Otel.Logger := { Otel.Logger.noop with clock := explicitClock }
    logAllSeverities explicitNoop
    checkEq h "S4 explicit noop logger performs zero clock reads with slot populated"
      (← explicitReads.get) 0
    checkEq h "S4 explicit noop logger does not enqueue through installed slot"
      (← probe.logEnqueues.get) 0
    let inertCounter ← Otel.Meter.inert.counter "explicit-inert-counter" {}
    inertCounter.addInt 1
    let inertUpDown ← Otel.Meter.inert.upDownCounter "explicit-inert-updown" {}
    inertUpDown.addInt 1
    let inertGauge ← Otel.Meter.inert.gauge "explicit-inert-gauge" {}
    inertGauge.recordInt 1
    let inertHistogram ← Otel.Meter.inert.histogram "explicit-inert-histogram" {}
    inertHistogram.record 1.0 []
    checkEq h "S4 explicit inert meter leaves installed slot meter untouched"
      ((← probe.meterFactories.get) + (← probe.metricRecords.get)) 0

    Otel.Global.clearTelemetry
    check h "S4 cleared slot currentTelemetry is none"
      (← Otel.Global.currentTelemetry).isNone
    let dynamicSpan ← Otel.Global.tracer.startSpan "dynamic-empty"
    check h "S4 dynamic tracer with empty slot returns non-recording span"
      (!dynamicSpan.isRecording)
    checkEq h "S4 dynamic tracer with empty slot returns invalid context"
      dynamicSpan.context Otel.SpanContext.invalid
    Otel.Logger.info Otel.Global.logger (Otel.Value.string "dynamic-empty-log")
    let dynamicCounter ← Otel.Global.meter.counter "dynamic-empty-counter" {}
    dynamicCounter.addInt 1
    let dynamicUpDown ← Otel.Global.meter.upDownCounter "dynamic-empty-updown" {}
    dynamicUpDown.addInt 1
    let dynamicGauge ← Otel.Global.meter.gauge "dynamic-empty-gauge" {}
    dynamicGauge.recordInt 1
    let dynamicHistogram ← Otel.Global.meter.histogram "dynamic-empty-histogram" {}
    dynamicHistogram.record 1.0 []
    checkEq h "S4 dynamic handles with empty slot leave probe untouched"
      ((← probe.spanStarts.get) + (← probe.logEnqueues.get) +
        (← probe.meterFactories.get) + (← probe.metricRecords.get)) 0

    let parsedDisabled := Otel.Config.parse [("OTEL_SDK_DISABLED", "true")]
    let warns ← IO.mkRef ([] : List String)
    let disabledOptions : Otel.Install.Options :=
      { warn := fun message => warns.modify (· ++ [message]) }
    let disabledBundle ←
      Otel.Install.installFromParseResult parsedDisabled disabledOptions
    try
      check h "S4 disabled install returns inert bundle" disabledBundle.isInert
      check h "S4 disabled install tracer is inert" disabledBundle.tracer.isInert
      check h "S4 disabled install logger has no queue" disabledBundle.logger.queue.isNone
      let (disabledClock, disabledReads) ← countingClock 777
      let disabledLogger : Otel.Logger := { disabledBundle.logger with clock := disabledClock }
      logAllSeverities disabledLogger
      checkEq h "S4 disabled install logger performs zero clock reads"
        (← disabledReads.get) 0
      let disabledSpan ← disabledBundle.tracer.startSpan "disabled-span"
      check h "S4 disabled install tracer span is non-recording"
        (!disabledSpan.isRecording)
      checkEq h "S4 disabled install tracer span context invalid"
        disabledSpan.context Otel.SpanContext.invalid
      let disabledCounter ← disabledBundle.meter.counter "disabled-counter" {}
      disabledCounter.addInt 1
      checkEq h "S4 disabled install warns sdkDisabled"
        (← warns.get) [Otel.Install.InstallWarning.sdkDisabled.message]
    finally
      disabledBundle.shutdown
  finally
    Otel.Global.clearTelemetry

def checkGlobal (h : Harness) : IO Unit := do
  checkS1Direct h
  checkS1Install h
  checkS2 h
  checkS3 h
  checkS4 h

end OtelTest
