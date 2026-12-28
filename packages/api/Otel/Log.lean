module

public import Otel.Value
public import Otel.Data
public import Otel.Clock
public import Otel.TraceContext
public import Otel.Queue
public import Otel.Sink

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

/-- The concrete log behavior a dynamic handle resolves to; carries no resolver. -/
structure LoggerTarget where
  scope : Scope
  resource : Resource
  clock : Clock
  queue : Option (ExportQueue LogRecord)
  sinks : List LogSink := []

/-- A logger bound to an instrumentation scope, resource, clock and optional export queue.

An explicit handle leaves `resolve` as `none` and uses its own queue, ignoring any global
telemetry slot. A dynamic handle sets `resolve`; `Logger.log` awaits it before consulting the
queue and does nothing when it yields `none`. The resolved value is a concrete `LoggerTarget`,
not a `Logger`, because a structure cannot contain itself through `IO`. -/
structure Logger where
  scope : Scope
  resource : Resource
  clock : Clock
  queue : Option (ExportQueue LogRecord)
  sinks : List LogSink := []
  /-- Optional dynamic resolver consulted before the queue check. -/
  resolve : Option (IO (Option LoggerTarget)) := none

namespace Logger

/-- Create an inert logger with no export queue and a fixed clock. -/
def noop (scope : Scope := {}) : Logger :=
  { scope := scope, resource := {}, clock := Clock.fixed 0, queue := none }

private def resolveTarget (logger : Logger) : IO (Option LoggerTarget) := do
  match logger.resolve with
  | some resolve => resolve
  | none =>
      pure (some
        { scope := logger.scope
          resource := logger.resource
          clock := logger.clock
          queue := logger.queue
          sinks := logger.sinks })

private def buildRecord (scope : Scope) (resource : Resource) (clock : Clock)
    (severity : Severity) (body : Value) (attributes : Attributes)
    (timeUnixNano : Option Nat) (observedTimeUnixNano : Option Nat)
    (spanContext : Option SpanContext) : IO LogRecord := do
  let (time, observed) ←
    match timeUnixNano, observedTimeUnixNano with
    | some t, some o => pure (t, o)
    | some t, none => do
        let now ← clock.nowUnixNanos
        pure (t, now)
    | none, some o => do
        let now ← clock.nowUnixNanos
        pure (now, o)
    | none, none => do
        let now ← clock.nowUnixNanos
        pure (now, now)
  pure
    { timeUnixNano := time
      observedTimeUnixNano := observed
      severityNumber := severity.number
      severityText := severity.text
      body := body
      attributes := attributes
      spanContext := spanContext
      resource := resource
      scope := scope }

private def logWithQueue (scope : Scope) (resource : Resource) (clock : Clock)
    (queue : ExportQueue LogRecord) (severity : Severity) (body : Value)
    (attributes : Attributes) (timeUnixNano : Option Nat)
    (observedTimeUnixNano : Option Nat) (spanContext : Option SpanContext) : IO Unit := do
  let record ← buildRecord scope resource clock severity body attributes
    timeUnixNano observedTimeUnixNano spanContext
  let _ ← queue.enqueue record
  pure ()

private def dispatchRecord (target : LoggerTarget) (severity : Severity) (body : Value)
    (attributes : Attributes) (timeUnixNano : Option Nat)
    (observedTimeUnixNano : Option Nat) (spanContext : Option SpanContext)
    (sync : Bool) : IO Unit := do
  if !target.sinks.isEmpty then
    let accepted := target.sinks.filter (fun sink => sink.accepts severity.number)
    if accepted.isEmpty then
      pure ()
    else
      let record ← buildRecord target.scope target.resource target.clock severity body attributes
        timeUnixNano observedTimeUnixNano spanContext
      for sink in accepted do
        try
          if sync then sink.submitSync record else sink.submit record
        catch _ => pure ()
  else
    match target.queue with
    | some queue =>
        logWithQueue target.scope target.resource target.clock queue severity body attributes
          timeUnixNano observedTimeUnixNano spanContext
    | none => pure ()

/-- Record a log entry without waiting for export; a noop logger does nothing.

A dynamic handle resolves the current logger first; when the resolution is `none` the call
returns before reading the clock, formatting the severity or constructing a log record. When the
resolved target has configured sinks, accepted sinks are filtered by severity number before the
clock is read, one record is built once and fanned out to each accepted sink in configured order,
and a failing sink does not prevent later sinks from receiving it. With no configured sinks the
legacy export queue path enqueues the record, so a logger with `queue := none` performs no work. -/
def log (logger : Logger) (severity : Severity) (body : Value)
    (attributes : Attributes := [])
    (timeUnixNano : Option Nat := none)
    (observedTimeUnixNano : Option Nat := none)
    (spanContext : Option SpanContext := none) : IO Unit := do
  match ← resolveTarget logger with
  | some target =>
      dispatchRecord target severity body attributes timeUnixNano observedTimeUnixNano
        spanContext false
  | none => pure ()

/-- Record a log entry synchronously against configured sinks.

Resolution, pre-filtering, record construction and error isolation match `Logger.log`, but each
accepted sink receives the record through `submitSync`. With no configured sinks the legacy
queue path enqueues the record as `Logger.log` does. -/
def logSync (logger : Logger) (severity : Severity) (body : Value)
    (attributes : Attributes := [])
    (timeUnixNano : Option Nat := none)
    (observedTimeUnixNano : Option Nat := none)
    (spanContext : Option SpanContext := none) : IO Unit := do
  match ← resolveTarget logger with
  | some target =>
      dispatchRecord target severity body attributes timeUnixNano observedTimeUnixNano
        spanContext true
  | none => pure ()

/-- Flush every configured sink, or flush the legacy export queue when no sinks are configured. -/
def flush (logger : Logger) : IO Unit := do
  match ← resolveTarget logger with
  | none => pure ()
  | some target =>
      if !target.sinks.isEmpty then
        for sink in target.sinks do
          try
            sink.flush
          catch _ => pure ()
      else
        match target.queue with
        | some queue => queue.flush
        | none => pure ()

/-- Shut down every configured sink, or shut down the legacy export queue when no sinks are
configured. Repeated calls are idempotent. -/
def shutdown (logger : Logger) : IO Unit := do
  match ← resolveTarget logger with
  | none => pure ()
  | some target =>
      if !target.sinks.isEmpty then
        for sink in target.sinks do
          try
            sink.shutdown
          catch _ => pure ()
      else
        match target.queue with
        | some queue => queue.shutdown
        | none => pure ()

/-- Snapshot each configured sink's name and statistics in configured order. -/
def sinkStats (logger : Logger) : IO (List (String × SinkStats)) := do
  match ← resolveTarget logger with
  | none => pure []
  | some target =>
      target.sinks.mapM (fun sink => do
        pure (sink.name, ← sink.stats))

/-- Create a dynamic logger whose log calls resolve the active logger on each call.

While the resolver yields `none`, `Logger.log` returns without touching the clock, formatting a
record or enqueuing. A resolved logger that is itself dynamic is flattened to its concrete
target. -/
def dynamicWith (resolve : IO (Option Logger)) : Logger :=
  { Logger.noop with
    resolve := some (do
      match ← resolve with
      | none => pure none
      | some active => resolveTarget active) }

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

/-- Log at `SEVERITY_NUMBER_FATAL` (21), delivering synchronously to configured sinks and through
the legacy queue when no sinks are configured. -/
def fatal (logger : Logger) (body : Value) (attributes : Attributes := [])
    (timeUnixNano : Option Nat := none) (observedTimeUnixNano : Option Nat := none)
    (spanContext : Option SpanContext := none) : IO Unit :=
  Logger.logSync logger .fatal body attributes timeUnixNano observedTimeUnixNano spanContext

end Logger

end Otel
