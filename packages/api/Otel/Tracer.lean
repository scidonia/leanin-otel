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

/-- The concrete span-start behavior a dynamic handle resolves to; carries no resolver. -/
structure TracerTarget where
  /-- When true, starting a span returns `Span.inert` without any provider work. -/
  isInert : Bool := false
  /-- Active span-start implementation; ignored by an inert target. -/
  startSpanImpl : String → Option SpanContext → SpanKind → Attributes → List Link → IO Span

/-- A tracer handle: inert flag, the active span-start callback and an optional dynamic resolver.

An explicit handle leaves `resolve` as `none` and uses its own callback, ignoring any global
telemetry slot. A dynamic handle sets `resolve`; `Tracer.startSpan` awaits it first and returns
`Span.inert` with no provider work when it yields `none`. The resolved value is a concrete
`TracerTarget`, not a `Tracer`, because a structure cannot contain itself through `IO`. -/
structure Tracer where
  /-- When true, `Tracer.startSpan` returns `Span.inert` without any provider work. -/
  isInert : Bool := false
  /-- Active span-start implementation; ignored by an inert handle. -/
  startSpanImpl : String → Option SpanContext → SpanKind → Attributes → List Link → IO Span
  /-- Optional dynamic resolver consulted before `isInert` and `startSpanImpl`. -/
  resolve : Option (IO (Option TracerTarget)) := none

/-- The inert tracer: every start returns `Span.inert`. -/
def Tracer.inert : Tracer :=
  { isInert := true
    startSpanImpl := fun _ _ _ _ _ => pure Span.inert }

private def resolveTarget (t : Tracer) : IO (Option TracerTarget) := do
  match t.resolve with
  | some resolve => resolve
  | none => pure (some { isInert := t.isInert, startSpanImpl := t.startSpanImpl })

/-- Start a span under an explicit parent context.

A dynamic handle resolves the current tracer first; an empty resolution returns `Span.inert`
without any provider work. An explicit handle uses its own inert flag and callback. -/
def Tracer.startSpan (t : Tracer) (name : String)
    (parent : Option SpanContext := none)
    (kind : SpanKind := .internal)
    (attributes : Attributes := [])
    (links : List Link := []) : IO Span := do
  match t.resolve with
  | some resolve =>
      match ← resolve with
      | some target =>
          if target.isInert then
            pure Span.inert
          else
            target.startSpanImpl name parent kind attributes links
      | none => pure Span.inert
  | none =>
      if t.isInert then
        pure Span.inert
      else
        t.startSpanImpl name parent kind attributes links

/-- Create a dynamic tracer whose span starts resolve the active tracer on each call.

While the resolver yields `none`, `Tracer.startSpan` returns `Span.inert` without provider work.
`isInert` is false so combinators that check it still route through `Tracer.startSpan`. A
resolved tracer that is itself dynamic is flattened to its concrete target. -/
def Tracer.dynamicWith (resolve : IO (Option Tracer)) : Tracer :=
  { isInert := false
    startSpanImpl := fun _ _ _ _ _ => pure Span.inert
    resolve := some (do
      match ← resolve with
      | none => pure none
      | some active => resolveTarget active) }

end Otel
