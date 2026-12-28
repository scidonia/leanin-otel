import Otel.Log
import Otel.Data
import Otel.Clock
import Otel.Config
import Otel.Export
import Otel.Export.Console
import Otel.Export.File
import Otel.Export.OtlpHttp
import Otel.Export.Transport

/-!
Logger providers binding log handles to a resource, clock and optional export queue, plus the
built-in stdout, stderr, rotating file and OTLP log sinks wrapping the existing exporters.
-/

namespace Otel

/-- A logger provider holding the resource, clock and export queue shared by its loggers. -/
structure LoggerProvider where
  resource : Resource
  clock : Clock
  queue : Option (ExportQueue LogRecord)
  sinks : List LogSink := []

namespace LoggerProvider

/-- Create a provider that enqueues log records onto the given export queue. -/
def new (resource : Resource) (queue : ExportQueue LogRecord)
    (clock : Clock := Clock.system) : LoggerProvider :=
  { resource := resource, clock := clock, queue := some queue }

/-- Create an inert provider with no export queue and a fixed clock. -/
def noop (resource : Resource := {}) : LoggerProvider :=
  { resource := resource, clock := Clock.fixed 0, queue := none }

/-- Create a provider that fans log records out to the given sinks over an optional clock. -/
def withSinks (resource : Resource) (sinks : List LogSink)
    (clock : Clock := Clock.system) : LoggerProvider :=
  { resource := resource, clock := clock, queue := none, sinks := sinks }

/-- Bound a logger to the provider's resource, clock, export queue and sinks under the given
scope. -/
def logger (provider : LoggerProvider) (scope : Scope := {}) : Logger :=
  { scope := scope
    resource := provider.resource
    clock := provider.clock
    queue := provider.queue
    sinks := provider.sinks }

end LoggerProvider

namespace Log

private def sinkErrorOfExport (error : ExportError) : SinkError :=
  { operation := error.operation
    message := error.message
    details := error.details
    status := error.status }

private def configureRefusal (sink reason : String) : ExportError :=
  { operation := "configure"
    message := s!"{sink} log sink refused: {reason}"
    details := ""
    status := none }

private def consoleFormatName : ConsoleFormat → String
  | .pretty => "pretty"
  | .otlp => "otlp"
  | .flat => "flat"

private def adaptLogExporter (exporter : LogExporter) :
    List LogRecord → IO (Except SinkError Unit) := fun batch => do
  let result : Except ExportError Unit ←
    try
      exporter.export batch
    catch e =>
      pure (Except.error (ExportError.ofException "export" e))
  match result with
  | Except.ok () => pure (Except.ok ())
  | Except.error error => pure (Except.error (sinkErrorOfExport error))

private def buildExporterSink (exporter : LogExporter) (name : String)
    (minSeverityNumber : Nat) (delivery : SinkDelivery)
    (reporter : SinkFailureReporter) (clock : Clock) : IO LogSink :=
  LogSink.create name (minSeverityNumber := minSeverityNumber) (enabled := true)
    (delivery := delivery) (write := adaptLogExporter exporter)
    (reporter := reporter) (clock := clock)

/-- Build a log sink writing console-formatted records to standard output.

The console exporter is constructed for `config.console.format` and writes its newline-terminated
chunks to `write` (default `IO.print`, so no second newline is added). Formatting, batch order and
exporter failures match `Otel.Export.Console.logsExporter`; a disabled policy returns an inert
sink before constructing the exporter or a worker. -/
def stdoutSink (config : Config := {}) (minSeverityNumber : Nat := 0) (enabled : Bool := true)
    (delivery : SinkDelivery := .async) (write : String → IO Unit := IO.print)
    (reporter : SinkFailureReporter := defaultSinkFailureReporter)
    (clock : Clock := Clock.system) : IO (Except ExportError LogSink) := do
  if !enabled then
    pure (.ok (LogSink.disabled "stdout" minSeverityNumber))
  else
    let exporter := Otel.Export.Console.logsExporter config write
    let sink ← buildExporterSink exporter "stdout" minSeverityNumber delivery reporter clock
    pure (.ok sink)

/-- Build a log sink writing console-formatted records to standard error.

Output, format and failure semantics match `stdoutSink` with a default `write` of `IO.eprint` and
the deterministic sink name `stderr`. -/
def stderrSink (config : Config := {}) (minSeverityNumber : Nat := 0) (enabled : Bool := true)
    (delivery : SinkDelivery := .async) (write : String → IO Unit := IO.eprint)
    (reporter : SinkFailureReporter := defaultSinkFailureReporter)
    (clock : Clock := Clock.system) : IO (Except ExportError LogSink) := do
  if !enabled then
    pure (.ok (LogSink.disabled "stderr" minSeverityNumber))
  else
    let exporter := Otel.Export.Console.logsExporter config write
    let sink ← buildExporterSink exporter "stderr" minSeverityNumber delivery reporter clock
    pure (.ok sink)

/-- Build a log sink writing rotating flat JSONL records through `Otel.Export.File.logsExporter`.

Only the flat format is supported; `config.console.format` must be `.flat`, otherwise the sink
refuses with `ExportError.operation = "configure"`. Empty path, zero `maxSizeBytes` and zero
`maxSegments` are likewise refused during construction without filesystem activity. A disabled
policy returns an inert sink before format validation or exporter construction, so it performs no
I/O and spawns no worker. -/
def fileSink (config : Config := {}) (minSeverityNumber : Nat := 0) (enabled : Bool := true)
    (delivery : SinkDelivery := .async)
    (reporter : SinkFailureReporter := defaultSinkFailureReporter)
    (clock : Clock := Clock.system) : IO (Except ExportError LogSink) := do
  if !enabled then
    pure (.ok (LogSink.disabled "file" minSeverityNumber))
  else if config.console.format != .flat then
    pure (.error (configureRefusal "file"
      s!"unsupported console format '{consoleFormatName config.console.format}' \
        (only flat is supported)"))
  else
    match Otel.Export.File.logsExporter config with
    | Except.error error => pure (.error error)
    | Except.ok exporter =>
        let sink ← buildExporterSink exporter "file" minSeverityNumber delivery reporter clock
        pure (.ok sink)

/-- Build a log sink from a backend-provided OTLP log exporter factory.

This is the backend-aware OTLP sink construction used by `Otel.Install`: the same format
validation and disabled-policy handling as `otlpSink` run before `makeExporter` is called with
the effective `Config` whose `logs` signal is marked enabled, so no backend session starts for a
disabled sink or unsupported console format. -/
def otlpSinkWithExporter (config : Config := {}) (minSeverityNumber : Nat := 0)
    (enabled : Bool := true) (delivery : SinkDelivery := .async)
    (makeExporter : Config → IO (Except ExportError LogExporter))
    (reporter : SinkFailureReporter := defaultSinkFailureReporter)
    (clock : Clock := Clock.system) : IO (Except ExportError LogSink) := do
  if !enabled then
    pure (.ok (LogSink.disabled "otlp" minSeverityNumber))
  else if config.console.format != .otlp then
    pure (.error (configureRefusal "otlp"
      s!"unsupported console format '{consoleFormatName config.console.format}' \
        (only otlp is supported)"))
  else
    let effective : Config :=
      { config with logs := { config.logs with enabled := true } }
    match ← makeExporter effective with
    | Except.error error => pure (.error error)
    | Except.ok exporter =>
        let sink ← buildExporterSink exporter "otlp" minSeverityNumber delivery reporter clock
        pure (.ok sink)

/-- Build a log sink encoding records as OTLP/HTTP through `Otel.Export.OtlpHttp.logsExporter`.

Encoding follows `config.logs.protocol`: `http/json` passes each `LogRecord` unflattened to
`Otel.Otlp.encodeLogs`, and `http/protobuf` passes it to `Otel.Otlp.Protobuf.encodeLogs`,
preserving typed bodies, ordered and duplicate attributes, timestamps, severity, span context,
resource and scope. The effective `config.logs` signal configuration is enabled on a copy so the
exporter refuses only a missing endpoint or unsupported protocol (surfaced as `ExportError` with
operation `"configure"`). Only the OTLP format is supported; `config.console.format` must be
`.otlp`. A disabled policy returns an inert sink before format validation or exporter
construction, so no transport or worker side effects occur. -/
def otlpSink (config : Config := {}) (minSeverityNumber : Nat := 0) (enabled : Bool := true)
    (delivery : SinkDelivery := .async)
    (transport : Otel.Export.Transport.Transport := Otel.Export.Transport.defaultTransport)
    (reporter : SinkFailureReporter := defaultSinkFailureReporter)
    (clock : Clock := Clock.system) : IO (Except ExportError LogSink) :=
  otlpSinkWithExporter config (minSeverityNumber := minSeverityNumber) (enabled := enabled)
    (delivery := delivery)
    (makeExporter := fun effective =>
      pure (Otel.Export.OtlpHttp.logsExporter effective transport))
    (reporter := reporter) (clock := clock)

end Log

end Otel
