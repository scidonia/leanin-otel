
import Otel.Export
import Otel.Export.Http

/-!
Compatibility aliases for the injectable HTTP transport seam.

`Otel.Export.Http` defines the transport-neutral `HttpRequest` and `HttpResponse` values, the
injectable `Transport` seam and the default `defaultTransport` backed by the released
`sc-http-lean` v0.34.2 `transport-std` adapter. This module re-exports those definitions under the
`Otel.Export.Transport` namespace so existing callers keep the same names and types.

The default transport delegates one HTTP/1.1 exchange per request to the adapter over plain
`http://` or `https://`, with verified TLS (hostname and peer certificate checked against the
platform trust store plus the optional PEM CA file from `tlsCaFile`). `timeoutMs` maps to the
exchange deadline (`0` disables it). Transport failures return a structured `ExportError` with
`operation = "transport"` and `status = none`, with the message naming the failure class and
details carrying the adapter detail; no HTTP wire parsing lives in this module.
-/


namespace Otel.Export.Transport

/-- A transport-neutral HTTP request. -/
abbrev HttpRequest := Otel.Export.Http.HttpRequest

/-- A transport-neutral HTTP response. -/
abbrev HttpResponse := Otel.Export.Http.HttpResponse

/-- An injectable HTTP transport. -/
abbrev Transport := Otel.Export.Http.Transport

/-- The default transport backed by the `sc-http-lean` `TransportStd` adapter. -/
abbrev defaultTransport : Transport := Otel.Export.Http.defaultTransport

end Otel.Export.Transport

