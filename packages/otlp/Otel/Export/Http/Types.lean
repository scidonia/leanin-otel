module

public import Otel.Export

/-!
Transport-neutral values and the injectable transport seam for OTLP/HTTP export.

`HttpRequest` and `HttpResponse` are the request and response values exchanged across the
`Transport` seam. `Transport` pairs a diagnostic `name` with `send`; callers may inject any
implementation of `send`. This module carries no transport implementation and imports no network
or TLS package, so the seam can be used and tested without the default adapter.

Request and response bodies are UTF-8 strings. A positive `timeoutMs` maps to the adapter's
exchange deadline and `timeoutMs = 0` disables that deadline. `tlsCaFile` optionally names a PEM
CA file path added to the adapter TLS trust configuration for `https://` requests; `none` uses
only the platform trust store. HTTPS requests verify the server hostname and peer certificate
against that trust configuration.
-/

public section

namespace Otel.Export.Http

/-- A transport-neutral HTTP request. -/
structure HttpRequest where
  /-- The HTTP method. -/
  method : String := "POST"
  /-- The absolute request URL. -/
  url : String
  /-- Extra request headers, in the order supplied. -/
  headers : List (String × String) := []
  /-- The UTF-8 request body. -/
  body : String := ""
  /-- Total timeout in milliseconds; `0` disables the timeout. -/
  timeoutMs : Nat := 10000
  /-- Optional PEM CA file path passed to the adapter TLS configuration; `none` uses platform roots. -/
  tlsCaFile : Option String := none
  deriving Repr, BEq, Inhabited

/-- A transport-neutral HTTP response. -/
structure HttpResponse where
  /-- The numeric HTTP status code. -/
  status : Nat
  /-- Response headers in received order. -/
  headers : List (String × String) := []
  /-- The UTF-8 response body. -/
  body : String := ""
  deriving Repr, BEq, Inhabited

/-- An injectable HTTP transport. -/
structure Transport where
  /-- Diagnostic transport name. -/
  name : String := "http"
  /-- Send one request and produce a response or a structured transport error. -/
  send : HttpRequest → IO (Except ExportError HttpResponse)

end Otel.Export.Http

end
