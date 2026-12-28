import OtelTest.LeanIn.Harness

namespace OtelTest

open Otel
open LeanInHarness

private structure AsyncObs where
  firstLocal : Std.Mutex (Option LeanIn.Task.Local)
  scopedLocal : Std.Mutex (Option LeanIn.Task.Local)
  afterScopedLocal : Std.Mutex (Option LeanIn.Task.Local)
  innerSpanCtx : Std.Mutex (Option Otel.SpanContext)
  innerBodyLocal : Std.Mutex (Option LeanIn.Task.Local)
  afterInnerLocal : Std.Mutex (Option LeanIn.Task.Local)
  finalLocal : Std.Mutex (Option LeanIn.Task.Local)

private def AsyncObs.new : IO AsyncObs := do
  pure
    { firstLocal := ← Std.Mutex.new (none : Option LeanIn.Task.Local)
      scopedLocal := ← Std.Mutex.new (none : Option LeanIn.Task.Local)
      afterScopedLocal := ← Std.Mutex.new (none : Option LeanIn.Task.Local)
      innerSpanCtx := ← Std.Mutex.new (none : Option Otel.SpanContext)
      innerBodyLocal := ← Std.Mutex.new (none : Option LeanIn.Task.Local)
      afterInnerLocal := ← Std.Mutex.new (none : Option LeanIn.Task.Local)
      finalLocal := ← Std.Mutex.new (none : Option LeanIn.Task.Local) }

private async def lin3Inner (u : Unit) (push : LeanIn.Task.Item → BaseIO Unit)
    (obs : AsyncObs) : Unit := do
  let l : LeanIn.Task.Local :=
    await (LeanIn.Async.awaitOp push LeanIn.Task.Async.«local»)
  (do setOpt obs.innerBodyLocal (some l))
  return ()

private async def lin3Machine (u : Unit) (push : LeanIn.Task.Item → BaseIO Unit)
    (obs : AsyncObs) (tracer : Otel.Tracer) (clock : Otel.Testing.ManualClock) : String := do
  let first : LeanIn.Task.Local :=
    await (LeanIn.Async.awaitOp push LeanIn.Task.Async.«local»)
  (do setOpt obs.firstLocal (some first))
  let opLocal : LeanIn.Task.Local := { requestId := 99, trace := "child-op" }
  let opScoped : LeanIn.Task.Local :=
    await (LeanIn.Async.awaitOp push
      (LeanIn.Task.Async.withLocal opLocal LeanIn.Task.Async.«local»))
  (do setOpt obs.scopedLocal (some opScoped))
  let afterScoped : LeanIn.Task.Local :=
    await (LeanIn.Async.awaitOp push LeanIn.Task.Async.«local»)
  (do setOpt obs.afterScopedLocal (some afterScoped))
  await (LeanIn.Async.awaitOp push
    (Otel.LeanIn.inSpan tracer "inner"
      (fun span => do
        (do setOpt obs.innerSpanCtx (some span.context))
        (do clock.setUnixNanos 1500)
        let r ← lin3Inner () push obs
        match r with
        | .ok () => pure ()
        | .error e => LeanIn.Task.Async.ofIO (throw e))
      (kind := .client)
      (attributes := [("b", Otel.Value.int 2)])))
  let afterInner : LeanIn.Task.Local :=
    await (LeanIn.Async.awaitOp push LeanIn.Task.Async.«local»)
  (do setOpt obs.afterInnerLocal (some afterInner))
  return "ok"

def checkLeanInAsync (h : Harness) : IO Unit := do
  let parentCtx : Otel.SpanContext :=
    { traceId := ⟨0xB1, 0xB2⟩
      spanId := ⟨0x55⟩
      flags := 1
      traceState := "vendor=abc" }
  let entryLocal := Otel.LeanIn.localWithSpanContext parentCtx
    { requestId := 7, deadline := some 77 }
  let outerCtx : Otel.SpanContext :=
    { traceId := parentCtx.traceId
      spanId := ⟨0x101⟩
      flags := parentCtx.flags
      traceState := parentCtx.traceState }
  let innerCtx : Otel.SpanContext :=
    { traceId := outerCtx.traceId
      spanId := ⟨0x102⟩
      flags := outerCtx.flags
      traceState := outerCtx.traceState }
  let outerLocal := Otel.LeanIn.localWithSpanContext outerCtx entryLocal
  let innerLocal := Otel.LeanIn.localWithSpanContext innerCtx outerLocal
  let opLocal : LeanIn.Task.Local := { requestId := 99, trace := "child-op" }

  let fixture ← Fixture.new (⟨0xA1, 0xA2⟩ : Otel.TraceId)
    [(⟨0x101⟩ : Otel.SpanId), (⟨0x102⟩ : Otel.SpanId), (⟨0x103⟩ : Otel.SpanId)] 1000
  let obs ← AsyncObs.new
  let result ← runMachine entryLocal (fun push => LeanIn.Task.EAsync.ofAsync do
    let v ← Otel.LeanIn.withSpan fixture.tracer "outer" (do
      let r ← lin3Machine () push obs fixture.tracer fixture.clock
      match r with
      | .ok v => pure v
      | .error e => LeanIn.Task.Async.ofIO (throw e))
      (kind := .internal)
      (attributes := [("a", Otel.Value.string "outer")])
    let afterOuter ← LeanIn.Task.Async.«local»
    LeanIn.Task.Async.ofIO (setOpt obs.finalLocal (some afterOuter))
    pure v)
  match result with
  | some (.ok v) =>
      checkEq h "LIN3 outer withSpan result preserved" v "ok"
  | some (.error e) =>
      check h "LIN3 outer withSpan result preserved" false (errorText e)
  | none =>
      check h "LIN3 outer withSpan result preserved" false "machine did not settle"

  checkEq h "LIN3 compiled machine first local is outer child Local"
    (localFields ((← readOpt obs.firstLocal).getD ({} : LeanIn.Task.Local)))
    (localFields outerLocal)
  checkEq h "LIN3 per-op withLocal scopes awaited context"
    (localFields ((← readOpt obs.scopedLocal).getD ({} : LeanIn.Task.Local)))
    (localFields opLocal)
  checkEq h "LIN3 body Local restored after per-op scope"
    (localFields ((← readOpt obs.afterScopedLocal).getD ({} : LeanIn.Task.Local)))
    (localFields outerLocal)
  checkEq h "LIN3 inner body local is inner child Local"
    (localFields ((← readOpt obs.innerBodyLocal).getD ({} : LeanIn.Task.Local)))
    (localFields innerLocal)
  checkEq h "LIN3 inner span context is innerCtx"
    (← readOpt obs.innerSpanCtx) (some innerCtx)
  checkEq h "LIN3 outer continuation sees outer Local after inner returns"
    (localFields ((← readOpt obs.afterInnerLocal).getD ({} : LeanIn.Task.Local)))
    (localFields outerLocal)
  checkEq h "LIN3 enclosing step sees entryLocal after outer returns"
    (localFields ((← readOpt obs.finalLocal).getD ({} : LeanIn.Task.Local)))
    (localFields entryLocal)

  let records ← flushAndRecords fixture.exporter fixture.queue
  checkEq h "LIN3 exports outer and inner once each" records.length 2
  let expectedOuter : Otel.SpanData :=
    { ctx := outerCtx
      name := "outer"
      startUnixNano := 1000
      endUnixNano := 1500
      parentSpanId := some parentCtx.spanId
      kind := .internal
      attributes := [("a", Otel.Value.string "outer")] }
  let expectedInner : Otel.SpanData :=
    { ctx := innerCtx
      name := "inner"
      startUnixNano := 1000
      endUnixNano := 1500
      parentSpanId := some outerCtx.spanId
      kind := .client
      attributes := [("b", Otel.Value.int 2)] }
  match spanNamed records "outer" with
  | some outer => checkEq h "LIN3 outer exported SpanData matches" outer expectedOuter
  | none => check h "LIN3 outer exported SpanData matches" false "outer span missing"
  match spanNamed records "inner" with
  | some inner => checkEq h "LIN3 inner exported SpanData matches" inner expectedInner
  | none => check h "LIN3 inner exported SpanData matches" false "inner span missing"

  let raiseCheck (name : String)
      (task : Otel.Testing.ManualClock → Otel.Tracer → LeanIn.Task.Async Unit) : IO Unit := do
    let f ← Fixture.new (⟨0xA1, 0xA2⟩ : Otel.TraceId) [(⟨0x101⟩ : Otel.SpanId)] 1000
    let cancel ← LeanIn.Task.Cancel.new
    let sink ← Sink.new
    let ctx := LeanIn.Task.Ctx.unbound cancel (Sink.push sink)
    let caughtCell ← IO.mkRef (none : Option IO.Error)
    try
      let _ ← (LeanIn.Task.Async.withLocal entryLocal (task f.clock f.tracer)).step
        (fun _ _ => pure ()) ctx
    catch e =>
      caughtCell.set (some e)
    match ← caughtCell.get with
    | some e => checkEq h s!"LIN3 {name} rethrows IO.Error message" (errorText e) "async-boom"
    | none => check h s!"LIN3 {name} rethrows IO.Error message" false "no throw observed"
    let recs ← flushAndRecords f.exporter f.queue
    checkEq h s!"LIN3 {name} exports one span" recs.length 1
    match recs with
    | [spanData] =>
        checkEq h s!"LIN3 {name} status is error with message"
          spanData.status { code := .error, message := "async-boom" }
        checkEq h s!"LIN3 {name} end time at raise" spanData.endUnixNano 1500
        checkEq h s!"LIN3 {name} exception event recorded" spanData.events.length 1
        match spanData.events with
        | [ev] =>
            checkEq h s!"LIN3 {name} exception event name" ev.name "exception"
            checkEq h s!"LIN3 {name} exception event time" ev.timeUnixNano 1500
            checkEq h s!"LIN3 {name} exception event fields" ev.attributes
              [ (Otel.Conventions.exceptionType, Otel.Value.string "IO.Error")
              , (Otel.Conventions.exceptionMessage, Otel.Value.string "async-boom")
              , (Otel.Conventions.exceptionStacktrace, Otel.Value.string "") ]
        | _ => pure ()
    | _ => pure ()

  raiseCheck "withSpan" (fun clock tracer =>
    Otel.LeanIn.withSpan tracer "raise-async"
      (LeanIn.Task.Async.ofIO (do
        clock.setUnixNanos 1500
        throw (IO.userError "async-boom")) : LeanIn.Task.Async Unit))
  raiseCheck "inSpan" (fun clock tracer =>
    Otel.LeanIn.inSpan tracer "raise-inspan" (fun _ =>
      (LeanIn.Task.Async.ofIO (do
        clock.setUnixNanos 1500
        throw (IO.userError "async-boom")) : LeanIn.Task.Async Unit)))

end OtelTest
