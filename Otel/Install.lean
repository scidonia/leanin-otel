
import Otel.Config
import Otel.Resource
import Otel.Export
import Otel.Export.Transport
import Otel.Export.OtlpHttp
import Otel.Export.OtlpHttpBackend
import Otel.Export.Backend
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
`otlp` selects the first backend in `Options.otlpBackends` (defaulting to
`[Otel.Export.OtlpHttpBackend.backend options.transport]`) whose `protocols` contain the signal's
resolved protocol and uses that backend session's exporter with the signal marked enabled,
`console` uses `Otel.Export.Console` with the configured console format, `flat` uses
`Otel.Export.Console` with the format forced to `.flat` (there is no standalone flat exporter),
and `file` uses `Otel.Export.File`. A requested OTLP protocol outside the known set emits an
`unsupportedProtocol` install warning; a known protocol with no linked backend emits an
`unlinkedProtocol` install warning and adds no OTLP exporter. Both are omitted. An exporter
construction or backend start refusal emits an `exporterRefused` install warning and is omitted.
Multiple usable exporters for one signal fan out through one combined `Exporter` that attempts
every exporter in list order and reports the first error.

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
queue, shuts down each active queue in canonical order, shuts down each started backend session
exactly once, then clears the global slot if its generation still matches; repeated shutdown is
idempotent. Backend sessions start lazily, once per selected backend per installation, and are
shared across all signals and log-sink paths; a disabled SDK or an installation with no matching
OTLP request starts none.

`Options.transport` defaults to `Otel.Export.Transport.defaultTransport`, the repository's pinned
`sc-http-lean` `transport-std` adapter for OTLP/HTTP export (plain HTTP or verified-TLS HTTPS,
per-signal exchange deadlines, optional CA file from the signal's `certificate`), and remains the
injectable HTTP transport seam used by the default `OtlpHttpBackend` and by `Log.otlpSink`.
`Options.otlpBackends` defaults to `none`, which links the default HTTP backend over
`options.transport`; `some backends` links exactly those backends, including `some []` linking
none.
-/


namespace Otel.Install

open Otel.Export.Backend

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
  | unlinkedProtocol (signal : Signal) (protocol : String)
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
  | .unlinkedProtocol signal protocol =>
      s!"{signalLabel signal}: requested OTLP protocol '{protocol}' has no linked backend; \
        exporter omitted"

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
  stdoutWrite : String → IO Unit := IO.print
  stderrWrite : String → IO Unit := IO.eprint
  extraLogSinks : List LogSink := []
  otlpBackends : Option (List OtlpBackend) := none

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

private def effectiveBackends (options : Options) : List OtlpBackend :=
  match options.otlpBackends with
  | some backends => backends
  | none => [Otel.Export.OtlpHttpBackend.backend options.transport]

private structure BackendRegistry where
  backends : List OtlpBackend
  results : IO.Ref (List (Nat × Except ExportError OtlpBackendSession))
  shutdownDone : IO.Ref Bool

private def BackendRegistry.new (backends : List OtlpBackend) : IO BackendRegistry := do
  let results ← IO.mkRef ([] : List (Nat × Except ExportError OtlpBackendSession))
  let shutdownDone ← IO.mkRef false
  pure { backends := backends, results := results, shutdownDone := shutdownDone }

private def BackendRegistry.acquire (registry : BackendRegistry) (index : Nat)
    (backend : OtlpBackend) (config : Config) :
    IO (Except ExportError OtlpBackendSession) := do
  let entries ← registry.results.get
  match entries.find? (fun entry => entry.1 == index) with
  | some (_, result) => pure result
  | none =>
      let result := backend.start config
      registry.results.modify (fun entries => entries ++ [(index, result)])
      pure result

private def BackendRegistry.shutdown (registry : BackendRegistry) : IO Unit := do
  let done ← registry.shutdownDone.get
  if !done then
    registry.shutdownDone.set true
    let entries ← registry.results.get
    for (_, result) in entries do
      match result with
      | .ok session => session.shutdown
      | .error _ => pure ()

private def findBackend? (backends : List OtlpBackend) (protocol : Protocol) :
    Option (Nat × OtlpBackend) :=
  let rec go (index : Nat) : List OtlpBackend → Option (Nat × OtlpBackend)
    | [] => none
    | backend :: rest =>
        if backend.protocols.contains protocol then some (index, backend)
        else go (index + 1) rest
  go 0 backends

private def selectSession (registry : BackendRegistry) (signal : Signal) (config : Config)
    (protocol : Protocol) : IO (Except InstallWarning OtlpBackendSession) := do
  match protocol with
  | .unsupported name => pure (.error (.unsupportedProtocol signal name))
  | known =>
      match findBackend? registry.backends known with
      | none => pure (.error (.unlinkedProtocol signal (Protocol.name known)))
      | some (index, backend) =>
          match ← registry.acquire index backend config with
          | .error error => pure (.error (.exporterRefused signal error))
          | .ok session => pure (.ok session)

private def buildExporterEntries {α : Type} (signal : Signal) (config : Config)
    (signalConfig : SignalConfig) (options : Options) (registry : BackendRegistry)
    (otlp : OtlpBackendSession → Config → Except ExportError (Exporter α))
    (console : Config → (String → IO Unit) → Exporter α)
    (file : Config → Except ExportError (Exporter α)) :
    IO (List (ExporterKind × Exporter α) × List InstallWarning) := do
  let mut built : List (ExporterKind × Exporter α) := []
  let mut warnings : List InstallWarning := []
  for kind in signalConfig.exporters do
    match kind with
    | .none => pure ()
    | .otlp =>
        let effective := setSignalEnabled config signal true
        match ← selectSession registry signal effective signalConfig.protocol with
        | .error warning => warnings := warnings ++ [warning]
        | .ok session =>
            match otlp session effective with
            | .ok exporter => built := built ++ [(kind, exporter)]
            | .error error => warnings := warnings ++ [.exporterRefused signal error]
    | .console =>
        built := built ++ [(kind, console config options.consoleWrite)]
    | .flat =>
        let flatConfig := { config with console := { config.console with format := .flat } }
        built := built ++ [(kind, console flatConfig options.consoleWrite)]
    | .file =>
        match file config with
        | .ok exporter => built := built ++ [(kind, exporter)]
        | .error error => warnings := warnings ++ [.exporterRefused signal error]
  pure (built, warnings)

private def buildExporters {α : Type} (signal : Signal) (config : Config)
    (signalConfig : SignalConfig) (options : Options) (registry : BackendRegistry)
    (otlp : OtlpBackendSession → Config → Except ExportError (Exporter α))
    (console : Config → (String → IO Unit) → Exporter α)
    (file : Config → Except ExportError (Exporter α)) :
    IO (List (Exporter α) × List InstallWarning) := do
  let (entries, warnings) ← buildExporterEntries signal config signalConfig options registry
    otlp console file
  pure (entries.map (fun entry => entry.2), warnings)

private def sinkFailureReporter (options : Options) : SinkFailureReporter :=
  fun failure =>
    options.errorReporter
      { signal := .logs
        error :=
          { operation := failure.error.operation
            message := failure.error.message
            details := failure.error.details
            status := failure.error.status } }

private def adaptLogWriter (exporter : LogExporter) :
    List LogRecord → IO (Except SinkError Unit) := fun batch => do
  let result : Except ExportError Unit ←
    try
      exporter.export batch
    catch e =>
      pure (Except.error (ExportError.ofException "export" e))
  match result with
  | Except.ok () => pure (Except.ok ())
  | Except.error error =>
      pure (Except.error
        { operation := error.operation
          message := error.message
          details := error.details
          status := error.status })

private def batchDeliveryFor (config : Config) : SinkDelivery :=
  .async (capacity := config.batch.maxQueueSize)
    (batchSize := config.batch.maxExportBatchSize)
    (batchDelayMillis := config.batch.scheduleDelayMs)

private def envSinkBaseName : ExporterKind → String
  | .console => "env-console"
  | .flat => "env-flat"
  | .file => "env-file"
  | .otlp => "env-otlp"
  | .none => "env"

private def allocateSinkName (used : List String) (base : String) :
    String × List String :=
  if !used.contains base then
    (base, used ++ [base])
  else
    let rec pick (n : Nat) (fuel : Nat) : String :=
      match fuel with
      | 0 => s!"{base}#{n}"
      | fuel' + 1 =>
          let candidate := s!"{base}#{n}"
          if used.contains candidate then pick (n + 1) fuel' else candidate
    let name := pick 2 (used.length + 1)
    (name, used ++ [name])

private def buildEnvLogSinks (config : Config) (options : Options) (registry : BackendRegistry)
    (used : List String) :
    IO (List LogSink × List InstallWarning × List String) := do
  let (entries, warnings) ← buildExporterEntries Signal.logs config config.logs options registry
    (fun (session : OtlpBackendSession) (c : Config) => session.logsExporter c)
    (fun (c : Config) (write : String → IO Unit) =>
      Otel.Export.Console.logsExporter c write)
    Otel.Export.File.logsExporter
  let mut sinks : List LogSink := []
  let mut usedNames := used
  for (kind, exporter) in entries do
    let (name, nextUsed) := allocateSinkName usedNames (envSinkBaseName kind)
    usedNames := nextUsed
    let sink ← LogSink.create name (minSeverityNumber := 0) (enabled := true)
      (delivery := batchDeliveryFor config)
      (write := adaptLogWriter exporter)
      (reporter := sinkFailureReporter options)
      (clock := options.clock)
    sinks := sinks ++ [sink]
  pure (sinks, warnings, usedNames)

private def configSinkFormat (entry : LogSinkConfig) : ConsoleFormat :=
  match entry.format with
  | some format => format
  | none =>
      match entry.kind with
      | .stdout => .pretty
      | .stderr => .pretty
      | .file => .flat
      | .otlp => .otlp

private def configSinkBaseName : LogSinkKind → String
  | .stdout => "stdout"
  | .stderr => "stderr"
  | .file => "file"
  | .otlp => "otlp"

private def effectiveFileConfig (config : Config) (entry : LogSinkConfig) : FileConfig :=
  if entry.file.path.isEmpty then config.file else entry.file

private def effectiveOtlpSignal (config : Config) (entry : LogSinkConfig) : SignalConfig :=
  match entry.otlp.endpoint with
  | none => { config.logs with enabled := true }
  | some endpoint =>
      if endpoint.isEmpty then { config.logs with enabled := true }
      else { entry.otlp with enabled := true }

private def buildProgrammaticLogSink (config : Config) (options : Options)
    (registry : BackendRegistry) (entry : LogSinkConfig) (name : String) :
    IO (Option LogSink × List InstallWarning) := do
  if !entry.enabled then
    pure (some (LogSink.disabled name entry.minSeverity.number), [])
  else
    let format := configSinkFormat entry
    let minSeverity := entry.minSeverity.number
    let reporter := sinkFailureReporter options
    match entry.kind with
    | .stdout =>
        let sinkConfig := { config with console := { config.console with format := format } }
        match ← Otel.Log.stdoutSink sinkConfig (minSeverityNumber := minSeverity)
            (enabled := true) (delivery := entry.delivery)
            (write := options.stdoutWrite) (reporter := reporter)
            (clock := options.clock) with
        | .ok sink => pure (some sink, [])
        | .error error => pure (none, [.exporterRefused .logs error])
    | .stderr =>
        let sinkConfig := { config with console := { config.console with format := format } }
        match ← Otel.Log.stderrSink sinkConfig (minSeverityNumber := minSeverity)
            (enabled := true) (delivery := entry.delivery)
            (write := options.stderrWrite) (reporter := reporter)
            (clock := options.clock) with
        | .ok sink => pure (some sink, [])
        | .error error => pure (none, [.exporterRefused .logs error])
    | .file =>
        let sinkConfig :=
          { config with
            console := { config.console with format := format }
            file := effectiveFileConfig config entry }
        match ← Otel.Log.fileSink sinkConfig (minSeverityNumber := minSeverity)
            (enabled := true) (delivery := entry.delivery)
            (reporter := reporter) (clock := options.clock) with
        | .ok sink => pure (some sink, [])
        | .error error => pure (none, [.exporterRefused .logs error])
    | .otlp =>
        let signal := effectiveOtlpSignal config entry
        match signal.protocol with
        | .unsupported protocol =>
            pure (none, [.unsupportedProtocol .logs protocol])
        | known =>
            match findBackend? registry.backends known with
            | none =>
                pure (none, [.unlinkedProtocol .logs (Protocol.name known)])
            | some (index, backend) =>
                let sinkConfig :=
                  { config with
                    console := { config.console with format := format }
                    logs := signal }
                match ← Otel.Log.otlpSinkWithExporter sinkConfig
                    (minSeverityNumber := minSeverity) (enabled := true)
                    (delivery := entry.delivery)
                    (fun effective => do
                      match ← registry.acquire index backend effective with
                      | .error error => pure (.error error)
                      | .ok session => pure (session.logsExporter effective))
                    (reporter := reporter) (clock := options.clock) with
                | .ok sink => pure (some sink, [])
                | .error error => pure (none, [.exporterRefused .logs error])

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
  let registry ← BackendRegistry.new (effectiveBackends options)

  let mut tracesQueue : Option (ExportQueue SpanData) := none
  let mut logsQueue : Option (ExportQueue LogRecord) := none
  let mut logSinks : List LogSink := []
  let mut metricsQueue : Option (ExportQueue MetricData) := none

  if config.sdkDisabled then
    installWarnings := installWarnings ++ [.sdkDisabled]
  else
    if config.traces.exporters.isEmpty then
      inertSignals := inertSignals ++ [Signal.traces]
    else
      let (built, warnings) ← buildExporters Signal.traces config config.traces options registry
        (fun (session : OtlpBackendSession) (c : Config) => session.tracesExporter c)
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

    let multiSinkLogs := !config.logSinks.isEmpty || !options.extraLogSinks.isEmpty
    if !multiSinkLogs then
      if config.logs.exporters.isEmpty then
        inertSignals := inertSignals ++ [Signal.logs]
      else
        let (built, warnings) ← buildExporters Signal.logs config config.logs options registry
          (fun (session : OtlpBackendSession) (c : Config) => session.logsExporter c)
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
    else
      let (envSinks, envWarnings, usedAfterEnv) ← buildEnvLogSinks config options registry []
      installWarnings := installWarnings ++ envWarnings
      let mut sinks : List LogSink := envSinks
      let mut usedNames := usedAfterEnv
      let mut configWarnings : List InstallWarning := []
      for entry in config.logSinks do
        let (name, nextUsed) := allocateSinkName usedNames (configSinkBaseName entry.kind)
        usedNames := nextUsed
        let (built?, warnings) ← buildProgrammaticLogSink config options registry entry name
        configWarnings := configWarnings ++ warnings
        match built? with
        | some sink => sinks := sinks ++ [sink]
        | none => pure ()
      installWarnings := installWarnings ++ configWarnings
      for sink in options.extraLogSinks do
        sinks := sinks ++ [sink]
      logSinks := sinks
      if sinks.any (fun sink => sink.enabled) then
        activeSignals := activeSignals ++ [Signal.logs]
      else
        inertSignals := inertSignals ++ [Signal.logs]

    if config.metrics.exporters.isEmpty then
      inertSignals := inertSignals ++ [Signal.metrics]
    else
      let (built, warnings) ← buildExporters Signal.metrics config config.metrics options registry
        (fun (session : OtlpBackendSession) (c : Config) => session.metricsExporter c)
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
    if !logSinks.isEmpty then
      (LoggerProvider.withSinks resource logSinks options.clock).logger scope
    else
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
    Logger.flush logger
    match metricsQueue with
    | some queue => queue.flush
    | none => pure ()

  let shutdown : IO Unit := do
    meterProvider.shutdown
    match tracesQueue with
    | some queue => queue.flush
    | none => pure ()
    Logger.flush logger
    match metricsQueue with
    | some queue => queue.flush
    | none => pure ()
    match tracesQueue with
    | some queue => queue.shutdown
    | none => pure ()
    Logger.shutdown logger
    match metricsQueue with
    | some queue => queue.shutdown
    | none => pure ()
    registry.shutdown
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

