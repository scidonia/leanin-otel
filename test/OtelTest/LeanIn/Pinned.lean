import OtelTest.LeanIn.Harness

namespace OtelTest

open Otel
open LeanInHarness

def checkLeanInPinned (h : Harness) : IO Unit := do
  let parentCtx : Otel.SpanContext :=
    { traceId := ⟨0x71, 0x72⟩
      spanId := ⟨0x73⟩
      flags := 1
      traceState := "vendor=abc" }
  let entryLocal := Otel.LeanIn.localWithSpanContext parentCtx
    { requestId := 31, deadline := some 131 }
  let rootExpectedCtx : Otel.SpanContext :=
    { traceId := parentCtx.traceId
      spanId := ⟨0x301⟩
      flags := parentCtx.flags
      traceState := parentCtx.traceState }
  let fixture ← Fixture.new (⟨0x81, 0x82⟩ : Otel.TraceId)
    [ (⟨0x301⟩ : Otel.SpanId), (⟨0x302⟩ : Otel.SpanId), (⟨0x303⟩ : Otel.SpanId) ] 1000

  let rootLocalCell ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let afterRootCell ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let innerSpanCtxCell ← Std.Mutex.new (none : Option Otel.SpanContext)
  let innerLocalCell ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let afterInnerCell ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let caughtCell ← Std.Mutex.new (none : Option String)

  let pinnedBody : LeanIn.Runtime.Pinned Unit := do
    let _ ← Otel.LeanIn.withSpanPinned fixture.tracer "pinned-root"
      (do
        let l ← LeanIn.Task.Async.«local»
        LeanIn.Task.Async.ofIO (setOpt rootLocalCell (some l))
        LeanIn.Task.Async.ofIO (fixture.clock.setUnixNanos 1500)
        pure ())
      (kind := .internal) (attributes := [("root", Otel.Value.string "r")])
    let afterRoot ← LeanIn.Runtime.Pinned.awaitTask LeanIn.Task.Async.«local»
    LeanIn.Runtime.Pinned.liftIO (setOpt afterRootCell (some afterRoot))
    let _ ← Otel.LeanIn.inSpanPinned fixture.tracer "pinned-inner"
      (fun span => do
        let l ← LeanIn.Task.Async.«local»
        LeanIn.Task.Async.ofIO (setOpt innerSpanCtxCell (some span.context))
        LeanIn.Task.Async.ofIO (setOpt innerLocalCell (some l))
        pure ())
      (kind := .client) (attributes := [("inner", Otel.Value.int 1)])
      (parent := some rootExpectedCtx)
    let afterInner ← LeanIn.Runtime.Pinned.awaitTask LeanIn.Task.Async.«local»
    LeanIn.Runtime.Pinned.liftIO (setOpt afterInnerCell (some afterInner))
    let _ ← LeanIn.Runtime.Pinned.handle
      (do
        let _ ← Otel.LeanIn.withSpanPinned fixture.tracer "pinned-fail"
          (LeanIn.Task.Async.ofIO
            (throw (IO.userError "pinned-boom")) : LeanIn.Task.Async Unit)
        pure ())
      (fun err => do
        LeanIn.Runtime.Pinned.liftIO (setOpt caughtCell (some (errorText err)))
        pure ())
    pure ()

  let e ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let settlement ← LeanIn.Runtime.run e do
    let started ← LeanIn.Task.Async.withLocal entryLocal
      (LeanIn.Runtime.Pinned.startOn e 0 pinnedBody)
    match started with
    | .error refusal =>
        pure (match refusal with
          | .noIdentity => "refused:noIdentity"
          | .wrongExecutor => "refused:wrongExecutor"
          | .unregisteredThread => "refused:unregisteredThread"
          | .stoppedLane => "refused:stoppedLane")
    | .ok entry =>
        let s ← LeanIn.Runtime.PinnedEntry.await entry
        match s with
        | .completed () => pure "completed"
        | .failed err => pure ("failed:" ++ errorText err)
        | .cancelled err => pure ("cancelled:" ++ errorText err)
        | .laneStopped => pure "laneStopped"
  checkEq h "LIN6 pinned entry settles completed" settlement "completed"

  let records ← flushAndRecords fixture.exporter fixture.queue
  checkEq h "LIN6 exports root, inner and fail spans once each"
    (records.map (·.name)) ["pinned-root", "pinned-inner", "pinned-fail"]
  let rootSpan? := spanNamed records "pinned-root"
  let innerSpan? := spanNamed records "pinned-inner"
  let failSpan? := spanNamed records "pinned-fail"
  match rootSpan?, innerSpan?, failSpan? with
  | some rootSpan, some innerSpan, some failSpan =>
      let expectedRoot : Otel.SpanData :=
        { ctx := rootExpectedCtx
          name := "pinned-root"
          startUnixNano := 1000
          endUnixNano := 1500
          parentSpanId := some parentCtx.spanId
          kind := .internal
          attributes := [("root", Otel.Value.string "r")] }
      checkEq h "LIN6 root span matches propagated parent and attributes"
        rootSpan expectedRoot
      checkEq h "LIN6 root body observes child Local"
        (localFields ((← readOpt rootLocalCell).getD ({} : LeanIn.Task.Local)))
        (localFields (Otel.LeanIn.localWithSpanContext rootSpan.ctx entryLocal))
      checkEq h "LIN6 pinned Local restores to entryLocal after root"
        (localFields ((← readOpt afterRootCell).getD ({} : LeanIn.Task.Local)))
        (localFields entryLocal)
      checkEq h "LIN6 inner span parent is root span"
        innerSpan.parentSpanId (some rootSpan.ctx.spanId)
      checkEq h "LIN6 inner body observes inner span context"
        (← readOpt innerSpanCtxCell) (some innerSpan.ctx)
      checkEq h "LIN6 inner body observes child Local"
        (localFields ((← readOpt innerLocalCell).getD ({} : LeanIn.Task.Local)))
        (localFields (Otel.LeanIn.localWithSpanContext innerSpan.ctx entryLocal))
      checkEq h "LIN6 pinned Local restores to entryLocal after inner"
        (localFields ((← readOpt afterInnerCell).getD ({} : LeanIn.Task.Local)))
        (localFields entryLocal)
      checkEq h "LIN6 failure rethrows message unchanged"
        (← readOpt caughtCell) (some "pinned-boom")
      checkEq h "LIN6 failure span status is error"
        failSpan.status { code := .error, message := "pinned-boom" }
      checkEq h "LIN6 failure span ends at 1500" failSpan.endUnixNano 1500
      checkEq h "LIN6 failure span records one exception event"
        failSpan.events.length 1
      match failSpan.events with
      | [ev] =>
          checkEq h "LIN6 failure exception event name" ev.name "exception"
          checkEq h "LIN6 failure exception event attributes" ev.attributes
            [ (Otel.Conventions.exceptionType, Otel.Value.string "IO.Error")
            , (Otel.Conventions.exceptionMessage, Otel.Value.string "pinned-boom")
            , (Otel.Conventions.exceptionStacktrace, Otel.Value.string "") ]
      | _ => pure ()
  | _, _, _ =>
      check h "LIN6 named spans present" false "one or more spans missing"

end OtelTest
