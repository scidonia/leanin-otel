import Otel.Export
import Otel.Grpc.Client
import Otel.Grpc.Config
import Otel.Grpc.Exporter

/-!
Loopback smoke check for the optional OTLP/gRPC exporters against a real collector.

The executable reads `OTEL_EXPORTER_OTLP_ENDPOINT` (and `OTEL_EXPORTER_OTLP_PROTOCOL`) from the
environment, builds the package-local gRPC configuration, constructs one `Client` and the three
signal exporters, exports one span, one log and one metric each carrying a unique marker name,
and prints `PASS COLLECTOR1` only when all three exports return `ok ()`, otherwise
`FAIL COLLECTOR1: <detail>` and exits nonzero.
-/

namespace CollectorSmoke

private def traceMarker : String := "leanin-otel-g1-collector-trace-7f3a"
private def logMarker : String := "leanin-otel-g1-collector-log-8b4c"
private def metricMarker : String := "leanin-otel-g1-collector-metric-9d5e"

private def require (label : String) (condition : Bool) : IO Unit :=
  if condition then pure () else throw (IO.userError label)

private def sampleSpan : Otel.SpanData :=
  { ctx :=
      { traceId := { hi := 0x0102030405060708, lo := 0x090a0b0c0d0e0f10 }
        spanId := { value := 0x1112131415161718 }
        flags := 1 }
    name := traceMarker
    startUnixNano := 1000
    endUnixNano := 2000
    attributes := [("marker", Otel.Value.string traceMarker)]
    status := { code := .ok }
    resource := { attributes := [("service.name", Otel.Value.string "collector-smoke")] }
    scope := { name := "collector-smoke", version := "1" } }

private def sampleLog : Otel.LogRecord :=
  { timeUnixNano := 3000
    observedTimeUnixNano := 3000
    severityNumber := 9
    severityText := "INFO"
    body := Otel.Value.string logMarker
    attributes := [("marker", Otel.Value.string logMarker), ("body.marker", Otel.Value.string logMarker)] }

private def sampleMetric : Otel.MetricData :=
  .sum
    { name := metricMarker
      points :=
        [{ timeUnixNano := 4000
           value := .int 7
           attributes := [("marker", Otel.Value.string metricMarker)] }]
      temporality := .cumulative
      monotonic := true }

private def run : IO Unit := do
  let endpointOpt ← IO.getEnv "OTEL_EXPORTER_OTLP_ENDPOINT"
  let endpoint ←
    match endpointOpt with
    | some value =>
        let trimmed := value.trimAscii.toString
        if trimmed.isEmpty then
          throw (IO.userError "OTEL_EXPORTER_OTLP_ENDPOINT is empty")
        else pure trimmed
    | none => throw (IO.userError "OTEL_EXPORTER_OTLP_ENDPOINT is not set")
  let protocol ←
    match ← IO.getEnv "OTEL_EXPORTER_OTLP_PROTOCOL" with
    | some value => pure value.trimAscii.toString
    | none => pure "grpc"
  let parsed := Otel.Grpc.Config.parse
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", endpoint)
    , ("OTEL_EXPORTER_OTLP_PROTOCOL", protocol) ]
  let config := parsed.config
  require "configuration disabled the traces signal" config.traces.enabled
  require "configuration disabled the logs signal" config.logs.enabled
  require "configuration disabled the metrics signal" config.metrics.enabled
  let client ←
    match ← Otel.Grpc.Client.new config with
    | .ok client => pure client
    | .error error => throw (IO.userError s!"Client.new refused: {reprStr error}")
  try
    let tracesExporter ←
      match Otel.Grpc.tracesExporter client config with
      | .ok exporter => pure exporter
      | .error error => throw (IO.userError s!"tracesExporter refused: {reprStr error}")
    let logsExporter ←
      match Otel.Grpc.logsExporter client config with
      | .ok exporter => pure exporter
      | .error error => throw (IO.userError s!"logsExporter refused: {reprStr error}")
    let metricsExporter ←
      match Otel.Grpc.metricsExporter client config with
      | .ok exporter => pure exporter
      | .error error => throw (IO.userError s!"metricsExporter refused: {reprStr error}")
    match ← tracesExporter.export [sampleSpan] with
    | .ok () => pure ()
    | .error error => throw (IO.userError s!"traces export failed: {reprStr error}")
    match ← logsExporter.export [sampleLog] with
    | .ok () => pure ()
    | .error error => throw (IO.userError s!"logs export failed: {reprStr error}")
    match ← metricsExporter.export [sampleMetric] with
    | .ok () => pure ()
    | .error error => throw (IO.userError s!"metrics export failed: {reprStr error}")
  finally
    let _ ← Otel.Grpc.Client.close client

def main : IO UInt32 := do
  let outcome : Except String Unit ←
    try
      run
      pure (.ok ())
    catch error =>
      pure (.error (toString error))
  match outcome with
  | .ok () =>
      IO.println "PASS COLLECTOR1"
      pure 0
  | .error detail =>
      IO.println s!"FAIL COLLECTOR1: {detail}"
      pure 1

end CollectorSmoke

def main : IO UInt32 := CollectorSmoke.main
