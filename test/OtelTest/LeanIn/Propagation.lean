import OtelTest.LeanIn.Harness

namespace OtelTest

open Otel
open LeanInHarness

private def lookupOf (pairs : List (String × String)) : String → Option String :=
  fun key => (pairs.find? (fun entry => entry.1 == key)).map (fun entry => entry.2)

def checkLeanInPropagation (h : Harness) : IO Unit := do
  let ctx : SpanContext :=
    { traceId := ⟨0x0102030405060708, 0x090a0b0c0d0e0f10⟩
      spanId := ⟨0x0001020304050607⟩
      flags := 0x03
      traceState := "vendor=abc,other=def" }
  let ctxA : SpanContext :=
    { traceId := ⟨0x3132333435363738, 0x393a3b3c3d3e3f40⟩
      spanId := ⟨0x0001020304050609⟩
      flags := 0x01
      traceState := "vendor=abc" }
  let ctxB : SpanContext :=
    { traceId := ⟨0x4142434445464748, 0x494a4b4c4d4e4f50⟩
      spanId := ⟨0x000102030405060a⟩
      flags := 0x00
      traceState := "" }
  let tp := (SpanContext.formatTraceparent? ctx).getD ""
  let tpB := (SpanContext.formatTraceparent? ctxB).getD ""
  let ts := (SpanContext.parseTracestate? ctx.traceState).getD ""
  checkEq h "LIN2 tracestate fixture is canonical" ts "vendor=abc,other=def"

  checkEq h "LIN2 inject emits traceparent and tracestate pairs"
    (Otel.LeanIn.injectSpanContext ctx)
    [("traceparent", tp), ("tracestate", "vendor=abc,other=def")]
  checkEq h "LIN2 inject canonicalizes tracestate whitespace"
    (Otel.LeanIn.injectSpanContext { ctx with traceState := " vendor=abc , other=def " })
    [("traceparent", tp), ("tracestate", ts)]
  checkEq h "LIN2 extract round-trips injected headers"
    (Otel.LeanIn.extractSpanContext (lookupOf (Otel.LeanIn.injectSpanContext ctx)))
    (some ctx)
  checkEq h "LIN2 extract accepts traceparent without tracestate"
    (Otel.LeanIn.extractSpanContext (lookupOf [("traceparent", tp)]))
    (some { ctx with traceState := "" })
  checkEq h "LIN2 missing traceparent extracts none"
    (Otel.LeanIn.extractSpanContext (lookupOf []))
    (none : Option SpanContext)
  checkEq h "LIN2 malformed traceparent extracts none"
    (Otel.LeanIn.extractSpanContext (lookupOf [("traceparent", "not-a-traceparent")]))
    (none : Option SpanContext)
  checkEq h "LIN2 invalid context injects no headers"
    (Otel.LeanIn.injectSpanContext SpanContext.invalid)
    ([] : List (String × String))
  checkEq h "LIN2 invalid tracestate is omitted while traceparent remains"
    (Otel.LeanIn.injectSpanContext { ctx with traceState := "a=1,a=2" })
    [("traceparent", tp)]

  let upperTp := tp.toUpper
  checkEq h "LIN2 uppercase traceparent extracts none"
    (Otel.LeanIn.extractSpanContext (lookupOf [("traceparent", upperTp)]))
    (none : Option SpanContext)
  let version01 := s!"01-{ctx.traceId.toHex}-{ctx.spanId.toHex}-03"
  checkEq h "LIN2 non-00 version extracts none"
    (Otel.LeanIn.extractSpanContext (lookupOf [("traceparent", version01)]))
    (none : Option SpanContext)
  let zeroTrace := s!"00-00000000000000000000000000000000-{ctx.spanId.toHex}-03"
  checkEq h "LIN2 all-zero trace id extracts none"
    (Otel.LeanIn.extractSpanContext (lookupOf [("traceparent", zeroTrace)]))
    (none : Option SpanContext)
  let zeroSpan := s!"00-{ctx.traceId.toHex}-0000000000000000-03"
  checkEq h "LIN2 all-zero span id extracts none"
    (Otel.LeanIn.extractSpanContext (lookupOf [("traceparent", zeroSpan)]))
    (none : Option SpanContext)
  let wrongLength := s!"00-{ctx.traceId.toHex}-{ctx.spanId.toHex}-0"
  checkEq h "LIN2 wrong-length traceparent extracts none"
    (Otel.LeanIn.extractSpanContext (lookupOf [("traceparent", wrongLength)]))
    (none : Option SpanContext)
  checkEq h "LIN2 invalid tracestate rejects extraction"
    (Otel.LeanIn.extractSpanContext
      (lookupOf [("traceparent", tp), ("tracestate", "a=1,a=2")]))
    (none : Option SpanContext)
  checkEq h "LIN2 uppercase header key alone extracts none"
    (Otel.LeanIn.extractSpanContext (lookupOf [("Traceparent", tp)]))
    (none : Option SpanContext)

  let base : LeanIn.Task.Local := { requestId := 51, deadline := some 151 }
  let fromHeaders := Otel.LeanIn.localFromHeaders (lookupOf (Otel.LeanIn.injectSpanContext ctx)) base
  checkEq h "LIN2 localFromHeaders builds the same Local as localWithSpanContext"
    (localFields fromHeaders) (localFields (Otel.LeanIn.localWithSpanContext ctx base))
  let fromMissing := Otel.LeanIn.localFromHeaders (lookupOf []) base
  checkEq h "LIN2 localFromHeaders returns base on missing headers"
    (localFields fromMissing) (localFields base)
  let fromInvalid := Otel.LeanIn.localFromHeaders
    (lookupOf [("traceparent", tp), ("tracestate", "a=1,a=2")]) base
  checkEq h "LIN2 localFromHeaders returns base on invalid tracestate"
    (localFields fromInvalid) (localFields base)

  let localTyped : LeanIn.Task.Local :=
    { requestId := 52
      traceContext := Otel.LeanIn.toTraceContext ctxA
      trace := tpB }
  checkEq h "LIN2 headersFromLocal prefers typed traceContext over legacy trace"
    (Otel.LeanIn.headersFromLocal localTyped)
    (Otel.LeanIn.injectSpanContext ctxA)

end OtelTest
