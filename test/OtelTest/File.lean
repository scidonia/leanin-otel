import OtelTest.Foundation
import Otel
import Otel.Config
import Otel.Export
import Otel.Export.Flat
import Otel.Export.File

namespace OtelTest

private def cleanRoot (root : System.FilePath) : IO Unit := do
  if ← root.pathExists then
    IO.FS.removeDirAll root

private def readIfPresent? (p : System.FilePath) : IO (Option String) := do
  if ← p.pathExists then
    pure (some (← IO.FS.readFile p))
  else
    pure none

private def errText (e : Otel.ExportError) : String :=
  s!"{e.operation}: {e.message} ({e.details})"

private def jsonl (lines : List String) : String :=
  String.join (lines.map (fun l => l ++ "\n"))

private def fileConfig (path : String) (maxSizeBytes : Nat := 1000)
    (maxSegments : Nat := 3) : Otel.Config :=
  { file := { path := path, maxSizeBytes := maxSizeBytes, maxSegments := maxSegments } }

private def traceSpan : Otel.SpanData :=
  { ctx := { traceId := ⟨0x0102030405060708, 0x090a0b0c0d0e0f10⟩
             spanId := ⟨0x0001020304050607⟩ }
    name := "file-span"
    startUnixNano := 100
    endUnixNano := 200
    attributes := [("k", Otel.Value.string "v")]
    resource := { attributes := [("service.name", Otel.Value.string "checkout")] }
    scope := { name := "file.tracer", version := "1.0.0" } }

private def traceGolden : String :=
  "{\"signal\":\"trace\",\"timestamp_unix_nano\":\"100\",\"name\":\"file-span\",\"trace_id\":\"0102030405060708090a0b0c0d0e0f10\",\"span_id\":\"0001020304050607\",\"start_unix_nano\":\"100\",\"end_unix_nano\":\"200\",\"kind\":\"internal\",\"status_code\":\"unset\",\"status_message\":\"\",\"events\":[],\"links\":[],\"resource\":{\"service.name\":\"checkout\"},\"scope\":{\"name\":\"file.tracer\",\"version\":\"1.0.0\"},\"attributes\":{\"k\":\"v\"}}"

private def logRecord : Otel.LogRecord :=
  { timeUnixNano := 300
    observedTimeUnixNano := 301
    severityNumber := 9
    severityText := "INFO"
    body := Otel.Value.string "file-log"
    attributes := [("n", Otel.Value.int 1)]
    resource := { attributes := [("service.name", Otel.Value.string "checkout")] }
    scope := { name := "file.logger", version := "1.0.0" } }

private def logGolden : String :=
  "{\"signal\":\"log\",\"timestamp_unix_nano\":\"300\",\"time_unix_nano\":\"300\",\"observed_time_unix_nano\":\"301\",\"severity_number\":9,\"severity_text\":\"INFO\",\"body\":\"file-log\",\"resource\":{\"service.name\":\"checkout\"},\"scope\":{\"name\":\"file.logger\",\"version\":\"1.0.0\"},\"attributes\":{\"n\":\"1\"}}"

private def sumMetric : Otel.MetricData :=
  .sum { name := "file.metric"
         description := "file metric"
         unit := "count"
         temporality := .delta
         monotonic := true
         points := [
           { timeUnixNano := 400
             startUnixNano := 399
             value := .int 7
             attributes := [("a", Otel.Value.string "b")] },
           { timeUnixNano := 401
             startUnixNano := 400
             value := .double 1.5
             attributes := [] }
         ]
         resource := { attributes := [("service.name", Otel.Value.string "checkout")] }
         scope := { name := "file.meter", version := "1.0.0" } }

private def sumP0Golden : String :=
  "{\"signal\":\"metric\",\"metric_kind\":\"sum\",\"name\":\"file.metric\",\"description\":\"file metric\",\"unit\":\"count\",\"timestamp_unix_nano\":\"400\",\"start_unix_nano\":\"399\",\"time_unix_nano\":\"400\",\"attributes\":{\"a\":\"b\"},\"value\":\"7\",\"temporality\":\"delta\",\"monotonic\":true,\"resource\":{\"service.name\":\"checkout\"},\"scope\":{\"name\":\"file.meter\",\"version\":\"1.0.0\"}}"

private def sumP1Golden : String :=
  "{\"signal\":\"metric\",\"metric_kind\":\"sum\",\"name\":\"file.metric\",\"description\":\"file metric\",\"unit\":\"count\",\"timestamp_unix_nano\":\"401\",\"start_unix_nano\":\"400\",\"time_unix_nano\":\"401\",\"attributes\":{},\"value\":1.500000,\"temporality\":\"delta\",\"monotonic\":true,\"resource\":{\"service.name\":\"checkout\"},\"scope\":{\"name\":\"file.meter\",\"version\":\"1.0.0\"}}"

private def rotLog (i : Nat) : Otel.LogRecord :=
  { timeUnixNano := i
    observedTimeUnixNano := i * 10
    severityNumber := i
    severityText := s!"L{i}"
    body := Otel.Value.string s!"b{i}" }

private def rotGolden1 : String :=
  "{\"signal\":\"log\",\"timestamp_unix_nano\":\"1\",\"time_unix_nano\":\"1\",\"observed_time_unix_nano\":\"10\",\"severity_number\":1,\"severity_text\":\"L1\",\"body\":\"b1\",\"resource\":{},\"scope\":{\"name\":\"\",\"version\":\"\"},\"attributes\":{}}"

private def rotGolden2 : String :=
  "{\"signal\":\"log\",\"timestamp_unix_nano\":\"2\",\"time_unix_nano\":\"2\",\"observed_time_unix_nano\":\"20\",\"severity_number\":2,\"severity_text\":\"L2\",\"body\":\"b2\",\"resource\":{},\"scope\":{\"name\":\"\",\"version\":\"\"},\"attributes\":{}}"

private def rotGolden3 : String :=
  "{\"signal\":\"log\",\"timestamp_unix_nano\":\"3\",\"time_unix_nano\":\"3\",\"observed_time_unix_nano\":\"30\",\"severity_number\":3,\"severity_text\":\"L3\",\"body\":\"b3\",\"resource\":{},\"scope\":{\"name\":\"\",\"version\":\"\"},\"attributes\":{}}"

private def rotGolden4 : String :=
  "{\"signal\":\"log\",\"timestamp_unix_nano\":\"4\",\"time_unix_nano\":\"4\",\"observed_time_unix_nano\":\"40\",\"severity_number\":4,\"severity_text\":\"L4\",\"body\":\"b4\",\"resource\":{},\"scope\":{\"name\":\"\",\"version\":\"\"},\"attributes\":{}}"

private def rotGolden5 : String :=
  "{\"signal\":\"log\",\"timestamp_unix_nano\":\"5\",\"time_unix_nano\":\"5\",\"observed_time_unix_nano\":\"50\",\"severity_number\":5,\"severity_text\":\"L5\",\"body\":\"b5\",\"resource\":{},\"scope\":{\"name\":\"\",\"version\":\"\"},\"attributes\":{}}"

private def rotGolden6 : String :=
  "{\"signal\":\"log\",\"timestamp_unix_nano\":\"6\",\"time_unix_nano\":\"6\",\"observed_time_unix_nano\":\"60\",\"severity_number\":6,\"severity_text\":\"L6\",\"body\":\"b6\",\"resource\":{},\"scope\":{\"name\":\"\",\"version\":\"\"},\"attributes\":{}}"

private def rotGolden7 : String :=
  "{\"signal\":\"log\",\"timestamp_unix_nano\":\"7\",\"time_unix_nano\":\"7\",\"observed_time_unix_nano\":\"70\",\"severity_number\":7,\"severity_text\":\"L7\",\"body\":\"b7\",\"resource\":{},\"scope\":{\"name\":\"\",\"version\":\"\"},\"attributes\":{}}"

private def utf8Log : Otel.LogRecord :=
  { timeUnixNano := 1
    observedTimeUnixNano := 10
    severityNumber := 1
    severityText := "U"
    body := Otel.Value.string "ééééé" }

private def utf8Golden : String :=
  "{\"signal\":\"log\",\"timestamp_unix_nano\":\"1\",\"time_unix_nano\":\"1\",\"observed_time_unix_nano\":\"10\",\"severity_number\":1,\"severity_text\":\"U\",\"body\":\"ééééé\",\"resource\":{},\"scope\":{\"name\":\"\",\"version\":\"\"},\"attributes\":{}}"

private def checkFl1Signal {α : Type} (h : Harness) (signal : String) (root : System.FilePath)
    (build : Otel.Config → Except Otel.ExportError (Otel.Exporter α))
    (empty : List α) : IO Unit := do
  let active := root / "valid" / s!"{signal}.jsonl"
  let expectRefusal (label field : String) (cfg : Otel.Config) : IO Unit := do
    match build cfg with
    | Except.ok _ =>
        check h s!"FL1 {signal} {label} is refused" false "construction returned Ok"
    | Except.error e =>
        checkEq h s!"FL1 {signal} {label} operation is configure" e.operation "configure"
        checkEq h s!"FL1 {signal} {label} status is none" e.status (none : Option Nat)
        checkEq h s!"FL1 {signal} {label} details are empty" e.details ""
        check h s!"FL1 {signal} {label} message names signal and field"
          (e.message.contains signal && e.message.contains field)
          s!"message was '{e.message}'"
  expectRefusal "empty path" "path" (fileConfig "")
  expectRefusal "zero maxSizeBytes" "maxSizeBytes"
    (fileConfig active.toString 0 3)
  expectRefusal "zero maxSegments" "maxSegments"
    (fileConfig active.toString 1000 0)
  check h s!"FL1 {signal} refusals create no path" !(← active.pathExists)
  check h s!"FL1 {signal} refusals create no parent"
    !(← (root / "valid").pathExists)
  match build (fileConfig active.toString 1000 3) with
  | Except.error e =>
      check h s!"FL1 {signal} valid construction succeeds" false (errText e)
  | Except.ok exporter =>
      checkEq h s!"FL1 {signal} exporter name" exporter.name s!"file-{signal}"
      check h s!"FL1 {signal} construction creates no path" !(← active.pathExists)
      check h s!"FL1 {signal} construction creates no parent"
        !(← (root / "valid").pathExists)
      match ← exporter.export empty with
      | Except.ok () =>
          check h s!"FL1 {signal} empty export returns ok" true
      | Except.error e =>
          check h s!"FL1 {signal} empty export returns ok" false (errText e)
      check h s!"FL1 {signal} empty export leaves path absent" !(← active.pathExists)

private def checkFl2Signal {α : Type} (h : Harness) (signal : String) (root : System.FilePath)
    (build : Otel.Config → Except Otel.ExportError (Otel.Exporter α))
    (records : List α) (goldenLines : List String) : IO Unit := do
  let active := root / "nested" / "deep" / s!"{signal}.jsonl"
  let expected := jsonl goldenLines
  match build (fileConfig active.toString 100000 5) with
  | Except.error e =>
      check h s!"FL2 {signal} valid construction succeeds" false (errText e)
  | Except.ok exporter =>
      match ← exporter.export records with
      | Except.ok () =>
          check h s!"FL2 {signal} first export succeeds" true
      | Except.error e =>
          check h s!"FL2 {signal} first export succeeds" false (errText e)
      check h s!"FL2 {signal} creates missing parent directories" (← active.pathExists)
      match ← readIfPresent? active with
      | some content =>
          checkEq h s!"FL2 {signal} active file holds flat JSONL" content expected
      | none =>
          check h s!"FL2 {signal} active file exists" false "missing"
      match ← exporter.export records with
      | Except.ok () =>
          check h s!"FL2 {signal} second export succeeds" true
      | Except.error e =>
          check h s!"FL2 {signal} second export succeeds" false (errText e)
      match ← readIfPresent? active with
      | some content =>
          checkEq h s!"FL2 {signal} second export appends after prior bytes"
            content (expected ++ expected)
      | none =>
          check h s!"FL2 {signal} active file exists after append" false "missing"
      match ← exporter.export [] with
      | Except.ok () =>
          check h s!"FL2 {signal} empty export after content succeeds" true
      | Except.error e =>
          check h s!"FL2 {signal} empty export after content succeeds" false (errText e)
      match ← readIfPresent? active with
      | some content =>
          checkEq h s!"FL2 {signal} empty export leaves bytes unchanged"
            content (expected ++ expected)
      | none =>
          check h s!"FL2 {signal} active file exists after empty export" false "missing"

private def checkFl3 (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-file-fl3"
  cleanRoot root
  try
    let active := root / "rot.log"
    let allLines := [
      rotGolden1, rotGolden2, rotGolden3, rotGolden4, rotGolden5, rotGolden6, rotGolden7 ]
    let lengths := allLines.map (fun l => (l ++ "\n").toUTF8.size)
    let lineLen := lengths.head!
    check h "FL3 fixture lines have equal byte length"
      (lengths.all (fun n => n == lineLen))
    let maxSizeBytes := 2 * lineLen
    match Otel.Export.File.logsExporter
        (fileConfig active.toString maxSizeBytes 3) with
    | Except.error e =>
        check h "FL3 constructs rotating logs exporter" false (errText e)
    | Except.ok exporter =>
        let expectedStates : List (String × Option String × Option String) := [
          (by exact rotGolden1 ++ "\n", none, none),
          (by exact rotGolden1 ++ "\n" ++ rotGolden2 ++ "\n", none, none),
          (by exact rotGolden3 ++ "\n",
            some (rotGolden1 ++ "\n" ++ rotGolden2 ++ "\n"), none),
          (by exact rotGolden3 ++ "\n" ++ rotGolden4 ++ "\n",
            some (rotGolden1 ++ "\n" ++ rotGolden2 ++ "\n"), none),
          (by exact rotGolden5 ++ "\n",
            some (rotGolden3 ++ "\n" ++ rotGolden4 ++ "\n"),
            some (rotGolden1 ++ "\n" ++ rotGolden2 ++ "\n")),
          (by exact rotGolden5 ++ "\n" ++ rotGolden6 ++ "\n",
            some (rotGolden3 ++ "\n" ++ rotGolden4 ++ "\n"),
            some (rotGolden1 ++ "\n" ++ rotGolden2 ++ "\n")),
          (by exact rotGolden7 ++ "\n",
            some (rotGolden5 ++ "\n" ++ rotGolden6 ++ "\n"),
            some (rotGolden3 ++ "\n" ++ rotGolden4 ++ "\n"))
        ]
        for idx in List.range 7 do
          let i := idx + 1
          let _ ← exporter.export [rotLog i]
          match expectedStates[idx]? with
          | none => pure ()
          | some (expActive, expSeg1, expSeg2) =>
              let gotActive ← readIfPresent? active
              let gotSeg1 ← readIfPresent? (System.FilePath.mk s!"{active}.1")
              let gotSeg2 ← readIfPresent? (System.FilePath.mk s!"{active}.2")
              let gotSeg3 ← readIfPresent? (System.FilePath.mk s!"{active}.3")
              checkEq h s!"FL3 step {i} active content" gotActive (some expActive)
              checkEq h s!"FL3 step {i} segment 1 content" gotSeg1 expSeg1
              checkEq h s!"FL3 step {i} segment 2 content" gotSeg2 expSeg2
              checkEq h s!"FL3 step {i} has no segment 3" gotSeg3 (none : Option String)
              let count := (if gotActive.isSome then 1 else 0) +
                (if gotSeg1.isSome then 1 else 0) +
                (if gotSeg2.isSome then 1 else 0) +
                (if gotSeg3.isSome then 1 else 0)
              check h s!"FL3 step {i} total segments at most maxSegments"
                (count <= 3) s!"count was {count}"
  finally
    cleanRoot root

private def checkFl4 (h : Harness) : IO Unit := do
  -- (a) a line larger than maxSizeBytes is written whole, and a nonempty active file rotates first.
  let rootA : System.FilePath := ".tmp-file-fl4a"
  cleanRoot rootA
  try
    let active := rootA / "oversized.log"
    match Otel.Export.File.logsExporter (fileConfig active.toString 1 3) with
    | Except.error e => check h "FL4a constructs exporter" false (errText e)
    | Except.ok exporter =>
        let _ ← exporter.export [rotLog 1]
        checkEq h "FL4a oversized line written whole"
          (← readIfPresent? active) (some (rotGolden1 ++ "\n"))
        checkEq h "FL4a first oversized line creates no segment 1"
          (← readIfPresent? (System.FilePath.mk s!"{active}.1")) (none : Option String)
        let _ ← exporter.export [rotLog 2]
        checkEq h "FL4a active rotates before oversized line"
          (← readIfPresent? active) (some (rotGolden2 ++ "\n"))
        checkEq h "FL4a rotated previous oversized line stays whole"
          (← readIfPresent? (System.FilePath.mk s!"{active}.1"))
          (some (rotGolden1 ++ "\n"))
        checkEq h "FL4a no segment 2 is created"
          (← readIfPresent? (System.FilePath.mk s!"{active}.2")) (none : Option String)
  finally
    cleanRoot rootA
  -- (b) maxSegments = 1 discards prior content on rotation and creates no path.1.
  let rootB : System.FilePath := ".tmp-file-fl4b"
  cleanRoot rootB
  try
    let active := rootB / "single.log"
    let lineLen := (rotGolden1 ++ "\n").toUTF8.size
    match Otel.Export.File.logsExporter (fileConfig active.toString lineLen 1) with
    | Except.error e => check h "FL4b constructs exporter" false (errText e)
    | Except.ok exporter =>
        let _ ← exporter.export [rotLog 1]
        checkEq h "FL4b first line fills active"
          (← readIfPresent? active) (some (rotGolden1 ++ "\n"))
        let _ ← exporter.export [rotLog 2]
        checkEq h "FL4b maxSegments=1 truncates prior content"
          (← readIfPresent? active) (some (rotGolden2 ++ "\n"))
        checkEq h "FL4b maxSegments=1 creates no segment 1"
          (← readIfPresent? (System.FilePath.mk s!"{active}.1")) (none : Option String)
  finally
    cleanRoot rootB
  -- (c) rotation measures UTF-8 bytes including the newline, not code points.
  let rootC : System.FilePath := ".tmp-file-fl4c"
  cleanRoot rootC
  try
    let active := rootC / "utf8.log"
    let lineText := utf8Golden ++ "\n"
    let byteLen := lineText.toUTF8.size
    let charLen := lineText.toList.length
    let maxSizeBytes := 2 * charLen + 1
    check h "FL4c chosen maxSizeBytes distinguishes code points from UTF-8 bytes"
      (2 * charLen <= maxSizeBytes && maxSizeBytes < 2 * byteLen)
      s!"chars={charLen}, bytes={byteLen}, max={maxSizeBytes}"
    match Otel.Export.File.logsExporter (fileConfig active.toString maxSizeBytes 3) with
    | Except.error e => check h "FL4c constructs exporter" false (errText e)
    | Except.ok exporter =>
        let _ ← exporter.export [utf8Log]
        checkEq h "FL4c first multi-byte line is active"
          (← readIfPresent? active) (some lineText)
        let _ ← exporter.export [utf8Log]
        checkEq h "FL4c byte-count overflow rotates active file"
          (← readIfPresent? active) (some lineText)
        checkEq h "FL4c rotated multi-byte line is in segment 1"
          (← readIfPresent? (System.FilePath.mk s!"{active}.1")) (some lineText)
        checkEq h "FL4c byte-count rotation creates no segment 2"
          (← readIfPresent? (System.FilePath.mk s!"{active}.2")) (none : Option String)
  finally
    cleanRoot rootC

private def checkFl5Signal {α : Type} (h : Harness) (signal : String) (root : System.FilePath)
    (build : Otel.Config → Except Otel.ExportError (Otel.Exporter α))
    (records : List α) : IO Unit := do
  let targetDir := root / "target"
  let cfg := fileConfig targetDir.toString 1000 3
  match build cfg with
  | Except.error e =>
      check h s!"FL5 {signal} constructs exporter before export" false (errText e)
  | Except.ok exporter =>
      match ← exporter.export records with
      | Except.ok () =>
          check h s!"FL5 {signal} directory target reports IO failure" false "returned ok"
      | Except.error e =>
          checkEq h s!"FL5 {signal} operation is export" e.operation "export"
          checkEq h s!"FL5 {signal} status is none" e.status (none : Option Nat)
          check h s!"FL5 {signal} message names signal and path"
            (e.message.contains signal && e.message.contains targetDir.toString)
            s!"message was '{e.message}'"
          check h s!"FL5 {signal} details carry underlying IO error"
            (e.details.contains "not a regular file") s!"details was '{e.details}'"

private def checkFl5 (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-file-fl5"
  cleanRoot root
  try
    IO.FS.createDirAll (root / "target")
    checkFl5Signal h "traces" root
      (fun cfg => Otel.Export.File.tracesExporter cfg) [traceSpan]
    checkFl5Signal h "logs" root
      (fun cfg => Otel.Export.File.logsExporter cfg) [logRecord]
    checkFl5Signal h "metrics" root
      (fun cfg => Otel.Export.File.metricsExporter cfg) [sumMetric]
  finally
    cleanRoot root

def checkFile (h : Harness) : IO Unit := do
  -- FL1: construction refusals and empty-batch no-op.
  let root1 : System.FilePath := ".tmp-file-fl1"
  cleanRoot root1
  try
    checkFl1Signal h "traces" root1
      (fun cfg => Otel.Export.File.tracesExporter cfg) ([] : List Otel.SpanData)
    checkFl1Signal h "logs" root1
      (fun cfg => Otel.Export.File.logsExporter cfg) ([] : List Otel.LogRecord)
    checkFl1Signal h "metrics" root1
      (fun cfg => Otel.Export.File.metricsExporter cfg) ([] : List Otel.MetricData)
  finally
    cleanRoot root1
  -- FL2: append flat JSONL for all three signals.
  let root2 : System.FilePath := ".tmp-file-fl2"
  cleanRoot root2
  try
    checkFl2Signal h "traces" root2
      (fun cfg => Otel.Export.File.tracesExporter cfg) [traceSpan] [traceGolden]
    checkFl2Signal h "logs" root2
      (fun cfg => Otel.Export.File.logsExporter cfg) [logRecord] [logGolden]
    checkFl2Signal h "metrics" root2
      (fun cfg => Otel.Export.File.metricsExporter cfg) [sumMetric]
      [sumP0Golden, sumP1Golden]
  finally
    cleanRoot root2
  checkFl3 h
  checkFl4 h
  checkFl5 h

end OtelTest
