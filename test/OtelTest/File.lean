import OtelTest.Foundation
import Otel
import Otel.Config
import Otel.Export
import Otel.Export.Flat
import Otel.Export.File
import Otel.Log.Provider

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

private def flbAwait {α : Type} (t : Task α) (timeoutMs : Nat := 3000) : IO (Option α) := do
  let mut waited := 0
  while !(← IO.hasFinished t) && waited < timeoutMs do
    IO.sleep 5
    waited := waited + 5
  if ← IO.hasFinished t then
    pure (some t.get)
  else
    pure none

private def flbRunBounded {α : Type} (act : IO α) (timeoutMs : Nat := 3000) :
    IO (Option α) := do
  let t ← IO.asTask act
  match ← flbAwait t timeoutMs with
  | some (Except.ok a) => pure (some a)
  | some (Except.error _) => pure none
  | none => pure none

private def fileSinkConfig (path : String) (maxSizeBytes : Nat := 1000)
    (maxSegments : Nat := 3) : Otel.Config :=
  { console := { format := .flat }
    file := { path := path, maxSizeBytes := maxSizeBytes, maxSegments := maxSegments } }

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

private def checkFl6Refusals (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-file-fl6-refuse"
  cleanRoot root
  try
    let active := root / "refuse.log"
    let checkRefusal (label : String) (cfg : Otel.Config) : IO Unit := do
      match ← Otel.Log.fileSink cfg (delivery := .direct) with
      | Except.ok _ => check h label false "construction returned Ok"
      | Except.error e =>
          checkEq h s!"{label} operation is configure" e.operation "configure"
          checkEq h s!"{label} status is none" e.status (none : Option Nat)
          checkEq h s!"{label} details are empty" e.details ""
          check h s!"{label} message names refusal"
            (e.message.contains "refused") s!"message was '{e.message}'"
    checkRefusal "FL6 file sink refuses pretty format"
      { console := { format := .pretty }
        file := { path := active.toString, maxSizeBytes := 1000, maxSegments := 3 } }
    checkRefusal "FL6 file sink refuses otlp format"
      { console := { format := .otlp }
        file := { path := active.toString, maxSizeBytes := 1000, maxSegments := 3 } }
    checkRefusal "FL6 file sink refuses empty path" (fileSinkConfig "" 1000 3)
    checkRefusal "FL6 file sink refuses zero maxSizeBytes"
      (fileSinkConfig active.toString 0 3)
    checkRefusal "FL6 file sink refuses zero maxSegments"
      (fileSinkConfig active.toString 1000 0)
    check h "FL6 refusals create no path" !(← active.pathExists)
    check h "FL6 refusals create no parent" !(← root.pathExists)
    match ← Otel.Log.fileSink
        { console := { format := .pretty }, file := { path := active.toString } }
        (enabled := false) with
    | Except.error e => check h "FL6 disabled file sink constructs" false (errText e)
    | Except.ok sink =>
        check h "FL6 disabled file sink is disabled" (!sink.enabled)
        checkEq h "FL6 disabled file sink keeps name" sink.name "file"
        checkEq h "FL6 disabled file sink accepts no severity"
          (sink.accepts 0, sink.accepts 24) (false, false)
        sink.submit (rotLog 1)
        sink.submitSync (rotLog 1)
        sink.flush
        sink.shutdown
        let st ← sink.stats
        checkEq h "FL6 disabled file sink leaves stats zero"
          (st.accepted, st.exportedRecords, st.failedRecords, st.pendingRecords,
            st.shutdownRequested, st.stopped)
          (0, 0, 0, 0, false, false)
    check h "FL6 disabled file sink creates no path" !(← active.pathExists)
    match ← Otel.Log.fileSink (fileSinkConfig "" 1000 3) (enabled := false) with
    | Except.error e =>
        check h "FL6 disabled empty-path file sink constructs" false (errText e)
    | Except.ok sink =>
        check h "FL6 disabled empty-path file sink is disabled" (!sink.enabled)
  finally
    cleanRoot root

private def checkFl6Rotation (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-file-fl6-rot"
  cleanRoot root
  try
    let active := root / "rot.log"
    let allLines := [
      rotGolden1, rotGolden2, rotGolden3, rotGolden4, rotGolden5, rotGolden6, rotGolden7 ]
    let lengths := allLines.map (fun l => (l ++ "\n").toUTF8.size)
    let lineLen := lengths.head!
    check h "FL6 fixture lines have equal byte length"
      (lengths.all (fun n => n == lineLen))
    let maxSizeBytes := 2 * lineLen
    match ← Otel.Log.fileSink (fileSinkConfig active.toString maxSizeBytes 3)
        (delivery := .direct) with
    | Except.error e =>
        check h "FL6 rotating file sink constructs" false (errText e)
    | Except.ok sink =>
        checkEq h "FL6 rotating file sink name" sink.name "file"
        check h "FL6 rotating file sink enabled" sink.enabled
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
          sink.submit (rotLog i)
          match expectedStates[idx]? with
          | none => pure ()
          | some (expActive, expSeg1, expSeg2) =>
              let gotActive ← readIfPresent? active
              let gotSeg1 ← readIfPresent? (System.FilePath.mk s!"{active}.1")
              let gotSeg2 ← readIfPresent? (System.FilePath.mk s!"{active}.2")
              let gotSeg3 ← readIfPresent? (System.FilePath.mk s!"{active}.3")
              checkEq h s!"FL6 step {i} active content" gotActive (some expActive)
              checkEq h s!"FL6 step {i} segment 1 content" gotSeg1 expSeg1
              checkEq h s!"FL6 step {i} segment 2 content" gotSeg2 expSeg2
              checkEq h s!"FL6 step {i} has no segment 3" gotSeg3 (none : Option String)
              let count := (if gotActive.isSome then 1 else 0) +
                (if gotSeg1.isSome then 1 else 0) +
                (if gotSeg2.isSome then 1 else 0) +
                (if gotSeg3.isSome then 1 else 0)
              check h s!"FL6 step {i} total segments at most maxSegments"
                (count <= 3) s!"count was {count}"
        let st ← sink.stats
        checkEq h "FL6 rotating file sink stats count exported records"
          (st.accepted, st.exportedRecords, st.failedRecords, st.pendingRecords,
            st.overflowDrops, st.shutdownDrops)
          (7, 7, 0, 0, 0, 0)
        sink.shutdown
  finally
    cleanRoot root

private def checkFl6LoggerAsync (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-file-fl6-async"
  cleanRoot root
  try
    let active := root / "nested" / "logs.jsonl"
    match ← Otel.Log.fileSink (fileSinkConfig active.toString 100000 3)
        (minSeverityNumber := 9)
        (delivery := .async (capacity := 16) (batchSize := 8) (batchDelayMillis := 0))
        (clock := Otel.Clock.fixed 5) with
    | Except.error e => check h "FL6 async file sink constructs" false (errText e)
    | Except.ok sink =>
        let resource : Otel.Resource :=
          { attributes := [("service.name", Otel.Value.string "file-async-svc")] }
        let scope : Otel.Scope := { name := "file.async.scope", version := "1.0" }
        let provider := Otel.LoggerProvider.withSinks resource [sink] (Otel.Clock.fixed 5)
        let logger := provider.logger scope
        try
          Otel.Logger.info logger (Otel.Value.string "first") [("n", Otel.Value.int 1)]
          Otel.Logger.debug logger (Otel.Value.string "below-threshold")
          Otel.Logger.warn logger (Otel.Value.string "second") [("n", Otel.Value.int 2)]
          let flushed ← flbRunBounded (Otel.Logger.flush logger) 3000
          check h "FL6 async file sink flush completes within timeout" flushed.isSome
          let infoRec : Otel.LogRecord :=
            { timeUnixNano := 5
              observedTimeUnixNano := 5
              severityNumber := 9
              severityText := "INFO"
              body := Otel.Value.string "first"
              attributes := [("n", Otel.Value.int 1)]
              resource := resource
              scope := scope }
          let warnRec : Otel.LogRecord :=
            { infoRec with
              severityNumber := 13
              severityText := "WARN"
              body := Otel.Value.string "second"
              attributes := [("n", Otel.Value.int 2)] }
          let expected := jsonl (Otel.Export.Flat.logRows [infoRec, warnRec])
          checkEq h "FL6 async file sink creates parents and writes flat JSONL in order"
            (← readIfPresent? active) (some expected)
          let stats ← Otel.Logger.sinkStats logger
          checkEq h "FL6 async file sink filters below threshold and counts exported"
            (stats.map (fun e => (e.1, e.2.accepted, e.2.exportedRecords, e.2.failedRecords)))
            [("file", 2, 2, 0)]
        finally
          let _ ← flbRunBounded (Otel.Logger.shutdown logger) 3000
          pure ()
  finally
    cleanRoot root

private def checkFl6Failure (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-file-fl6-fail"
  cleanRoot root
  try
    let targetDir := root / "target"
    IO.FS.createDirAll targetDir
    let failures ← IO.mkRef ([] : List Otel.SinkFailure)
    match ← Otel.Log.fileSink (fileSinkConfig targetDir.toString 1000 3)
        (delivery := .direct)
        (reporter := fun f => failures.modify (fun xs => xs ++ [f])) with
    | Except.error e => check h "FL6 failure file sink constructs" false (errText e)
    | Except.ok sink =>
        sink.submit (rotLog 1)
        let fs ← failures.get
        checkEq h "FL6 file write failure reports one SinkFailure" fs.length 1
        match fs with
        | [failure] =>
            checkEq h "FL6 file failure names file sink" failure.sink "file"
            checkEq h "FL6 file failure operation is export" failure.error.operation "export"
            check h "FL6 file failure message names file logs export and path"
              (failure.error.message.contains "file logs export failed" &&
                failure.error.message.contains targetDir.toString)
              s!"message was '{failure.error.message}'"
            check h "FL6 file failure details carry IO error"
              (failure.error.details.contains "not a regular file")
              s!"details was '{failure.error.details}'"
        | _ => pure ()
        let st ← sink.stats
        checkEq h "FL6 file failure stats count failed record and batch"
          (st.accepted, st.exportedRecords, st.failedRecords, st.failedBatches)
          (1, 0, 1, 1)
  finally
    cleanRoot root

private def checkFl6 (h : Harness) : IO Unit := do
  checkFl6Refusals h
  checkFl6Rotation h
  checkFl6LoggerAsync h
  checkFl6Failure h

private def checkLsb2Rotation (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-file-lsb2-rot"
  cleanRoot root
  try
    let active := root / "rot.log"
    let allLines := [
      rotGolden1, rotGolden2, rotGolden3, rotGolden4, rotGolden5, rotGolden6, rotGolden7 ]
    let lengths := allLines.map (fun l => (l ++ "\n").toUTF8.size)
    let lineLen := lengths.head!
    check h "LSB2 rotation fixture lines have equal byte length"
      (lengths.all (fun n => n == lineLen))
    let maxSizeBytes := 2 * lineLen
    match ← Otel.Log.fileSink (fileSinkConfig active.toString maxSizeBytes 3)
        (delivery := .direct) with
    | Except.error e =>
        check h "LSB2 rotating file sink constructs" false (errText e)
    | Except.ok sink =>
        checkEq h "LSB2 rotating file sink name" sink.name "file"
        check h "LSB2 rotating file sink enabled" sink.enabled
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
          sink.submit (rotLog i)
          match expectedStates[idx]? with
          | none => pure ()
          | some (expActive, expSeg1, expSeg2) =>
              let gotActive ← readIfPresent? active
              let gotSeg1 ← readIfPresent? (System.FilePath.mk s!"{active}.1")
              let gotSeg2 ← readIfPresent? (System.FilePath.mk s!"{active}.2")
              let gotSeg3 ← readIfPresent? (System.FilePath.mk s!"{active}.3")
              checkEq h s!"LSB2 step {i} active content" gotActive (some expActive)
              checkEq h s!"LSB2 step {i} segment 1 content" gotSeg1 expSeg1
              checkEq h s!"LSB2 step {i} segment 2 content" gotSeg2 expSeg2
              checkEq h s!"LSB2 step {i} has no segment 3" gotSeg3 (none : Option String)
              let count := (if gotActive.isSome then 1 else 0) +
                (if gotSeg1.isSome then 1 else 0) +
                (if gotSeg2.isSome then 1 else 0) +
                (if gotSeg3.isSome then 1 else 0)
              check h s!"LSB2 step {i} total segments at most maxSegments"
                (count <= 3) s!"count was {count}"
        let st ← sink.stats
        checkEq h "LSB2 rotation stats count accepted and exported records"
          (st.accepted, st.exportedRecords, st.failedRecords, st.pendingRecords,
            st.overflowDrops, st.shutdownDrops)
          (7, 7, 0, 0, 0, 0)
        sink.shutdown
  finally
    cleanRoot root

private def checkLsb2Async (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-file-lsb2-async"
  cleanRoot root
  try
    let active := root / "nested" / "logs.jsonl"
    match ← Otel.Log.fileSink (fileSinkConfig active.toString 100000 3)
        (minSeverityNumber := 9)
        (delivery := .async (capacity := 16) (batchSize := 8) (batchDelayMillis := 0))
        (clock := Otel.Clock.fixed 5) with
    | Except.error e => check h "LSB2 async file sink constructs" false (errText e)
    | Except.ok sink =>
        let resource : Otel.Resource :=
          { attributes := [("service.name", Otel.Value.string "lsb2-svc")] }
        let scope : Otel.Scope := { name := "lsb2.scope", version := "1.0" }
        let provider := Otel.LoggerProvider.withSinks resource [sink] (Otel.Clock.fixed 5)
        let logger := provider.logger scope
        try
          Otel.Logger.info logger (Otel.Value.string "first") [("n", Otel.Value.int 1)]
          Otel.Logger.debug logger (Otel.Value.string "below-threshold")
          Otel.Logger.warn logger (Otel.Value.string "second") [("n", Otel.Value.int 2)]
          let flushed ← flbRunBounded (Otel.Logger.flush logger) 3000
          check h "LSB2 async file sink flush completes within bound" flushed.isSome
          let infoRec : Otel.LogRecord :=
            { timeUnixNano := 5
              observedTimeUnixNano := 5
              severityNumber := 9
              severityText := "INFO"
              body := Otel.Value.string "first"
              attributes := [("n", Otel.Value.int 1)]
              resource := resource
              scope := scope }
          let warnRec : Otel.LogRecord :=
            { infoRec with
              severityNumber := 13
              severityText := "WARN"
              body := Otel.Value.string "second"
              attributes := [("n", Otel.Value.int 2)] }
          let expected := jsonl (Otel.Export.Flat.logRows [infoRec, warnRec])
          check h "LSB2 async file sink creates missing parents" (← active.pathExists)
          let content ← readIfPresent? active
          checkEq h "LSB2 async file sink writes flat JSONL for accepted records in order"
            content (some expected)
          check h "LSB2 async file sink omits below-threshold debug record"
            (match content with
             | some c => !c.contains "below-threshold"
             | none => false)
            "below-threshold record was written or file missing"
          let stats ← Otel.Logger.sinkStats logger
          checkEq h "LSB2 async file sink stats count accepted and exported records"
            (stats.map (fun e => (e.1, e.2.accepted, e.2.exportedRecords,
              e.2.failedRecords)))
            [("file", 2, 2, 0)]
        finally
          let _ ← flbRunBounded (Otel.Logger.shutdown logger) 3000
          pure ()
  finally
    cleanRoot root

private def checkLsb2Refusals (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-file-lsb2-refuse"
  cleanRoot root
  try
    let active := root / "nested" / "refuse.log"
    let checkRefusal (label expectedFragment : String) (cfg : Otel.Config) : IO Unit := do
      match ← Otel.Log.fileSink cfg (delivery := .direct) with
      | Except.ok _ => check h label false "construction returned Ok"
      | Except.error e =>
          checkEq h s!"{label} operation is configure" e.operation "configure"
          checkEq h s!"{label} status is none" e.status (none : Option Nat)
          checkEq h s!"{label} details are empty" e.details ""
          check h s!"{label} message names refusal"
            (e.message.contains "refused") s!"message was '{e.message}'"
          check h s!"{label} message names {expectedFragment}"
            (e.message.contains expectedFragment) s!"message was '{e.message}'"
    checkRefusal "LSB2 file refuses pretty format" "pretty"
      { console := { format := .pretty }
        file := { path := active.toString, maxSizeBytes := 1000, maxSegments := 3 } }
    checkRefusal "LSB2 file refuses otlp format" "otlp"
      { console := { format := .otlp }
        file := { path := active.toString, maxSizeBytes := 1000, maxSegments := 3 } }
    checkRefusal "LSB2 file refuses empty path" "path"
      (fileSinkConfig "" 1000 3)
    checkRefusal "LSB2 file refuses zero maxSizeBytes" "maxSizeBytes"
      (fileSinkConfig active.toString 0 3)
    checkRefusal "LSB2 file refuses zero maxSegments" "maxSegments"
      (fileSinkConfig active.toString 1000 0)
    check h "LSB2 file refusals create no path" !(← active.pathExists)
    check h "LSB2 file refusals create no parent" !(← (root / "nested").pathExists)
    match ← Otel.Log.fileSink
        { console := { format := .pretty }
          file := { path := active.toString, maxSizeBytes := 0, maxSegments := 0 } }
        (enabled := false) with
    | Except.error e =>
        check h "LSB2 disabled invalid file sink constructs" false (errText e)
    | Except.ok sink =>
        check h "LSB2 disabled file sink is disabled" (!sink.enabled)
        checkEq h "LSB2 disabled file sink keeps name" sink.name "file"
        check h "LSB2 disabled file sink accepts no severity 0..24"
          ((List.range 25).all (fun n => !(sink.accepts n)))
          "a disabled sink accepted a severity"
        sink.submit (rotLog 1)
        sink.submitSync (rotLog 1)
        sink.flush
        sink.shutdown
        let st ← sink.stats
        checkEq h "LSB2 disabled file sink leaves all stats zero"
          (st.accepted, st.exportedRecords, st.failedRecords, st.pendingRecords,
            st.failedBatches, st.overflowDrops, st.shutdownDrops,
            st.shutdownRequested, st.stopped)
          (0, 0, 0, 0, 0, 0, 0, false, false)
    match ← Otel.Log.fileSink (fileSinkConfig "" 1000 3) (enabled := false) with
    | Except.error e =>
        check h "LSB2 disabled empty-path file sink constructs" false (errText e)
    | Except.ok sink =>
        check h "LSB2 disabled empty-path file sink is disabled" (!sink.enabled)
        checkEq h "LSB2 disabled empty-path file sink keeps name" sink.name "file"
    check h "LSB2 disabled invalid file sink creates no path" !(← active.pathExists)
    check h "LSB2 disabled invalid file sink creates no parent"
      !(← (root / "nested").pathExists)
  finally
    cleanRoot root

private def checkLsb2Failure (h : Harness) : IO Unit := do
  let root : System.FilePath := ".tmp-file-lsb2-fail"
  cleanRoot root
  try
    let targetDir := root / "target"
    IO.FS.createDirAll targetDir
    let failures ← IO.mkRef ([] : List Otel.SinkFailure)
    match ← Otel.Log.fileSink (fileSinkConfig targetDir.toString 1000 3)
        (delivery := .direct)
        (reporter := fun f => failures.modify (fun xs => xs ++ [f])) with
    | Except.error e => check h "LSB2 failure file sink constructs" false (errText e)
    | Except.ok sink =>
        sink.submit (rotLog 1)
        let fs ← failures.get
        checkEq h "LSB2 directory target reports one SinkFailure" fs.length 1
        match fs with
        | [failure] =>
            checkEq h "LSB2 directory failure names file sink" failure.sink "file"
            checkEq h "LSB2 directory failure operation is export"
              failure.error.operation "export"
            check h "LSB2 directory failure message names file logs export and path"
              (failure.error.message.contains "file logs export failed" &&
                failure.error.message.contains targetDir.toString)
              s!"message was '{failure.error.message}'"
            check h "LSB2 directory failure details carry IO error"
              (failure.error.details.contains "not a regular file")
              s!"details was '{failure.error.details}'"
        | _ => pure ()
        let st ← sink.stats
        checkEq h "LSB2 directory failure stats count failed record and batch"
          (st.accepted, st.exportedRecords, st.failedRecords, st.failedBatches)
          (1, 0, 1, 1)
  finally
    cleanRoot root

private def checkLsb2 (h : Harness) : IO Unit := do
  checkLsb2Rotation h
  checkLsb2Async h
  checkLsb2Refusals h
  checkLsb2Failure h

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
  checkFl6 h
  checkLsb2 h


end OtelTest
