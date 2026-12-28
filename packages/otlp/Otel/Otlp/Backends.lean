import Otel.Export.Backend
import Otel.Export.OtlpHttpBackend
import Otel.Grpc.Backend

/-!
The OTLP backend list linked by applications that pass `Otel.Otlp.backends` to
`Otel.Install`. The list covers HTTP JSON, HTTP protobuf and gRPC over the shared
`Otel.Config` and the transport-neutral `Otel.Export.Backend` seam.
-/


namespace Otel.Otlp

open Otel.Export.Backend

/-- The OTLP backends provided by this package: HTTP JSON/protobuf and gRPC. -/
def backends : List OtlpBackend :=
  [Otel.Export.OtlpHttpBackend.backend, Otel.Grpc.backend]

end Otel.Otlp
