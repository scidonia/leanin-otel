import OtelTest.LeanIn.Harness

namespace OtelTest

open Otel
open LeanInHarness

private structure InertCounters where
  clockReads : Std.Mutex Nat
  traceDraws : Std.Mutex Nat
  spanDraws : Std.Mutex Nat
  enqueueCalls : Std.Mutex Nat

private def InertCounters.new : IO InertCounters := do
  pure
    { clockReads := ← Std.Mutex.new 0
      traceDraws := ← Std.Mutex.new 0
      spanDraws := ← Std.Mutex.new 0
      enqueueCalls := ← Std.Mutex.new 0 }

private def bump (m : Std.Mutex Nat) : IO Unit :=
  m.atomically do modify (· + 1)

private def readCount (m : Std.Mutex Nat) : IO Nat :=
  m.atomically do pure (← get)

private unsafe def extractProbeImpl (m : Std.Mutex Nat) : Nat :=
  match unsafeIO (do
    bump m
    readCount m) with
  | .ok n => n
  | .error _ => 0

@[implemented_by extractProbeImpl, noinline]
private def extractProbe (_m : Std.Mutex Nat) : Nat := 0

private structure InertObs where
  localSeen : Std.Mutex (Option LeanIn.Task.Local)
  spanSeen : Std.Mutex (Option (Otel.SpanContext × Bool))

private def InertObs.new : IO InertObs := do
  pure
    { localSeen := ← Std.Mutex.new (none : Option LeanIn.Task.Local)
      spanSeen := ← Std.Mutex.new (none : Option (Otel.SpanContext × Bool)) }

private def stepEAsync {ε α : Type} (entry : LeanIn.Task.Local)
    (a : LeanIn.Task.EAsync ε α) : IO (Option (Except ε α)) := do
  let cancel ← LeanIn.Task.Cancel.new
  let sink ← Sink.new
  let ctx := LeanIn.Task.Ctx.unbound cancel (Sink.push sink)
  let cell ← IO.mkRef (none : Option (Except ε α))
  let _ ← (LeanIn.Task.Async.withLocal entry a).step
    (fun r _ => cell.set (some r)) ctx
  cell.get

private async def inertMachine (u : Unit) (push : LeanIn.Task.Item → BaseIO Unit)
    (localCell : Std.Mutex (Option LeanIn.Task.Local)) (req : String) : String := do
  let l : LeanIn.Task.Local :=
    await (LeanIn.Async.awaitOp push LeanIn.Task.Async.«local»)
  (do setOpt localCell (some l))
  return "ok:" ++ req

private def checkLocal (h : Harness) (label : String)
    (cell : Std.Mutex (Option LeanIn.Task.Local))
    (expected : LeanIn.Task.Local) : IO Unit := do
  checkEq h label (localFields ((← readOpt cell).getD ({} : LeanIn.Task.Local)))
    (localFields expected)

def checkLeanInInert (h : Harness) : IO Unit := do
  let counters ← InertCounters.new
  let exporter ← Otel.Testing.InMemoryExporter.new (α := Otel.SpanData) "inert-spans"
  let countingQueue : Otel.ExportQueue Otel.SpanData :=
    { enqueue := fun data => do
        bump counters.enqueueCalls
        let _ ← exporter.exporter.export [data]
        pure true
      flush := pure ()
      shutdown := pure ()
      stats := pure {} }
  let provider : Otel.TracerProvider :=
    { clock :=
        { nowUnixNanos := do
            bump counters.clockReads
            pure 1000
          monoNanos := do
            bump counters.clockReads
            pure 0 }
      sampler := .alwaysOn
      exportQueue := some countingQueue
      newTraceId := do
        bump counters.traceDraws
        pure (⟨0xAA, 0xAB⟩ : Otel.TraceId)
      newSpanId := do
        bump counters.spanDraws
        pure (⟨0xAC⟩ : Otel.SpanId)
      isInert := true }
  let tracer := provider.tracer
  check h "LIN8 inert provider is inert" provider.isInert
  let entryLocal : LeanIn.Task.Local :=
    { requestId := 61, deadline := some 161, trace := "entry-legacy", traceContext := {} }

  -- Task.Async wrappers.
  let obsA ← InertObs.new
  let bodyA : LeanIn.Task.Async Nat := do
    let l ← LeanIn.Task.Async.«local»
    LeanIn.Task.Async.ofIO (setOpt obsA.localSeen (some l))
    pure 5
  let resultA ← runAsync entryLocal (Otel.LeanIn.withSpan tracer "inert-a" bodyA)
  checkEq h "LIN8 withSpan inert result preserved" resultA (some 5)
  checkLocal h "LIN8 withSpan inert body observes entryLocal" obsA.localSeen entryLocal

  let obsB ← InertObs.new
  let resultB ← runAsync entryLocal
    (Otel.LeanIn.inSpan tracer "inert-b" (fun span => do
      LeanIn.Task.Async.ofIO
        (setOpt obsB.spanSeen (some (span.context, span.isRecording)))
      let l ← LeanIn.Task.Async.«local»
      LeanIn.Task.Async.ofIO (setOpt obsB.localSeen (some l))
      pure 5))
  checkEq h "LIN8 inSpan inert result preserved" resultB (some 5)
  match ← readOpt obsB.spanSeen with
  | some (ctx, rec) =>
      checkEq h "LIN8 inSpan inert context invalid" ctx SpanContext.invalid
      checkEq h "LIN8 inSpan inert isRecording false" rec false
  | none => check h "LIN8 inSpan inert receives span" false "span not observed"
  checkLocal h "LIN8 inSpan inert body observes entryLocal" obsB.localSeen entryLocal

  -- Task.EAsync wrappers.
  let obsEOk ← InertObs.new
  let bodyEOk : LeanIn.Task.EAsync String Nat := do
    let l ← LeanIn.Task.EAsync.ofAsync LeanIn.Task.Async.«local»
    let _ ← LeanIn.Task.EAsync.ofAsync
      (LeanIn.Task.Async.ofIO (setOpt obsEOk.localSeen (some l)))
    pure 5
  let resEOk ← stepEAsync entryLocal
    (Otel.LeanIn.withSpanE tracer "inert-e-ok" bodyEOk)
  match resEOk with
  | some (.ok v) => checkEq h "LIN8 withSpanE inert ok result preserved" v 5
  | some (.error e) => check h "LIN8 withSpanE inert ok result preserved" false e
  | none => check h "LIN8 withSpanE inert ok result preserved" false "did not settle"
  checkLocal h "LIN8 withSpanE inert body observes entryLocal" obsEOk.localSeen entryLocal

  let obsEErr ← InertObs.new
  let bodyEErr : LeanIn.Task.EAsync String Nat := do
    let l ← LeanIn.Task.EAsync.ofAsync LeanIn.Task.Async.«local»
    let _ ← LeanIn.Task.EAsync.ofAsync
      (LeanIn.Task.Async.ofIO (setOpt obsEErr.localSeen (some l)))
    (LeanIn.Task.EAsync.fail "e-boom" : LeanIn.Task.EAsync String Nat)
  let resEErr ← stepEAsync entryLocal
    (Otel.LeanIn.withSpanE tracer "inert-e-err" bodyEErr)
  match resEErr with
  | some (.error "e-boom") => check h "LIN8 withSpanE inert error result preserved" true
  | some (.ok _) => check h "LIN8 withSpanE inert error result preserved" false "unexpected ok"
  | some (.error e) => check h "LIN8 withSpanE inert error result preserved" false e
  | none => check h "LIN8 withSpanE inert error result preserved" false "did not settle"
  checkLocal h "LIN8 withSpanE inert error body observes entryLocal"
    obsEErr.localSeen entryLocal

  let obsESpan ← InertObs.new
  let bodyESpan : Otel.Span → LeanIn.Task.EAsync String Nat := fun span => do
    let _ ← LeanIn.Task.EAsync.ofAsync
      (LeanIn.Task.Async.ofIO
        (setOpt obsESpan.spanSeen (some (span.context, span.isRecording))))
    let l ← LeanIn.Task.EAsync.ofAsync LeanIn.Task.Async.«local»
    let _ ← LeanIn.Task.EAsync.ofAsync
      (LeanIn.Task.Async.ofIO (setOpt obsESpan.localSeen (some l)))
    pure 5
  let resESpan ← stepEAsync entryLocal
    (Otel.LeanIn.inSpanE tracer "inert-inspan" bodyESpan)
  match resESpan with
  | some (.ok v) => checkEq h "LIN8 inSpanE inert result preserved" v 5
  | some (.error e) => check h "LIN8 inSpanE inert result preserved" false e
  | none => check h "LIN8 inSpanE inert result preserved" false "did not settle"
  match ← readOpt obsESpan.spanSeen with
  | some (ctx, rec) =>
      checkEq h "LIN8 inSpanE inert context invalid" ctx SpanContext.invalid
      checkEq h "LIN8 inSpanE inert isRecording false" rec false
  | none => check h "LIN8 inSpanE inert receives span" false "span not observed"
  checkLocal h "LIN8 inSpanE inert body observes entryLocal"
    obsESpan.localSeen entryLocal

  -- Pinned wrappers.
  let pinnedLocal ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let pinnedInnerLocal ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let pinnedAfter ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let pinnedSpan ← Std.Mutex.new (none : Option (Otel.SpanContext × Bool))
  let pinnedValue ← Std.Mutex.new (none : Option Nat)
  let pinnedInnerValue ← Std.Mutex.new (none : Option Nat)
  let pinnedBody : LeanIn.Runtime.Pinned Unit := do
    let v ← Otel.LeanIn.withSpanPinned tracer "inert-p" (do
      let l ← LeanIn.Task.Async.«local»
      LeanIn.Task.Async.ofIO (setOpt pinnedLocal (some l))
      pure 5)
    LeanIn.Runtime.Pinned.liftIO (setOpt pinnedValue (some v))
    let v2 ← Otel.LeanIn.inSpanPinned tracer "inert-pinspan" (fun span => do
      LeanIn.Task.Async.ofIO
        (setOpt pinnedSpan (some (span.context, span.isRecording)))
      let l ← LeanIn.Task.Async.«local»
      LeanIn.Task.Async.ofIO (setOpt pinnedInnerLocal (some l))
      pure 7)
    LeanIn.Runtime.Pinned.liftIO (setOpt pinnedInnerValue (some v2))
    let after ← LeanIn.Runtime.Pinned.awaitTask LeanIn.Task.Async.«local»
    LeanIn.Runtime.Pinned.liftIO (setOpt pinnedAfter (some after))
    pure ()
  let eP ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let settlement ← LeanIn.Runtime.run eP do
    let started ← LeanIn.Task.Async.withLocal entryLocal
      (LeanIn.Runtime.Pinned.startOn eP 0 pinnedBody)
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
  checkEq h "LIN8 pinned inert entry settles completed" settlement "completed"
  checkEq h "LIN8 withSpanPinned inert result preserved" (← readOpt pinnedValue) (some 5)
  checkEq h "LIN8 inSpanPinned inert result preserved"
    (← readOpt pinnedInnerValue) (some 7)
  match ← readOpt pinnedSpan with
  | some (ctx, rec) =>
      checkEq h "LIN8 inSpanPinned inert context invalid" ctx SpanContext.invalid
      checkEq h "LIN8 inSpanPinned inert isRecording false" rec false
  | none => check h "LIN8 inSpanPinned inert receives span" false "span not observed"
  checkLocal h "LIN8 withSpanPinned inert body observes entryLocal"
    pinnedLocal entryLocal
  checkLocal h "LIN8 inSpanPinned inert body observes entryLocal"
    pinnedInnerLocal entryLocal
  checkLocal h "LIN8 pinned inert Local remains entryLocal" pinnedAfter entryLocal

  -- Service wrapper.
  let eS ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let extractCalls ← Std.Mutex.new (0 : Nat)
  let reqCtx : Otel.SpanContext :=
    { traceId := ⟨0x9A, 0x9B⟩
      spanId := ⟨0x9C⟩
      flags := 1
      traceState := "vendor=inert-ctrl" }
  let extract : String → Option Otel.SpanContext := fun _ =>
    if extractProbe extractCalls == 0 then none else some reqCtx
  let handlerLocal ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let pubLocal ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let pubResult ← Std.Mutex.new (none : Option String)
  let faults ← Std.Mutex.new ([] : List String)
  let onFault : LeanIn.Async.Service.Fault IO.Error → IO Unit := fun fault =>
    faults.atomically do
      modify fun xs => xs ++
        [ match fault with
          | .handler err => "handler:" ++ errorText err
          | .publish err => "publish:" ++ errorText err ]
  let publish : String → LeanIn.Task.EAsync IO.Error Unit := fun res =>
    LeanIn.Task.EAsync.ofAsync do
      let l ← LeanIn.Task.Async.«local»
      LeanIn.Task.Async.ofIO do
        setOpt pubLocal (some l)
        setOpt pubResult (some res)
  let handler := Otel.LeanIn.handlerWithSpan tracer "inert-svc" extract
    (fun loc push acc done =>
      inertMachine.runWithAbort () loc push handlerLocal acc.payload.payload done
        LeanIn.Async.AbortDestination.unscoped)
  let svc ← LeanIn.Async.Service.newWithLocal handler publish onFault
    (LeanIn.Runtime.sharedPush eS) 4
  check h "LIN8 inert service installs handlerWithLocal"
    svc.handlerWithLocal.isSome
  let accepted ← LeanIn.Runtime.run eS do
    let acc ← LeanIn.Task.Async.withLocal entryLocal
      (LeanIn.Async.Service.accept svc "inert-req")
    let _ ← LeanIn.Async.Service.drain svc
    pure acc
  let acceptedTag :=
    match accepted with
    | .accepted _ => "accepted"
    | .full => "full"
    | .closed => "closed"
  checkEq h "LIN8 inert service accept result" acceptedTag "accepted"
  checkEq h "LIN8 inert service outstanding count"
    (← LeanIn.Async.Service.outstanding svc) 0
  checkLocal h "LIN8 inert service handler observes entryLocal" handlerLocal entryLocal
  checkLocal h "LIN8 inert service publication observes entryLocal" pubLocal entryLocal
  checkEq h "LIN8 inert service result preserved" (← readOpt pubResult)
    (some "ok:inert-req")
  checkEq h "LIN8 inert service extract not invoked"
    (← readCount extractCalls) 0
  checkEq h "LIN8 inert service records no faults"
    (← faults.atomically do pure (← get)) ([] : List String)

  -- Same-run affirmative control: the same counting extract closure is invoked on a
  -- non-inert handler, proving the compiled counter is live.
  let eCtrl ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let fixCtrl ← Fixture.new (⟨0x9D, 0x9E⟩ : Otel.TraceId) [(⟨0x501⟩ : Otel.SpanId)] 1000
  let ctrlHandlerLocal ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let ctrlPubLocal ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let ctrlPubResult ← Std.Mutex.new (none : Option String)
  let ctrlFaults ← Std.Mutex.new ([] : List String)
  let ctrlPublish : String → LeanIn.Task.EAsync IO.Error Unit := fun res =>
    LeanIn.Task.EAsync.ofAsync do
      let l ← LeanIn.Task.Async.«local»
      LeanIn.Task.Async.ofIO do
        setOpt ctrlPubLocal (some l)
        setOpt ctrlPubResult (some res)
  let ctrlOnFault : LeanIn.Async.Service.Fault IO.Error → IO Unit := fun fault =>
    ctrlFaults.atomically do
      modify fun xs => xs ++
        [ match fault with
          | .handler err => "handler:" ++ errorText err
          | .publish err => "publish:" ++ errorText err ]
  let ctrlHandler := Otel.LeanIn.handlerWithSpan fixCtrl.tracer "ctrl-svc" extract
    (fun loc push acc done =>
      inertMachine.runWithAbort () loc push ctrlHandlerLocal acc.payload.payload done
        LeanIn.Async.AbortDestination.unscoped)
  let ctrlSvc ← LeanIn.Async.Service.newWithLocal ctrlHandler ctrlPublish ctrlOnFault
    (LeanIn.Runtime.sharedPush eCtrl) 4
  let ctrlAccepted ← LeanIn.Runtime.run eCtrl do
    let acc ← LeanIn.Task.Async.withLocal entryLocal
      (LeanIn.Async.Service.accept ctrlSvc "ctrl-req")
    let _ ← LeanIn.Async.Service.drain ctrlSvc
    pure acc
  let ctrlTag :=
    match ctrlAccepted with
    | .accepted _ => "accepted"
    | .full => "full"
    | .closed => "closed"
  checkEq h "LIN8 control accept result" ctrlTag "accepted"
  checkEq h "LIN8 control outstanding count"
    (← LeanIn.Async.Service.outstanding ctrlSvc) 0
  checkEq h "LIN8 control extract invoked once" (← readCount extractCalls) 1
  let ctrlRecords ← flushAndRecords fixCtrl.exporter fixCtrl.queue
  checkEq h "LIN8 control exports one span" ctrlRecords.length 1
  match ctrlRecords with
  | [ctrlSpan] =>
      checkEq h "LIN8 control parent from extract" ctrlSpan.parentSpanId
        (some reqCtx.spanId)
      checkEq h "LIN8 control trace id from extract" ctrlSpan.ctx.traceId
        reqCtx.traceId
      checkEq h "LIN8 control flags from extract" ctrlSpan.ctx.flags reqCtx.flags
      checkEq h "LIN8 control trace state from extract" ctrlSpan.ctx.traceState
        reqCtx.traceState
      checkEq h "LIN8 control handler observes seeded child Local"
        (localFields ((← readOpt ctrlHandlerLocal).getD ({} : LeanIn.Task.Local)))
        (localFields (Otel.LeanIn.localWithSpanContext ctrlSpan.ctx entryLocal))
      checkEq h "LIN8 control publication observes entryLocal"
        (localFields ((← readOpt ctrlPubLocal).getD ({} : LeanIn.Task.Local)))
        (localFields entryLocal)
      checkEq h "LIN8 control publication receives handler result"
        (← readOpt ctrlPubResult) (some "ok:ctrl-req")
  | _ => check h "LIN8 control exports one span" false "expected one span"
  checkEq h "LIN8 control records no faults"
    (← ctrlFaults.atomically do pure (← get)) ([] : List String)

  -- No provider service touched and nothing exported.
  checkEq h "LIN8 inert clock never read"
    (← readCount counters.clockReads) 0
  checkEq h "LIN8 inert trace id never drawn"
    (← readCount counters.traceDraws) 0
  checkEq h "LIN8 inert span id never drawn"
    (← readCount counters.spanDraws) 0
  checkEq h "LIN8 inert queue enqueue never called"
    (← readCount counters.enqueueCalls) 0
  checkEq h "LIN8 inert exporter records empty"
    (← exporter.records) ([] : List Otel.SpanData)
  checkEq h "LIN8 inert counting queue accepted zero"
    (← countingQueue.stats).accepted 0

end OtelTest
