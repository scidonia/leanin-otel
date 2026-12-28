module

public import Otel.Span
public import Otel.Config
public import Otel.TraceContext
public import Otel.Data
public import Otel.Clock
public import Otel.Export

/-!
Tracer providers and deterministic span start with explicit parent resolution.

A provider carries the scope, resource, clock, sampler, optional export queue and injectable
trace/span id generators. Root spans draw a fresh trace id and consult the sampler; child spans
inherit the parent trace id, trace state and flags, draw only a new span id and are never
re-sampled.
-/

public section

namespace Otel

/-- Configuration and shared services for starting spans. -/
structure TracerProvider where
  scope : Scope := {}
  resource : Resource := {}
  clock : Clock := Clock.system
  sampler : Sampler := .alwaysOn
  exportQueue : Option (ExportQueue SpanData) := none
  newTraceId : IO TraceId := TraceId.random
  newSpanId : IO SpanId := SpanId.random
  /-- When true, `Tracer.startSpan` returns `Span.inert` without touching any provider service. -/
  isInert : Bool := false

/-- A provider whose spans are inert no-op handles. -/
def TracerProvider.inert : TracerProvider :=
  { isInert := true }

/-- A tracer bound to one provider. -/
structure Tracer where
  provider : TracerProvider

/-- Bind a tracer to a provider without copying or I/O. -/
def TracerProvider.tracer (p : TracerProvider) : Tracer :=
  { provider := p }

/-! Compare `traceId.lo / 2^64 < ratio` exactly by decoding the IEEE-754 bits of the finite
positive ratio, so trace ids close to a ratio boundary are not rounded. -/
private def traceIdRatioSampled (ratio : Float) (traceId : TraceId) : Bool :=
  if ratio.isNaN then
    false
  else if ratio <= 0.0 then
    false
  else if ratio >= 1.0 then
    true
  else
    let bits := ratio.toBits
    let expBits := ((bits >>> 52) &&& 0x7FF).toNat
    let frac := (bits &&& 0x000FFFFFFFFFFFFF).toNat
    let (mantissa, exponent) : Nat × Int :=
      if expBits == 0 then
        (frac, -1074)
      else
        (frac + (1 <<< 52), Int.ofNat expBits - 1023 - 52)
    let lo := traceId.lo.toNat
    let shift := exponent + 64
    if shift >= 0 then
      lo < (mantissa <<< shift.toNat)
    else
      (lo <<< (-shift).toNat) < mantissa

private def sampledBy (sampler : Sampler) (traceId : TraceId) : Bool :=
  match sampler with
  | .alwaysOn => true
  | .alwaysOff => false
  | .traceIdRatio ratio => traceIdRatioSampled ratio traceId

/-- Start a span under an explicit parent context. -/
def Tracer.startSpan (t : Tracer) (name : String)
    (parent : Option SpanContext := none)
    (kind : SpanKind := .internal)
    (attributes : Attributes := [])
    (links : List Link := []) : IO Span := do
  let p := t.provider
  if p.isInert then
    pure Span.inert
  else
    let (ctx, parentSpanId, sampled) ←
      match parent with
      | some c =>
          if c.isValid then
            let spanId ← p.newSpanId
            pure ({ c with spanId := spanId }, some c.spanId, c.isSampled)
          else
            let traceId ← p.newTraceId
            let spanId ← p.newSpanId
            let sampled := sampledBy p.sampler traceId
            let ctx : SpanContext :=
              { traceId := traceId
                spanId := spanId
                flags := if sampled then 1 else 0
                traceState := "" }
            pure (ctx, none, sampled)
      | none =>
          let traceId ← p.newTraceId
          let spanId ← p.newSpanId
          let sampled := sampledBy p.sampler traceId
          let ctx : SpanContext :=
            { traceId := traceId
              spanId := spanId
              flags := if sampled then 1 else 0
              traceState := "" }
          pure (ctx, none, sampled)
    let startUnixNano ← p.clock.nowUnixNanos
    Span.start
      { context := ctx
        name := name
        startUnixNano := startUnixNano
        parentSpanId := parentSpanId
        kind := kind
        attributes := attributes
        links := links
        recording := sampled
        resource := p.resource
        scope := p.scope
        clock := p.clock
        exportQueue := p.exportQueue }

end Otel
