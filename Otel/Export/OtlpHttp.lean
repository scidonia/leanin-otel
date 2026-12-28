module

public import Otel.Export
public import Otel.Config
public import Otel.Otlp
public import Otel.Export.Transport

/-!
OTLP/JSON over HTTP exporters for traces, logs and metrics.

Each per-signal constructor takes a resolved `Otel.Config` and an injectable `Transport`
(defaulting to `Otel.Export.Transport.defaultTransport`). Construction returns
`Except ExportError Exporter` and refuses explicitly with `operation = "configure"` when the
signal is disabled, has no endpoint, or does not use the `http/json` protocol. A refusal's
`message` names the signal and the reason (disabled signal, missing endpoint, or unsupported
protocol). Construction never returns a silent no-op exporter.

An export sends exactly one `HttpRequest` with method `POST`, the configured signal endpoint as
`url`, the configured signal timeout as `timeoutMs`, and the body from `Otel.Otlp.encodeTraces`,
`encodeLogs`, or `encodeMetrics`. The request headers are the configured headers with a single
`Content-Type`: when configured headers include a `Content-Type` (compared case-insensitively)
the first one is kept once and no default is added; otherwise `Content-Type: application/json`
is prepended, followed by the configured headers in order.

A 2xx response (`200 ≤ status < 300`) returns `ok ()`. Any other status returns an `ExportError`
with `operation = "export"`, `status = some status`, a `message` naming the HTTP failure, and
`details` holding the response body truncated to at most 512 UTF-8 bytes. A transport
`Except.error` is surfaced with `operation = "export"` while preserving its `message`, `details`
and `status`. A transport that throws an `IO.Error` is converted into an `ExportError` with
`operation = "export"`, a message naming the signal and exception, and the exception text as
`details`. An empty batch is still sent as one request with the encoder's empty payload.
-/

public section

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

private def requestHeaders (configured : List (String × String)) : List (String × String) :=
  let deduped := dedupContentType configured
  let hasContentType := deduped.any (fun (k, _) => k.toLower == "content-type")
  if hasContentType then deduped else ("Content-Type", "application/json") :: deduped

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

private def mkExporter {α : Type} (signalName : String) (signalConfig : SignalConfig)
    (encode : List α → String) (transport : Transport) :
    Except ExportError (Exporter α) := do
  if !signalConfig.enabled then
    throw (configureError signalName "signal is disabled")
  let endpoint ←
    match signalConfig.endpoint with
    | some endpoint => pure endpoint
    | none => throw (configureError signalName "missing endpoint")
  match signalConfig.protocol with
  | .httpJson =>
      let headers := requestHeaders signalConfig.headers
      let timeoutMs := signalConfig.timeoutMs
      let exporter : Exporter α := {
        name := s!"otlp-http-{signalName}"
        «export» := fun records => do
          let request : HttpRequest := {
            method := "POST"
            url := endpoint
            headers := headers
            body := encode records
            timeoutMs := timeoutMs }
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
      pure exporter
  | .unsupported name =>
      throw (configureError signalName
        s!"unsupported protocol '{name}' (only http/json is supported)")

/-- Build an OTLP/HTTP traces exporter, or refuse with a structured configuration error. -/
def tracesExporter (config : Config) (transport : Transport := defaultTransport) :
    Except ExportError SpanExporter :=
  mkExporter "traces" config.traces Otel.Otlp.encodeTraces transport

/-- Build an OTLP/HTTP logs exporter, or refuse with a structured configuration error. -/
def logsExporter (config : Config) (transport : Transport := defaultTransport) :
    Except ExportError LogExporter :=
  mkExporter "logs" config.logs Otel.Otlp.encodeLogs transport

/-- Build an OTLP/HTTP metrics exporter, or refuse with a structured configuration error. -/
def metricsExporter (config : Config) (transport : Transport := defaultTransport) :
    Except ExportError MetricExporter :=
  mkExporter "metrics" config.metrics Otel.Otlp.encodeMetrics transport

end Otel.Export.OtlpHttp

end
