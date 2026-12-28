
import Otel.Config
import Otel.Resource
import Otel.Export
import Otel.Export.Transport
import Otel.Export.OtlpHttp
import Otel.Export.Console
import Otel.Export.File
import Otel.Tracer.Provider
import Otel.Log.Provider
import Otel.Metrics.Provider
import Otel.Global
import Otel.Telemetry

/-!
Installation of a telemetry bundle from resolved configuration and a resource.

`installWithResource`, `install`, `installFromParseResult` and `installFromEnvironment` turn a
resolved `Otel.Config` into a `Telemetry` bundle holding a tracer, logger, meter, resource, scope,
active signal list, warnings and lifecycle operations.

A signal is active when `OTEL_SDK_DISABLED` is not true and its configured exporter list is
nonempty and yields at least one usable exporter. Exporters are built in configured list order:
`otlp` uses `Otel.Export.OtlpHttp` with the signal marked enabled, `console` uses
`Otel.Export.Console` with the configured console format, `flat` uses `Otel.Export.Console` with
the format forced to `.flat` (there is no standalone flat exporter), and `file` uses
`Otel.Export.File`. An `otlp` exporter whose configured protocol is unsupported emits an
`unsupportedProtocol` install warning and is omitted; an exporter construction refusal emits an
`exporterRefused` install warning and is omitted. Multiple usable exporters for one signal fan
out through one combined `Exporter` that attempts every exporter in list order and reports the
first error.

Each active signal gets one bounded export queue using the configured batch settings and one
provider handle. Inactive signals get inert handles. When the SDK is disabled, installation emits
one `sdkDisabled` warning; otherwise every signal left without a usable exporter is grouped into
one `noExporter` warning in canonical `traces`, `logs`, `metrics` order after any per-signal
warnings. Parse warnings are preserved as `.config` entries before install warnings. Every
warning's message is emitted once through `Options.warn` in the same order and returned in
`Telemetry.warnings`.

Every installation populates the process-global telemetry slot (`Otel.Global`) with its tracer,
logger and meter handles and captures the returned generation token. `Telemetry.shutdown`
clears the slot only when that token is still current, so shutting down an older bundle does not
remove a newer installation; calling `Otel.Global.clearTelemetry` resets the slot explicitly.

`Telemetry.flush` performs the metric provider flush and flushes the active trace and log queues.
`Telemetry.shutdown` stops the metric provider (with its final collection), flushes each active
queue, shuts down each active queue in canonical order, then clears the global slot if its
generation still matches; repeated shutdown is idempotent.

`Options.transport` defaults to `Otel.Export.Transport.defaultTransport`, the released
`sc-http-lean` v0.34.2 `transport-std` adapter for OTLP/HTTP export (plain HTTP or verified-TLS
HTTPS, per-signal exchange deadlines, optional CA file from the signal's `certificate`), and
remains the injectable HTTP transport seam for every OTLP/HTTP exporter installation.
-/


namespace Otel.Install

private def signalLabel : Signal → String
  | .traces => "traces"
  | .logs => "logs"
  | .metrics => "metrics"

private def joinWith (separator : String) : List String → String
  | [] => ""
  | [only] => only
  | first :: rest => first ++ separator ++ joinWith separator rest

/-- Installer-level warning; wraps a parse warning or reports bundle composition. -/
inductive InstallWarning where
  | config (warning : Otel.Warning)
  | sdkDisabled
  | noExporter (signals : List Signal)
  | exporterRefused (signal : Signal) (error : ExportError)
  | unsupportedProtocol (signal : Signal) (protocol : String)
  deriving Repr, BEq, Inhabited

namespace InstallWarning

/-- Human-readable single-line message emitted through `Options.warn`. -/
def message : InstallWarning → String
  | .config warning => warning.message
  | .sdkDisabled =>
      "telemetry disabled by OTEL_SDK_DISABLED; all signal handles are inert"
  | .noExporter signals =>
      s!"no exporter configured for signals: {joinWith ", " (signals.map signalLabel)}"
  | .exporterRefused signal error =>
      s!"{signalLabel signal} exporter refused: {error.message}"
  | .unsupportedProtocol signal protocol =>
      s!"{signalLabel signal}: unsupported protocol '{protocol}'; exporter omitted"

end InstallWarning

/-- Injectable seams and defaults for installation. -/
structure Options where
  clock : Clock := Clock.system
  transport : Export.Transport.Transport := Export.Transport.defaultTransport
  consoleWrite : String → IO Unit := IO.println
  errorReporter : ErrorReporter := defaultErrorReporter
  newTraceId : IO TraceId := TraceId.random
  newSpanId : IO SpanId := SpanId.random
  processName : Option String := none
  scopeName : String := "leanin-otel"
  scopeVersion : String := "0.1.0"
  warn : String → IO Unit := fun message =>
    IO.eprintln s!"otel install warning: {message}"

/-- Installed telemetry bundle and its lifecycle operations. -/
structure Telemetry where
  tracer : Tracer
  logger : Logger
  meter : Meter
  resource : Resource
  scope : Scope
  activeSignals : List Signal
  warnings : List InstallWarning
  isInert : Bool
  flush : IO Unit
  shutdown : IO Unit

private def setSignalEnabled (config : Config) (signal : Signal) (enabled : Bool) : Config :=
  match signal with
  | .traces => { config with traces := { config.traces with enabled := enabled } }
  | .logs => { config with logs := { config.logs with enabled := enabled } }
  | .metrics => { config with metrics := { config.metrics with enabled := enabled } }

private def buildExporters {α : Type} (signal : Signal) (config : Config)
    (signalConfig : SignalConfig) (options : Options)
    (otlp : Config → Except ExportError (Exporter α))
    (console : Config → (String → IO Unit) → Exporter α)
    (file : Config → Except ExportError (Exporter α)) :
    IO (List (Exporter α) × List InstallWarning) := do
  let mut built : List (Exporter α) := []
  let mut warnings : List InstallWarning := []
  for kind in signalConfig.exporters do
    match kind with
    | .none => pure ()
    | .otlp =>
        match signalConfig.protocol with
        | .unsupported name =>
            warnings := warnings ++ [.unsupportedProtocol signal name]
        | .httpJson | .httpProtobuf =>
            let effective := setSignalEnabled config signal true
            match otlp effective with
            | .ok exporter => built := built ++ [exporter]
            | .error error => warnings := warnings ++ [.exporterRefused signal error]
    | .console =>
        built := built ++ [console config options.consoleWrite]
    | .flat =>
        let flatConfig := { config with console := { config.console with format := .flat } }
        built := built ++ [console flatConfig options.consoleWrite]
    | .file =>
        match file config with
        | .ok exporter => built := built ++ [exporter]
        | .error error => warnings := warnings ++ [.exporterRefused signal error]
  pure (built, warnings)

private def combineExporters {α : Type} (exporters : List (Exporter α)) : Exporter α :=
  { name := joinWith "+" (exporters.map (fun exporter => exporter.name))
    «export» := fun records => do
      let mut firstError : Option ExportError := none
      for exporter in exporters do
        let result : Except ExportError Unit ←
          try
            exporter.export records
          catch e =>
            pure (Except.error (ExportError.ofException "export" e))
        match result, firstError with
        | .error err, none => firstError := some err
        | _, _ => pure ()
      pure (match firstError with
        | none => Except.ok ()
        | some err => Except.error err) }

private def queueConfigFor (config : Config) : ExportQueueConfig :=
  { capacity := config.batch.maxQueueSize
    batchSize := config.batch.maxExportBatchSize
    batchDelayMillis := config.batch.scheduleDelayMs }

private def installCore (config : Config) (resource : Resource)
    (parseWarnings : List Otel.Warning) (options : Options) : IO Telemetry := do
  let scope : Scope := { name := options.scopeName, version := options.scopeVersion }
  let mut installWarnings : List InstallWarning := []
  let mut activeSignals : List Signal := []
  let mut inertSignals : List Signal := []

  let mut tracesQueue : Option (ExportQueue SpanData) := none
  let mut logsQueue : Option (ExportQueue LogRecord) := none
  let mut metricsQueue : Option (ExportQueue MetricData) := none

  if config.sdkDisabled then
    installWarnings := installWarnings ++ [.sdkDisabled]
  else
    if config.traces.exporters.isEmpty then
      inertSignals := inertSignals ++ [Signal.traces]
    else
      let (built, warnings) ← buildExporters Signal.traces config config.traces options
        (fun (c : Config) => Otel.Export.OtlpHttp.tracesExporter c options.transport)
        (fun (c : Config) (write : String → IO Unit) =>
          Otel.Export.Console.tracesExporter c write)
        Otel.Export.File.tracesExporter
      installWarnings := installWarnings ++ warnings
      if built.isEmpty then
        inertSignals := inertSignals ++ [Signal.traces]
      else
        let queue ← ExportQueue.create Signal.traces (combineExporters built)
          (queueConfigFor config) options.errorReporter options.clock
        tracesQueue := some queue
        activeSignals := activeSignals ++ [Signal.traces]

    if config.logs.exporters.isEmpty then
      inertSignals := inertSignals ++ [Signal.logs]
    else
      let (built, warnings) ← buildExporters Signal.logs config config.logs options
        (fun (c : Config) => Otel.Export.OtlpHttp.logsExporter c options.transport)
        (fun (c : Config) (write : String → IO Unit) =>
          Otel.Export.Console.logsExporter c write)
        Otel.Export.File.logsExporter
      installWarnings := installWarnings ++ warnings
      if built.isEmpty then
        inertSignals := inertSignals ++ [Signal.logs]
      else
        let queue ← ExportQueue.create Signal.logs (combineExporters built)
          (queueConfigFor config) options.errorReporter options.clock
        logsQueue := some queue
        activeSignals := activeSignals ++ [Signal.logs]

    if config.metrics.exporters.isEmpty then
      inertSignals := inertSignals ++ [Signal.metrics]
    else
      let (built, warnings) ← buildExporters Signal.metrics config config.metrics options
        (fun (c : Config) => Otel.Export.OtlpHttp.metricsExporter c options.transport)
        (fun (c : Config) (write : String → IO Unit) =>
          Otel.Export.Console.metricsExporter c write)
        Otel.Export.File.metricsExporter
      installWarnings := installWarnings ++ warnings
      if built.isEmpty then
        inertSignals := inertSignals ++ [Signal.metrics]
      else
        let queue ← ExportQueue.create Signal.metrics (combineExporters built)
          (queueConfigFor config) options.errorReporter options.clock
        metricsQueue := some queue
        activeSignals := activeSignals ++ [Signal.metrics]

    if !inertSignals.isEmpty then
      installWarnings := installWarnings ++ [.noExporter inertSignals]

  let warnings : List InstallWarning :=
    parseWarnings.map InstallWarning.config ++ installWarnings

  let tracerProvider : TracerProvider :=
    match tracesQueue with
    | some queue =>
        { scope := scope
          resource := resource
          clock := options.clock
          sampler := config.sampler
          exportQueue := some queue
          newTraceId := options.newTraceId
          newSpanId := options.newSpanId }
    | none => TracerProvider.inert

  let logger : Logger :=
    match logsQueue with
    | some queue => (LoggerProvider.new resource queue options.clock).logger scope
    | none => Logger.noop scope

  let meterProvider : MeterProvider ←
    match metricsQueue with
    | some queue =>
        MeterProvider.create
          { scope := scope
            resource := resource
            clock := options.clock
            temporality := .cumulative
            exportIntervalMs := config.metricExportIntervalMs
            queue := some queue }
    | none => pure (MeterProvider.inert scope resource)

  let tracer : Tracer := tracerProvider.tracer
  let meter : Meter := meterProvider.meter
  let globalSlotGeneration ←
    Otel.Global.setTelemetry
      { tracer := tracer, logger := logger, meter := meter }

  let flush : IO Unit := do
    meterProvider.flush
    match tracesQueue with
    | some queue => queue.flush
    | none => pure ()
    match logsQueue with
    | some queue => queue.flush
    | none => pure ()

  let shutdown : IO Unit := do
    meterProvider.shutdown
    match tracesQueue with
    | some queue => queue.flush
    | none => pure ()
    match logsQueue with
    | some queue => queue.flush
    | none => pure ()
    match metricsQueue with
    | some queue => queue.flush
    | none => pure ()
    match tracesQueue with
    | some queue => queue.shutdown
    | none => pure ()
    match logsQueue with
    | some queue => queue.shutdown
    | none => pure ()
    match metricsQueue with
    | some queue => queue.shutdown
    | none => pure ()
    Otel.Global.clearIfGeneration globalSlotGeneration

  for warning in warnings do
    options.warn warning.message

  pure
    { tracer := tracer
      logger := logger
      meter := meterProvider.meter
      resource := resource
      scope := scope
      activeSignals := activeSignals
      warnings := warnings
      isInert := activeSignals.isEmpty
      flush := flush
      shutdown := shutdown }

/-- Build a bundle from a resolved config and resource (no parse warnings). -/
def installWithResource (config : Config) (resource : Resource)
    (options : Options := {}) : IO Telemetry :=
  installCore config resource [] options

/-- Build a bundle from a resolved config, deriving the resource with `Resource.build`. -/
def install (config : Config) (options : Options := {}) : IO Telemetry :=
  let resource := Resource.build config options.processName
  installWithResource config resource options

/-- Build a bundle from a parse result, preserving its warnings as `.config` entries first. -/
def installFromParseResult (parsed : ParseResult) (options : Options := {}) : IO Telemetry :=
  let resource := Resource.build parsed.config options.processName
  installCore parsed.config resource parsed.warnings options

/-- Read the process environment, parse it, and install (thin wrapper over the two above). -/
def installFromEnvironment (options : Options := {}) : IO Telemetry := do
  let parsed ← Config.fromEnvironment
  installFromParseResult parsed options

end Otel.Install

