import Otel.Export.Backend
import Otel.Grpc.Backend

/-!
The OTLP backend list linked by applications that pass `Otel.Otlp.backends` to
`Otel.Install`. This seed slice exposes the gRPC backend over the shared configuration; the
HTTP backends are added with the transport extraction.
-/


namespace Otel.Otlp

open Otel.Export.Backend

/-- The OTLP backends provided by this package. -/
def backends : List OtlpBackend := [Otel.Grpc.backend]

end Otel.Otlp
