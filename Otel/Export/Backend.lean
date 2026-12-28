import Otel.Config
import Otel.Export

/-!
Transport-neutral OTLP backend seam.

An `OtlpBackend` advertises the protocols it implements and starts one
`OtlpBackendSession` over the shared `Otel.Config`. A session builds the per-signal exporters and
owns the backend's shutdown; `Otel.Install` selects a backend by each signal's resolved protocol,
starts one session per selected backend per installation, and shuts started sessions down from
`Telemetry.shutdown`. This module depends only on the shared configuration and export types, not
on a transport-specific package.
-/

namespace Otel.Export.Backend

/-- One started backend session providing per-signal exporters and shutdown. -/
structure OtlpBackendSession where
  tracesExporter : Config → Except ExportError SpanExporter
  logsExporter : Config → Except ExportError LogExporter
  metricsExporter : Config → Except ExportError MetricExporter
  shutdown : IO Unit := pure ()

/-- A transport-neutral OTLP backend advertising its supported protocols. -/
structure OtlpBackend where
  name : String
  protocols : List Protocol
  start : Config → IO (Except ExportError OtlpBackendSession)

end Otel.Export.Backend
