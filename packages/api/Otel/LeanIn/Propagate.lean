module

public import Otel.TraceContext
public import LeanIn.TraceContext
public import LeanIn.Task.Basic
public import Otel.LeanIn.Context

/-!
Header-agnostic W3C `traceparent`/`tracestate` extraction and injection.

No transport or HTTP type appears: extraction takes a lowercase-key header lookup (`String →
Option String`) and injection returns a list of `(name, value)` pairs. Malformed, uppercase, or
zero-id traceparent values and invalid tracestate values are rejected; an invalid context injects
no headers.
-/

public section

namespace Otel.LeanIn

/-- Extract a valid span context from headers.

Looks up `"traceparent"` first; a missing or invalid strict lowercase version-`00` value yields
`none`. An optional `"tracestate"` is validated and canonicalized together with the traceparent
via `LeanIn.TraceContext.parseTraceContext`, so an invalid tracestate rejects the extraction. -/
def extractSpanContext (lookup : String → Option String) : Option Otel.SpanContext :=
  match lookup "traceparent" with
  | none => none
  | some tp =>
      let ts := (lookup "tracestate").getD ""
      match LeanIn.TraceContext.parseTraceContext tp ts with
      | some tc => some (ofTraceContext tc)
      | none => none

/-- Inject a span context as W3C header pairs.

An invalid context emits no headers. A valid context emits `("traceparent", ...)` and, when the
tracestate is valid and non-empty, `("tracestate", <canonical form>)`; an invalid tracestate is
omitted while the valid traceparent is still emitted. -/
def injectSpanContext (ctx : Otel.SpanContext) : List (String × String) :=
  match ctx.formatTraceparent? with
  | none => []
  | some tp =>
      match LeanIn.TraceContext.formatTracestate ctx.traceState with
      | some ts =>
          if ts.isEmpty then [("traceparent", tp)]
          else [("traceparent", tp), ("tracestate", ts)]
      | none => [("traceparent", tp)]

/-- Build a `Local` from headers, preserving `base`'s request id and deadline.

When extraction finds a valid context, both the typed `traceContext` and legacy `trace` fields
are set through `localWithSpanContext`; when no valid traceparent is present, `base` is returned
unchanged. -/
def localFromHeaders (lookup : String → Option String) (base : LeanIn.Task.Local := {}) :
    LeanIn.Task.Local :=
  match extractSpanContext lookup with
  | some ctx => localWithSpanContext ctx base
  | none => base

/-- Render a `Local`'s active span context as header pairs, using `spanContextOfLocal`'s
`traceContext`-first precedence and `injectSpanContext`'s omission rules. -/
def headersFromLocal (loc : LeanIn.Task.Local) : List (String × String) :=
  injectSpanContext (spanContextOfLocal loc)

end Otel.LeanIn

end
