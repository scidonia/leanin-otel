
import Otel.Export
import Otel.Grpc.Client
import Otel.Grpc.Config
import Otel.Otlp.Protobuf
import Grpc

/-!
OTLP/gRPC exporters for traces, logs and metrics over one shared, reused channel.

Each constructor takes an opaque `Client` created by `Client.new` and the resolved package
configuration, validates the signal's enabled flag, protocol (`grpc`), endpoint agreement with
the shared channel, metadata headers, and TLS settings, and returns an `Exporter` whose `export`
encodes the batch with the root `Otel.Otlp.Protobuf` encoders and sends one `GrpcLeanin.unary`
call on the shared channel. Construction refuses with `operation = "configure"` rather than
returning a silent no-op exporter.
-/


namespace Otel.Grpc

private def configureError (signalName reason : String) : ExportError :=
  { operation := "configure"
    message := s!"otlp/grpc {signalName} refused: {reason}"
    details := ""
    status := none }

private def validateHeadersAux (signalName : String)
    (headers : List (String × String)) (acc : List Grpc.MetaEntry) :
    Except ExportError (List Grpc.MetaEntry) :=
  match headers with
  | [] => .ok acc.reverse
  | (name, value) :: rest =>
      let entry : Grpc.MetaEntry := { name := name, value := .ascii value }
      match Grpc.validateMetadata [entry] with
      | .ok [validated] => validateHeadersAux signalName rest (validated :: acc)
      | .ok _ => validateHeadersAux signalName rest acc
      | .error detail =>
          .error (configureError signalName s!"invalid header '{name}': {detail}")

private def mkExporter {α : Type} (client : Client) (signalName : String)
    (signalConfig : SignalConfig) (encode : List α → ByteArray) (path : String) :
    Except ExportError (Exporter α) := do
  if !signalConfig.enabled then
    throw (configureError signalName "signal is disabled")
  if signalConfig.protocol.toLower != "grpc" then
    throw (configureError signalName
      s!"unsupported protocol '{signalConfig.protocol}' (supported: grpc)")
  let endpoint ←
    match signalConfig.endpoint with
    | some endpoint => pure endpoint
    | none => throw (configureError signalName "missing endpoint")
  if endpoint.authority != Client.authority client ||
      endpoint.security != Client.security client then
    throw (configureError signalName "endpoint differs from shared channel")
  let metadata ← validateHeadersAux signalName signalConfig.headers []
  if endpoint.security == .tls then
    match Internal.validateTlsConfig signalConfig.tls with
    | .error detail =>
        throw (configureError signalName s!"invalid TLS configuration: {detail}")
    | .ok _ => pure ()
  pure {
    name := s!"otlp-grpc-{signalName}"
    «export» := fun records => do
      let payload := encode records
      Client.unary client signalName path payload metadata signalConfig.timeoutMs }

private def tracesPath : String :=
  "/opentelemetry.proto.collector.trace.v1.TraceService/Export"

private def logsPath : String :=
  "/opentelemetry.proto.collector.logs.v1.LogsService/Export"

private def metricsPath : String :=
  "/opentelemetry.proto.collector.metrics.v1.MetricsService/Export"

/-- Build an OTLP/gRPC traces exporter over `client`, or refuse with a configuration error. -/
def tracesExporter (client : Client) (config : Config) :
    Except ExportError SpanExporter :=
  mkExporter client "traces" config.traces Otel.Otlp.Protobuf.encodeTraces tracesPath

/-- Build an OTLP/gRPC logs exporter over `client`, or refuse with a configuration error. -/
def logsExporter (client : Client) (config : Config) :
    Except ExportError LogExporter :=
  mkExporter client "logs" config.logs Otel.Otlp.Protobuf.encodeLogs logsPath

/-- Build an OTLP/gRPC metrics exporter over `client`, or refuse with a configuration error. -/
def metricsExporter (client : Client) (config : Config) :
    Except ExportError MetricExporter :=
  mkExporter client "metrics" config.metrics Otel.Otlp.Protobuf.encodeMetrics metricsPath

end Otel.Grpc

