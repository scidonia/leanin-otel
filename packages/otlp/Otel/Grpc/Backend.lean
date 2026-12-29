import Otel.Config
import Otel.Export
import Otel.Export.Backend
import Otel.Grpc.Client
import Otel.Grpc.Exporter

/-!
OTLP/gRPC adapter over the transport-neutral backend seam.

`backend` advertises `grpc`, starts one `Otel.Grpc.Client` per session, and builds all three
signal exporters over that single shared channel. Session shutdown closes the client exactly
once; `Otel.Grpc.Client.close` is idempotent.
-/


namespace Otel.Grpc

open Otel.Export.Backend

/-- The OTLP/gRPC backend over the shared configuration and one channel per session. -/
def backend : OtlpBackend :=
  { name := "otlp-grpc"
    protocols := [.grpc]
    start := fun config => do
      match ← Client.new config with
      | .error error => pure (.error error)
      | .ok client =>
          pure (.ok
            { tracesExporter := fun c => tracesExporter client c
              logsExporter := fun c => logsExporter client c
              metricsExporter := fun c => metricsExporter client c
              shutdown := do
                let _ ← Client.close client
                pure () }) }

end Otel.Grpc
