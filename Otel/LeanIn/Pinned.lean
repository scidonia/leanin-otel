module

public import Otel.TraceContext
public import Otel.Data
public import Otel.Span
public import Otel.Tracer
public import Otel.LeanIn.Context
public import LeanIn.Task.Basic
public import LeanIn.Task.Error
public import LeanIn.Runtime.Net

/-!
Pinned span combinators using the pinned route's propagated `Local`.

`withSpanPinned`/`inSpanPinned` read the calling pinned step's ambient `Local` through
`Pinned.awaitTask Task.Async.«local»`, start the span on the pinned route, run the body under the
child `Local` through `Task.Async.withLocal` and `Pinned.awaitTask`, end the span idempotently,
and record error status plus an exception event on failure. `Pinned.handle` carries the failure
back out unchanged.
-/

public section

namespace Otel.LeanIn

/-- Resolve the parent span context: an explicit valid `parent` wins, otherwise the valid span
context active in `local` (with `spanContextOfLocal` precedence) is used, otherwise root. -/
private def resolveParent (parent : Option Otel.SpanContext) (loc : LeanIn.Task.Local) :
    Option Otel.SpanContext :=
  match parent with
  | some ctx => if ctx.isValid then some ctx else
      let active := spanContextOfLocal loc
      if active.isValid then some active else none
  | none =>
      let active := spanContextOfLocal loc
      if active.isValid then some active else none

/-- Record an error status and exception event, then end the span idempotently. -/
private def recordRaise (span : Otel.Span) (excType msg : String) : IO Unit := do
  span.setStatus { code := .error, message := msg }
  span.recordException excType msg "" []
  span.endSpan

/-- Shared pinned span wrapper. The inert provider runs the body with `Span.inert` and no
provider service work; otherwise the span starts on the pinned route with the calling pinned
step's propagated `Local`, the child `Local` wraps the body via `Task.Async.withLocal`, and the
enclosing `Local` is restored. A failure result or synchronous `IO.Error` records error status
and an exception event, ends the span, and propagates the failure. -/
private def spanPinned {α : Type} (tracer : Otel.Tracer) (name : String)
    (makeBody : Otel.Span → LeanIn.Task.Async α)
    (kind : Otel.SpanKind := .internal) (attributes : Otel.Attributes := [])
    (parent : Option Otel.SpanContext := none) : LeanIn.Runtime.Pinned α :=
  if tracer.provider.isInert then
    LeanIn.Runtime.Pinned.awaitTask (makeBody Otel.Span.inert)
  else
    LeanIn.Runtime.Pinned.bind
      (LeanIn.Runtime.Pinned.awaitTask LeanIn.Task.Async.«local»)
      (fun loc => do
        let span ← LeanIn.Runtime.Pinned.awaitTask
          (LeanIn.Task.Async.ofIO do
            tracer.startSpan name (resolveParent parent loc) kind attributes)
        let childLocal := localWithSpanContext span.context loc
        LeanIn.Runtime.Pinned.handle
          (do
            let v ← LeanIn.Runtime.Pinned.awaitTask
              (LeanIn.Task.Async.withLocal childLocal (makeBody span))
            LeanIn.Runtime.Pinned.liftIO span.endSpan
            pure v)
          (fun e => do
            LeanIn.Runtime.Pinned.liftIO (recordRaise span "IO.Error" (toString e))
            throw e))

/-- Run a pinned `Task.Async` body inside a span.

With an inert provider, returns `Pinned.awaitTask body` unchanged. Otherwise reads the calling
pinned step's ambient `Local`, resolves the parent, starts the span on the pinned route, runs the
body under the child `Local` via `Task.Async.withLocal`, ends the span on success, and records
error status and an exception event on failure before propagating it. -/
def withSpanPinned {α : Type} (tracer : Otel.Tracer) (name : String)
    (body : LeanIn.Task.Async α)
    (kind : Otel.SpanKind := .internal) (attributes : Otel.Attributes := [])
    (parent : Option Otel.SpanContext := none) : LeanIn.Runtime.Pinned α :=
  spanPinned tracer name (fun _ => body) kind attributes parent

/-- Run a pinned `Task.Async` body that receives the started span.

The inert provider passes `Span.inert` to `body` with no provider service work. Otherwise
behaves like `withSpanPinned`: parent resolution, child `Local` through `Task.Async.withLocal`,
span end on success, and error status plus exception event on failure. -/
def inSpanPinned {α : Type} (tracer : Otel.Tracer) (name : String)
    (body : Otel.Span → LeanIn.Task.Async α)
    (kind : Otel.SpanKind := .internal) (attributes : Otel.Attributes := [])
    (parent : Option Otel.SpanContext := none) : LeanIn.Runtime.Pinned α :=
  spanPinned tracer name body kind attributes parent

end Otel.LeanIn

end
