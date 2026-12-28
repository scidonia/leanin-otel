module

public import Otel.Value
public import Otel.Data
public import Otel.Clock
public import Otel.TraceContext
public import Otel.Export

public section

namespace Otel

/-- An OpenTelemetry log severity level with four numbered sublevels per base level. -/
inductive Severity where
  | unspecified
  | trace | trace2 | trace3 | trace4
  | debug | debug2 | debug3 | debug4
  | info | info2 | info3 | info4
  | warn | warn2 | warn3 | warn4
  | error | error2 | error3 | error4
  | fatal | fatal2 | fatal3 | fatal4
  deriving Repr, BEq, DecidableEq, Inhabited

namespace Severity

/-- The numeric OTel severity value: unspecified is 0 and trace..fatal span 1..24. -/
def number : Severity → Nat
  | .unspecified => 0
  | .trace => 1
  | .trace2 => 2
  | .trace3 => 3
  | .trace4 => 4
  | .debug => 5
  | .debug2 => 6
  | .debug3 => 7
  | .debug4 => 8
  | .info => 9
  | .info2 => 10
  | .info3 => 11
  | .info4 => 12
  | .warn => 13
  | .warn2 => 14
  | .warn3 => 15
  | .warn4 => 16
  | .error => 17
  | .error2 => 18
  | .error3 => 19
  | .error4 => 20
  | .fatal => 21
  | .fatal2 => 22
  | .fatal3 => 23
  | .fatal4 => 24

/-- The short uppercase OTel severity text, with sublevel digits appended. -/
def text : Severity → String
  | .unspecified => "UNSPECIFIED"
  | .trace => "TRACE"
  | .trace2 => "TRACE2"
  | .trace3 => "TRACE3"
  | .trace4 => "TRACE4"
  | .debug => "DEBUG"
  | .debug2 => "DEBUG2"
  | .debug3 => "DEBUG3"
  | .debug4 => "DEBUG4"
  | .info => "INFO"
  | .info2 => "INFO2"
  | .info3 => "INFO3"
  | .info4 => "INFO4"
  | .warn => "WARN"
  | .warn2 => "WARN2"
  | .warn3 => "WARN3"
  | .warn4 => "WARN4"
  | .error => "ERROR"
  | .error2 => "ERROR2"
  | .error3 => "ERROR3"
  | .error4 => "ERROR4"
  | .fatal => "FATAL"
  | .fatal2 => "FATAL2"
  | .fatal3 => "FATAL3"
  | .fatal4 => "FATAL4"

end Severity

/-- A logger bound to an instrumentation scope, resource, clock and optional export queue. -/
structure Logger where
  scope : Scope
  resource : Resource
  clock : Clock
  queue : Option (ExportQueue LogRecord)

/-- A logger provider holding the resource, clock and export queue shared by its loggers. -/
structure LoggerProvider where
  resource : Resource
  clock : Clock
  queue : Option (ExportQueue LogRecord)

namespace LoggerProvider

/-- Create a provider that enqueues log records onto the given export queue. -/
def new (resource : Resource) (queue : ExportQueue LogRecord)
    (clock : Clock := Clock.system) : LoggerProvider :=
  { resource := resource, clock := clock, queue := some queue }

/-- Create an inert provider with no export queue and a fixed clock. -/
def noop (resource : Resource := {}) : LoggerProvider :=
  { resource := resource, clock := Clock.fixed 0, queue := none }

/-- Bound a logger to the provider's resource, clock and export queue under the given scope. -/
def logger (provider : LoggerProvider) (scope : Scope := {}) : Logger :=
  { scope := scope
    resource := provider.resource
    clock := provider.clock
    queue := provider.queue }

end LoggerProvider

namespace Logger

/-- Create an inert logger with no export queue and a fixed clock. -/
def noop (scope : Scope := {}) : Logger :=
  { scope := scope, resource := {}, clock := Clock.fixed 0, queue := none }

/-- Record a log entry and enqueue it without waiting for export; a noop logger does nothing. -/
def log (logger : Logger) (severity : Severity) (body : Value)
    (attributes : Attributes := [])
    (timeUnixNano : Option Nat := none)
    (observedTimeUnixNano : Option Nat := none)
    (spanContext : Option SpanContext := none) : IO Unit := do
  match logger.queue with
  | none => pure ()
  | some queue =>
      let (time, observed) ←
        match timeUnixNano, observedTimeUnixNano with
        | some t, some o => pure (t, o)
        | some t, none => do
            let now ← logger.clock.nowUnixNanos
            pure (t, now)
        | none, some o => do
            let now ← logger.clock.nowUnixNanos
            pure (now, o)
        | none, none => do
            let now ← logger.clock.nowUnixNanos
            pure (now, now)
      let record : LogRecord :=
        { timeUnixNano := time
          observedTimeUnixNano := observed
          severityNumber := severity.number
          severityText := severity.text
          body := body
          attributes := attributes
          spanContext := spanContext
          resource := logger.resource
          scope := logger.scope }
      let _ ← queue.enqueue record
      pure ()

/-- Log at `SEVERITY_NUMBER_TRACE` (1). -/
def trace (logger : Logger) (body : Value) (attributes : Attributes := [])
    (timeUnixNano : Option Nat := none) (observedTimeUnixNano : Option Nat := none)
    (spanContext : Option SpanContext := none) : IO Unit :=
  Logger.log logger .trace body attributes timeUnixNano observedTimeUnixNano spanContext

/-- Log at `SEVERITY_NUMBER_DEBUG` (5). -/
def debug (logger : Logger) (body : Value) (attributes : Attributes := [])
    (timeUnixNano : Option Nat := none) (observedTimeUnixNano : Option Nat := none)
    (spanContext : Option SpanContext := none) : IO Unit :=
  Logger.log logger .debug body attributes timeUnixNano observedTimeUnixNano spanContext

/-- Log at `SEVERITY_NUMBER_INFO` (9). -/
def info (logger : Logger) (body : Value) (attributes : Attributes := [])
    (timeUnixNano : Option Nat := none) (observedTimeUnixNano : Option Nat := none)
    (spanContext : Option SpanContext := none) : IO Unit :=
  Logger.log logger .info body attributes timeUnixNano observedTimeUnixNano spanContext

/-- Log at `SEVERITY_NUMBER_WARN` (13). -/
def warn (logger : Logger) (body : Value) (attributes : Attributes := [])
    (timeUnixNano : Option Nat := none) (observedTimeUnixNano : Option Nat := none)
    (spanContext : Option SpanContext := none) : IO Unit :=
  Logger.log logger .warn body attributes timeUnixNano observedTimeUnixNano spanContext

/-- Log at `SEVERITY_NUMBER_ERROR` (17). -/
def error (logger : Logger) (body : Value) (attributes : Attributes := [])
    (timeUnixNano : Option Nat := none) (observedTimeUnixNano : Option Nat := none)
    (spanContext : Option SpanContext := none) : IO Unit :=
  Logger.log logger .error body attributes timeUnixNano observedTimeUnixNano spanContext

/-- Log at `SEVERITY_NUMBER_FATAL` (21). -/
def fatal (logger : Logger) (body : Value) (attributes : Attributes := [])
    (timeUnixNano : Option Nat := none) (observedTimeUnixNano : Option Nat := none)
    (spanContext : Option SpanContext := none) : IO Unit :=
  Logger.log logger .fatal body attributes timeUnixNano observedTimeUnixNano spanContext

end Logger

end Otel
