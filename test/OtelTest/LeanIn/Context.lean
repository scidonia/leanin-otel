import OtelTest.LeanIn.Harness

namespace OtelTest

open Otel
open LeanInHarness

def checkLeanInContext (h : Harness) : IO Unit := do
  let ctxA : SpanContext :=
    { traceId := ⟨0x0102030405060708, 0x090a0b0c0d0e0f10⟩
      spanId := ⟨0x0001020304050607⟩
      flags := 0x03
      traceState := "vendor=abc,other=def" }
  let ctxB : SpanContext :=
    { traceId := ⟨0x1112131415161718, 0x191a1b1c1d1e1f20⟩
      spanId := ⟨0x0001020304050608⟩
      flags := 0x01
      traceState := "" }
  let base : LeanIn.Task.Local := { requestId := 42, deadline := some 99 }
  let tpA := (SpanContext.formatTraceparent? ctxA).getD ""
  let tpB := (SpanContext.formatTraceparent? ctxB).getD ""

  checkEq h "LIN1 traceparent for fixture contains exact ids and flags" tpA
    "00-0102030405060708090a0b0c0d0e0f10-0001020304050607-03"
  let expectedTc : LeanIn.TraceContext :=
    { traceIdHi := ctxA.traceId.hi
      traceIdLo := ctxA.traceId.lo
      spanId := ctxA.spanId.value
      flags := ctxA.flags
      traceState := ctxA.traceState }
  checkEq h "LIN1 toTraceContext maps every field"
    (Otel.LeanIn.toTraceContext ctxA) expectedTc
  checkEq h "LIN1 ofTraceContext round-trips toTraceContext"
    (Otel.LeanIn.ofTraceContext (Otel.LeanIn.toTraceContext ctxA)) ctxA

  let localA := Otel.LeanIn.localWithSpanContext ctxA base
  checkEq h "LIN1 localWithSpanContext preserves requestId"
    localA.requestId 42
  checkEq h "LIN1 localWithSpanContext preserves deadline"
    localA.deadline (some 99)
  checkEq h "LIN1 localWithSpanContext sets typed trace context"
    localA.traceContext expectedTc
  checkEq h "LIN1 localWithSpanContext sets legacy trace to same traceparent"
    localA.trace tpA

  let localBoth : LeanIn.Task.Local :=
    { requestId := 43
      traceContext := Otel.LeanIn.toTraceContext ctxA
      trace := tpB }
  checkEq h "LIN1 spanContextOfLocal prefers non-absent typed traceContext"
    (Otel.LeanIn.spanContextOfLocal localBoth) ctxA

  let localLegacy : LeanIn.Task.Local :=
    { requestId := 44, trace := tpB, traceContext := {} }
  checkEq h "LIN1 spanContextOfLocal falls back to legacy trace"
    (Otel.LeanIn.spanContextOfLocal localLegacy) ctxB

  let absentIds : LeanIn.Task.Local :=
    { traceContext := { flags := 0xFF, traceState := "x=1" }, trace := tpB }
  checkEq h "LIN1 absent ids fall back to legacy trace ignoring flags and state"
    (Otel.LeanIn.spanContextOfLocal absentIds) ctxB

  checkEq h "LIN1 empty local yields invalid context"
    (Otel.LeanIn.spanContextOfLocal {}) SpanContext.invalid
  checkEq h "LIN1 malformed legacy trace yields invalid context"
    (Otel.LeanIn.spanContextOfLocal { trace := "not-a-traceparent", traceContext := {} })
    SpanContext.invalid

  let cleared := Otel.LeanIn.localWithSpanContext SpanContext.invalid base
  checkEq h "LIN1 invalid context clears typed trace"
    cleared.traceContext ({} : LeanIn.TraceContext)
  checkEq h "LIN1 invalid context clears legacy trace"
    cleared.trace ""
  checkEq h "LIN1 invalid context preserves requestId"
    cleared.requestId 42
  checkEq h "LIN1 invalid context preserves deadline"
    cleared.deadline (some 99)

end OtelTest
