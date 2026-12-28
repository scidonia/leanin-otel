module

public import Otel.TraceContext
public import Otel.Data
public import Otel.Span
public import Otel.Tracer
public import Otel.LeanIn.Context
public import LeanIn.Task.Basic
public import LeanIn.Task.Error

/-!
Span combinators for LeanIn `Task.Async` and `Task.EAsync`, and the active-context helpers.

Each combinator resolves its parent, starts a span through `Tracer.startSpan`, installs the child
`Local` with `Task.Async.withLocal` so compiled `async def` machines and awaited operations see
it, restores the enclosing `Local` through `withLocal`'s continuation context, and ends the span
idempotently. On a synchronous `IO.Error` raise at the wrapper step the span records error status
and an exception event and then rethrows; `Task.EAsync` additionally records typed `.error ε`
results.

Limit: plain `Task.Async` has no failure channel, so a raised `IO.Error` is captured only when it
escapes a step synchronously through this wrapper; a raw throw raised asynchronously elsewhere is
outside `Task.Async`'s token. `Task.EAsync` carries `.error ε` as a value and records it.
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

/-- Read the current step's ambient `Local`. Usable inside compiled `async def` machines because
it is a plain `Task.Async` step reading the firing context. -/
def activeLocal : LeanIn.Task.Async LeanIn.Task.Local :=
  LeanIn.Task.Async.«local»

/-- Read the active span context from the current step's ambient `Local`, or `none` when no valid
context is present. Uses `spanContextOfLocal` precedence (`traceContext` before legacy `trace`). -/
def activeSpanContext : LeanIn.Task.Async (Option Otel.SpanContext) := do
  let loc ← activeLocal
  let ctx := spanContextOfLocal loc
  pure (if ctx.isValid then some ctx else none)

/-- Run a `Task.Async` body inside a span.

With an inert provider (`TracerProvider.inert`), runs `body` unchanged with no span or provider
service work. Otherwise starts a span named `name` with the resolved parent, installs the child
`Local` via `Task.Async.withLocal`, ends the span on completion, and restores the enclosing
`Local`. A synchronous `IO.Error` raise records error status and an exception event, ends the
span, and rethrows. -/
def withSpan {α : Type} (tracer : Otel.Tracer) (name : String)
    (body : LeanIn.Task.Async α)
    (kind : Otel.SpanKind := .internal) (attributes : Otel.Attributes := [])
    (parent : Option Otel.SpanContext := none) : LeanIn.Task.Async α :=
  if tracer.provider.isInert then
    body
  else
    ⟨fun k ctx => do
      let span ← tracer.startSpan name (resolveParent parent ctx.«local») kind attributes
      let childLocal := localWithSpanContext span.context ctx.«local»
      try
        (LeanIn.Task.Async.withLocal childLocal body).step (fun v ctx' => do
          span.endSpan
          k v ctx') ctx
      catch e =>
        recordRaise span "IO.Error" (toString e)
        throw e⟩

/-- Run a `Task.Async` body that receives the started span.

The inert provider passes `Span.inert` to `body` with no provider work. Otherwise behaves like
`withSpan`: resolved parent, child `Local`, span end on completion, enclosing `Local` restored,
and error status/exception recorded on a synchronous `IO.Error` raise. -/
def inSpan {α : Type} (tracer : Otel.Tracer) (name : String)
    (body : Otel.Span → LeanIn.Task.Async α)
    (kind : Otel.SpanKind := .internal) (attributes : Otel.Attributes := [])
    (parent : Option Otel.SpanContext := none) : LeanIn.Task.Async α :=
  if tracer.provider.isInert then
    body Otel.Span.inert
  else
    ⟨fun k ctx => do
      let span ← tracer.startSpan name (resolveParent parent ctx.«local») kind attributes
      let childLocal := localWithSpanContext span.context ctx.«local»
      try
        (LeanIn.Task.Async.withLocal childLocal (body span)).step (fun v ctx' => do
          span.endSpan
          k v ctx') ctx
      catch e =>
        recordRaise span "IO.Error" (toString e)
        throw e⟩

/-- Run a `Task.EAsync` body inside a span.

With an inert provider, runs `body` unchanged. Otherwise starts the span, installs the child
`Local` via `Task.Async.withLocal`, ends the span on both `.ok` and `.error` results, and
restores the enclosing `Local`. An `.error e` result records `Status.error` with message
`toString e` and an exception event before returning the error; a synchronous `IO.Error` raise
records `"IO.Error"` and rethrows. -/
def withSpanE {ε α : Type} [ToString ε] (tracer : Otel.Tracer) (name : String)
    (body : LeanIn.Task.EAsync ε α)
    (kind : Otel.SpanKind := .internal) (attributes : Otel.Attributes := [])
    (parent : Option Otel.SpanContext := none) : LeanIn.Task.EAsync ε α :=
  if tracer.provider.isInert then
    body
  else
    ⟨fun k ctx => do
      let span ← tracer.startSpan name (resolveParent parent ctx.«local») kind attributes
      let childLocal := localWithSpanContext span.context ctx.«local»
      try
        (LeanIn.Task.Async.withLocal childLocal body).step (fun r ctx' => do
          match r with
          | .ok v =>
              span.endSpan
              k (.ok v) ctx'
          | .error e =>
              recordRaise span "LeanIn.Task.EAsync" (toString e)
              k (.error e) ctx') ctx
      catch e =>
        recordRaise span "IO.Error" (toString e)
        throw e⟩

/-- Run a `Task.EAsync` body that receives the started span.

The inert provider passes `Span.inert` to `body` with no provider work. Otherwise behaves like
`withSpanE`: resolved parent, child `Local`, span end on `.ok` or `.error`, enclosing `Local`
restored, error status plus exception event on `.error e` or synchronous `IO.Error` raise. -/
def inSpanE {ε α : Type} [ToString ε] (tracer : Otel.Tracer) (name : String)
    (body : Otel.Span → LeanIn.Task.EAsync ε α)
    (kind : Otel.SpanKind := .internal) (attributes : Otel.Attributes := [])
    (parent : Option Otel.SpanContext := none) : LeanIn.Task.EAsync ε α :=
  if tracer.provider.isInert then
    body Otel.Span.inert
  else
    ⟨fun k ctx => do
      let span ← tracer.startSpan name (resolveParent parent ctx.«local») kind attributes
      let childLocal := localWithSpanContext span.context ctx.«local»
      try
        (LeanIn.Task.Async.withLocal childLocal (body span)).step (fun r ctx' => do
          match r with
          | .ok v =>
              span.endSpan
              k (.ok v) ctx'
          | .error e =>
              recordRaise span "LeanIn.Task.EAsync" (toString e)
              k (.error e) ctx') ctx
      catch e =>
        recordRaise span "IO.Error" (toString e)
        throw e⟩

end Otel.LeanIn

end
