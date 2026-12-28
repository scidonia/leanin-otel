
import Otel.Export.Http.Types
import Otel.Export.Http.TransportStd

/-!
OTLP/HTTP transport seam and the default `sc-http-lean`-backed adapter.

`HttpRequest`, `HttpResponse` and `Transport` are the transport-neutral seam values. Callers may
inject any `Transport`; the default transport is `defaultTransport`, implemented in
`Otel.Export.Http.TransportStd` over the released `sc-http-lean` `transport-std` adapter.

The default transport delegates every request to `TransportStd`, which owns all wire encoding and
parsing (no hand-written HTTP parser is used), and sends one HTTP/1.1 exchange per request.
`HttpRequest.timeoutMs` bounds the exchange as an adapter deadline; `0` disables that deadline.
`HttpRequest.tlsCaFile` is passed through to the adapter configuration. Request and response
bodies are UTF-8 strings, and an invalid UTF-8 response body is reported as a structured
transport error.

Transport failures return `ExportError` with `operation = "transport"` and `status = none`. The
message names the failure class (unsupported scheme, malformed URL, name resolution, connection,
send, receive, TLS/ALPN/protocol failure, deadline/timeout or cancellation), and `details`
carries the adapter error class and detail.
-/
