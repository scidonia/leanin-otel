module

public import Otel.Tracer
public import Otel.Log
public import Otel.Metrics

/-!
The telemetry handle bundle stored in the process-global slot.

`Telemetry` groups the tracer, logger and meter handles that form one installation. Each field
defaults to the corresponding inert or no-op handle, so an empty bundle emits nothing.
-/

public section

namespace Otel

/-- A bundle of telemetry handles: the payload of the global slot and a convenient handle group. -/
structure Telemetry where
  /-- The span-start handle for this telemetry. -/
  tracer : Tracer := Tracer.inert
  /-- The log-record handle for this telemetry. -/
  logger : Logger := Logger.noop
  /-- The metric-instrument factory handle for this telemetry. -/
  meter : Meter := Meter.inert

end Otel
