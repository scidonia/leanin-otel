
import Otel.Export
import Otel.Config
import Otel.Otlp
import Otel.Otlp.Protobuf
import Otel.Export.Transport

/-!
OTLP over HTTP exporters for traces, logs and metrics, supporting the `http/json` and
`http/protobuf` protocols.

Each per-signal constructor takes a resolved `Otel.Config` and an injectable `Transport`
(defaulting to `Otel.Export.Transport.defaultTransport`, the alias for the `Otel.Export.Http`
adapter over the released `sc-http-lean` v0.34.3 `transport-std` package). That default transport
sends one HTTP/1.1 exchange per request over plain `http://` or `https://`, with verified TLS
(hostname and peer certificate checked against platform trust plus the optional PEM CA file
from `tlsCaFile`, populated from the signal's `certificate` — `OTEL_EXPORTER_OTLP_CERTIFICATE`
or its per-signal variable). The signal timeout maps to the adapter exchange deadline
(`timeoutMs = 0` disables it), and adapter failures are reported as structured `ExportError`
values with `operation = "transport"` and `status = none`. This constructor parameter remains
the injectable seam. Construction returns
`Except ExportError Exporter` and refuses explicitly with `operation = "configure"` when the
signal is disabled, has no endpoint, or does not use a supported protocol (`http/json` or
`http/protobuf`). A refusal's `message` names the signal and the reason (disabled signal,
missing endpoint, or unsupported protocol). Construction never returns a silent no-op exporter.

An export sends exactly one `HttpRequest` with method `POST`, the configured signal endpoint as
`url`, the configured signal timeout as `timeoutMs`, the signal's configured `certificate` as
`tlsCaFile`, and a protocol-specific body: `http/json`
uses the `String` from `Otel.Otlp.encodeTraces`, `encodeLogs`, or `encodeMetrics`, while
`http/protobuf` uses the `ByteArray` from `Otel.Otlp.Protobuf.encodeTraces`, `encodeLogs`, or
`encodeMetrics`. The request headers are the configured headers with a single `Content-Type`:
when configured headers include a `Content-Type` (compared case-insensitively) the first one is
kept once and no default is added; otherwise the protocol default (`application/json` for
`http/json`, `application/x-protobuf` for `http/protobuf`) is prepended, followed by the
configured headers in order.

A 2xx response (`200 ≤ status < 300`) returns `ok ()`. Any other status returns an `ExportError`
with `operation = "export"`, `status = some status`, a `message` naming the HTTP failure, and
`details` holding the response body truncated to at most 512 UTF-8 bytes. A transport
`Except.error` is surfaced with `operation = "export"` while preserving its `message`, `details`
and `status`. A transport that throws an `IO.Error` is converted into an `ExportError` with
`operation = "export"`, a message naming the signal and exception, and the exception text as
`details`. An empty batch is still sent as one request with the encoder's empty payload (a
zero-byte body for an empty protobuf message).
-/


namespace Otel.Export.OtlpHttp

open Otel.Export.Transport

private def configureError (signalName reason : String) : ExportError :=
  { operation := "configure"
    message := s!"otlp/http {signalName} exporter refused: {reason}"
    details := ""
    status := none }

private def dedupContentType (headers : List (String × String)) : List (String × String) :=
  let rec go (seen : Bool) : List (String × String) → List (String × String)
    | [] => []
    | (k, v) :: rest =>
        if k.toLower == "content-type" then
          if seen then go seen rest else (k, v) :: go true rest
        else (k, v) :: go seen rest
  go false headers

private def requestHeaders (defaultContentType : String)
    (configured : List (String × String)) : List (String × String) :=
  let deduped := dedupContentType configured
  let hasContentType := deduped.any (fun (k, _) => k.toLower == "content-type")
  if hasContentType then deduped else ("Content-Type", defaultContentType) :: deduped

private partial def prefixUtf8 (bytes : ByteArray) (n : Nat) : String :=
  if n == 0 then ""
  else
    match String.fromUTF8? (bytes.extract 0 n) with
    | some head => head
    | none => prefixUtf8 bytes (n - 1)

private def truncateUtf8 (s : String) (limit : Nat) : String :=
  let bytes := s.toUTF8
  if bytes.size <= limit then s
  else prefixUtf8 bytes limit

/-!
Binary request-body carrier for the protobuf path. `HttpRequest.body` is a `String` and the
default sc-http-lean adapter sends its `toUTF8` bytes byte-for-byte, so a protobuf body is
carried in a `String` that is not valid UTF-8. The safe wrapper `bodyString` satisfies the type
checker while the `@[implemented_by]` implementation constructs the `String` without UTF-8
validation, keeping
the bytes unchanged at the wire boundary. The value is private to this module, applied only to
protobuf request bodies, and never exposed, inspected as text, validated, or logged; JSON bodies
remain ordinary valid UTF-8 strings.
-/
private unsafe def rawBodyString (b : ByteArray) : String :=
  String.ofByteArray b (unsafeCast ())

@[implemented_by rawBodyString]
private def bodyString (b : ByteArray) : String :=
  String.fromUTF8! b

private def mkBodyExporter {α : Type} (signalName endpoint : String) (timeoutMs : Nat)
    (certificate : Option String) (headers : List (String × String))
    (bodyOf : List α → String) (transport : Transport) :
    Exporter α := {
  name := s!"otlp-http-{signalName}"
  «export» := fun records => do
    let request : HttpRequest := {
      method := "POST"
      url := endpoint
      headers := headers
      body := bodyOf records
      timeoutMs := timeoutMs
      tlsCaFile := certificate }
    let response : Except ExportError HttpResponse ←
      try
        transport.send request
      catch e =>
        pure (Except.error {
          operation := "export"
          message := s!"otlp/http {signalName} export failed: transport error: {e}"
          details := toString e
          status := none })
    match response with
    | Except.error err =>
        pure (Except.error { err with operation := "export" })
    | Except.ok resp =>
        if 200 <= resp.status && resp.status < 300 then
          pure (Except.ok ())
        else
          pure (Except.error {
            operation := "export"
            message := s!"otlp/http {signalName} export failed: HTTP {resp.status}"
            details := truncateUtf8 resp.body 512
            status := some resp.status })
}

private def mkExporter {α : Type} (signalName : String) (signalConfig : SignalConfig)
    (encodeJson : List α → String) (encodeProtobuf : List α → ByteArray)
    (transport : Transport) :
    Except ExportError (Exporter α) := do
  if !signalConfig.enabled then
    throw (configureError signalName "signal is disabled")
  let endpoint ←
    match signalConfig.endpoint with
    | some endpoint => pure endpoint
    | none => throw (configureError signalName "missing endpoint")
  match signalConfig.protocol with
  | .httpJson =>
      let headers := requestHeaders "application/json" signalConfig.headers
      pure (mkBodyExporter signalName endpoint signalConfig.timeoutMs signalConfig.certificate
        headers encodeJson transport)
  | .httpProtobuf =>
      let headers := requestHeaders "application/x-protobuf" signalConfig.headers
      let bodyOf : List α → String := fun records => bodyString (encodeProtobuf records)
      pure (mkBodyExporter signalName endpoint signalConfig.timeoutMs signalConfig.certificate
        headers bodyOf transport)
  | .grpc =>
      throw (configureError signalName
        "unsupported protocol 'grpc' (supported: http/json, http/protobuf)")
  | .unsupported name =>
      throw (configureError signalName
        s!"unsupported protocol '{name}' (supported: http/json, http/protobuf)")

/-- Build an OTLP/HTTP traces exporter, or refuse with a structured configuration error. -/
def tracesExporter (config : Config) (transport : Transport := defaultTransport) :
    Except ExportError SpanExporter :=
  mkExporter "traces" config.traces Otel.Otlp.encodeTraces Otel.Otlp.Protobuf.encodeTraces
    transport

/-- Build an OTLP/HTTP logs exporter, or refuse with a structured configuration error. -/
def logsExporter (config : Config) (transport : Transport := defaultTransport) :
    Except ExportError LogExporter :=
  mkExporter "logs" config.logs Otel.Otlp.encodeLogs Otel.Otlp.Protobuf.encodeLogs transport

/-- Build an OTLP/HTTP metrics exporter, or refuse with a structured configuration error. -/
def metricsExporter (config : Config) (transport : Transport := defaultTransport) :
    Except ExportError MetricExporter :=
  mkExporter "metrics" config.metrics Otel.Otlp.encodeMetrics Otel.Otlp.Protobuf.encodeMetrics
    transport

end Otel.Export.OtlpHttp

