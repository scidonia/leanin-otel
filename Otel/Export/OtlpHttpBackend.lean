import Otel.Config
import Otel.Export
import Otel.Export.Transport
import Otel.Export.OtlpHttp
import Otel.Export.Backend

/-!
OTLP/HTTP adapter over the transport-neutral backend seam.

`backend` advertises `http/json` and `http/protobuf`, delegates each session exporter unchanged
to `Otel.Export.OtlpHttp` with the injectable `Transport`, and uses a no-op session shutdown.
-/

namespace Otel.Export.OtlpHttpBackend

open Otel.Export.Transport
open Otel.Export.Backend

/-- The OTLP/HTTP backend over `transport`, advertising the two HTTP protocols. -/
def backend (transport : Transport := defaultTransport) : OtlpBackend :=
  { name := "otlp-http"
    protocols := [.httpJson, .httpProtobuf]
    start := fun _ => pure (Except.ok
        { tracesExporter := fun config =>
            Otel.Export.OtlpHttp.tracesExporter config transport
          logsExporter := fun config =>
            Otel.Export.OtlpHttp.logsExporter config transport
          metricsExporter := fun config =>
            Otel.Export.OtlpHttp.metricsExporter config transport
          shutdown := pure () }) }

end Otel.Export.OtlpHttpBackend
