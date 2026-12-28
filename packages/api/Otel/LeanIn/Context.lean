module

public import Otel.TraceContext
public import LeanIn.TraceContext
public import LeanIn.Task.Basic

/-!
Conversion between `Otel.SpanContext` and the ambient `LeanIn.Task.Local` carried by LeanIn
computations.

`localWithSpanContext` writes the typed `Local.traceContext` and the legacy `Local.trace` string
with the same W3C `traceparent`. `spanContextOfLocal` reads the typed field first and falls back
to parsing the legacy `trace` string only when `traceContext` is absent (both trace and span ids
zero), matching LeanIn's documented reader precedence. The legacy string carries no `tracestate`.
-/

public section

namespace Otel.LeanIn

/-- Convert an OTel `SpanContext` to a LeanIn `TraceContext`, mapping trace id halves, span id,
trace flags, and tracestate one-to-one. -/
def toTraceContext (ctx : Otel.SpanContext) : LeanIn.TraceContext :=
  { traceIdHi := ctx.traceId.hi
    traceIdLo := ctx.traceId.lo
    spanId := ctx.spanId.value
    flags := ctx.flags
    traceState := ctx.traceState }

/-- Convert a LeanIn `TraceContext` to an OTel `SpanContext`, preserving all fields. An all-zero
trace or span id produces an invalid `SpanContext`. -/
def ofTraceContext (tc : LeanIn.TraceContext) : Otel.SpanContext :=
  { traceId := { hi := tc.traceIdHi, lo := tc.traceIdLo }
    spanId := { value := tc.spanId }
    flags := tc.flags
    traceState := tc.traceState }

/-- Install a span context on a `Local`, preserving its `requestId` and `deadline`.

For a valid context, sets `traceContext` to `toTraceContext ctx` and sets the legacy `trace`
string to the same W3C `traceparent` produced by `formatTraceparent?`. For an invalid context,
clears both trace fields (`traceContext := {}` and `trace := ""`). -/
def localWithSpanContext (ctx : Otel.SpanContext) (base : LeanIn.Task.Local := {}) :
    LeanIn.Task.Local :=
  if ctx.isValid then
    { base with
        traceContext := toTraceContext ctx
        trace := (ctx.formatTraceparent?).getD "" }
  else
    { base with traceContext := {}, trace := "" }

/-- Read the span context carried by a `Local`.

Reader precedence: a non-absent `traceContext` wins and is converted with `ofTraceContext`, even
when the legacy `trace` string differs. Only when `traceContext` is absent (both trace id halves
and span id zero) is the legacy `trace` string parsed with `SpanContext.parseTraceparent?`; a
missing or invalid legacy string yields `SpanContext.invalid`. The legacy string carries no
`tracestate`. -/
def spanContextOfLocal (loc : LeanIn.Task.Local) : Otel.SpanContext :=
  if !loc.traceContext.isAbsent then
    ofTraceContext loc.traceContext
  else if !loc.trace.isEmpty then
    match Otel.SpanContext.parseTraceparent? loc.trace with
    | some ctx => ctx
    | none => Otel.SpanContext.invalid
  else
    Otel.SpanContext.invalid

end Otel.LeanIn

end
