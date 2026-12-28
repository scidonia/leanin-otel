module

public import Otel.Span
public import Otel.TraceContext
public import Otel.Data
public import Otel.Clock

/-!
Tracer handles with an inert default and an injectable span-start callback.

An inert tracer returns `Span.inert` without touching any provider service. Active providers
supply the callback; the handle carries no provider configuration or mutable state.
-/

public section

namespace Otel

/-- A tracer handle: inert flag plus the active span-start callback. -/
structure Tracer where
  /-- When true, `Tracer.startSpan` returns `Span.inert` without any provider work. -/
  isInert : Bool := false
  /-- Active span-start implementation; ignored by an inert handle. -/
  startSpanImpl : String → Option SpanContext → SpanKind → Attributes → List Link → IO Span

/-- The inert tracer: every start returns `Span.inert`. -/
def Tracer.inert : Tracer :=
  { isInert := true
    startSpanImpl := fun _ _ _ _ _ => pure Span.inert }

/-- Start a span under an explicit parent context. -/
def Tracer.startSpan (t : Tracer) (name : String)
    (parent : Option SpanContext := none)
    (kind : SpanKind := .internal)
    (attributes : Attributes := [])
    (links : List Link := []) : IO Span := do
  if t.isInert then
    pure Span.inert
  else
    t.startSpanImpl name parent kind attributes links

end Otel
