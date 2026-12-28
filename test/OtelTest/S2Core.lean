import Otel
import Otel.Config
import Otel.Install
import Otel.Testing
import Lean.Data.Json

/-!
Loopback-free behavior contract `CORE2` for the core SDK default install surface.

The executable parses an explicit environment list with `Otel.Config.parse`, installs with the
default `Otel.Install.Options` seams (no OTLP backend passed), emits one deterministic span and one
log record, flushes under a bounded watchdog, and checks the exact installer warnings, rendered
warn-sink messages, console span line, flat JSONL file log row and empty error state. It prints
`PASS CORE2` and exits 0 when every relation holds, or `FAIL CORE2: <detail>` and exits nonzero
otherwise. The source uses only fields and instances shared by the base and S2 `Options` surface.
-/

namespace S2CoreContract

private def fixedTraceId : Otel.TraceId := ⟨0x0102030405060708, 0x090a0b0c0d0e0f10⟩
private def fixedSpanId : Otel.SpanId := ⟨0x1112131415161718⟩
private def fixedNow : Nat := 1700000000000000000

private def require (detail : String) (condition : Bool) : IO Unit :=
  if condition then pure () else throw (IO.userError detail)

private def requireEq {α : Type} [BEq α] [Repr α] (label : String) (actual expected : α) :
    IO Unit :=
  if actual == expected then pure ()
  else throw (IO.userError s!"{label}: expected {repr expected}, got {repr actual}")

private inductive WatchOutcome (α : Type) where
  | value (value : α)
  | failure (detail : String)

private def withWatchdog {α : Type} (ms : UInt32) (label : String) (action : IO α) :
    IO α := do
  let promise ← IO.Promise.new (α := Option (WatchOutcome α))
  let _worker ← IO.asTask (do
    try
      let value ← action
      promise.resolve (some (.value value))
    catch error =>
      promise.resolve (some (.failure (toString error)))) _root_.Task.Priority.dedicated
  let _timer ← IO.asTask (do
    IO.sleep ms
    promise.resolve (some (.failure s!"watchdog timeout: {label} after {ms} ms")))
    _root_.Task.Priority.dedicated
  match ← IO.wait promise.result? with
  | some (some (.value value)) => pure value
  | some (some (.failure detail)) => throw (IO.userError detail)
  | _ => throw (IO.userError s!"watchdog: {label} resolved without an outcome")

private def parseJsonRows (text : String) : List Lean.Json :=
  text.splitOn "\n" |>.filterMap fun line =>
    let trimmed := line.trimAscii.toString
    if trimmed.isEmpty then none
    else
      match Lean.Json.parse trimmed with
      | .ok json => some json
      | .error _ => none

private def field? (json : Lean.Json) (key : String) : Option Lean.Json :=
  match json.getObjVal? key with
  | .ok value => some value
  | .error _ => none

private def strField? (json : Lean.Json) (key : String) : Option String :=
  match field? json key with
  | none => none
  | some value =>
      match value.getStr? with
      | .ok text => some text
      | .error _ => none

private def envList (appLogPath : String) : List (String × String) :=
  [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:9")
  , ("OTEL_TRACES_EXPORTER", "console,otlp")
  , ("OTEL_LOGS_EXPORTER", "file,otlp")
  , ("OTEL_METRICS_EXPORTER", "none")
  , ("OTEL_CONSOLE_FORMAT", "flat")
  , ("OTEL_FILE_PATH", appLogPath)
  , ("OTEL_BSP_SCHEDULE_DELAY", "0")
  , ("OTEL_METRIC_EXPORT_INTERVAL", "0") ]

private def shutdownBundle (bundle : Otel.Install.Telemetry) : IO Unit := do
  try
    let _ ← withWatchdog 5000 "CORE2 shutdown" bundle.shutdown
    pure ()
  catch _ => pure ()

private def runCore2Body (tempDir : System.FilePath) : IO Unit := do
  let appLog := tempDir / "app.log"
  let console ← IO.mkRef ([] : List String)
  let warns ← IO.mkRef ([] : List String)
  let failures ← IO.mkRef ([] : List Otel.ExportFailure)
  let stdout ← IO.mkRef ([] : List String)
  let stderr ← IO.mkRef ([] : List String)
  let opts : Otel.Install.Options :=
    { clock := Otel.Clock.fixed fixedNow 0
      consoleWrite := fun line => console.modify (· ++ [line])
      errorReporter := fun failure => failures.modify (· ++ [failure])
      newTraceId := pure fixedTraceId
      newSpanId := pure fixedSpanId
      warn := fun message => warns.modify (· ++ [message])
      stdoutWrite := fun text => stdout.modify (· ++ [text])
      stderrWrite := fun text => stderr.modify (· ++ [text]) }
  let parsed := Otel.Config.parse (envList appLog.toString)
  let bundle ← Otel.Install.installFromParseResult parsed opts
  try
    let span ← bundle.tracer.startSpan "s2-core-span"
    span.endSpan
    Otel.Logger.info bundle.logger (Otel.Value.string "s2-core-log")
    let _ ← withWatchdog 5000 "CORE2 flush" bundle.flush
    let consoleLines ← console.get
    let warnMessages ← warns.get
    let failureRecords ← failures.get
    let fileContent ←
      if ← appLog.pathExists then IO.FS.readFile appLog else pure ""

    let expectedWarnings : List Otel.Install.InstallWarning :=
      [ .unlinkedProtocol .traces "http/json"
      , .unlinkedProtocol .logs "http/json"
      , .noExporter [.metrics] ]
    let expectedMessages : List String :=
      [ "traces: requested OTLP protocol 'http/json' has no linked backend; exporter omitted"
      , "logs: requested OTLP protocol 'http/json' has no linked backend; exporter omitted"
      , "no exporter configured for signals: metrics" ]

    requireEq "parse warnings" parsed.warnings ([] : List Otel.Warning)
    requireEq "active signals" bundle.activeSignals
      ([Otel.Signal.traces, Otel.Signal.logs] : List Otel.Signal)
    require
      s!"warnings: expected {reprStr expectedWarnings}, got {reprStr bundle.warnings}; \
        controls: consoleLines={consoleLines.length}, \
        fileBytes={fileContent.toUTF8.size}, failureCount={failureRecords.length}"
      (bundle.warnings == expectedWarnings)
    requireEq "rendered warning derivation"
      (expectedWarnings.map Otel.Install.InstallWarning.message) expectedMessages
    requireEq "warn sink messages" warnMessages expectedMessages
    requireEq "error reporter failures" failureRecords
      ([] : List Otel.ExportFailure)

    let consoleRows := parseJsonRows (String.join consoleLines)
    require "console output contains the emitted flat trace row"
      (consoleRows.any fun row =>
        strField? row "signal" == some "trace" &&
          strField? row "name" == some "s2-core-span")

    let fileRows := parseJsonRows fileContent
    require "temporary file contains the emitted flat log row"
      (fileRows.any fun row =>
        strField? row "signal" == some "log" &&
          strField? row "body" == some "s2-core-log")
  catch error =>
    shutdownBundle bundle
    throw error
  shutdownBundle bundle

private def runCore2 : IO Unit := do
  let tempDir ← IO.FS.createTempDir
  let outcome : Except String Unit ←
    try
      runCore2Body tempDir
      pure (.ok ())
    catch error =>
      pure (.error (toString error))
  try IO.FS.removeDirAll tempDir catch _ => pure ()
  match outcome with
  | .ok () => pure ()
  | .error detail => throw (IO.userError detail)

end S2CoreContract

def main : IO UInt32 := do
  let outcome : Except String Unit ←
    try
      S2CoreContract.runCore2
      pure (.ok ())
    catch error =>
      pure (.error (toString error))
  match outcome with
  | .ok () =>
      IO.println "PASS CORE2"
      pure 0
  | .error detail =>
      IO.println s!"FAIL CORE2: {detail}"
      pure 1
