import OtelTest.LeanIn.Harness

namespace OtelTest

open Otel
open LeanInHarness

private def runEAsyncWithRestore {ε α : Type} (entry : LeanIn.Task.Local)
    (a : LeanIn.Task.EAsync ε α) :
    IO (Option (Except ε α) × Option LeanIn.Task.Local) := do
  let cancel ← LeanIn.Task.Cancel.new
  let sink ← Sink.new
  let ctx := LeanIn.Task.Ctx.unbound cancel (Sink.push sink)
  let localCell ← IO.mkRef (none : Option LeanIn.Task.Local)
  let resCell ← IO.mkRef (none : Option (Except ε α))
  let task : LeanIn.Task.Async (Except ε α) := do
    let r ← a
    let l ← LeanIn.Task.Async.«local»
    LeanIn.Task.Async.ofIO (localCell.set (some l))
    pure r
  let _ ← (LeanIn.Task.Async.withLocal entry task).step
    (fun r _ => resCell.set (some r)) ctx
  pure (← resCell.get, ← localCell.get)

private def bodyE (cell : Std.Mutex (Option LeanIn.Task.Local))
    (clock : Otel.Testing.ManualClock) (v : Nat) :
    LeanIn.Task.EAsync String Nat := do
  let l ← LeanIn.Task.EAsync.ofAsync LeanIn.Task.Async.«local»
  let _ ← LeanIn.Task.EAsync.ofAsync
    (LeanIn.Task.Async.ofIO (setOpt cell (some l)))
  let _ ← LeanIn.Task.EAsync.ofAsync
    (LeanIn.Task.Async.ofIO (clock.setUnixNanos 1500))
  pure v

private def bodyFail (cell : Std.Mutex (Option LeanIn.Task.Local))
    (clock : Otel.Testing.ManualClock) :
    LeanIn.Task.EAsync String Nat := do
  let l ← LeanIn.Task.EAsync.ofAsync LeanIn.Task.Async.«local»
  let _ ← LeanIn.Task.EAsync.ofAsync
    (LeanIn.Task.Async.ofIO (setOpt cell (some l)))
  let _ ← LeanIn.Task.EAsync.ofAsync
    (LeanIn.Task.Async.ofIO (clock.setUnixNanos 1500))
  (LeanIn.Task.EAsync.fail "e-boom" : LeanIn.Task.EAsync String Nat)

def checkLeanInEAsync (h : Harness) : IO Unit := do
  let parentCtx : Otel.SpanContext :=
    { traceId := ⟨0xE1, 0xE2⟩
      spanId := ⟨0x71⟩
      flags := 1
      traceState := "vendor=abc" }
  let entryLocal := Otel.LeanIn.localWithSpanContext parentCtx
    { requestId := 21, deadline := some 121 }
  let spanCtx (id : Otel.SpanId) : Otel.SpanContext :=
    { traceId := parentCtx.traceId
      spanId := id
      flags := parentCtx.flags
      traceState := parentCtx.traceState }
  let fixture ← Fixture.new (⟨0xF1, 0xF2⟩ : Otel.TraceId)
    [ (⟨0x201⟩ : Otel.SpanId), (⟨0x202⟩ : Otel.SpanId)
    , (⟨0x203⟩ : Otel.SpanId), (⟨0x204⟩ : Otel.SpanId) ] 1000

  let ctxOk1 := spanCtx ⟨0x201⟩
  let cell1 ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  fixture.clock.setUnixNanos 1000
  let (res1, loc1) ← runEAsyncWithRestore entryLocal
    (Otel.LeanIn.withSpanE fixture.tracer "e-ok" (bodyE cell1 fixture.clock 7))
  match res1 with
  | some (.ok v) => checkEq h "LIN5 withSpanE success result preserved" v 7
  | some (.error e) => check h "LIN5 withSpanE success result preserved" false e
  | none => check h "LIN5 withSpanE success result preserved" false "did not settle"
  match loc1 with
  | some l => checkEq h "LIN5 withSpanE restores entryLocal" (localFields l) (localFields entryLocal)
  | none => check h "LIN5 withSpanE restores entryLocal" false "no local observed"
  checkEq h "LIN5 withSpanE body observes child Local"
    (localFields ((← readOpt cell1).getD ({} : LeanIn.Task.Local)))
    (localFields (Otel.LeanIn.localWithSpanContext ctxOk1 entryLocal))

  let ctxOk2 := spanCtx ⟨0x202⟩
  let cell2 ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  let spanCell2 ← Std.Mutex.new (none : Option Otel.SpanContext)
  let bodySpan : Otel.Span → LeanIn.Task.EAsync String Nat := fun span => do
    let _ ← LeanIn.Task.EAsync.ofAsync
      (LeanIn.Task.Async.ofIO (setOpt spanCell2 (some span.context)))
    bodyE cell2 fixture.clock 7
  fixture.clock.setUnixNanos 1000
  let (res2, loc2) ← runEAsyncWithRestore entryLocal
    (Otel.LeanIn.inSpanE fixture.tracer "inspan-ok" bodySpan
      (kind := .client) (attributes := [("b", Otel.Value.int 2)]))
  match res2 with
  | some (.ok v) => checkEq h "LIN5 inSpanE success result preserved" v 7
  | some (.error e) => check h "LIN5 inSpanE success result preserved" false e
  | none => check h "LIN5 inSpanE success result preserved" false "did not settle"
  match loc2 with
  | some l => checkEq h "LIN5 inSpanE restores entryLocal" (localFields l) (localFields entryLocal)
  | none => check h "LIN5 inSpanE restores entryLocal" false "no local observed"
  checkEq h "LIN5 inSpanE passes expected span context"
    (← readOpt spanCell2) (some ctxOk2)
  checkEq h "LIN5 inSpanE body observes child Local"
    (localFields ((← readOpt cell2).getD ({} : LeanIn.Task.Local)))
    (localFields (Otel.LeanIn.localWithSpanContext ctxOk2 entryLocal))

  let ctxErr1 := spanCtx ⟨0x203⟩
  let cell3 ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  fixture.clock.setUnixNanos 1000
  let (res3, loc3) ← runEAsyncWithRestore entryLocal
    (Otel.LeanIn.withSpanE fixture.tracer "e-fail" (bodyFail cell3 fixture.clock))
  match res3 with
  | some (.error "e-boom") => check h "LIN5 withSpanE preserves typed error" true
  | some (.ok _) => check h "LIN5 withSpanE preserves typed error" false "unexpected ok"
  | some (.error e) => check h "LIN5 withSpanE preserves typed error" false e
  | none => check h "LIN5 withSpanE preserves typed error" false "did not settle"
  match loc3 with
  | some l => checkEq h "LIN5 withSpanE error restores entryLocal" (localFields l) (localFields entryLocal)
  | none => check h "LIN5 withSpanE error restores entryLocal" false "no local observed"
  checkEq h "LIN5 withSpanE error body observes child Local"
    (localFields ((← readOpt cell3).getD ({} : LeanIn.Task.Local)))
    (localFields (Otel.LeanIn.localWithSpanContext ctxErr1 entryLocal))

  let ctxErr2 := spanCtx ⟨0x204⟩
  let cell4 ← Std.Mutex.new (none : Option LeanIn.Task.Local)
  fixture.clock.setUnixNanos 1000
  let (res4, loc4) ← runEAsyncWithRestore entryLocal
    (Otel.LeanIn.inSpanE fixture.tracer "inspan-fail"
      (fun _ => bodyFail cell4 fixture.clock))
  match res4 with
  | some (.error "e-boom") => check h "LIN5 inSpanE preserves typed error" true
  | some (.ok _) => check h "LIN5 inSpanE preserves typed error" false "unexpected ok"
  | some (.error e) => check h "LIN5 inSpanE preserves typed error" false e
  | none => check h "LIN5 inSpanE preserves typed error" false "did not settle"
  match loc4 with
  | some l => checkEq h "LIN5 inSpanE error restores entryLocal" (localFields l) (localFields entryLocal)
  | none => check h "LIN5 inSpanE error restores entryLocal" false "no local observed"
  checkEq h "LIN5 inSpanE error body observes child Local"
    (localFields ((← readOpt cell4).getD ({} : LeanIn.Task.Local)))
    (localFields (Otel.LeanIn.localWithSpanContext ctxErr2 entryLocal))

  let records ← flushAndRecords fixture.exporter fixture.queue
  checkEq h "LIN5 exports four spans in end order"
    (records.map (·.name)) ["e-ok", "inspan-ok", "e-fail", "inspan-fail"]

  let expectedOk1 : Otel.SpanData :=
    { ctx := ctxOk1
      name := "e-ok"
      startUnixNano := 1000
      endUnixNano := 1500
      parentSpanId := some parentCtx.spanId
      kind := .internal
      attributes := [] }
  let expectedOk2 : Otel.SpanData :=
    { ctx := ctxOk2
      name := "inspan-ok"
      startUnixNano := 1000
      endUnixNano := 1500
      parentSpanId := some parentCtx.spanId
      kind := .client
      attributes := [("b", Otel.Value.int 2)] }
  let exceptionEvent : Otel.Event :=
    { name := "exception"
      timeUnixNano := 1500
      attributes :=
        [ (Otel.Conventions.exceptionType, Otel.Value.string "LeanIn.Task.EAsync")
        , (Otel.Conventions.exceptionMessage, Otel.Value.string "e-boom")
        , (Otel.Conventions.exceptionStacktrace, Otel.Value.string "") ] }
  let expectedErr1 : Otel.SpanData :=
    { ctx := ctxErr1
      name := "e-fail"
      startUnixNano := 1000
      endUnixNano := 1500
      parentSpanId := some parentCtx.spanId
      kind := .internal
      attributes := []
      events := [exceptionEvent]
      status := { code := .error, message := "e-boom" } }
  let expectedErr2 : Otel.SpanData :=
    { ctx := ctxErr2
      name := "inspan-fail"
      startUnixNano := 1000
      endUnixNano := 1500
      parentSpanId := some parentCtx.spanId
      kind := .internal
      attributes := []
      events := [exceptionEvent]
      status := { code := .error, message := "e-boom" } }

  match spanNamed records "e-ok" with
  | some s => checkEq h "LIN5 e-ok exported SpanData matches" s expectedOk1
  | none => check h "LIN5 e-ok exported SpanData matches" false "missing"
  match spanNamed records "inspan-ok" with
  | some s => checkEq h "LIN5 inspan-ok exported SpanData matches" s expectedOk2
  | none => check h "LIN5 inspan-ok exported SpanData matches" false "missing"
  match spanNamed records "e-fail" with
  | some s => checkEq h "LIN5 e-fail exported SpanData matches" s expectedErr1
  | none => check h "LIN5 e-fail exported SpanData matches" false "missing"
  match spanNamed records "inspan-fail" with
  | some s => checkEq h "LIN5 inspan-fail exported SpanData matches" s expectedErr2
  | none => check h "LIN5 inspan-fail exported SpanData matches" false "missing"

end OtelTest
