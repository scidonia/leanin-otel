import Otel.Journald

/-!
Loopback smoke contract for the optional journald log sink. The executable spawns the
stdlib-only `tests/journald_peer.py` datagram peer on a short temporary Unix socket path,
drives the public `Otel.Journald.sink` through public API loggers and checks the exact
datagram fields and bytes, failure reporting, statistics and disabled-sink behavior. It
prints `PASS JRD2` / `PASS JRD3` / `PASS JRD4` only after every relation for that scenario
holds, prints `FAIL <id>: <detail>` and exits nonzero otherwise, and keeps all socket and
temporary files under the temporary directory.
-/

namespace SinkSmoke

open Otel

/-! ## Byte helpers -/

private def bytes (xs : List UInt8) : ByteArray :=
  ByteArray.mk xs.toArray

private def strBytes (s : String) : ByteArray :=
  s.toUTF8

private def u64le (n : Nat) : ByteArray :=
  let rec go (k : Nat) (v : Nat) (acc : List UInt8) : List UInt8 :=
    match k with
    | 0 => acc.reverse
    | k + 1 => go k (v / 256) (UInt8.ofNat (v % 256) :: acc)
  bytes (go 8 n [])

private def showBytes (b : ByteArray) : String :=
  s!"len={b.size} bytes={b.toList.map (fun x => x.toNat)}"

private def joinStrings (sep : String) : List String → String
  | [] => ""
  | [s] => s
  | s :: rest => s ++ sep ++ joinStrings sep rest

private def showFields (fs : List (String × ByteArray)) : String :=
  joinStrings ", " (fs.map (fun (name, value) => s!"{name}={showBytes value}"))

/-! ## Independent expected tagged values and wire layout -/

private def concatBytes (xs : List ByteArray) : List UInt8 :=
  xs.foldl (fun acc b => acc ++ b.toList) []

private def tagString (s : String) : ByteArray :=
  let b := s.toUTF8
  bytes ([0x73] ++ (u64le b.size).toList ++ b.toList)

private def tagStringBytes (bs : List UInt8) : ByteArray :=
  bytes ([0x73] ++ (u64le bs.length).toList ++ bs)

private def tagBool (b : Bool) : ByteArray :=
  bytes [0x62, if b then 0x31 else 0x30]

private def tagInt (i : Int) : ByteArray :=
  bytes ([0x69] ++ (toString i).toUTF8.toList)

private def tagBytes (bs : List UInt8) : ByteArray :=
  bytes ([0x79] ++ (u64le bs.length).toList ++ bs)

private def tagArray (elems : List ByteArray) : ByteArray :=
  bytes ([0x61] ++ (u64le elems.length).toList ++ concatBytes elems)

private def tagKvlist (entries : List (String × ByteArray)) : ByteArray :=
  let payload := entries.foldl (fun acc (key, value) =>
    let kb := key.toUTF8
    acc ++ (u64le kb.size).toList ++ kb.toList ++ value.toList) []
  bytes ([0x6B] ++ (u64le entries.length).toList ++ payload)

private def method1Field (name : String) (value : ByteArray) : ByteArray :=
  bytes (name.toUTF8.toList ++ [0x3D] ++ value.toList ++ [0x0A])

private def method2Field (name : String) (value : ByteArray) : ByteArray :=
  bytes (name.toUTF8.toList ++ [0x0A] ++ (u64le value.size).toList ++ value.toList ++ [0x0A])

private def serializeFieldExpected (name : String) (value : ByteArray) : ByteArray :=
  if value.toList.any (fun b => b == 0x0A) then
    method2Field name value
  else
    method1Field name value

private def expectedDatagram (fs : List (String × ByteArray)) : ByteArray :=
  fs.foldl (fun acc (name, value) => acc ++ serializeFieldExpected name value)
    ByteArray.empty

private def startsWithBytes (haystack needle : List UInt8) : Bool :=
  match needle with
  | [] => true
  | n :: ns =>
      match haystack with
      | [] => false
      | h :: hs => h == n && startsWithBytes hs ns

private def containsBytes (haystack needle : List UInt8) : Bool :=
  match haystack with
  | [] => needle.isEmpty
  | h :: hs => startsWithBytes (h :: hs) needle || containsBytes hs needle

/-! ## Wire datagram parser -/

private def takeN (n : Nat) (xs : List UInt8) : Option (List UInt8 × List UInt8) :=
  if xs.length < n then none else some (xs.take n, xs.drop n)

private def readU64le (xs : List UInt8) : Option (Nat × List UInt8) :=
  match xs with
  | b0 :: b1 :: b2 :: b3 :: b4 :: b5 :: b6 :: b7 :: rest =>
      let n := b0.toNat + b1.toNat * 256 + b2.toNat * 65536 +
        b3.toNat * 16777216 + b4.toNat * 4294967296 +
        b5.toNat * 1099511627776 + b6.toNat * 281474976710656 +
        b7.toNat * 72057594037927936
      some (n, rest)
  | _ => none

private def bytesToAsciiString (xs : List UInt8) : String :=
  String.ofList (xs.map (fun b => Char.ofNat b.toNat))

private def splitFieldName (xs : List UInt8) :
    Except String (List UInt8 × UInt8 × List UInt8) :=
  let rec go (acc : List UInt8) : List UInt8 → Except String (List UInt8 × UInt8 × List UInt8)
    | [] => .error "unterminated field name"
    | b :: rest =>
        if b == 0x3D || b == 0x0A then .ok (acc.reverse, b, rest)
        else go (b :: acc) rest
  go [] xs

private def takeUntilNewline (xs : List UInt8) : Option (List UInt8 × List UInt8) :=
  let rec go (acc : List UInt8) : List UInt8 → Option (List UInt8 × List UInt8)
    | [] => none
    | b :: rest =>
        if b == 0x0A then some (acc.reverse, rest)
        else go (b :: acc) rest
  go [] xs

private partial def parseFieldsList (xs : List UInt8) :
    Except String (List (String × ByteArray)) :=
  match xs with
  | [] => .ok []
  | _ =>
      match splitFieldName xs with
      | .error e => .error e
      | .ok (nameBytes, sep, rest) =>
          let name := bytesToAsciiString nameBytes
          if sep == 0x3D then
            match takeUntilNewline rest with
            | none => .error s!"unterminated text field {name}"
            | some (valBytes, r2) =>
                match parseFieldsList r2 with
                | .error e => .error e
                | .ok fs => .ok ((name, bytes valBytes) :: fs)
          else if sep == 0x0A then
            match readU64le rest with
            | none => .error s!"truncated binary field length {name}"
            | some (len, r) =>
                match takeN len r with
                | none => .error s!"truncated binary field value {name}"
                | some (valBytes, r2) =>
                    match r2 with
                    | b :: r3 =>
                        if b == 0x0A then
                          match parseFieldsList r3 with
                          | .error e => .error e
                          | .ok fs => .ok ((name, bytes valBytes) :: fs)
                        else
                          .error s!"missing binary field terminator {name}"
                    | [] => .error s!"missing binary field terminator {name}"
          else
            .error s!"invalid field separator {sep.toNat}"

private partial def parseDatagramsAux (xs : List UInt8) (acc : List ByteArray) :
    Except String (List ByteArray) :=
  match xs with
  | [] => .ok acc.reverse
  | _ =>
      match readU64le xs with
      | none => .error "truncated datagram length"
      | some (len, rest) =>
          match takeN len rest with
          | none => .error "truncated datagram bytes"
          | some (data, rest2) => parseDatagramsAux rest2 (bytes data :: acc)

private def parseDatagrams (xs : List UInt8) : Except String (List ByteArray) :=
  parseDatagramsAux xs []

/-! ## Check helpers -/

private def ensureE (condition : Bool) (detail : String) : Except String Unit :=
  if condition then .ok () else .error detail

private def allOk : List (Except String Unit) → Except String Unit
  | [] => .ok ()
  | x :: rest =>
      match x with
      | .error e => .error e
      | .ok () => allOk rest

private def check (condition : Bool) (detail : String) : IO Unit :=
  if condition then pure () else throw (IO.userError detail)

private def expectParsedAndBytes (label : String) (datagram : ByteArray)
    (expected : List (String × ByteArray)) : Except String Unit :=
  match parseFieldsList datagram.toList with
  | .error e => .error s!"{label}: parse failed: {e}"
  | .ok parsed =>
      if parsed != expected then
        .error s!"{label}: parsed fields differ (actual [{showFields parsed}], expected [{showFields expected}])"
      else
        let expectedBytes := expectedDatagram expected
        if datagram != expectedBytes then
          .error s!"{label}: datagram bytes differ (actual {showBytes datagram}, expected {showBytes expectedBytes})"
        else
          .ok ()

/-! ## Fixtures -/

private def validCtx : SpanContext := {
  traceId := { hi := 0x0123456789abcdef, lo := 0xfedcba9876543210 }
  spanId := { value := 0x0123456789abcdef } }

private def jrd2Attributes : Attributes := [
  ("http.method", .string "GET"),
  ("a_b", .int (-7)),
  ("B", .bool true),
  ("Y", .bytes [0x00, 0xFF, 0x10]),
  ("A", .array [.string "x", .int 1]),
  ("K", .kvlist [("k", .bool false), ("n", .int 2)])
]

private def jrd2ExpectedValid : List (String × ByteArray) := [
  ("PRIORITY", strBytes "3"),
  ("SYSLOG_IDENTIFIER", strBytes "svc"),
  ("MESSAGE", strBytes "hello"),
  ("TRACE_ID", strBytes validCtx.traceId.toHex),
  ("SPAN_ID", strBytes validCtx.spanId.toHex),
  ("OTEL_ATTR__68_74_74_70_2E_6D_65_74_68_6F_64", tagString "GET"),
  ("OTEL_ATTR__61_5F_62", tagInt (-7)),
  ("OTEL_ATTR_B", tagBool true),
  ("OTEL_ATTR_Y", tagBytes [0x00, 0xFF, 0x10]),
  ("OTEL_ATTR_A", tagArray [tagString "x", tagInt 1]),
  ("OTEL_ATTR_K", tagKvlist [("k", tagBool false), ("n", tagInt 2)])
]

private def jrd2ExpectedNoSpan (priority body : String) : List (String × ByteArray) := [
  ("PRIORITY", strBytes priority),
  ("SYSLOG_IDENTIFIER", strBytes "svc"),
  ("MESSAGE", strBytes body)
]

private def jrd3NulString : String :=
  String.ofList ['x', Char.ofNat 0, 'y']

private def jrd3Body : String := "line1\nline2\nline3"

private def jrd3Attributes : Attributes := [
  ("NL", .string "a\nb"),
  ("BIN", .bytes [0x00, 0x0A, 0xFF, 0x7F]),
  ("NUL", .string jrd3NulString),
  ("PLAIN", .string "plain")
]

private def jrd3Expected : List (String × ByteArray) := [
  ("PRIORITY", strBytes "3"),
  ("SYSLOG_IDENTIFIER", strBytes "svc3"),
  ("MESSAGE", strBytes jrd3Body),
  ("OTEL_ATTR_NL", tagString "a\nb"),
  ("OTEL_ATTR_BIN", tagBytes [0x00, 0x0A, 0xFF, 0x7F]),
  ("OTEL_ATTR_NUL", tagStringBytes [0x78, 0x00, 0x79]),
  ("OTEL_ATTR_PLAIN", tagString "plain")
]

private def jrd4GoodExpected : List (String × ByteArray) := [
  ("PRIORITY", strBytes "6"),
  ("SYSLOG_IDENTIFIER", strBytes "svc4"),
  ("MESSAGE", strBytes "good"),
  ("OTEL_ATTR_OK", tagString "yes")
]

/-! ## Peer process fixture -/

private abbrev PeerChild := IO.Process.Child
  { stdin := .inherit, stdout := .inherit, stderr := .inherit }

private def removeDirQuiet (dir : System.FilePath) : IO Unit := do
  try IO.FS.removeDirAll dir catch _ => pure ()

private def killChildQuiet (child : PeerChild) : IO Unit := do
  try child.kill catch _ => pure ()
  try let _ ← child.wait catch _ => pure ()

private def waitForPath (path : String) (attempts : Nat) : IO Bool := do
  let mut i := 0
  let mut found := false
  while i < attempts && !found do
    let present ← System.FilePath.pathExists ⟨path⟩
    if present then
      found := true
    else
      IO.sleep 10
    i := i + 1
  pure found

private def waitForChild (child : PeerChild) (timeoutMillis : Nat) :
    IO (Except String UInt32) := do
  let promise ← IO.Promise.new (α := Option (Except String UInt32))
  let _waiter ← IO.asTask (do
    try
      let code ← child.wait
      promise.resolve (some (.ok code))
    catch e =>
      promise.resolve (some (.error s!"peer wait failed: {e}"))) _root_.Task.Priority.dedicated
  let _timer ← IO.asTask (do
    IO.sleep timeoutMillis.toUInt32
    promise.resolve (some (.error "peer timed out"))) _root_.Task.Priority.dedicated
  let outcome ← IO.wait promise.result?
  match outcome with
  | some (some (.ok code)) => pure (.ok code)
  | some (some (.error detail)) =>
      try child.kill catch _ => pure ()
      pure (.error detail)
  | _ =>
      try child.kill catch _ => pure ()
      pure (.error "peer wait unresolved")

private def withPeer (count : Nat) (timeoutSec : Nat)
    (perform : String → IO Unit)
    (verify : List ByteArray → Except String Unit) : IO (Except String Unit) := do
  let root ← IO.currentDir
  let scriptPath := (root / "tests" / "journald_peer.py").toString
  let scriptExists ← System.FilePath.pathExists ⟨scriptPath⟩
  if !scriptExists then
    pure (.error s!"missing peer fixture {scriptPath}")
  else do
    let tempDir ← IO.FS.createTempDir
    let socketPath := (tempDir / "s").toString
    let outPath := (tempDir / "d").toString
    let spawnResult ←
      try
        let child ← IO.Process.spawn {
          cmd := "python3"
          args := #["-B", scriptPath, socketPath, outPath, toString count, toString timeoutSec]
          cwd := some root
          env := #[("PYTHONDONTWRITEBYTECODE", some "1"), ("PYTHONNOUSERSITE", some "1")]
          inheritEnv := true
          stdin := .inherit
          stdout := .inherit
          stderr := .inherit }
        pure (.ok child : Except String PeerChild)
      catch e =>
        pure (.error s!"could not start peer: {e}")
    let result ←
      match spawnResult with
      | .error detail => pure (.error detail)
      | .ok child => do
          let ready ← waitForPath socketPath 500
          if !ready then
            killChildQuiet child
            pure (.error "peer socket did not become ready")
          else do
            let performResult ←
              try
                perform socketPath
                pure (.ok () : Except String Unit)
              catch e =>
                pure (.error s!"{e}")
            match performResult with
            | .error detail =>
                killChildQuiet child
                pure (.error detail)
            | .ok () =>
                match ← waitForChild child ((timeoutSec + 3) * 1000) with
                | .error detail => pure (.error detail)
                | .ok code =>
                    if code != 0 then
                      pure (.error s!"peer exited with status {code}")
                    else
                      try
                        let outBytes ← IO.FS.readBinFile ⟨outPath⟩
                        match parseDatagrams outBytes.toList with
                        | .error detail => pure (.error s!"peer output parse: {detail}")
                        | .ok ds => pure (verify ds)
                      catch e =>
                        pure (.error s!"cannot read peer output: {e}")
    removeDirQuiet tempDir
    pure result

private def withTempDir (action : System.FilePath → IO Unit) : IO (Except String Unit) := do
  let dir ← IO.FS.createTempDir
  let result ←
    try
      action dir
      pure (.ok () : Except String Unit)
    catch e =>
      pure (.error s!"{e}")
  removeDirQuiet dir
  pure result

/-! ## JRD2 — Loopback journald field mapping -/

private def checkJrd2Datagrams (ds : List ByteArray) : Except String Unit :=
  match ds with
  | [validDatagram, noSpanDatagram, invalidSpanDatagram] =>
      allOk [
        ensureE (validCtx.traceId.toHex == "0123456789abcdeffedcba9876543210")
          s!"trace hex fixture changed: {validCtx.traceId.toHex}",
        ensureE (validCtx.spanId.toHex == "0123456789abcdef")
          s!"span hex fixture changed: {validCtx.spanId.toHex}",
        expectParsedAndBytes "JRD2 valid-span record" validDatagram jrd2ExpectedValid,
        expectParsedAndBytes "JRD2 absent-span record" noSpanDatagram
          (jrd2ExpectedNoSpan "6" "no-span"),
        expectParsedAndBytes "JRD2 invalid-span record" invalidSpanDatagram
          (jrd2ExpectedNoSpan "4" "invalid-span")
      ]
  | _ => .error s!"expected 3 datagrams, got {ds.length}"

private def rowJrd2 : IO Unit := do
  let result ← withPeer 3 5 (fun socketPath => do
    let failures ← IO.mkRef ([] : List SinkFailure)
    let reporter : SinkFailureReporter := fun f => failures.modify (fun xs => xs ++ [f])
    let sink ← Otel.Journald.sink (delivery := .direct) (socketPath := socketPath)
      (reporter := reporter) (clock := Clock.fixed 0)
    let logger : Logger := {
      scope := { name := "scope" }
      resource := { attributes := [("service.name", .string "svc")] }
      clock := Clock.fixed 0
      queue := none
      sinks := [sink] }
    Logger.logSync logger .error (.string "hello") jrd2Attributes
      (timeUnixNano := some 100) (observedTimeUnixNano := some 100)
      (spanContext := some validCtx)
    Logger.logSync logger .info (.string "no-span")
      (timeUnixNano := some 101) (observedTimeUnixNano := some 101)
    Logger.logSync logger .warn (.string "invalid-span") []
      (timeUnixNano := some 102) (observedTimeUnixNano := some 102)
      (spanContext := some SpanContext.invalid)
    Logger.flush logger
    let reported ← failures.get
    check reported.isEmpty s!"expected no sink failures, got {repr reported}"
    let stats ← sink.stats
    check (stats.accepted == 3) s!"accepted {stats.accepted} != 3"
    check (stats.exportedRecords == 3) s!"exportedRecords {stats.exportedRecords} != 3"
    check (stats.failedRecords == 0) s!"failedRecords {stats.failedRecords} != 0"
    check (stats.failedBatches == 0) s!"failedBatches {stats.failedBatches} != 0"
    Logger.shutdown logger) checkJrd2Datagrams
  match result with
  | .ok () => pure ()
  | .error detail => throw (IO.userError detail)

/-! ## JRD3 — Newline and binary-safe datagram through loopback -/

private def checkJrd3Datagram (datagram : ByteArray) : Except String Unit :=
  let raw := datagram.toList
  let messageValue := strBytes jrd3Body
  let nlValue := tagString "a\nb"
  let binValue := tagBytes [0x00, 0x0A, 0xFF, 0x7F]
  let nulValue := tagStringBytes [0x78, 0x00, 0x79]
  allOk [
    ensureE (messageValue.toList.any (fun b => b == 0x0A))
      "JRD3 MESSAGE fixture has no newline byte",
    ensureE (nlValue.toList.any (fun b => b == 0x0A))
      "JRD3 newline attribute fixture tagged value has no newline byte",
    ensureE (binValue.toList.any (fun b => b == 0x0A))
      "JRD3 binary attribute fixture tagged value has no newline byte",
    ensureE (containsBytes raw (method2Field "MESSAGE" messageValue).toList)
      "JRD3 MESSAGE field is not the exact method-2 layout",
    ensureE (containsBytes raw (method2Field "OTEL_ATTR_NL" nlValue).toList)
      "JRD3 newline attribute field is not the exact method-2 layout",
    ensureE (containsBytes raw (method2Field "OTEL_ATTR_BIN" binValue).toList)
      "JRD3 binary attribute field is not the exact method-2 layout",
    ensureE (containsBytes raw (method1Field "OTEL_ATTR_NUL" nulValue).toList)
      "JRD3 NUL attribute field is not the exact method-1 layout",
    ensureE (containsBytes raw (method1Field "OTEL_ATTR_PLAIN" (tagString "plain")).toList)
      "JRD3 plain attribute field is not the exact method-1 layout",
    expectParsedAndBytes "JRD3 record" datagram jrd3Expected
  ]

private def checkJrd3Datagrams (ds : List ByteArray) : Except String Unit :=
  match ds with
  | [datagram] => checkJrd3Datagram datagram
  | _ => .error s!"expected exactly 1 datagram, got {ds.length}"

private def rowJrd3 : IO Unit := do
  let result ← withPeer 1 5 (fun socketPath => do
    let failures ← IO.mkRef ([] : List SinkFailure)
    let reporter : SinkFailureReporter := fun f => failures.modify (fun xs => xs ++ [f])
    let sink ← Otel.Journald.sink (delivery := .direct) (socketPath := socketPath)
      (reporter := reporter) (clock := Clock.fixed 0)
    let logger : Logger := {
      scope := { name := "scope3" }
      resource := { attributes := [("service.name", .string "svc3")] }
      clock := Clock.fixed 0
      queue := none
      sinks := [sink] }
    Logger.logSync logger .error (.string jrd3Body) jrd3Attributes
      (timeUnixNano := some 200) (observedTimeUnixNano := some 200)
    Logger.flush logger
    let reported ← failures.get
    check reported.isEmpty s!"expected no sink failures, got {repr reported}"
    let stats ← sink.stats
    check (stats.accepted == 1) s!"accepted {stats.accepted} != 1"
    check (stats.exportedRecords == 1) s!"exportedRecords {stats.exportedRecords} != 1"
    check (stats.failedRecords == 0) s!"failedRecords {stats.failedRecords} != 0"
    Logger.shutdown logger) checkJrd3Datagrams
  match result with
  | .ok () => pure ()
  | .error detail => throw (IO.userError detail)

/-! ## JRD4 — Failure isolation, caller safety and disabled sink -/

private def checkJrd4MissingSocket : IO Unit := do
  let result ← withTempDir fun dir => do
    let missingSocket := (dir / "missing.sock").toString
    let failures ← IO.mkRef ([] : List SinkFailure)
    let reporter : SinkFailureReporter := fun f => failures.modify (fun xs => xs ++ [f])
    let journald ← Otel.Journald.sink (delivery := .direct) (socketPath := missingSocket)
      (reporter := reporter) (clock := Clock.fixed 0)
    let memoryRecords ← IO.mkRef ([] : List LogRecord)
    let memorySink ← LogSink.create "memory" 0 true .direct
      (fun records => do
        memoryRecords.modify (fun xs => xs ++ records)
        pure (.ok ()))
      (reporter := fun _ => pure ()) (clock := Clock.fixed 0)
    let logger : Logger := {
      scope := { name := "scope4-missing" }
      resource := { attributes := [("service.name", .string "svc4-missing")] }
      clock := Clock.fixed 0
      queue := none
      sinks := [journald, memorySink] }
    let callOutcome ←
      try
        Logger.logSync logger .error (.string "payload") [("K", .int 7)]
          (timeUnixNano := some 300) (observedTimeUnixNano := some 300)
        pure (.ok () : Except String Unit)
      catch e =>
        pure (.error s!"caller threw: {e}")
    match callOutcome with
    | .error detail => throw (IO.userError detail)
    | .ok () => pure ()
    Logger.flush logger
    let reported ← failures.get
    match reported with
    | [failure] =>
        check (failure.sink == "journald") s!"failure sink {failure.sink} != journald"
        check (failure.error.operation == "export")
          s!"failure operation {failure.error.operation} != export"
        check (!failure.error.message.isEmpty) "failure message is empty"
        check (!failure.error.details.isEmpty) "failure details is empty"
    | xs => throw (IO.userError s!"expected 1 sink failure, got {xs.length}: {repr xs}")
    let stats ← journald.stats
    check (stats.accepted >= 1) s!"accepted {stats.accepted} < 1"
    check (stats.failedRecords >= 1) s!"failedRecords {stats.failedRecords} < 1"
    check (stats.failedBatches >= 1) s!"failedBatches {stats.failedBatches} < 1"
    check (stats.exportedRecords == 0) s!"exportedRecords {stats.exportedRecords} != 0"
    let captured ← memoryRecords.get
    match captured with
    | [record] =>
        check (record.body == Value.string "payload") s!"memory sink body {repr record.body}"
        check (record.attributes == [("K", Value.int 7)])
          s!"memory sink attributes {repr record.attributes}"
        check (record.severityNumber == 17) s!"memory sink severity {record.severityNumber}"
    | xs => throw (IO.userError s!"memory sink received {xs.length} records")
    Logger.shutdown logger
  match result with
  | .ok () => pure ()
  | .error detail => throw (IO.userError s!"missing socket: {detail}")

private def checkJrd4FieldFailure : IO Unit := do
  let result ← withPeer 1 5 (fun socketPath => do
    let failures ← IO.mkRef ([] : List SinkFailure)
    let reporter : SinkFailureReporter := fun f => failures.modify (fun xs => xs ++ [f])
    let sink ← Otel.Journald.sink (delivery := .direct) (socketPath := socketPath)
      (reporter := reporter) (clock := Clock.fixed 0)
    let logger : Logger := {
      scope := { name := "scope4" }
      resource := { attributes := [("service.name", .string "svc4")] }
      clock := Clock.fixed 0
      queue := none
      sinks := [sink] }
    let invalidOutcome ←
      try
        Logger.logSync logger .error (.string "invalid") [("", .string "bad")]
          (timeUnixNano := some 400) (observedTimeUnixNano := some 400)
        pure (.ok () : Except String Unit)
      catch e =>
        pure (.error s!"invalid record caller threw: {e}")
    match invalidOutcome with
    | .error detail => throw (IO.userError detail)
    | .ok () => pure ()
    let goodOutcome ←
      try
        Logger.logSync logger .info (.string "good") [("OK", .string "yes")]
          (timeUnixNano := some 401) (observedTimeUnixNano := some 401)
        pure (.ok () : Except String Unit)
      catch e =>
        pure (.error s!"good record caller threw: {e}")
    match goodOutcome with
    | .error detail => throw (IO.userError detail)
    | .ok () => pure ()
    Logger.flush logger
    let reported ← failures.get
    match reported with
    | [failure] =>
        check (failure.sink == "journald") s!"failure sink {failure.sink} != journald"
        check (failure.error.operation == "encode")
          s!"failure operation {failure.error.operation} != encode"
    | xs => throw (IO.userError s!"expected 1 encode failure, got {xs.length}: {repr xs}")
    let stats ← sink.stats
    check (stats.accepted == 2) s!"accepted {stats.accepted} != 2"
    check (stats.exportedRecords == 1) s!"exportedRecords {stats.exportedRecords} != 1"
    check (stats.failedRecords == 1) s!"failedRecords {stats.failedRecords} != 1"
    check (stats.failedBatches == 1) s!"failedBatches {stats.failedBatches} != 1"
    Logger.shutdown logger) (fun ds =>
      match ds with
      | [datagram] => expectParsedAndBytes "JRD4 field-failure good record" datagram jrd4GoodExpected
      | _ => .error s!"expected exactly 1 datagram, got {ds.length}")
  match result with
  | .ok () => pure ()
  | .error detail => throw (IO.userError s!"field failure: {detail}")

private def checkJrd4Disabled : IO Unit := do
  let result ← withPeer 0 1 (fun socketPath => do
    let failures ← IO.mkRef ([] : List SinkFailure)
    let reporter : SinkFailureReporter := fun f => failures.modify (fun xs => xs ++ [f])
    let sink ← Otel.Journald.sink (enabled := false) (delivery := .direct)
      (socketPath := socketPath) (reporter := reporter) (clock := Clock.fixed 0)
    check (!sink.enabled) "disabled sink reports enabled == true"
    let record : LogRecord := {
      timeUnixNano := 500
      observedTimeUnixNano := 500
      severityNumber := 17
      severityText := "ERROR"
      body := .string "disabled-body"
      attributes := [("K", .string "v")] }
    sink.submit record
    sink.submitSync record
    sink.flush
    sink.shutdown
    let reported ← failures.get
    check reported.isEmpty s!"disabled sink reported failures: {repr reported}"
    let stats ← sink.stats
    check (stats == ({} : SinkStats)) s!"disabled sink stats not zero: {repr stats}") (fun ds =>
      match ds with
      | [] => .ok ()
      | _ => .error s!"disabled sink delivered {ds.length} datagram(s)")
  match result with
  | .ok () => pure ()
  | .error detail => throw (IO.userError s!"disabled sink: {detail}")

private def rowJrd4 : IO Unit := do
  checkJrd4MissingSocket
  checkJrd4FieldFailure
  checkJrd4Disabled

/-! ## Reporting and entry point -/

private def reportRow (id : String) (action : IO Unit) : IO Bool := do
  try
    action
    IO.println s!"PASS {id}"
    pure true
  catch error =>
    IO.println s!"FAIL {id}: {error}"
    pure false

private def runAll : IO UInt32 := do
  let ok2 ← reportRow "JRD2" rowJrd2
  let ok3 ← reportRow "JRD3" rowJrd3
  let ok4 ← reportRow "JRD4" rowJrd4
  if ok2 && ok3 && ok4 then pure 0 else pure 1

end SinkSmoke

def main : IO UInt32 := SinkSmoke.runAll
