module

public import Otel.Export
public import Otel.Config
public import Otel.Export.Flat
import Std.Sync

/-!
Rotating JSONL file exporters for traces, logs and metrics.

`tracesExporter`, `logsExporter` and `metricsExporter` take a resolved `Otel.Config` and use its
`FileConfig`. Construction returns `Except ExportError Exporter` with no filesystem activity
until export. Construction refuses with `operation = "configure"` and a message naming the
signal and reason when `path` is empty, `maxSizeBytes = 0`, or `maxSegments = 0`. Successful
exporters are named `file-traces`, `file-logs` and `file-metrics`.

Each record is rendered as one flat JSON line from `Otel.Export.Flat` for the signal, followed
by `\n` (a line's size is its UTF-8 byte count including the newline). Lines are appended to the
active file `path`, creating missing parent directories and appending to an existing file. An
empty batch writes nothing and returns `ok ()`.

Rotation happens before writing a line: when the active file is nonempty and
`activeBytes + lineBytes > maxSizeBytes`, the active file is rotated and a fresh `path` starts.
For `maxSegments > 1`, rotation removes `path.(maxSegments-1)` if present, renames
`path.(i)` to `path.(i+1)` for `i` descending from `maxSegments-2` to `1`, and renames `path` to
`path.1`; the total number of segments including the active file never exceeds `maxSegments`.
For `maxSegments = 1`, rotation truncates the active file, discarding prior content. A single
line larger than `maxSizeBytes` is written whole as its own segment and is never split; if a
nonempty active file exists it rotates first so the oversized line starts fresh.

Writes from all file exporter instances in the same process are serialized through a
process-wide mutex, so no two lines interleave and concurrent instances targeting the same path
do not race in-process. Concurrent exporters in separate processes targeting the same path are
outside the guarantee and may race on rotation. Filesystem failures return `ExportError` with
`operation = "export"`, a message naming the signal and path, and the exception text as
`details`; a failure may leave earlier lines of the batch on disk.
-/

public section

namespace Otel.Export.File

private initialize fileWriteMutex : Std.BaseMutex ← Std.BaseMutex.new

private def withFileLock {α : Type} (act : IO α) : IO α := do
  fileWriteMutex.lock
  try
    act
  finally
    fileWriteMutex.unlock

private def configureError (signalName reason : String) : ExportError :=
  { operation := "configure"
    message := s!"file {signalName} exporter refused: {reason}"
    details := ""
    status := none }

private def validate (signalName : String) (fc : FileConfig) : Except ExportError Unit := do
  if fc.path.isEmpty then
    throw (configureError signalName "path is empty")
  if fc.maxSizeBytes == 0 then
    throw (configureError signalName "maxSizeBytes is 0")
  if fc.maxSegments == 0 then
    throw (configureError signalName "maxSegments is 0")
  pure ()

private def segmentPath (active : System.FilePath) (i : Nat) : System.FilePath :=
  System.FilePath.mk s!"{active}.{i}"

private def ensureParent (active : System.FilePath) : IO Unit := do
  match active.parent with
  | some parent =>
      if !parent.toString.isEmpty then
        IO.FS.createDirAll parent
  | none => pure ()

private def activeSize (active : System.FilePath) : IO Nat := do
  if ← active.pathExists then
    let md ← active.metadata
    if md.type != .file then
      throw (IO.userError s!"path '{active}' exists and is not a regular file")
    pure md.byteSize.toNat
  else
    pure 0

private def rotate (active : System.FilePath) (maxSegments : Nat) : IO Unit := do
  if maxSegments == 1 then
    IO.FS.withFile active .write fun _ => pure ()
  else
    let last := segmentPath active (maxSegments - 1)
    if ← last.pathExists then
      IO.FS.removeFile last
    let indices := ((List.range (maxSegments - 1)).filter (fun i => i >= 1)).reverse
    for i in indices do
      let src := segmentPath active i
      let dst := segmentPath active (i + 1)
      if ← src.pathExists then
        IO.FS.rename src dst
    if ← active.pathExists then
      IO.FS.rename active (segmentPath active 1)

private def exportLines {α : Type} (signalName : String) (fc : FileConfig)
    (rows : List α → List String) (records : List α) :
    IO (Except ExportError Unit) := do
  if records.isEmpty then
    pure (Except.ok ())
  else
    let lines := rows records
    let active := System.FilePath.mk fc.path
    try
      withFileLock do
        ensureParent active
        let mut size ← activeSize active
        for text in lines do
          let line := text ++ "\n"
          let lineBytes := line.toUTF8.size
          if size > 0 && size + lineBytes > fc.maxSizeBytes then
            rotate active fc.maxSegments
            size := 0
          IO.FS.withFile active .append fun handle => do
            handle.putStr line
            handle.flush
          size := size + lineBytes
      pure (Except.ok ())
    catch e =>
      pure (Except.error {
        operation := "export"
        message := s!"file {signalName} export failed at '{fc.path}': {e}"
        details := toString e
        status := none })

private def mkExporter {α : Type} (signalName : String) (fc : FileConfig)
    (rows : List α → List String) : Except ExportError (Exporter α) := do
  validate signalName fc
  pure {
    name := s!"file-{signalName}"
    «export» := fun records => exportLines signalName fc rows records }

/-- Build a rotating JSONL file exporter for traces, or refuse a misconfiguration. -/
def tracesExporter (config : Config) : Except ExportError SpanExporter :=
  mkExporter "traces" config.file Otel.Export.Flat.traceRows

/-- Build a rotating JSONL file exporter for logs, or refuse a misconfiguration. -/
def logsExporter (config : Config) : Except ExportError LogExporter :=
  mkExporter "logs" config.file Otel.Export.Flat.logRows

/-- Build a rotating JSONL file exporter for metrics, or refuse a misconfiguration. -/
def metricsExporter (config : Config) : Except ExportError MetricExporter :=
  mkExporter "metrics" config.file Otel.Export.Flat.metricRows

end Otel.Export.File

end
