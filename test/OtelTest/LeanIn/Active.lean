import OtelTest.LeanIn.Harness

namespace OtelTest

open Otel
open LeanInHarness

private structure ActiveObs where
  localSeen : Std.Mutex (Option LeanIn.Task.Local)
  ctxSeen : Std.Mutex (Option (Option Otel.SpanContext))

private def ActiveObs.new : IO ActiveObs := do
  pure
    { localSeen := ← Std.Mutex.new (none : Option LeanIn.Task.Local)
      ctxSeen := ← Std.Mutex.new (none : Option (Option Otel.SpanContext)) }

private async def lin4Machine (u : Unit) (push : LeanIn.Task.Item → BaseIO Unit)
    (obs : ActiveObs) : Unit := do
  let l : LeanIn.Task.Local :=
    await (LeanIn.Async.awaitOp push Otel.LeanIn.activeLocal)
  let c : Option Otel.SpanContext :=
    await (LeanIn.Async.awaitOp push Otel.LeanIn.activeSpanContext)
  (do setOpt obs.localSeen (some l))
  (do setOpt obs.ctxSeen (some c))
  return ()

private def runActiveMachine (entry : LeanIn.Task.Local) (obs : ActiveObs) :
    IO (Option (Except IO.Error Unit)) :=
  runMachine entry (fun push => lin4Machine () push obs)

def checkLeanInActive (h : Harness) : IO Unit := do
  let ctxTyped : Otel.SpanContext :=
    { traceId := ⟨0xC1, 0xC2⟩
      spanId := ⟨0xC3⟩
      flags := 0x03
      traceState := "vendor=abc" }
  let ctxLegacy : Otel.SpanContext :=
    { traceId := ⟨0xD1, 0xD2⟩
      spanId := ⟨0xD3⟩
      flags := 0x01
      traceState := "" }
  let legacyTp := (Otel.SpanContext.formatTraceparent? ctxLegacy).getD ""
  let localTyped : LeanIn.Task.Local :=
    { requestId := 11
      deadline := some 111
      traceContext := Otel.LeanIn.toTraceContext ctxTyped
      trace := "typed-legacy-different" }
  let localLegacy : LeanIn.Task.Local :=
    { requestId := 12, trace := legacyTp, traceContext := {} }
  let localBoth : LeanIn.Task.Local :=
    { requestId := 13
      trace := legacyTp
      traceContext := Otel.LeanIn.toTraceContext ctxTyped }
  let empty : LeanIn.Task.Local := {}

  let cases : List (String × LeanIn.Task.Local × Option Otel.SpanContext) :=
    [ ("typed", localTyped, some ctxTyped)
    , ("legacy", localLegacy, some ctxLegacy)
    , ("both", localBoth, some ctxTyped)
    , ("empty", empty, none) ]
  for (label, entry, expectedCtx) in cases do
    let obs ← ActiveObs.new
    let result ← runActiveMachine entry obs
    check h s!"LIN4 {label} compiled machine completes"
      (match result with | some (.ok ()) => true | _ => false)
    checkEq h s!"LIN4 {label} activeLocal matches propagated Local"
      (localFields ((← readOpt obs.localSeen).getD {})) (localFields entry)
    checkEq h s!"LIN4 {label} activeSpanContext matches precedence"
      (← readOpt obs.ctxSeen) (some expectedCtx)

  let fixture ← Fixture.new (⟨0xE1, 0xE2⟩ : Otel.TraceId) [(⟨0xE3⟩ : Otel.SpanId)] 1000
  let obsSpan ← ActiveObs.new
  let resultSpan ← runMachine empty (fun push => LeanIn.Task.EAsync.ofAsync do
    let v ← Otel.LeanIn.withSpan fixture.tracer "active-span" (do
      let r ← lin4Machine () push obsSpan
      match r with
      | .ok () => pure ()
      | .error e => LeanIn.Task.Async.ofIO (throw e)
      LeanIn.Task.Async.ofIO (fixture.clock.setUnixNanos 1500))
    pure v)
  check h "LIN4 span-wrapped machine completes"
    (match resultSpan with | some (.ok ()) => true | _ => false)
  let records ← flushAndRecords fixture.exporter fixture.queue
  checkEq h "LIN4 active-span exports exactly one span" records.length 1
  match records with
  | [spanData] =>
      checkEq h "LIN4 active-span name" spanData.name "active-span"
      checkEq h "LIN4 active-span start time" spanData.startUnixNano 1000
      checkEq h "LIN4 active-span end time" spanData.endUnixNano 1500
      checkEq h "LIN4 activeSpanContext equals exported span context"
        (← readOpt obsSpan.ctxSeen) (some (some spanData.ctx))
      checkEq h "LIN4 activeLocal inside span equals child Local"
        (localFields ((← readOpt obsSpan.localSeen).getD {}))
        (localFields (Otel.LeanIn.localWithSpanContext spanData.ctx empty))
  | _ =>
      check h "LIN4 active-span single exported span shape" false
        s!"expected one record, got {records.length}"

end OtelTest
