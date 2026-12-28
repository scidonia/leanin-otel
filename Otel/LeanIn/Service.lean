module

public import Otel.TraceContext
public import Otel.Data
public import Otel.Span
public import Otel.Tracer
public import Otel.LeanIn.Context
public import LeanIn.Task.Basic
public import LeanIn.Task.Error
public import LeanIn.Async.Service

/-!
Service handler wrapper that seeds per-entry `LeanIn.Task.Local`.

`handlerWithSpan` returns a `LeanIn.Async.Service.HandlerWithLocal`, installed by
`Service.newWithLocal` so each entry's `runWithLocal` receives the accept `Local` and its
handler sees a `Local` carrying the server span context. The entry `Local` flows through
`Service.handlerWithLocal` and `Service.newWithLocal` without changing `Service`.
-/

public section

namespace Otel.LeanIn

/-- Wrap a service handler with a server span and per-entry `Local` seeding.

Returns a `HandlerWithLocal` whose `runWithLocal entryLocal push acc done`:
- with an inert provider, runs `body entryLocal push acc done` unchanged;
- otherwise derives the parent from `extract request` when that context is valid, else from the
  valid `spanContextOfLocal entryLocal`, else root;
- starts a span (default kind `.server`) with `tracer.startSpan`;
- computes `childLocal := localWithSpanContext span.context entryLocal` and calls
  `body childLocal push acc wrapped`, so a compiled machine handler closed over the entry local
  seeds its hidden local and awaited operation contexts with the server span context;
- ends the span on completion (`done`) or records error status and an exception event on failure
  (`fail` / synchronous `IO.Error` raise) before forwarding, and rethrows a synchronous raise.

Install it with `LeanIn.Async.Service.newWithLocal`; the dispatcher already installs the entry's
`Local` through `Task.Async.withLocal` and invokes `runWithLocal` with that entry local. -/
def handlerWithSpan {Req Res : Type} (tracer : Otel.Tracer) (name : String)
    (extract : Req → Option Otel.SpanContext)
    (body : LeanIn.Task.Local → LeanIn.Async.Service.Runner Req Res)
    (kind : Otel.SpanKind := .server) (attributes : Otel.Attributes := [])
    : LeanIn.Async.Service.HandlerWithLocal Req Res :=
  { runWithLocal := fun entryLocal push acc done => do
      if tracer.provider.isInert then
        body entryLocal push acc done
      else
        let request := acc.payload.payload
        let activeParent := spanContextOfLocal entryLocal
        let parent : Option Otel.SpanContext :=
          match extract request with
          | some ctx =>
              if ctx.isValid then some ctx
              else if activeParent.isValid then some activeParent
              else none
          | none => if activeParent.isValid then some activeParent else none
        let span ← tracer.startSpan name parent kind attributes
        let childLocal := localWithSpanContext span.context entryLocal
        let wrapped : LeanIn.Async.Completion Res :=
          { done := fun res => do
              span.endSpan
              done.done res
            fail := fun err => do
              span.setStatus { code := .error, message := toString err }
              span.recordException "IO.Error" (toString err) "" []
              span.endSpan
              done.fail err }
        try
          body childLocal push acc wrapped
        catch e =>
          span.setStatus { code := .error, message := toString e }
          span.recordException "IO.Error" (toString e) "" []
          span.endSpan
          throw e }

end Otel.LeanIn

end
