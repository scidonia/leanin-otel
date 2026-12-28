import OtelTest.Foundation
import Otel
import Otel.Span
import Otel.Tracer
import Otel.Tracer.Provider
import Otel.Testing

namespace OtelTest

open Otel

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

private def checkLifecycle (h : Harness) : IO Unit := do
  let clock ← Otel.Testing.ManualClock.new 1000 0
  let exporter ← Otel.Testing.InMemoryExporter.new (α := SpanData) "trace-lifecycle"
  let queue ← ExportQueue.create .traces exporter.exporter
    { capacity := 64, batchSize := 1, batchDelayMillis := 0 }
  let traceId : TraceId := ⟨0x0102, 0x0304⟩
  let spanId : SpanId := ⟨0x0506⟩
  let scope : Scope :=
    { name := "trace-scope"
      version := "1.0"
      attributes := [("scope", Value.string "s")] }
  let resource : Resource :=
    { attributes := [("service.name", Value.string "svc")] }
  let provider : TracerProvider :=
    { scope := scope
      resource := resource
      clock := clock.clock
      sampler := .alwaysOn
      exportQueue := some queue
      newTraceId := pure traceId
      newSpanId := pure spanId }
  let tracer := provider.tracer
  clock.setUnixNanos 1000
  let linkCtx : SpanContext :=
    { traceId := ⟨0x11, 0x22⟩
      spanId := ⟨0x33⟩
      flags := 1
      traceState := "vendor=abc" }
  let span ← tracer.startSpan "root-op" none .server
    [("init", Value.string "a")]
    [{ traceId := linkCtx.traceId
       spanId := linkCtx.spanId
       flags := linkCtx.flags
       traceState := linkCtx.traceState
       attributes := [("l0", Value.string "first")] }]
  checkEq h "TR1 root start context" span.context
    ({ traceId := traceId, spanId := spanId, flags := 1, traceState := "" } : SpanContext)
  check h "TR1 root start is recording" span.isRecording
  span.recordAttribute "k" (Value.string "v1")
  span.recordAttribute "k" (Value.string "v2")
  span.recordAttributes [("a2", Value.int 1), ("k", Value.string "v3")]
  clock.setUnixNanos 1500
  span.recordEvent "evt" [("e", Value.bool true)]
  span.recordLink linkCtx [("l1", Value.string "second")]
  span.recordLink SpanContext.invalid [("ignored", Value.bool true)]
  span.updateName "renamed"
  span.setStatus { code := .error, message := "boom" }
  clock.setUnixNanos 1600
  span.recordException "IOError" "failed" "at main" [("extra", Value.int 5)]
  clock.setUnixNanos 2000
  span.endSpan
  span.endSpan
  span.recordAttribute "after" (Value.string "end")
  span.recordAttributes [("after2", Value.string "end")]
  span.recordEvent "after-event" []
  span.recordLink linkCtx []
  span.updateName "after-name"
  span.setStatus { code := .ok }
  span.recordException "X" "Y" "Z" []
  let flushed ← runBounded queue.flush 3000
  check h "TR1 flush completes" flushed.isSome
  let stopped ← runBounded queue.shutdown 3000
  check h "TR1 shutdown completes" stopped.isSome
  let records ← exporter.records
  checkEq h "TR1 exactly one SpanData exported" records.length 1
  let expected : SpanData :=
    { ctx := { traceId := traceId, spanId := spanId, flags := 1, traceState := "" }
      name := "renamed"
      startUnixNano := 1000
      endUnixNano := 2000
      parentSpanId := none
      kind := .server
      attributes :=
        [ ("init", Value.string "a")
        , ("k", Value.string "v1")
        , ("k", Value.string "v2")
        , ("a2", Value.int 1)
        , ("k", Value.string "v3") ]
      events :=
        [ { name := "evt"
            timeUnixNano := 1500
            attributes := [("e", Value.bool true)] }
        , { name := "exception"
            timeUnixNano := 1600
            attributes :=
              [ (Conventions.exceptionType, Value.string "IOError")
              , (Conventions.exceptionMessage, Value.string "failed")
              , (Conventions.exceptionStacktrace, Value.string "at main")
              , ("extra", Value.int 5) ] } ]
      links :=
        [ { traceId := linkCtx.traceId
            spanId := linkCtx.spanId
            flags := linkCtx.flags
            traceState := linkCtx.traceState
            attributes := [("l0", Value.string "first")] }
        , { traceId := linkCtx.traceId
            spanId := linkCtx.spanId
            flags := linkCtx.flags
            traceState := linkCtx.traceState
            attributes := [("l1", Value.string "second")] } ]
      status := { code := .error, message := "boom" }
      resource := resource
      scope := scope }
  checkEq h "TR1 exported SpanData matches all recorded fields" records [expected]
  checkEq h "TR1 queue accepted one record" (← queue.stats).accepted 1

private def checkParentChild (h : Harness) : IO Unit := do
  let exporter ← Otel.Testing.InMemoryExporter.new (α := SpanData) "trace-child"
  let queue ← ExportQueue.create .traces exporter.exporter
    { capacity := 16, batchSize := 1, batchDelayMillis := 0 }
  let parentCtx : SpanContext :=
    { traceId := ⟨0x11, 0x22⟩
      spanId := ⟨0x33⟩
      flags := 0x03
      traceState := "vendor=abc" }
  let childId : SpanId := ⟨0x44⟩
  let traceDraws ← IO.mkRef (0 : Nat)
  let provider : TracerProvider :=
    { clock := Clock.fixed 10
      sampler := .alwaysOn
      exportQueue := some queue
      newTraceId := (do
        traceDraws.modify (· + 1)
        pure (⟨0x99, 0x88⟩ : TraceId))
      newSpanId := pure childId }
  let child ← provider.tracer.startSpan "child" (some parentCtx) .client
  checkEq h "TR2 child inherits trace id" child.context.traceId parentCtx.traceId
  checkEq h "TR2 child inherits trace state" child.context.traceState parentCtx.traceState
  checkEq h "TR2 child inherits flags" child.context.flags parentCtx.flags
  checkEq h "TR2 child draws a new span id" child.context.spanId childId
  check h "TR2 child is sampled" child.context.isSampled
  check h "TR2 child is recording" child.isRecording
  checkEq h "TR2 child does not draw a trace id" (← traceDraws.get) 0
  child.endSpan
  let _ ← runBounded queue.flush 3000
  let stopped ← runBounded queue.shutdown 3000
  check h "TR2 child queue shutdown completes" stopped.isSome
  let records ← exporter.records
  checkEq h "TR2 child exports one span" records.length 1
  checkEq h "TR2 child records parent span id"
    (records.map (·.parentSpanId)) [some parentCtx.spanId]
  checkEq h "TR2 child exports its resolved context"
    (records.map (·.ctx)) [child.context]

  let exporter2 ← Otel.Testing.InMemoryExporter.new (α := SpanData) "trace-root-invalid"
  let queue2 ← ExportQueue.create .traces exporter2.exporter
    { capacity := 16, batchSize := 1, batchDelayMillis := 0 }
  let rootTrace : TraceId := ⟨0x77, 0x66⟩
  let rootSpanId : SpanId := ⟨0x55⟩
  let rootDraws ← IO.mkRef (0 : Nat)
  let provider2 : TracerProvider :=
    { clock := Clock.fixed 20
      sampler := .alwaysOn
      exportQueue := some queue2
      newTraceId := (do
        rootDraws.modify (· + 1)
        pure rootTrace)
      newSpanId := pure rootSpanId }
  let root ← provider2.tracer.startSpan "root-invalid-parent" (some SpanContext.invalid)
  checkEq h "TR2 invalid parent creates fresh trace id" root.context.traceId rootTrace
  checkEq h "TR2 invalid parent creates fresh span id" root.context.spanId rootSpanId
  checkEq h "TR2 invalid parent draws a trace id once" (← rootDraws.get) 1
  check h "TR2 invalid parent span is recording" root.isRecording
  root.endSpan
  let _ ← runBounded queue2.flush 3000
  let stopped2 ← runBounded queue2.shutdown 3000
  check h "TR2 invalid-parent queue shutdown completes" stopped2.isSome
  let records2 ← exporter2.records
  checkEq h "TR2 invalid-parent root exports one span" records2.length 1
  checkEq h "TR2 invalid-parent root has no parent span id"
    (records2.map (·.parentSpanId)) [none]

  let exporter3 ← Otel.Testing.InMemoryExporter.new (α := SpanData) "trace-child-off"
  let queue3 ← ExportQueue.create .traces exporter3.exporter
    { capacity := 16, batchSize := 1, batchDelayMillis := 0 }
  let parentOff : SpanContext :=
    { traceId := ⟨0xAB, 0xCD⟩
      spanId := ⟨0xEF⟩
      flags := 0x00
      traceState := "ts=1" }
  let offTraceDraws ← IO.mkRef (0 : Nat)
  let provider3 : TracerProvider :=
    { clock := Clock.fixed 30
      sampler := .alwaysOn
      exportQueue := some queue3
      newTraceId := (do
        offTraceDraws.modify (· + 1)
        pure (⟨1, 2⟩ : TraceId))
      newSpanId := pure (⟨0x10⟩ : SpanId) }
  let childOff ← provider3.tracer.startSpan "child-off" (some parentOff) .internal
  check h "TR2 child of sampled-out parent is not sampled" (!childOff.context.isSampled)
  check h "TR2 child of sampled-out parent has valid context" childOff.context.isValid
  check h "TR2 child of sampled-out parent is not recording" (!childOff.isRecording)
  checkEq h "TR2 child of sampled-out parent keeps trace id"
    childOff.context.traceId parentOff.traceId
  checkEq h "TR2 child of sampled-out parent keeps trace state"
    childOff.context.traceState parentOff.traceState
  checkEq h "TR2 child of sampled-out parent does not draw trace id"
    (← offTraceDraws.get) 0
  childOff.recordAttribute "ignored" (Value.string "x")
  childOff.endSpan
  let _ ← runBounded queue3.flush 3000
  let stopped3 ← runBounded queue3.shutdown 3000
  check h "TR2 child-off queue shutdown completes" stopped3.isSome
  checkEq h "TR2 child of sampled-out parent never enqueues"
    (← queue3.stats).accepted 0
  checkEq h "TR2 child of sampled-out parent exports nothing"
    (← exporter3.records) ([] : List SpanData)

private def rootRecords (sampler : Sampler) (traceId : TraceId) : IO Bool := do
  let provider : TracerProvider :=
    { clock := Clock.fixed 1
      sampler := sampler
      newTraceId := pure traceId
      newSpanId := pure (⟨1⟩ : SpanId) }
  let span ← provider.tracer.startSpan "root"
  pure span.isRecording

private def checkSamplers (h : Harness) : IO Unit := do
  let exporterOff ← Otel.Testing.InMemoryExporter.new (α := SpanData) "trace-always-off"
  let queueOff ← ExportQueue.create .traces exporterOff.exporter
    { capacity := 8, batchSize := 1, batchDelayMillis := 0 }
  let providerOff : TracerProvider :=
    { clock := Clock.fixed 50
      sampler := .alwaysOff
      exportQueue := some queueOff
      newTraceId := pure (⟨1, 2⟩ : TraceId)
      newSpanId := pure (⟨3⟩ : SpanId) }
  let offSpan ← providerOff.tracer.startSpan "off-root"
  check h "TR3 alwaysOff context is valid" offSpan.context.isValid
  check h "TR3 alwaysOff context is not sampled" (!offSpan.context.isSampled)
  check h "TR3 alwaysOff span is not recording" (!offSpan.isRecording)
  offSpan.endSpan
  let _ ← runBounded queueOff.flush 3000
  let stoppedOff ← runBounded queueOff.shutdown 3000
  check h "TR3 alwaysOff queue shutdown completes" stoppedOff.isSome
  checkEq h "TR3 alwaysOff never enqueues" (← queueOff.stats).accepted 0
  checkEq h "TR3 alwaysOff exports nothing" (← exporterOff.records) ([] : List SpanData)

  let ratioCases : List (Float × TraceId × Bool) :=
    [ (0.5, ⟨1, 0x0000000000000000⟩, true)
    , (0.5, ⟨1, 0x4000000000000000⟩, true)
    , (0.5, ⟨1, 0x8000000000000000⟩, false)
    , (0.5, ⟨1, 0x8000000000000001⟩, false)
    , (0.25, ⟨1, 0x3FFFFFFFFFFFFFFF⟩, true)
    , (0.25, ⟨1, 0x4000000000000000⟩, false)
    , (0.0, ⟨1, 0x0000000000000000⟩, false)
    , (1.0, ⟨1, 0x0000000000000000⟩, true)
    , (-0.5, ⟨1, 0x0000000000000000⟩, false)
    , (1.5, ⟨1, 0x0000000000000000⟩, true)
    , (Float.ofBits 0x7FF8000000000000, ⟨1, 0x0000000000000000⟩, false)
    ]
  for (ratio, traceId, expected) in ratioCases do
    let first ← rootRecords (.traceIdRatio ratio) traceId
    let second ← rootRecords (.traceIdRatio ratio) traceId
    checkEq h s!"TR3 traceIdRatio {ratio} lo={traceId.lo} decision" first expected
    checkEq h s!"TR3 traceIdRatio {ratio} lo={traceId.lo} repeated decision"
      second first
  -- High bits do not affect the low-64-bit decision.
  let highOnly ← rootRecords (.traceIdRatio 0.5) ⟨0xFFFFFFFFFFFFFFFF, 0⟩
  check h "TR3 traceIdRatio depends on low 64 bits only" highOnly

  -- A child inherits the parent decision and is not re-sampled.
  let sampledParent : SpanContext :=
    { traceId := ⟨0x10, 0x20⟩, spanId := ⟨0x30⟩, flags := 1, traceState := "" }
  let providerChildOn : TracerProvider :=
    { clock := Clock.fixed 60
      sampler := .alwaysOff
      newTraceId := pure (⟨0xAA, 0xBB⟩ : TraceId)
      newSpanId := pure (⟨0x40⟩ : SpanId) }
  let childUnderOff ← providerChildOn.tracer.startSpan "child" (some sampledParent)
  check h "TR3 child is not re-sampled under alwaysOff" childUnderOff.isRecording
  check h "TR3 child keeps parent sampled flag under alwaysOff"
    childUnderOff.context.isSampled
  let offParent : SpanContext :=
    { traceId := ⟨0x10, 0x20⟩, spanId := ⟨0x30⟩, flags := 0, traceState := "" }
  let providerChildOff : TracerProvider :=
    { clock := Clock.fixed 60
      sampler := .alwaysOn
      newTraceId := pure (⟨0xAA, 0xBB⟩ : TraceId)
      newSpanId := pure (⟨0x40⟩ : SpanId) }
  let childUnderOn ← providerChildOff.tracer.startSpan "child-off" (some offParent)
  check h "TR3 child of sampled-out parent is not re-sampled under alwaysOn"
    (!childUnderOn.isRecording)
  check h "TR3 child of sampled-out parent keeps sampled flag clear"
    (!childUnderOn.context.isSampled)

  let exporterRatio ← Otel.Testing.InMemoryExporter.new (α := SpanData)
    "trace-ratio"
  let queueRatio ← ExportQueue.create .traces exporterRatio.exporter
    { capacity := 8, batchSize := 1, batchDelayMillis := 0 }
  let providerRatio : TracerProvider :=
    { clock := Clock.fixed 70
      sampler := .traceIdRatio 0.5
      exportQueue := some queueRatio
      newTraceId := pure (⟨1, 0x8000000000000000⟩ : TraceId)
      newSpanId := pure (⟨3⟩ : SpanId) }
  let outSpan ← providerRatio.tracer.startSpan "ratio-out"
  check h "TR3 traceIdRatio boundary is not recording" (!outSpan.isRecording)
  outSpan.endSpan
  let _ ← runBounded queueRatio.flush 3000
  let stoppedRatio ← runBounded queueRatio.shutdown 3000
  check h "TR3 traceIdRatio queue shutdown completes" stoppedRatio.isSome
  checkEq h "TR3 traceIdRatio boundary never enqueues"
    (← queueRatio.stats).accepted 0

private def checkSampledOut (h : Harness) : IO Unit := do
  let exporter ← Otel.Testing.InMemoryExporter.new (α := SpanData) "trace-sampled-out"
  let queue ← ExportQueue.create .traces exporter.exporter
    { capacity := 8, batchSize := 1, batchDelayMillis := 0 }
  let ctx : SpanContext := { traceId := ⟨1, 2⟩, spanId := ⟨3⟩ }
  let provider : TracerProvider :=
    { clock := Clock.fixed 5
      sampler := .alwaysOff
      exportQueue := some queue
      newTraceId := pure ctx.traceId
      newSpanId := pure ctx.spanId }
  let span ← provider.tracer.startSpan "off"
  check h "TR4 sampled-out context is valid" span.context.isValid
  check h "TR4 sampled-out sampled flag is clear" (!span.context.isSampled)
  checkEq h "TR4 sampled-out flags are zero" span.context.flags 0
  checkEq h "TR4 sampled-out keeps trace id" span.context.traceId ctx.traceId
  checkEq h "TR4 sampled-out keeps span id" span.context.spanId ctx.spanId
  check h "TR4 sampled-out span is not recording" (!span.isRecording)
  span.recordAttribute "a" (Value.string "b")
  span.recordEvent "e" []
  span.recordLink ctx []
  span.updateName "n"
  span.setStatus { code := .error }
  span.recordException "t" "m" "s" []
  span.endSpan
  span.endSpan
  let _ ← runBounded queue.flush 3000
  let stopped ← runBounded queue.shutdown 3000
  check h "TR4 sampled-out queue shutdown completes" stopped.isSome
  checkEq h "TR4 sampled-out never enqueues" (← queue.stats).accepted 0
  checkEq h "TR4 sampled-out exports nothing" (← exporter.records) ([] : List SpanData)

  let enqueueCalls ← IO.mkRef (0 : Nat)
  let directQueue : ExportQueue SpanData :=
    { enqueue := fun _ => do
        enqueueCalls.modify (· + 1)
        pure true
      flush := pure ()
      shutdown := pure ()
      stats := pure {} }
  let sampledCtx : SpanContext :=
    { traceId := ⟨9, 8⟩, spanId := ⟨7⟩, flags := 0x03, traceState := "x=1" }
  let direct ← Span.start
    { context := sampledCtx
      name := "direct"
      startUnixNano := 0
      recording := false
      clock := Clock.fixed 99
      exportQueue := some directQueue }
  check h "TR4 direct non-recording handle is not recording" (!direct.isRecording)
  check h "TR4 direct non-recording context is valid" direct.context.isValid
  check h "TR4 direct non-recording clears sampled bit" (!direct.context.isSampled)
  checkEq h "TR4 direct non-recording preserves other flag bits" direct.context.flags 0x02
  direct.recordAttribute "a" (Value.string "b")
  direct.recordEvent "e" []
  direct.endSpan
  checkEq h "TR4 direct non-recording never enqueues" (← enqueueCalls.get) 0

private def checkInert (h : Harness) : IO Unit := do
  let clockCalls ← IO.mkRef (0 : Nat)
  let clock : Clock :=
    { nowUnixNanos := do
        clockCalls.modify (· + 1)
        pure 123
      monoNanos := do
        clockCalls.modify (· + 1)
        pure 456 }
  let traceCalls ← IO.mkRef (0 : Nat)
  let spanCalls ← IO.mkRef (0 : Nat)
  let enqueueCalls ← IO.mkRef (0 : Nat)
  let queue : ExportQueue SpanData :=
    { enqueue := fun _ => do
        enqueueCalls.modify (· + 1)
        pure true
      flush := pure ()
      shutdown := pure ()
      stats := pure {} }
  checkEq h "TR5 Span.inert context is invalid" Span.inert.context SpanContext.invalid
  check h "TR5 Span.inert is not recording" (!Span.inert.isRecording)
  Span.inert.recordAttribute "a" (Value.string "b")
  Span.inert.recordAttributes [("a", Value.string "b")]
  Span.inert.recordEvent "e" []
  Span.inert.recordLink { traceId := ⟨1, 2⟩, spanId := ⟨3⟩ } []
  Span.inert.updateName "n"
  Span.inert.setStatus { code := .error }
  Span.inert.recordException "t" "m" "s" []
  Span.inert.endSpan
  let provider : TracerProvider :=
    { clock := clock
      sampler := .alwaysOff
      exportQueue := some queue
      newTraceId := (do
        traceCalls.modify (· + 1)
        pure (⟨1, 2⟩ : TraceId))
      newSpanId := (do
        spanCalls.modify (· + 1)
        pure (⟨3⟩ : SpanId))
      isInert := true }
  check h "TR5 TracerProvider.inert is marked inert" TracerProvider.inert.isInert
  let inertParent : SpanContext :=
    { traceId := ⟨1, 2⟩, spanId := ⟨3⟩, flags := 3 }
  let span ← provider.tracer.startSpan "inert" (some inertParent) .server
  checkEq h "TR5 inert provider returns Span.inert context"
    span.context SpanContext.invalid
  check h "TR5 inert provider returns non-recording handle" (!span.isRecording)
  span.recordAttribute "a" (Value.string "b")
  span.recordEvent "e" []
  span.recordLink inertParent []
  span.updateName "n"
  span.setStatus { code := .error }
  span.recordException "t" "m" "s" []
  span.endSpan
  let inertSpan ← TracerProvider.inert.tracer.startSpan "inert-default"
  checkEq h "TR5 TracerProvider.inert start returns inert handle"
    inertSpan.context SpanContext.invalid
  inertSpan.endSpan
  checkEq h "TR5 inert contract reads no clock" (← clockCalls.get) 0
  checkEq h "TR5 inert contract draws no trace id" (← traceCalls.get) 0
  checkEq h "TR5 inert contract draws no span id" (← spanCalls.get) 0
  checkEq h "TR5 inert contract never enqueues" (← enqueueCalls.get) 0

private def checkNonBlockingEnqueue (h : Harness) : IO Unit := do
  let started ← IO.Promise.new
  let release ← IO.Promise.new
  let batches ← IO.mkRef ([] : List (List SpanData))
  let exporter : Exporter SpanData :=
    { name := "trace-blocked"
      «export» := fun batch => do
        batches.modify (· ++ [batch])
        started.resolve ()
        let _ ← IO.wait release.result?
        pure (Except.ok ()) }
  let queue ← ExportQueue.create .traces exporter
    { capacity := 8, batchSize := 1, batchDelayMillis := 0 }
  let provider : TracerProvider :=
    { clock := Clock.fixed 100
      sampler := .alwaysOn
      exportQueue := some queue
      newTraceId := pure (⟨1, 2⟩ : TraceId)
      newSpanId := pure (⟨3⟩ : SpanId) }
  let tracer := provider.tracer
  try
    let span1 ← tracer.startSpan "first"
    span1.endSpan
    let startedOk ← promiseResolved started 3000
    check h "TR6 exporter entered on first span" startedOk
    if startedOk then
      let span2 ← tracer.startSpan "second"
      let ended ← runBounded span2.endSpan 3000
      checkEq h "TR6 end returns while exporter is blocked" ended (some ())
      checkEq h "TR6 blocked exporter holds the first record"
        (← queue.stats).inFlightRecords 1
      checkEq h "TR6 second record accepted while blocked"
        (← queue.stats).accepted 2
      span2.endSpan
      checkEq h "TR6 repeated end does not enqueue again"
        (← queue.stats).accepted 2
      release.resolve ()
      let flushed ← runBounded queue.flush 3000
      check h "TR6 flush completes after release" flushed.isSome
      let stopped ← runBounded queue.shutdown 3000
      check h "TR6 shutdown completes after release" stopped.isSome
      checkEq h "TR6 both records exported once"
        (← queue.stats).exportedRecords 2
      checkEq h "TR6 exported span order matches ends"
        ((← batches.get).flatten.map (·.name)) ["first", "second"]
  finally
    release.resolve ()
    let _ ← runBounded queue.shutdown 3000
    pure ()

private def checkConcurrentRecording (h : Harness) : IO Unit := do
  let batches ← IO.mkRef ([] : List (List SpanData))
  let exporter : Exporter SpanData :=
    { name := "trace-concurrent"
      «export» := fun batch => do
        batches.modify (· ++ [batch])
        pure (Except.ok ()) }
  let queue ← ExportQueue.create .traces exporter
    { capacity := 64, batchSize := 1, batchDelayMillis := 0 }
  let provider : TracerProvider :=
    { clock := Clock.fixed 700
      sampler := .alwaysOn
      exportQueue := some queue
      newTraceId := pure (⟨0x10, 0x20⟩ : TraceId)
      newSpanId := pure (⟨0x30⟩ : SpanId) }
  let span ← provider.tracer.startSpan "concurrent"
  try
    let n := 4
    let m := 10
    let tasks ← (List.range n).mapM fun (i : Nat) =>
      IO.asTask (do
        for j in List.range m do
          span.recordAttribute s!"k-{i}-{j}" (Value.int j)
          span.recordEvent s!"e-{i}-{j}"
            [("i", Value.int (Int.ofNat i)), ("j", Value.int j)]
        pure ())
    let results ← tasks.mapM (fun t => awaitTask t 5000)
    let allDone := results.all (fun r =>
      match r with
      | some (Except.ok _) => true
      | _ => false)
    check h "TR7 all recording tasks finish" allDone
    let endTasks ← (List.range 6).mapM fun _ => IO.asTask span.endSpan
    let endResults ← endTasks.mapM (fun t => awaitTask t 5000)
    let allEnded := endResults.all (fun r =>
      match r with
      | some (Except.ok _) => true
      | _ => false)
    check h "TR7 all concurrent end calls finish" allEnded
    span.recordAttribute "after-end" (Value.int 0)
    span.recordEvent "after-end" []
    let flushed ← runBounded queue.flush 5000
    check h "TR7 flush completes" flushed.isSome
    let stopped ← runBounded queue.shutdown 5000
    check h "TR7 shutdown completes" stopped.isSome
    checkEq h "TR7 queue accepted exactly one span" (← queue.stats).accepted 1
    let records := (← batches.get).flatten
    checkEq h "TR7 exactly one span exported" records.length 1
    match records with
    | [data] =>
        checkEq h "TR7 all attributes recorded" data.attributes.length (n * m)
        let attrKeys := data.attributes.map (fun p => p.1)
        let expectedAttr := (List.range n).flatMap fun i =>
          (List.range m).map fun j => s!"k-{i}-{j}"
        check h "TR7 every expected attribute key present"
          (expectedAttr.all (fun k => attrKeys.contains k))
        check h "TR7 no duplicate attribute keys"
          (attrKeys.eraseDups.length == n * m)
        checkEq h "TR7 all events recorded" data.events.length (n * m)
        let eventNames := data.events.map (fun e => e.name)
        let expectedEvents := (List.range n).flatMap fun i =>
          (List.range m).map fun j => s!"e-{i}-{j}"
        check h "TR7 every expected event present"
          (expectedEvents.all (fun e => eventNames.contains e))
    | _ =>
        check h "TR7 concurrent span exported" false
  finally
    let _ ← runBounded queue.shutdown 3000
    pure ()

def checkTrace (h : Harness) : IO Unit := do
  checkLifecycle h
  checkParentChild h
  checkSamplers h
  checkSampledOut h
  checkInert h
  checkNonBlockingEnqueue h
  checkConcurrentRecording h

end OtelTest
