
import Otel.Export.Http.Types
import Otel.Export.Http.TransportStd

/-!
OTLP/HTTP transport seam and the default `sc-http-lean`-backed adapter.

`HttpRequest`, `HttpResponse` and `Transport` are the transport-neutral seam values. Callers may
inject any `Transport`; the default transport is `defaultTransport`, implemented in
`Otel.Export.Http.TransportStd` over the released `sc-http-lean` v0.34.2 `transport-std` adapter.

The default transport delegates every request to `TransportStd`, which owns all wire encoding and
parsing (no hand-written HTTP parser is used), and sends one HTTP/1.1 exchange per request over
plain `http://` or `https://`. For `https://`, TLS is verified: the server hostname and peer
certificate are checked against the platform trust store, plus the optional PEM CA file from
`HttpRequest.tlsCaFile` when supplied. `HttpRequest.timeoutMs` maps to the exchange deadline as an
adapter timeout; `0` disables that deadline. Request and response bodies are UTF-8 strings, and an
invalid UTF-8 response body is reported as a structured transport error.

Transport failures return `ExportError` with `operation = "transport"` and `status = none`. The
message names the failure class (unsupported scheme, malformed URL, name resolution, connection,
send, receive, TLS/ALPN/protocol failure, deadline/timeout or cancellation), and `details`
carries the adapter error class and detail.
-/
