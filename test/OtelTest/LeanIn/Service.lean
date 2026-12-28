import OtelTest.LeanIn.Harness

namespace OtelTest

open Otel
open LeanInHarness

private structure ServiceObs where
  handlerLocal : Std.Mutex (Option LeanIn.Task.Local)
  clock : Otel.Testing.ManualClock

private def ServiceObs.new (clock : Otel.Testing.ManualClock) : IO ServiceObs := do
  pure
    { handlerLocal := ← Std.Mutex.new (none : Option LeanIn.Task.Local)
      clock := clock }

private async def lin7Machine (u : Unit) (push : LeanIn.Task.Item → BaseIO Unit)
    (obs : ServiceObs) (req : String) : String := do
  let l : LeanIn.Task.Local :=
    await (LeanIn.Async.awaitOp push LeanIn.Task.Async.«local»)
  (do setOpt obs.handlerLocal (some l))
  (do obs.clock.setUnixNanos 1500)
  return "ok:" ++ req

private def publishRecording (localCell : Std.Mutex (Option LeanIn.Task.Local))
    (resultCell : Std.Mutex (Option String)) :
    String → LeanIn.Task.EAsync IO.Error Unit := fun res =>
  LeanIn.Task.EAsync.ofAsync do
    let l ← LeanIn.Task.Async.«local»
    LeanIn.Task.Async.ofIO do
      setOpt localCell (some l)
      setOpt resultCell (some res)

private def faultsRecorder (faults : Std.Mutex (List String)) :
    LeanIn.Async.Service.Fault IO.Error → IO Unit := fun fault =>
  faults.atomically do
    modify fun xs => xs ++
      [ match fault with
        | .handler err => "handler:" ++ errorText err
        | .publish err => "publish:" ++ errorText err ]

private def driveService {Req Res ε : Type} (e : LeanIn.Runtime.Executor 256)
    (svc : LeanIn.Async.Service.Service Req Res ε)
    (entry : LeanIn.Task.Local) (req : Req) : IO (String × Nat) := do
  let accepted ← LeanIn.Runtime.run e do
    let acc ← LeanIn.Task.Async.withLocal entry
      (LeanIn.Async.Service.accept svc req)
    let _ ← LeanIn.Async.Service.drain svc
    pure acc
  let tag :=
    match accepted with
    | .accepted _ => "accepted"
    | .full => "full"
    | .closed => "closed"
  let outstanding ← LeanIn.Async.Service.outstanding svc
  pure (tag, outstanding)

def checkLeanInService (h : Harness) : IO Unit := do
  let reqCtx : Otel.SpanContext :=
    { traceId := ⟨0x91, 0x92⟩
      spanId := ⟨0x93⟩
      flags := 1
      traceState := "vendor=abc" }
  let entryCtx : Otel.SpanContext :=
    { traceId := ⟨0x94, 0x95⟩
      spanId := ⟨0x96⟩
      flags := 1
      traceState := "vendor=req" }
  let entryLocal := Otel.LeanIn.localWithSpanContext entryCtx
    { requestId := 41, deadline := some 141 }

  -- Case A: request extraction supplies the parent.
  let eA ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let fixA ← Fixture.new (⟨0x97, 0x98⟩ : Otel.TraceId) [(⟨0x401⟩ : Otel.SpanId)] 1000
  let obsA ← ServiceObs.new fixA.clock
  let pubLocalA ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let pubResultA ← Std.Mutex.new (none : Option String)
  let faultsA ← Std.Mutex.new ([] : List String)
  let handlerA := Otel.LeanIn.handlerWithSpan fixA.tracer "svc-op"
    (fun req => if req == "req" then some reqCtx else none)
    (fun loc push acc done =>
      lin7Machine.runWithAbort () loc push obsA acc.payload.payload done
        LeanIn.Async.AbortDestination.unscoped)
    (attributes := [("svc", Otel.Value.string "a")])
  let svcA ← LeanIn.Async.Service.newWithLocal handlerA
    (publishRecording pubLocalA pubResultA) (faultsRecorder faultsA)
    (LeanIn.Runtime.sharedPush eA) 4
  check h "LIN7 case A installs handlerWithLocal" svcA.handlerWithLocal.isSome
  let (accA, outA) ← driveService eA svcA entryLocal "req"
  checkEq h "LIN7 case A accept result" accA "accepted"
  checkEq h "LIN7 case A outstanding count" outA 0
  let recsA ← flushAndRecords fixA.exporter fixA.queue
  checkEq h "LIN7 case A exports one span" recsA.length 1
  match recsA with
  | [spanA] =>
      let expectedA : Otel.SpanData :=
        { ctx := { traceId := reqCtx.traceId
                   spanId := ⟨0x401⟩
                   flags := reqCtx.flags
                   traceState := reqCtx.traceState }
          name := "svc-op"
          startUnixNano := 1000
          endUnixNano := 1500
          parentSpanId := some reqCtx.spanId
          kind := .server
          attributes := [("svc", Otel.Value.string "a")] }
      checkEq h "LIN7 case A exported span matches" spanA expectedA
      checkEq h "LIN7 case A handler observes seeded Local"
        (localFields ((← readOpt obsA.handlerLocal).getD ({} : LeanIn.Task.Local)))
        (localFields (Otel.LeanIn.localWithSpanContext spanA.ctx entryLocal))
      checkEq h "LIN7 case A publication observes accept entry Local"
        (localFields ((← readOpt pubLocalA).getD ({} : LeanIn.Task.Local)))
        (localFields entryLocal)
      checkEq h "LIN7 case A publication receives handler result"
        (← readOpt pubResultA) (some "ok:req")
  | _ => check h "LIN7 case A exported span matches" false "expected one span"

  -- Case B: no request context; entry Local supplies the parent.
  let eB ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let fixB ← Fixture.new (⟨0x97, 0x98⟩ : Otel.TraceId) [(⟨0x402⟩ : Otel.SpanId)] 1000
  let obsB ← ServiceObs.new fixB.clock
  let pubLocalB ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let pubResultB ← Std.Mutex.new (none : Option String)
  let faultsB ← Std.Mutex.new ([] : List String)
  let handlerB := Otel.LeanIn.handlerWithSpan fixB.tracer "svc-op"
    (fun _ => none)
    (fun loc push acc done =>
      lin7Machine.runWithAbort () loc push obsB acc.payload.payload done
        LeanIn.Async.AbortDestination.unscoped)
  let svcB ← LeanIn.Async.Service.newWithLocal handlerB
    (publishRecording pubLocalB pubResultB) (faultsRecorder faultsB)
    (LeanIn.Runtime.sharedPush eB) 4
  let (accB, outB) ← driveService eB svcB entryLocal "req"
  checkEq h "LIN7 case B accept result" accB "accepted"
  checkEq h "LIN7 case B outstanding count" outB 0
  let recsB ← flushAndRecords fixB.exporter fixB.queue
  checkEq h "LIN7 case B exports one span" recsB.length 1
  match recsB with
  | [spanB] =>
      checkEq h "LIN7 case B parent is entry context"
        spanB.parentSpanId (some entryCtx.spanId)
      checkEq h "LIN7 case B inherits entry trace id"
        spanB.ctx.traceId entryCtx.traceId
      checkEq h "LIN7 case B inherits entry flags"
        spanB.ctx.flags entryCtx.flags
      checkEq h "LIN7 case B inherits entry trace state"
        spanB.ctx.traceState entryCtx.traceState
      checkEq h "LIN7 case B handler observes seeded Local"
        (localFields ((← readOpt obsB.handlerLocal).getD ({} : LeanIn.Task.Local)))
        (localFields (Otel.LeanIn.localWithSpanContext spanB.ctx entryLocal))
      checkEq h "LIN7 case B publication observes accept entry Local"
        (localFields ((← readOpt pubLocalB).getD ({} : LeanIn.Task.Local)))
        (localFields entryLocal)
  | _ => check h "LIN7 case B exports one span" false "expected one span"

  -- Case C: no request or entry context; root span.
  let eC ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let fixC ← Fixture.new (⟨0x97, 0x98⟩ : Otel.TraceId) [(⟨0x403⟩ : Otel.SpanId)] 1000
  let obsC ← ServiceObs.new fixC.clock
  let pubLocalC ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let pubResultC ← Std.Mutex.new (none : Option String)
  let faultsC ← Std.Mutex.new ([] : List String)
  let entryLocalC : LeanIn.Task.Local := { requestId := 43, deadline := some 143 }
  let handlerC := Otel.LeanIn.handlerWithSpan fixC.tracer "svc-op"
    (fun _ => none)
    (fun loc push acc done =>
      lin7Machine.runWithAbort () loc push obsC acc.payload.payload done
        LeanIn.Async.AbortDestination.unscoped)
  let svcC ← LeanIn.Async.Service.newWithLocal handlerC
    (publishRecording pubLocalC pubResultC) (faultsRecorder faultsC)
    (LeanIn.Runtime.sharedPush eC) 4
  let (accC, outC) ← driveService eC svcC entryLocalC "req"
  checkEq h "LIN7 case C accept result" accC "accepted"
  checkEq h "LIN7 case C outstanding count" outC 0
  let recsC ← flushAndRecords fixC.exporter fixC.queue
  checkEq h "LIN7 case C exports one span" recsC.length 1
  match recsC with
  | [spanC] =>
      checkEq h "LIN7 case C root has no parent" spanC.parentSpanId none
      checkEq h "LIN7 case C root draws trace id" spanC.ctx.traceId (⟨0x97, 0x98⟩ : Otel.TraceId)
      checkEq h "LIN7 case C handler preserves requestId and deadline"
        (localFields ((← readOpt obsC.handlerLocal).getD ({} : LeanIn.Task.Local)))
        (localFields (Otel.LeanIn.localWithSpanContext spanC.ctx entryLocalC))
      checkEq h "LIN7 case C publication observes accept entry Local"
        (localFields ((← readOpt pubLocalC).getD ({} : LeanIn.Task.Local)))
        (localFields entryLocalC)
  | _ => check h "LIN7 case C exports one span" false "expected one span"

  -- Direct HandlerWithLocal record construction installed by newWithLocal.
  let eD ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let directLocal ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let pubLocalD ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let pubResultD ← Std.Mutex.new (none : Option String)
  let faultsD ← Std.Mutex.new ([] : List String)
  let directHandler : LeanIn.Async.Service.HandlerWithLocal String String :=
    { runWithLocal := fun loc _push acc done => do
        setOpt directLocal (some loc)
        done.done ("direct:" ++ acc.payload.payload) }
  let svcD ← LeanIn.Async.Service.newWithLocal directHandler
    (publishRecording pubLocalD pubResultD) (faultsRecorder faultsD)
    (LeanIn.Runtime.sharedPush eD) 4
  check h "LIN7 direct HandlerWithLocal is installed" svcD.handlerWithLocal.isSome
  let (accD, outD) ← driveService eD svcD entryLocal "req"
  checkEq h "LIN7 direct accept result" accD "accepted"
  checkEq h "LIN7 direct outstanding count" outD 0
  checkEq h "LIN7 direct handler observes accept entry Local"
    (localFields ((← readOpt directLocal).getD ({} : LeanIn.Task.Local)))
    (localFields entryLocal)
  checkEq h "LIN7 direct publication observes accept entry Local"
    (localFields ((← readOpt pubLocalD).getD ({} : LeanIn.Task.Local)))
    (localFields entryLocal)
  checkEq h "LIN7 direct publication receives result"
    (← readOpt pubResultD) (some "direct:req")

  -- Legacy ordinary Handler through Service.new observes the default empty Local.
  let eL ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let fixL ← Fixture.new (⟨0x97, 0x98⟩ : Otel.TraceId) [(⟨0x404⟩ : Otel.SpanId)] 1000
  let obsL ← ServiceObs.new fixL.clock
  let pubLocalL ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let pubResultL ← Std.Mutex.new (none : Option String)
  let faultsL ← Std.Mutex.new ([] : List String)
  let legacyHandler : LeanIn.Async.Service.Handler String String :=
    LeanIn.Async.Service.Handler.machine (fun push acc done =>
      lin7Machine.run () push obsL acc.payload.payload done)
  let svcL ← LeanIn.Async.Service.new legacyHandler
    (publishRecording pubLocalL pubResultL) (faultsRecorder faultsL)
    (LeanIn.Runtime.sharedPush eL) 4
  check h "LIN7 legacy Service.new leaves handlerWithLocal unset"
    svcL.handlerWithLocal.isNone
  let (accL, outL) ← driveService eL svcL entryLocal "req"
  checkEq h "LIN7 legacy accept result" accL "accepted"
  checkEq h "LIN7 legacy outstanding count" outL 0
  checkEq h "LIN7 legacy handler observes default empty Local"
    (localFields ((← readOpt obsL.handlerLocal).getD ({} : LeanIn.Task.Local)))
    (localFields ({} : LeanIn.Task.Local))
  let _ ← flushAndRecords fixL.exporter fixL.queue

  -- Failure: done.fail records status and exception, reports a handler fault, settles cleanly.
  let eF ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let fixF ← Fixture.new (⟨0x97, 0x98⟩ : Otel.TraceId) [(⟨0x405⟩ : Otel.SpanId)] 1000
  let failLocal ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let pubLocalF ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let pubResultF ← Std.Mutex.new (none : Option String)
  let faultsF ← Std.Mutex.new ([] : List String)
  let handlerF := Otel.LeanIn.handlerWithSpan fixF.tracer "svc-fail"
    (fun _ => none)
    (fun loc _push _acc done => do
      setOpt failLocal (some loc)
      fixF.clock.setUnixNanos 1500
      done.fail (IO.userError "svc-boom"))
  let svcF ← LeanIn.Async.Service.newWithLocal handlerF
    (publishRecording pubLocalF pubResultF) (faultsRecorder faultsF)
    (LeanIn.Runtime.sharedPush eF) 4
  check h "LIN7 failure installs handlerWithLocal" svcF.handlerWithLocal.isSome
  let (accF, outF) ← driveService eF svcF entryLocal "req"
  checkEq h "LIN7 failure accept result" accF "accepted"
  checkEq h "LIN7 failure outstanding count" outF 0
  checkEq h "LIN7 failure onFault reports handler fault"
    (← faultsF.atomically do pure (← get)) ["handler:svc-boom"]
  let recsF ← flushAndRecords fixF.exporter fixF.queue
  checkEq h "LIN7 failure exports one span" recsF.length 1
  match recsF with
  | [spanF] =>
      checkEq h "LIN7 failure span status is error"
        spanF.status { code := .error, message := "svc-boom" }
      checkEq h "LIN7 failure span ends at 1500" spanF.endUnixNano 1500
      checkEq h "LIN7 failure span records one exception event"
        spanF.events.length 1
      match spanF.events with
      | [ev] =>
          checkEq h "LIN7 failure exception event name" ev.name "exception"
          checkEq h "LIN7 failure exception event attributes" ev.attributes
            [ (Otel.Conventions.exceptionType, Otel.Value.string "IO.Error")
            , (Otel.Conventions.exceptionMessage, Otel.Value.string "svc-boom")
            , (Otel.Conventions.exceptionStacktrace, Otel.Value.string "") ]
      | _ => pure ()
      checkEq h "LIN7 failure handler observes seeded Local"
        (localFields ((← readOpt failLocal).getD ({} : LeanIn.Task.Local)))
        (localFields (Otel.LeanIn.localWithSpanContext spanF.ctx entryLocal))
  | _ => check h "LIN7 failure exports one span" false "expected one span"

end OtelTest
