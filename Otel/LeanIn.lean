module

public import Otel.Value
public import Otel.TraceContext
public import Otel.Data
public import Otel.Span
public import Otel.Tracer
public import LeanIn.TraceContext
public import LeanIn.Task.Basic
public import LeanIn.Task.Error
public import LeanIn.Async.Service
public import LeanIn.Runtime.Net
public import Otel.LeanIn.Context
public import Otel.LeanIn.Propagate
public import Otel.LeanIn.Span
public import Otel.LeanIn.Pinned
public import Otel.LeanIn.Service

/-!
`Otel.LeanIn` — LeanIn ambient-context integration for the OpenTelemetry SDK.

The public surface lives in `Otel.LeanIn` and covers:
- conversion and legacy `trace` precedence (`toTraceContext`, `ofTraceContext`,
  `localWithSpanContext`, `spanContextOfLocal`);
- header-agnostic W3C propagation (`extractSpanContext`, `injectSpanContext`,
  `localFromHeaders`, `headersFromLocal`);
- `Task.Async` and `Task.EAsync` span combinators and active-context helpers
  (`withSpan`, `inSpan`, `withSpanE`, `inSpanE`, `activeLocal`, `activeSpanContext`);
- pinned combinators (`withSpanPinned`, `inSpanPinned`);
- the service handler wrapper (`handlerWithSpan`).

Every combinator has a safe inert path when the provider is `TracerProvider.inert`.
-/
