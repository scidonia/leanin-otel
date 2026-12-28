import Std
import Lean.Data.Json
import Otel

namespace OtelTest

/-! Shared harness for the OtelTest suites. -/

structure Harness where
  passed : IO.Ref Nat
  failed : IO.Ref Nat
  failures : IO.Ref (List String)

def Harness.new : IO Harness := do
  pure
    { passed := ← IO.mkRef 0
      failed := ← IO.mkRef 0
      failures := ← IO.mkRef [] }

def Harness.recordFail (h : Harness) (label : String) (detail : String) : IO Unit := do
  let n ← h.failed.get
  h.failed.set (n + 1)
  let xs ← h.failures.get
  h.failures.set (xs ++ [if detail.isEmpty then label else s!"{label}: {detail}"])

def check (h : Harness) (label : String) (cond : Bool) (detail : String := "") : IO Unit := do
  if cond then
    let n ← h.passed.get
    h.passed.set (n + 1)
    IO.println s!"ok {label}"
  else
    h.recordFail label detail
    let msg := if detail.isEmpty then label else s!"{label}: {detail}"
    IO.println s!"FAIL {msg}"

def checkEq {α : Type} [BEq α] [Repr α]
    (h : Harness) (label : String) (actual expected : α) : IO Unit :=
  if actual == expected then
    check h label true
  else
    check h label false s!"expected {reprStr expected}, got {reprStr actual}"

def runSuite (name : String) (checks : Harness → IO Unit) : IO Nat := do
  let h ← Harness.new
  IO.println s!"suite {name}"
  try
    checks h
  catch e =>
    h.recordFail s!"{name} harness" (toString e)
    IO.println s!"FAIL {name} harness: {toString e}"
  let passed ← h.passed.get
  let failed ← h.failed.get
  let failures ← h.failures.get
  if failed == 0 then
    IO.println s!"suite {name}: ok ({passed} checks)"
  else
    IO.println s!"suite {name}: FAIL ({failed} failed, {passed} passed)"
    for f in failures do
      IO.println s!"  - {f}"
  pure failed

def runAll (suites : List (String × (Harness → IO Unit))) : IO UInt32 := do
  let mut totalFailed := 0
  for (name, checks) in suites do
    let failed ← runSuite name checks
    totalFailed := totalFailed + failed
  if totalFailed == 0 then
    IO.println "ALL SUITES OK"
    pure 0
  else
    IO.println s!"SUITES FAILED: {totalFailed} failed checks"
    pure 1

/-! Filesystem, manifest and import-audit helpers. -/

private def trimStr (s : String) : String :=
  (s.trimAscii).toString

private def readIfPresent? (p : System.FilePath) : IO (Option String) := do
  if ← System.FilePath.pathExists p then
    pure (some (← IO.FS.readFile p))
  else
    pure none

private def repoRoot : IO System.FilePath := do
  let parent := System.FilePath.mk ".."
  if ← System.FilePath.pathExists (parent / "lakefile.lean") then
    pure parent
  else
    pure (System.FilePath.mk ".")

private def getObj? (j : Lean.Json) (k : String) : Option Lean.Json :=
  match j.getObjVal? k with
  | .ok v => some v
  | .error _ => none

private def getStr? (j : Lean.Json) (k : String) : Option String :=
  match getObj? j k with
  | none => none
  | some v =>
      match v.getStr? with
      | .ok s => some s
      | .error _ => none

private def getBool? (j : Lean.Json) (k : String) : Option Bool :=
  match getObj? j k with
  | none => none
  | some v =>
      match v with
      | Lean.Json.bool b => some b
      | _ => none

private def getPackages? (j : Lean.Json) : Option (List Lean.Json) :=
  match getObj? j "packages" with
  | none => none
  | some v =>
      match v.getArr? with
      | .ok arr => some arr.toList
      | .error _ => none

private def leaninUrl : String := "https://github.com/scidonia/leanin"
private def leaninRev : String := "02b5feb520ee03e2a33eef7cb38591c84be6e70a"

private def checkManifest (h : Harness) (label : String) (path : System.FilePath) : IO Unit := do
  let content ← IO.FS.readFile path
  match Lean.Json.parse content with
  | .error err =>
      check h s!"F9 {label} manifest parses as JSON" false err
  | .ok j =>
      check h s!"F9 {label} manifest parses as JSON" true
      match getPackages? j with
      | none =>
          check h s!"F9 {label} manifest has packages array" false "missing packages array"
      | some pkgs =>
          let leaninPkg := pkgs.find? (fun p => getStr? p "name" == some "leanin")
          check h s!"F9 {label} manifest lists leanin package" leaninPkg.isSome
          match leaninPkg with
          | none => pure ()
          | some p =>
              checkEq h s!"F9 {label} leanin type is git" (getStr? p "type") (some "git")
              checkEq h s!"F9 {label} leanin url" (getStr? p "url") (some leaninUrl)
              checkEq h s!"F9 {label} leanin rev" (getStr? p "rev") (some leaninRev)
              checkEq h s!"F9 {label} leanin inputRev" (getStr? p "inputRev") (some leaninRev)
          let corePkg := pkgs.find? (fun p => getStr? p "name" == some "«leanin-core»")
          check h s!"F9 {label} manifest lists leanin-core path package" corePkg.isSome
          match corePkg with
          | none => pure ()
          | some p =>
              checkEq h s!"F9 {label} leanin-core type is path" (getStr? p "type") (some "path")
              checkEq h s!"F9 {label} leanin-core dir" (getStr? p "dir")
                (some ".lake/packages/leanin/leanin-core")
              checkEq h s!"F9 {label} leanin-core inherited" (getBool? p "inherited") (some true)
          let names := pkgs.filterMap (fun p => getStr? p "name")
          let forbiddenNames : List String :=
            ["http", "«transport-std»", "«transport-leanin»", "sc-http-lean",
              "sc_tls", "«leanin-grpc»", "leanin-grpc", "protobuf", "binary"]
          let present := names.filter (fun n => forbiddenNames.contains n)
          check h s!"F9 {label} manifest omits transport and OTLP dependency packages"
            present.isEmpty (reprStr present)
          let urls := pkgs.filterMap (fun p => getStr? p "url")
          let forbiddenUrls := urls.filter (fun u =>
            u.contains "sc-http-lean" || u.contains "sc-tls-lean" ||
              u.contains "leanin-grpc" || u.contains "protobuf")
          check h s!"F9 {label} manifest omits transport and OTLP dependency sources"
            forbiddenUrls.isEmpty (reprStr forbiddenUrls)

private def words (s : String) : List String :=
  ((s.splitOn " ").flatMap (fun w => w.splitOn "\t")).map trimStr |>.filter (fun w => !w.isEmpty)

private def importTarget? (line : String) : Option String :=
  match words line with
  | "import" :: m :: _ => some m
  | "public" :: "import" :: m :: _ => some m
  | "private" :: "import" :: m :: _ => some m
  | "meta" :: "import" :: m :: _ => some m
  | "public" :: "meta" :: "import" :: m :: _ => some m
  | _ => none

private def lineImports (content : String) : List String :=
  (content.splitOn "\n").flatMap fun line =>
    match importTarget? line with
    | none => []
    | some m => [m]

private def isCompilerImport (m : String) : Bool :=
  m == "Lean" || m.startsWith "Lean."

private def isLeanInImport (m : String) : Bool :=
  m == "LeanIn" || m.startsWith "LeanIn."

private def allowsLeanInImport (rel : String) : Bool :=
  rel == "packages/api/Otel/LeanIn.lean" ||
    rel.startsWith "packages/api/Otel/LeanIn/"

private def isForbiddenImport (rel m : String) : Bool :=
  isCompilerImport m || (isLeanInImport m && !allowsLeanInImport rel)

private partial def collectLeanFiles (dir : System.FilePath) (relDir : String) :
    IO (List (String × System.FilePath)) := do
  let entries ← System.FilePath.readDir dir
  let mut acc : List (String × System.FilePath) := []
  for e in entries.toList do
    let name := e.fileName
    let rel := relDir ++ "/" ++ name
    let path := dir / name
    if ← System.FilePath.isDir path then
      acc := acc ++ (← collectLeanFiles path rel)
    else if name.endsWith ".lean" then
      acc := acc ++ [(rel, path)]
  pure acc

/-! Foundation checks F1-F11. -/

private def checkF1 (h : Harness) : IO Unit := do
  let attrs : Otel.Attributes := [
    ("service.name", (("checkout" : String) : Otel.Value)),
    ("enabled", ((true : Bool) : Otel.Value)),
    ("retries", ((-2 : Int) : Otel.Value)),
    ("count", ((7 : Nat) : Otel.Value)),
    ("ratio", ((0.25 : Float) : Otel.Value)),
    ("tags", ([Otel.Value.string "a", Otel.Value.string "b"] : Otel.Value)),
    ("labels", ([("k", (("v" : String) : Otel.Value))] : Otel.Value)),
    ("payload", (Otel.Value.bytes [1, 2, 3]))
  ]
  checkEq h "F1 String coercion lands on Value.string"
    (Otel.Attributes.find? attrs "service.name") (some (Otel.Value.string "checkout"))
  checkEq h "F1 Bool coercion lands on Value.bool"
    (Otel.Attributes.find? attrs "enabled") (some (Otel.Value.bool true))
  checkEq h "F1 Int coercion lands on Value.int"
    (Otel.Attributes.find? attrs "retries") (some (Otel.Value.int (-2)))
  checkEq h "F1 Nat coercion lands on Value.int"
    (Otel.Attributes.find? attrs "count") (some (Otel.Value.int 7))
  checkEq h "F1 Float coercion lands on Value.double"
    (Otel.Attributes.find? attrs "ratio") (some (Otel.Value.double 0.25))
  checkEq h "F1 List Value coercion lands on Value.array"
    (Otel.Attributes.find? attrs "tags")
    (some (Otel.Value.array [Otel.Value.string "a", Otel.Value.string "b"]))
  checkEq h "F1 List (String × Value) coercion lands on Value.kvlist"
    (Otel.Attributes.find? attrs "labels")
    (some (Otel.Value.kvlist [("k", Otel.Value.string "v")]))
  checkEq h "F1 bytes value is retrievable"
    (Otel.Attributes.find? attrs "payload") (some (Otel.Value.bytes [1, 2, 3]))
  checkEq h "F1 missing attribute returns none"
    (Otel.Attributes.find? attrs "absent") (none : Option Otel.Value)
  checkEq h "F1 empty attributes find? returns none"
    (Otel.Attributes.find? ([] : Otel.Attributes) "service.name") (none : Option Otel.Value)
  let literalAttrs : Otel.Attributes := [("code", 200), ("ratio", 1.5)]
  checkEq h "F1 OfNat literal elaborates to Value.int"
    (Otel.Attributes.find? literalAttrs "code") (some (Otel.Value.int 200))
  checkEq h "F1 OfScientific literal elaborates to Value.double"
    (Otel.Attributes.find? literalAttrs "ratio") (some (Otel.Value.double 1.5))
  let dupAttrs : Otel.Attributes := [("k", (("first" : String) : Otel.Value)),
    ("k", (("second" : String) : Otel.Value))]
  checkEq h "F1 Attributes.find? returns the first matching entry"
    (Otel.Attributes.find? dupAttrs "k") (some (Otel.Value.string "first"))

private def checkF2 (h : Harness) : IO Unit := do
  let tid : Otel.TraceId := ⟨0x0102030405060708, 0x090a0b0c0d0e0f10⟩
  checkEq h "F2 TraceId.toHex renders 32 lowercase hex characters"
    (Otel.TraceId.toHex tid) "0102030405060708090a0b0c0d0e0f10"
  let leadingTrace : Otel.TraceId := ⟨0, 0x000000000000000a⟩
  checkEq h "F2 TraceId.toHex preserves leading zeroes"
    (Otel.TraceId.toHex leadingTrace) "0000000000000000000000000000000a"
  checkEq h "F2 TraceId.ofHex? parses lowercase hex"
    (Otel.TraceId.ofHex? "0102030405060708090a0b0c0d0e0f10") (some tid)
  checkEq h "F2 TraceId.ofHex? rejects all-zero"
    (Otel.TraceId.ofHex? "00000000000000000000000000000000") (none : Option Otel.TraceId)
  checkEq h "F2 TraceId.ofHex? rejects uppercase"
    (Otel.TraceId.ofHex? "0102030405060708090A0B0C0D0E0F10") (none : Option Otel.TraceId)
  checkEq h "F2 TraceId.ofHex? rejects wrong length"
    (Otel.TraceId.ofHex? "0102030405060708090a0b0c0d0e0f1") (none : Option Otel.TraceId)
  let traceBytes : List UInt8 := (List.range 16).map (fun i => UInt8.ofNat (i + 1))
  checkEq h "F2 TraceId.fromBytes? parses 16 big-endian bytes"
    (Otel.TraceId.fromBytes? traceBytes) (some tid)
  checkEq h "F2 TraceId.fromBytes? rejects all-zero bytes"
    (Otel.TraceId.fromBytes? (List.replicate 16 0)) (none : Option Otel.TraceId)
  checkEq h "F2 TraceId.fromBytes? rejects wrong byte length"
    (Otel.TraceId.fromBytes? (traceBytes.take 15)) (none : Option Otel.TraceId)
  let sid : Otel.SpanId := ⟨0x0001020304050607⟩
  checkEq h "F2 SpanId.toHex renders 16 lowercase hex characters"
    (Otel.SpanId.toHex sid) "0001020304050607"
  checkEq h "F2 SpanId.ofHex? parses lowercase hex"
    (Otel.SpanId.ofHex? "0001020304050607") (some sid)
  checkEq h "F2 SpanId.ofHex? rejects all-zero"
    (Otel.SpanId.ofHex? "0000000000000000") (none : Option Otel.SpanId)
  checkEq h "F2 SpanId.ofHex? rejects uppercase"
    (Otel.SpanId.ofHex? "000102030405060A") (none : Option Otel.SpanId)
  checkEq h "F2 SpanId.ofHex? rejects wrong length"
    (Otel.SpanId.ofHex? "000102030405060") (none : Option Otel.SpanId)
  let spanBytes : List UInt8 := (List.range 8).map (fun i => UInt8.ofNat (i + 1))
  checkEq h "F2 SpanId.fromBytes? parses 8 big-endian bytes"
    (Otel.SpanId.fromBytes? spanBytes) (some ⟨0x0102030405060708⟩)
  checkEq h "F2 SpanId.fromBytes? rejects all-zero bytes"
    (Otel.SpanId.fromBytes? (List.replicate 8 0)) (none : Option Otel.SpanId)

private def checkF3 (h : Harness) : IO Unit := do
  let traceCalls ← IO.mkRef (0 : Nat)
  let zeroTraceBytes : List UInt8 := List.replicate 16 0
  let validTraceBytes : List UInt8 := (List.range 16).map (fun i => UInt8.ofNat (i + 1))
  let traceDraw : IO (List UInt8) := do
    let n ← traceCalls.get
    traceCalls.set (n + 1)
    pure (if n == 0 then zeroTraceBytes else validTraceBytes)
  let tid ← Otel.TraceId.randomWith traceDraw
  check h "F3 TraceId.randomWith retries past a zero draw to a nonzero id" (!tid.isZero)
  checkEq h "F3 TraceId.randomWith consumed zero then valid draws"
    (← traceCalls.get) 2
  checkEq h "F3 TraceId.randomWith returns the valid drawn id"
    tid (⟨0x0102030405060708, 0x090a0b0c0d0e0f10⟩ : Otel.TraceId)
  let spanCalls ← IO.mkRef (0 : Nat)
  let zeroSpanBytes : List UInt8 := List.replicate 8 0
  let validSpanBytes : List UInt8 := (List.range 8).map (fun i => UInt8.ofNat (i + 1))
  let spanDraw : IO (List UInt8) := do
    let n ← spanCalls.get
    spanCalls.set (n + 1)
    pure (if n == 0 then zeroSpanBytes else validSpanBytes)
  let sid ← Otel.SpanId.randomWith spanDraw
  check h "F3 SpanId.randomWith retries past a zero draw to a nonzero id" (!sid.isZero)
  checkEq h "F3 SpanId.randomWith consumed zero then valid draws"
    (← spanCalls.get) 2
  checkEq h "F3 SpanId.randomWith returns the valid drawn id"
    sid (⟨0x0102030405060708⟩ : Otel.SpanId)
  let systemTrace ← Otel.TraceId.random
  check h "F3 TraceId.random draws a nonzero id from the system source" (!systemTrace.isZero)
  let systemSpan ← Otel.SpanId.random
  check h "F3 SpanId.random draws a nonzero id from the system source" (!systemSpan.isZero)

private def checkF4 (h : Harness) : IO Unit := do
  let tid : Otel.TraceId := ⟨0x0102030405060708, 0x090a0b0c0d0e0f10⟩
  let sid : Otel.SpanId := ⟨0x0102030405060708⟩
  let ctx : Otel.SpanContext :=
    { traceId := tid, spanId := sid, flags := 0x03, traceState := "vendor=abc, other=def" }
  check h "F4 SpanContext.isValid accepts nonzero ids" ctx.isValid
  check h "F4 SpanContext.isSampled reads bit 0" ctx.isSampled
  checkEq h "F4 withSampled false clears only bit 0"
    (Otel.SpanContext.withSampled ctx false).flags 0x02
  checkEq h "F4 withSampled true sets only bit 0"
    (Otel.SpanContext.withSampled { ctx with flags := 0 } true).flags 0x01
  checkEq h "F4 withSampled true preserves other flag bits"
    (Otel.SpanContext.withSampled { ctx with flags := 0x02 } true).flags 0x03
  let traceparent := "00-0102030405060708090a0b0c0d0e0f10-0102030405060708-03"
  checkEq h "F4 formatTraceparent? renders canonical lowercase traceparent"
    (Otel.SpanContext.formatTraceparent? ctx) (some traceparent)
  let parsedTp := Otel.SpanContext.parseTraceparent? traceparent
  match parsedTp with
  | none =>
      check h "F4 parseTraceparent? parses a valid traceparent" false "returned none"
  | some p =>
      checkEq h "F4 parseTraceparent? binds traceId" p.traceId tid
      checkEq h "F4 parseTraceparent? binds spanId" p.spanId sid
      checkEq h "F4 parseTraceparent? binds flags" p.flags 0x03
      check h "F4 parseTraceparent? yields sampled context" p.isSampled
  checkEq h "F4 parseTracestate? canonicalizes OWS around members"
    (Otel.SpanContext.parseTracestate? "  vendor=abc , other=def  ")
    (some "vendor=abc,other=def")
  checkEq h "F4 formatTracestate? canonicalizes OWS around members"
    (Otel.SpanContext.formatTracestate? "  vendor=abc , other=def  ")
    (some "vendor=abc,other=def")
  checkEq h "F4 parseTracestate? accepts empty input"
    (Otel.SpanContext.parseTracestate? "") (some "")
  let canonicalTp := "00-0102030405060708090a0b0c0d0e0f10-0102030405060708-01"
  let combined := Otel.SpanContext.parse? canonicalTp "vendor=abc, other=def"
  checkEq h "F4 parse? combines traceparent and canonical tracestate"
    combined
    (some { traceId := tid, spanId := sid, flags := 0x01,
            traceState := "vendor=abc,other=def" })
  let formatted := Otel.SpanContext.format? ctx
  checkEq h "F4 format? renders traceparent and canonical tracestate"
    formatted (some (traceparent, "vendor=abc,other=def"))
  checkEq h "F4 parse? accepts an omitted tracestate"
    (Otel.SpanContext.parse? canonicalTp)
    (some { traceId := tid, spanId := sid, flags := 0x01, traceState := "" })
  let invalidCtx : Otel.SpanContext := Otel.SpanContext.invalid
  check h "F4 SpanContext.invalid is not valid" (!invalidCtx.isValid)
  checkEq h "F4 formatTraceparent? refuses invalid ids"
    (Otel.SpanContext.formatTraceparent? invalidCtx) (none : Option String)
  checkEq h "F4 format? refuses an invalid context"
    (Otel.SpanContext.format? invalidCtx) (none : Option (String × String))
  checkEq h "F4 parse? refuses an invalid tracestate"
    (Otel.SpanContext.parse? canonicalTp "a=") (none : Option Otel.SpanContext)
  checkEq h "F4 parse? refuses an invalid traceparent"
    (Otel.SpanContext.parse? "00-00000000000000000000000000000000-0102030405060708-01" "")
    (none : Option Otel.SpanContext)

private def checkF5 (h : Harness) : IO Unit := do
  let goodTrace := "0102030405060708090a0b0c0d0e0f10"
  let goodSpan := "0102030405060708"
  let badCases : List (String × String) := [
    ("zero trace id", "00-00000000000000000000000000000000-0102030405060708-01"),
    ("zero span id", s!"00-{goodTrace}-0000000000000000-01"),
    ("uppercase trace id", "00-0102030405060708090A0B0C0D0E0F10-0102030405060708-01"),
    ("uppercase span id", s!"00-{goodTrace}-010203040506070A-01"),
    ("uppercase flags", s!"00-{goodTrace}-{goodSpan}-0A"),
    ("version 01", s!"01-{goodTrace}-{goodSpan}-01"),
    ("version ff", s!"ff-{goodTrace}-{goodSpan}-01"),
    ("version 0a", s!"0a-{goodTrace}-{goodSpan}-01"),
    ("short length", s!"00-{goodTrace}-{goodSpan}-0"),
    ("long length", s!"00-{goodTrace}-{goodSpan}-010"),
    ("bad first separator", s!"00_{goodTrace}-{goodSpan}-01"),
    ("bad second separator", s!"00-{goodTrace}_{goodSpan}-01"),
    ("bad third separator", s!"00-{goodTrace}-{goodSpan}_01"),
    ("non-hex trace id", "00-0102030405060708090a0b0c0d0e0fg0-0102030405060708-01"),
    ("non-hex span id", s!"00-{goodTrace}-010203040506070g-01"),
    ("non-hex flags", s!"00-{goodTrace}-{goodSpan}-zz"),
    ("empty string", ""),
    ("leading whitespace", s!" 00-{goodTrace}-{goodSpan}-01"),
    ("trailing whitespace", s!"00-{goodTrace}-{goodSpan}-01 "),
    ("missing flags field", s!"00-{goodTrace}-{goodSpan}"),
    ("missing a field", "00-0102030405060708090a0b0c0d0e0f10-01")
  ]
  for (name, s) in badCases do
    checkEq h s!"F5 parseTraceparent? refuses {name}"
      (Otel.SpanContext.parseTraceparent? s) (none : Option Otel.SpanContext)
  let zeroTraceCtx : Otel.SpanContext :=
    { traceId := Otel.TraceId.zero, spanId := ⟨1⟩ }
  let zeroSpanCtx : Otel.SpanContext :=
    { traceId := ⟨1, 2⟩, spanId := Otel.SpanId.zero }
  checkEq h "F5 formatTraceparent? refuses a zero trace id"
    (Otel.SpanContext.formatTraceparent? zeroTraceCtx) (none : Option String)
  checkEq h "F5 formatTraceparent? refuses a zero span id"
    (Otel.SpanContext.formatTraceparent? zeroSpanCtx) (none : Option String)

private def checkF6 (h : Harness) : IO Unit := do
  let badCases : List (String × String) := [
    ("uppercase key", "A=1"),
    ("key starting with a digit", "1a=1"),
    ("key with invalid character", "a!b=1"),
    ("empty key", "=1"),
    ("multi-tenant key with digit system", "a@1=1"),
    ("multi-tenant key with empty tenant", "@b=1"),
    ("empty value", "a="),
    ("duplicate key", "a=1,a=2"),
    ("duplicate key with OWS", "a=1, a=2"),
    ("member without equals", "a"),
    ("trailing comma", "a=1,"),
    ("leading comma", ",a=1"),
    ("equals inside value", "a=b=c"),
    ("control character in value", "a=b\nc")
  ]
  for (name, s) in badCases do
    checkEq h s!"F6 parseTracestate? refuses {name}"
      (Otel.SpanContext.parseTracestate? s) (none : Option String)
  let thirtyThree := String.intercalate "," ((List.range 33).map (fun i => s!"k{i}=v{i}"))
  checkEq h "F6 parseTracestate? refuses more than 32 members"
    (Otel.SpanContext.parseTracestate? thirtyThree) (none : Option String)
  let longValue := String.ofList (List.replicate 200 'x')
  let oversized := String.intercalate ","
    [s!"a={longValue}", s!"b={longValue}", s!"c={longValue}"]
  check h "F6 oversized tracestate input exceeds 512 bytes" (oversized.length > 512)
  checkEq h "F6 parseTracestate? refuses input over 512 bytes"
    (Otel.SpanContext.parseTracestate? oversized) (none : Option String)
  checkEq h "F6 parseTracestate? canonicalizes surrounding OWS"
    (Otel.SpanContext.parseTracestate? "\ta=1\t,\tb=2\t") (some "a=1,b=2")
  checkEq h "F6 parseTracestate? treats whitespace-only input as empty"
    (Otel.SpanContext.parseTracestate? "   ") (some "")
  checkEq h "F6 parseTracestate? accepts a multi-tenant key"
    (Otel.SpanContext.parseTracestate? "a@b=1") (some "a@b=1")

private def checkF7 (h : Harness) : IO Unit := do
  let fixed := Otel.Clock.fixed 123456789 987654321
  let now ← fixed.nowUnixNanos
  let mono ← fixed.monoNanos
  checkEq h "F7 Clock.fixed returns the configured wall nanoseconds" now 123456789
  checkEq h "F7 Clock.fixed returns the configured monotonic nanoseconds" mono 987654321
  let fixedDefault := Otel.Clock.fixed 42
  let nowDefault ← fixedDefault.nowUnixNanos
  let monoDefault ← fixedDefault.monoNanos
  checkEq h "F7 Clock.fixed wall value defaults to the given instant" nowDefault 42
  checkEq h "F7 Clock.fixed defaults monoNanos to zero" monoDefault 0
  let literal : Otel.Clock :=
    { nowUnixNanos := pure 1000, monoNanos := pure 2000 }
  let literalNow ← literal.nowUnixNanos
  let literalMono ← literal.monoNanos
  checkEq h "F7 literal function-valued Clock reads nowUnixNanos" literalNow 1000
  checkEq h "F7 literal function-valued Clock reads monoNanos" literalMono 2000

private def checkF8 (h : Harness) : IO Unit := do
  let res : Otel.Resource := {}
  checkEq h "F8 Resource defaults attributes to empty" res.attributes ([] : Otel.Attributes)
  let scope : Otel.Scope := {}
  checkEq h "F8 Scope defaults name to empty" scope.name ""
  checkEq h "F8 Scope defaults version to empty" scope.version ""
  checkEq h "F8 Scope defaults attributes to empty" scope.attributes ([] : Otel.Attributes)
  let tid : Otel.TraceId := ⟨1, 2⟩
  let sid : Otel.SpanId := ⟨3⟩
  let ctx : Otel.SpanContext := { traceId := tid, spanId := sid }
  let span : Otel.SpanData :=
    { ctx := ctx, name := "op", startUnixNano := 10, endUnixNano := 20 }
  checkEq h "F8 SpanData parentSpanId defaults to none" span.parentSpanId (none : Option Otel.SpanId)
  checkEq h "F8 SpanData kind defaults to internal" span.kind Otel.SpanKind.internal
  checkEq h "F8 SpanData attributes default to empty" span.attributes ([] : Otel.Attributes)
  checkEq h "F8 SpanData events default to empty" span.events ([] : List Otel.Event)
  checkEq h "F8 SpanData links default to empty" span.links ([] : List Otel.Link)
  checkEq h "F8 SpanData status code defaults to unset" span.status.code Otel.StatusCode.unset
  checkEq h "F8 SpanData status message defaults to empty" span.status.message ""
  checkEq h "F8 SpanData resource defaults to empty" span.resource.attributes ([] : Otel.Attributes)
  checkEq h "F8 SpanData scope defaults to empty" span.scope.name ""
  let log : Otel.LogRecord :=
    { timeUnixNano := 1, observedTimeUnixNano := 2, severityNumber := 9,
      severityText := "INFO", body := Otel.Value.string "hello" }
  checkEq h "F8 LogRecord attributes default to empty" log.attributes ([] : Otel.Attributes)
  checkEq h "F8 LogRecord spanContext defaults to none"
    log.spanContext (none : Option Otel.SpanContext)
  checkEq h "F8 LogRecord resource defaults to empty" log.resource.attributes ([] : Otel.Attributes)
  checkEq h "F8 LogRecord scope defaults to empty" log.scope.attributes ([] : Otel.Attributes)
  let np : Otel.NumberPoint :=
    { timeUnixNano := 5, value := Otel.MetricNumber.int (-7) }
  checkEq h "F8 NumberPoint startUnixNano defaults to zero" np.startUnixNano 0
  checkEq h "F8 NumberPoint attributes default to empty" np.attributes ([] : Otel.Attributes)
  let hp : Otel.HistogramPoint :=
    { timeUnixNano := 6, count := 3, explicitBounds := [1.0, 2.0],
      bucketCounts := [1, 1, 1] }
  checkEq h "F8 HistogramPoint startUnixNano defaults to zero" hp.startUnixNano 0
  checkEq h "F8 HistogramPoint attributes default to empty" hp.attributes ([] : Otel.Attributes)
  checkEq h "F8 HistogramPoint sum defaults to none" hp.sum (none : Option Float)
  checkEq h "F8 HistogramPoint min defaults to none" hp.min (none : Option Float)
  checkEq h "F8 HistogramPoint max defaults to none" hp.max (none : Option Float)
  let sumData : Otel.SumData := { name := "requests", points := [np] }
  checkEq h "F8 SumData description defaults to empty" sumData.description ""
  checkEq h "F8 SumData unit defaults to empty" sumData.unit ""
  checkEq h "F8 SumData temporality defaults to cumulative"
    sumData.temporality Otel.AggregationTemporality.cumulative
  checkEq h "F8 SumData monotonic defaults to true" sumData.monotonic true
  checkEq h "F8 SumData resource defaults to empty"
    sumData.resource.attributes ([] : Otel.Attributes)
  checkEq h "F8 SumData scope defaults to empty" sumData.scope.name ""
  let gaugeData : Otel.GaugeData := { name := "temperature", points := [np] }
  checkEq h "F8 GaugeData description defaults to empty" gaugeData.description ""
  checkEq h "F8 GaugeData unit defaults to empty" gaugeData.unit ""
  checkEq h "F8 GaugeData resource defaults to empty"
    gaugeData.resource.attributes ([] : Otel.Attributes)
  checkEq h "F8 GaugeData scope defaults to empty" gaugeData.scope.name ""
  let histData : Otel.HistogramData := { name := "latency", points := [hp] }
  checkEq h "F8 HistogramData description defaults to empty" histData.description ""
  checkEq h "F8 HistogramData unit defaults to empty" histData.unit ""
  checkEq h "F8 HistogramData temporality defaults to cumulative"
    histData.temporality Otel.AggregationTemporality.cumulative
  checkEq h "F8 HistogramData resource defaults to empty"
    histData.resource.attributes ([] : Otel.Attributes)
  checkEq h "F8 HistogramData scope defaults to empty" histData.scope.name ""
  let metricSum : Otel.MetricData := .sum sumData
  let metricGauge : Otel.MetricData := .gauge gaugeData
  let metricHist : Otel.MetricData := .histogram histData
  checkEq h "F8 MetricData.sum constructs a sum metric" metricSum (.sum sumData)
  checkEq h "F8 MetricData.gauge constructs a gauge metric" metricGauge (.gauge gaugeData)
  checkEq h "F8 MetricData.histogram constructs a histogram metric"
    metricHist (.histogram histData)
  check h "F8 MetricData distinguishes constructors"
    (metricSum != metricGauge && metricGauge != metricHist)

private def checkF9 (h : Harness) : IO Unit := do
  let root ← repoRoot
  checkManifest h "root" (root / "lake-manifest.json")
  checkManifest h "test" (root / "test" / "lake-manifest.json")
  checkManifest h "api" (root / "packages" / "api" / "lake-manifest.json")

private def checkF10 (h : Harness) : IO Unit := do
  let tree := System.FilePath.mk ".lake" / "packages" / "leanin"
  let tcPath := tree / "LeanIn" / "TraceContext.lean"
  match ← readIfPresent? tcPath with
  | none =>
      check h "F10 pinned LeanIn/TraceContext.lean exists and is nonempty" false "missing file"
  | some s =>
      check h "F10 pinned LeanIn/TraceContext.lean exists and is nonempty" (s.length > 0)
  match ← readIfPresent? (tree / "LeanIn" / "Task" / "Basic.lean") with
  | none =>
      check h "F10 pinned Task/Basic.lean declares Task.Local traceContext field"
        false "missing file"
  | some s =>
      check h "F10 pinned Task/Basic.lean declares Task.Local traceContext field"
        (s.contains "structure Local where" && s.contains "traceContext : TraceContext")
  match ← readIfPresent? (tree / "LeanIn" / "Async" / "Service.lean") with
  | none =>
      check h "F10 pinned Service.lean declares HandlerWithLocal and handlerWithLocal field"
        false "missing file"
  | some s =>
      check h "F10 pinned Service.lean declares HandlerWithLocal and handlerWithLocal field"
        (s.contains "structure HandlerWithLocal" &&
          s.contains "handlerWithLocal : Option (HandlerWithLocal")

private def checkF11 (h : Harness) : IO Unit := do
  let root ← repoRoot
  let mut scanned : List (String × String) := []
  match ← readIfPresent? (root / "packages" / "api" / "Otel.lean") with
  | none =>
      check h "F11 production audit reads packages/api/Otel.lean" false "missing file"
  | some c =>
      check h "F11 production audit reads packages/api/Otel.lean nonempty" (c.length > 0)
      scanned := scanned ++ [("packages/api/Otel.lean", c)]
  let otelDir := root / "Otel"
  let nestedFiles ← collectLeanFiles otelDir "Otel"
  for (rel, path) in nestedFiles do
    match ← readIfPresent? path with
    | none =>
        check h s!"F11 production audit reads {rel} nonempty" false "missing file"
    | some c =>
        check h s!"F11 production audit reads {rel} nonempty" (c.length > 0)
        scanned := scanned ++ [(rel, c)]
  let apiOtelDir := root / "packages" / "api" / "Otel"
  let apiFiles ← collectLeanFiles apiOtelDir "packages/api/Otel"
  for (rel, path) in apiFiles do
    match ← readIfPresent? path with
    | none =>
        check h s!"F11 production audit reads {rel} nonempty" false "missing file"
    | some c =>
        check h s!"F11 production audit reads {rel} nonempty" (c.length > 0)
        scanned := scanned ++ [(rel, c)]
  let expectedFiles := [
    "packages/api/Otel.lean",
    "packages/api/Otel/Value.lean",
    "packages/api/Otel/TraceContext.lean",
    "packages/api/Otel/Clock.lean",
    "packages/api/Otel/Data.lean",
    "packages/api/Otel/Conventions.lean",
    "packages/api/Otel/Queue.lean",
    "packages/api/Otel/Span.lean",
    "packages/api/Otel/Tracer.lean",
    "packages/api/Otel/Log.lean",
    "packages/api/Otel/Metrics.lean",
    "packages/api/Otel/LeanIn.lean",
    "packages/api/Otel/LeanIn/Context.lean",
    "Otel/Export.lean",
    "Otel/Config.lean",
    "Otel/Resource.lean",
    "Otel/Install.lean",
    "Otel/Testing.lean",
    "Otel/Tracer/Provider.lean",
    "Otel/Log/Provider.lean",
    "Otel/Metrics/Provider.lean"
  ]
  let scannedNames := scanned.map (fun p => p.1)
  let missing := expectedFiles.filter (fun n => !(scannedNames.any (fun x => x == n)))
  check h "F11 production import audit scanned all expected production files"
    (scanned.length >= expectedFiles.length && missing.isEmpty) (reprStr missing)
  check h "F11 detector control: audit scanned nonempty production files"
    (scanned.length >= expectedFiles.length && scanned.all (fun p => p.2.length > 0))
  let imports : List (String × String) :=
    scanned.flatMap (fun p => (lineImports p.2).map (fun m => (p.1, m)))
  let hasImport (rel m : String) : Bool :=
    imports.any (fun p => p.1 == rel && p.2 == m)
  check h "F11 detector control: import parser found known production imports"
    (hasImport "packages/api/Otel.lean" "Otel.Value" &&
      hasImport "packages/api/Otel.lean" "Otel.Conventions" &&
      hasImport "packages/api/Otel/Clock.lean" "Std.Time")
  check h "F11 detector control: LeanIn import from a non-integration module is flagged"
    (isForbiddenImport "packages/api/Otel/Tracer.lean" "LeanIn.TraceContext")
  check h "F11 detector control: compiler import in API LeanIn.lean is flagged"
    (isForbiddenImport "packages/api/Otel/LeanIn.lean" "Lean.Compiler.LCNF.Basic")
  check h "F11 detector control: LeanIn imports are allowed in integration modules"
    (!isForbiddenImport "packages/api/Otel/LeanIn.lean" "LeanIn.TraceContext" &&
      !isForbiddenImport "packages/api/Otel/LeanIn/Context.lean" "LeanIn.Task.Basic")
  let violations := imports.filter (fun p => isForbiddenImport p.1 p.2)
  let rendered := violations.map (fun p => p.1 ++ ": " ++ p.2)
  check h "F11 production modules import no Lean compiler-library or forbidden LeanIn modules"
    violations.isEmpty (String.intercalate ", " rendered)

def checkFoundation (h : Harness) : IO Unit := do
  checkF1 h
  checkF2 h
  checkF3 h
  checkF4 h
  checkF5 h
  checkF6 h
  checkF7 h
  checkF8 h
  checkF9 h
  checkF10 h
  checkF11 h

end OtelTest
