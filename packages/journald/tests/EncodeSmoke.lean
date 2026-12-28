import Otel.Journald

/-!
In-process smoke check for the pure journald protocol encoder. The executable exercises the
public `Otel.Journald` functions on fixed deterministic records, checks the encoded relations
and exact bytes, prints `PASS JRD1` only after every relation holds, and exits nonzero printing
`FAIL JRD1: <detail>` otherwise. No socket, network, filesystem, clock or external process is
used.
-/

namespace EncodeSmoke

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

/-! ## Tagged value and wire expectations -/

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

private def tagDouble (f : Float) : ByteArray :=
  bytes ([0x66] ++ (toString f).toUTF8.toList)

private def tagBytes (bs : List UInt8) : ByteArray :=
  bytes ([0x79] ++ (u64le bs.length).toList ++ bs)

private def tagArray (elems : List ByteArray) : ByteArray :=
  bytes ([0x61] ++ (u64le elems.length).toList ++ concatBytes elems)

private def tagKvlist (entries : List (String × ByteArray)) : ByteArray :=
  let payload := entries.foldl (fun acc (key, value) =>
    let kb := key.toUTF8
    acc ++ (u64le kb.size).toList ++ kb.toList ++ value.toList) []
  bytes ([0x6B] ++ (u64le entries.length).toList ++ payload)

private def serializeFieldExpected (name : String) (value : ByteArray) : ByteArray :=
  let nb := name.toUTF8
  if value.toList.any (fun b => b == 0x0A) then
    bytes (nb.toList ++ [0x0A] ++ (u64le value.size).toList ++ value.toList ++ [0x0A])
  else
    bytes (nb.toList ++ [0x3D] ++ value.toList ++ [0x0A])

private def expectedDatagram (fs : List (String × ByteArray)) : ByteArray :=
  fs.foldl (fun acc (name, value) => acc ++ serializeFieldExpected name value)
    ByteArray.empty

/-! ## Parsed tagged value representation -/

private inductive DVal where
  | str (bs : List UInt8)
  | bool (b : Bool)
  | int (text : List UInt8)
  | double (text : List UInt8)
  | bytes (bs : List UInt8)
  | array (xs : List DVal)
  | kvlist (entries : List (List UInt8 × DVal))
  deriving BEq, Repr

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

private def takeDigits (xs : List UInt8) : List UInt8 × List UInt8 :=
  let rec go (acc : List UInt8) : List UInt8 → List UInt8 × List UInt8
    | b :: rest =>
        if (0x30 : UInt8) <= b && b <= (0x39 : UInt8) then
          go (b :: acc) rest
        else
          (acc.reverse, b :: rest)
    | [] => (acc.reverse, [])
  go [] xs

mutual

  partial def decodeValue (xs : List UInt8) : Except String (DVal × List UInt8) :=
    match xs with
    | [] => .error "empty tagged value"
    | tag :: rest =>
        if tag == 0x73 then
          match readU64le rest with
          | none => .error "truncated string length"
          | some (len, r) =>
              match takeN len r with
              | none => .error "truncated string bytes"
              | some (bs, r2) => .ok (DVal.str bs, r2)
        else if tag == 0x62 then
          match rest with
          | b :: r =>
              if b == 0x31 then .ok (DVal.bool true, r)
              else if b == 0x30 then .ok (DVal.bool false, r)
              else .error "invalid bool value"
          | [] => .error "truncated bool value"
        else if tag == 0x69 then
          match rest with
          | b :: r =>
              if b == 0x2D then
                let (digits, r2) := takeDigits r
                if digits.isEmpty then .error "invalid negative int"
                else .ok (DVal.int (0x2D :: digits), r2)
              else
                let (digits, r2) := takeDigits (b :: r)
                if digits.isEmpty then .error "invalid int"
                else .ok (DVal.int digits, r2)
          | [] => .error "truncated int value"
        else if tag == 0x66 then
          .ok (DVal.double rest, [])
        else if tag == 0x79 then
          match readU64le rest with
          | none => .error "truncated bytes length"
          | some (len, r) =>
              match takeN len r with
              | none => .error "truncated bytes payload"
              | some (bs, r2) => .ok (DVal.bytes bs, r2)
        else if tag == 0x61 then
          match readU64le rest with
          | none => .error "truncated array count"
          | some (count, r) =>
              match decodeValues count r [] with
              | .error e => .error e
              | .ok (vs, r2) => .ok (DVal.array vs, r2)
        else if tag == 0x6B then
          match readU64le rest with
          | none => .error "truncated kvlist count"
          | some (count, r) =>
              match decodeEntries count r [] with
              | .error e => .error e
              | .ok (es, r2) => .ok (DVal.kvlist es, r2)
        else
          .error s!"unknown tag {tag.toNat}"

  partial def decodeValues (n : Nat) (xs : List UInt8) (acc : List DVal) :
      Except String (List DVal × List UInt8) :=
    if n == 0 then .ok (acc.reverse, xs)
    else
      match decodeValue xs with
      | .error e => .error e
      | .ok (v, r) => decodeValues (n - 1) r (v :: acc)

  partial def decodeEntries (n : Nat) (xs : List UInt8)
      (acc : List (List UInt8 × DVal)) :
      Except String (List (List UInt8 × DVal) × List UInt8) :=
    if n == 0 then .ok (acc.reverse, xs)
    else
      match readU64le xs with
      | none => .error "truncated kvlist key length"
      | some (klen, r) =>
          match takeN klen r with
          | none => .error "truncated kvlist key"
          | some (keyBytes, r2) =>
              match decodeValue r2 with
              | .error e => .error e
              | .ok (v, r3) => decodeEntries (n - 1) r3 ((keyBytes, v) :: acc)

end

private def decodeSingle (xs : List UInt8) : Except String DVal :=
  match decodeValue xs with
  | .error e => .error e
  | .ok (v, rest) =>
      if rest.isEmpty then .ok v
      else .error s!"trailing bytes after tagged value: {rest.length}"

/-! ## Wire datagram parser -/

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

/-! ## Check helpers -/

private def ensure (condition : Bool) (detail : String) : Except String Unit :=
  if condition then .ok () else .error detail

private def expectBytes (label : String) (actual expected : ByteArray) : Except String Unit :=
  if actual == expected then .ok ()
  else .error s!"{label}: bytes differ (actual {showBytes actual}, expected {showBytes expected})"

private def checkAll {α : Type} (xs : List α) (f : α → Except String Unit) :
    Except String Unit :=
  match xs with
  | [] => .ok ()
  | x :: rest =>
      match f x with
      | .error e => .error e
      | .ok () => checkAll rest f

private def sequenceRows : List (String × Except String Unit) → Except String Unit
  | [] => .ok ()
  | (name, action) :: rest =>
      match action with
      | .error detail => .error s!"{name}: {detail}"
      | .ok () => sequenceRows rest

private def findField (fs : List (String × ByteArray)) (name : String) : Option ByteArray :=
  match fs.find? (fun entry => entry.1 == name) with
  | some (_, value) => some value
  | none => none

private def expectFields (label : String) (actual : Except SinkError (List (String × ByteArray)))
    (expected : List (String × ByteArray)) : Except String Unit :=
  match actual with
  | .error err =>
      .error s!"{label}: unexpected error operation={err.operation} message={err.message}"
  | .ok fs =>
      if fs == expected then .ok ()
      else .error s!"{label}: fields differ (actual [{showFields fs}], expected [{showFields expected}])"

private def fieldValue? (record : LogRecord) (name : String) : Except String ByteArray :=
  match Otel.Journald.fields record with
  | .error err =>
      .error s!"field {name}: fields returned error operation={err.operation} message={err.message}"
  | .ok fs =>
      match findField fs name with
      | some value => .ok value
      | none => .error s!"field {name}: missing"

private def recordWith (severity : Nat) (body : Value) : LogRecord :=
  { timeUnixNano := 0
    observedTimeUnixNano := 0
    severityNumber := severity
    severityText := ""
    body := body }

private structure AttrCase where
  key : String
  value : Value
  decoded : DVal
  encoded : ByteArray

private def checkPriority : Except String Unit := do
  let expected : List (Nat × String) := [
    (0, "6"),
    (1, "7"), (2, "7"), (3, "7"), (4, "7"),
    (5, "7"), (6, "7"), (7, "7"), (8, "7"),
    (9, "6"), (10, "6"), (11, "6"), (12, "6"),
    (13, "4"), (14, "4"), (15, "4"), (16, "4"),
    (17, "3"), (18, "3"), (19, "3"), (20, "3"),
    (21, "2"), (22, "2"), (23, "2"), (24, "2"), (25, "2")
  ]
  checkAll expected fun (severity, want) => do
    ensure (toString (Otel.Journald.priority severity) == want)
      s!"severity {severity}: priority {Otel.Journald.priority severity} != {want}"
    let field ← fieldValue? (recordWith severity (.string "x")) "PRIORITY"
    expectBytes s!"severity {severity} PRIORITY field" field (strBytes want)

private def checkSyslogIdentifier : Except String Unit := do
  let firstWins := {
    recordWith 9 (.string "m") with
    resource := { attributes := [
      ("service.name", .string ""),
      ("service.name", .string "svc-first"),
      ("service.name", .string "svc-second")
    ] }
    scope := { name := "scope-name" } }
  let v1 ← fieldValue? firstWins "SYSLOG_IDENTIFIER"
  expectBytes "first nonempty service.name wins" v1 (strBytes "svc-first")

  let scopeFallback := {
    recordWith 9 (.string "m") with
    resource := { attributes := [
      ("service.name", .int 5),
      ("service.name", .string "")
    ] }
    scope := { name := "scope-name" } }
  let v2 ← fieldValue? scopeFallback "SYSLOG_IDENTIFIER"
  expectBytes "non-string/empty service.name falls back to scope" v2 (strBytes "scope-name")

  let emptyFallback := {
    recordWith 9 (.string "m") with
    resource := { attributes := [("service.name", .string "")] }
    scope := { name := "" } }
  let v3 ← fieldValue? emptyFallback "SYSLOG_IDENTIFIER"
  expectBytes "empty service.name and empty scope fallback" v3 (strBytes "leanin-otel")

  let defaultRecord := recordWith 9 (.string "m")
  let v4 ← fieldValue? defaultRecord "SYSLOG_IDENTIFIER"
  expectBytes "default identifier" v4 (strBytes "leanin-otel")

private def checkAttributeFieldNames : Except String Unit := do
  let successes : List (String × String) := [
    ("http.method", "OTEL_ATTR__68_74_74_70_2E_6D_65_74_68_6F_64"),
    ("a_b", "OTEL_ATTR__61_5F_62"),
    ("A_B", "OTEL_ATTR_A_5FB")
  ]
  checkAll successes fun (key, want) => do
    match Otel.Journald.attributeFieldName key with
    | .error err =>
        .error s!"key {repr key}: unexpected error operation={err.operation} message={err.message}"
    | .ok got =>
        ensure (got == want) s!"key {repr key}: got {got} want {want}"

  let key64 := "aaaaaaaaaaaaaaaaaa"
  match Otel.Journald.attributeFieldName key64 with
  | .error err =>
      .error s!"64-byte field name: unexpected error operation={err.operation} message={err.message}"
  | .ok got =>
      ensure (got.length == 64) s!"64-byte field name length {got.length} != 64"

  let failures : List String := [
    "",
    "aaaaaaaaaaaaaaaaaaa",
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  ]
  checkAll failures fun key => do
    match Otel.Journald.attributeFieldName key with
    | .ok name => .error s!"key {repr key}: unexpectedly ok with {name}"
    | .error err =>
        ensure (err.operation == "encode")
          s!"key {repr key}: operation {err.operation} != encode"

private def checkOrderAndDuplicates : Except String Unit := do
  let record := {
    recordWith 9 (.string "m") with
    attributes := [
      ("dup", .string "one"),
      ("dup", .string "two"),
      ("X.Y", .int 7)
    ] }
  let expected : List (String × ByteArray) := [
    ("PRIORITY", strBytes "6"),
    ("SYSLOG_IDENTIFIER", strBytes "leanin-otel"),
    ("MESSAGE", strBytes "m"),
    ("OTEL_ATTR__64_75_70", tagString "one"),
    ("OTEL_ATTR__64_75_70", tagString "two"),
    ("OTEL_ATTR_X_2EY", tagInt 7)
  ]
  expectFields "duplicate attribute fields" (Otel.Journald.fields record) expected

private def checkSpanContext : Except String Unit := do
  let hexLower : String → Bool := fun s =>
    s.toList.all (fun c =>
      ('0' <= c && c <= '9') || ('a' <= c && c <= 'f'))
  let ctx : SpanContext := {
    traceId := { hi := 0x0123456789abcdef, lo := 0xfedcba9876543210 }
    spanId := { value := 0x0123456789abcdef } }
  let validRecord := {
    recordWith 13 (.string "body") with
    spanContext := some ctx
    resource := { attributes := [("service.name", .string "svc")] }
    attributes := [("Z", .int 1)] }
  match Otel.Journald.fields validRecord with
  | .error err =>
      .error s!"valid span: fields returned error operation={err.operation} message={err.message}"
  | .ok fs => do
      let names := fs.map (fun entry => entry.1)
      ensure (names == [
        "PRIORITY", "SYSLOG_IDENTIFIER", "MESSAGE",
        "TRACE_ID", "SPAN_ID", "OTEL_ATTR_Z"
      ]) s!"valid span field order: {names}"
      let traceValue ← match findField fs "TRACE_ID" with
        | some v => .ok v
        | none => .error "valid span: missing TRACE_ID"
      let spanValue ← match findField fs "SPAN_ID" with
        | some v => .ok v
        | none => .error "valid span: missing SPAN_ID"
      let traceHex := ctx.traceId.toHex
      let spanHex := ctx.spanId.toHex
      ensure (traceHex == "0123456789abcdeffedcba9876543210")
        s!"trace hex {traceHex}"
      ensure (spanHex == "0123456789abcdef") s!"span hex {spanHex}"
      ensure (hexLower traceHex && traceHex.length == 32)
        s!"trace hex not lowercase 32-hex: {traceHex}"
      ensure (hexLower spanHex && spanHex.length == 16)
        s!"span hex not lowercase 16-hex: {spanHex}"
      expectBytes "TRACE_ID bytes" traceValue (strBytes traceHex)
      expectBytes "SPAN_ID bytes" spanValue (strBytes spanHex)

  let invalidRecord := {
    recordWith 13 (.string "body") with
    spanContext := some SpanContext.invalid
    attributes := [("Z", .int 1)] }
  match Otel.Journald.fields invalidRecord with
  | .error err =>
      .error s!"invalid span: fields returned error operation={err.operation} message={err.message}"
  | .ok fs =>
      let names := fs.map (fun entry => entry.1)
      ensure (names == [
        "PRIORITY", "SYSLOG_IDENTIFIER", "MESSAGE", "OTEL_ATTR_Z"
      ]) s!"invalid span field order: {names}"

  let partialRecord := {
    recordWith 13 (.string "body") with
    spanContext := some { traceId := ctx.traceId, spanId := SpanId.zero }
    attributes := [("Z", .int 1)] }
  match Otel.Journald.fields partialRecord with
  | .error err =>
      .error s!"partial span: fields returned error operation={err.operation} message={err.message}"
  | .ok fs =>
      let names := fs.map (fun entry => entry.1)
      ensure (names == [
        "PRIORITY", "SYSLOG_IDENTIFIER", "MESSAGE", "OTEL_ATTR_Z"
      ]) s!"partial span field order: {names}"

  let missingRecord := {
    recordWith 13 (.string "body") with
    attributes := [("Z", .int 1)] }
  match Otel.Journald.fields missingRecord with
  | .error err =>
      .error s!"missing span: fields returned error operation={err.operation} message={err.message}"
  | .ok fs =>
      let names := fs.map (fun entry => entry.1)
      ensure (names == [
        "PRIORITY", "SYSLOG_IDENTIFIER", "MESSAGE", "OTEL_ATTR_Z"
      ]) s!"missing span field order: {names}"

private def checkBodyMapping : Except String Unit := do
  let arrayBody : Value := .array [.string "x", .int 1]
  let arrayBytes := tagArray [tagString "x", tagInt 1]
  let kvBody : Value := .kvlist [("k", .bool true)]
  let kvBytes := tagKvlist [("k", tagBool true)]
  let cases : List (String × Value × ByteArray) := [
    ("string utf8", .string "héllo", bytes [0x68, 0xC3, 0xA9, 0x6C, 0x6C, 0x6F]),
    ("bytes raw", .bytes [0x00, 0xFF, 0x0A, 0x41], bytes [0x00, 0xFF, 0x0A, 0x41]),
    ("bool true", .bool true, strBytes "true"),
    ("bool false", .bool false, strBytes "false"),
    ("int negative", .int (-42), strBytes "-42"),
    ("int positive", .int 123, strBytes "123"),
    ("double", .double 1.5, strBytes (toString (1.5 : Float))),
    ("array", arrayBody, arrayBytes),
    ("kvlist", kvBody, kvBytes),
    ("empty body", .string "", bytes [])
  ]
  checkAll cases fun (label, body, expected) => do
    let record := recordWith 9 body
    let msg ← fieldValue? record "MESSAGE"
    expectBytes s!"body {label}" msg expected
    if label == "array" then
      match decodeSingle msg.toList with
      | .error e => .error s!"body array decode: {e}"
      | .ok decoded =>
          ensure (decoded == DVal.array [DVal.str "x".toUTF8.toList, DVal.int "1".toUTF8.toList])
            s!"body array decoded {repr decoded}"
    else if label == "kvlist" then
      match decodeSingle msg.toList with
      | .error e => .error s!"body kvlist decode: {e}"
      | .ok decoded =>
          ensure (decoded == DVal.kvlist [("k".toUTF8.toList, DVal.bool true)])
            s!"body kvlist decoded {repr decoded}"
    else
      pure ()

private def checkStructuredValues : Except String Unit := do
  let nestedArrayVal : Value :=
    .array [.string "x", .int (-3), .bool false, .bytes [0x00, 0x7F], .array [.int 9]]
  let nestedArrayBytes := tagArray [
    tagString "x",
    tagInt (-3),
    tagBool false,
    tagBytes [0x00, 0x7F],
    tagArray [tagInt 9]
  ]
  let nestedArrayDecoded := DVal.array [
    DVal.str "x".toUTF8.toList,
    DVal.int "-3".toUTF8.toList,
    DVal.bool false,
    DVal.bytes [0x00, 0x7F],
    DVal.array [DVal.int "9".toUTF8.toList]
  ]
  let nestedKvVal : Value := .kvlist [
    ("key", .string "v"),
    ("nested", .kvlist [("flag", .bool true)]),
    ("arr", .array [.int 1, .int 2])
  ]
  let nestedKvBytes := tagKvlist [
    ("key", tagString "v"),
    ("nested", tagKvlist [("flag", tagBool true)]),
    ("arr", tagArray [tagInt 1, tagInt 2])
  ]
  let nestedKvDecoded := DVal.kvlist [
    ("key".toUTF8.toList, DVal.str "v".toUTF8.toList),
    ("nested".toUTF8.toList, DVal.kvlist [("flag".toUTF8.toList, DVal.bool true)]),
    ("arr".toUTF8.toList, DVal.array [
      DVal.int "1".toUTF8.toList, DVal.int "2".toUTF8.toList
    ])
  ]
  let cases : List AttrCase := [
    { key := "S", value := .string "hi",
      decoded := DVal.str "hi".toUTF8.toList, encoded := tagString "hi" },
    { key := "S2", value := .string "é",
      decoded := DVal.str [0xC3, 0xA9], encoded := tagStringBytes [0xC3, 0xA9] },
    { key := "B", value := .bool true,
      decoded := DVal.bool true, encoded := tagBool true },
    { key := "B0", value := .bool false,
      decoded := DVal.bool false, encoded := tagBool false },
    { key := "I", value := .int (-42),
      decoded := DVal.int "-42".toUTF8.toList, encoded := tagInt (-42) },
    { key := "D", value := .double 1.5,
      decoded := DVal.double (toString (1.5 : Float)).toUTF8.toList, encoded := tagDouble 1.5 },
    { key := "Y", value := .bytes [0x00, 0xFF, 0x0A],
      decoded := DVal.bytes [0x00, 0xFF, 0x0A], encoded := tagBytes [0x00, 0xFF, 0x0A] },
    { key := "A", value := nestedArrayVal,
      decoded := nestedArrayDecoded, encoded := nestedArrayBytes },
    { key := "K", value := nestedKvVal,
      decoded := nestedKvDecoded, encoded := nestedKvBytes }
  ]
  let attrs := cases.map (fun c => (c.key, c.value))
  let base := recordWith 9 (.string "body")
  let record := { base with attributes := attrs }
  match Otel.Journald.fields record with
  | .error err =>
      .error s!"structured values: fields returned error operation={err.operation} message={err.message}"
  | .ok fs => do
      let names := fs.map (fun entry => entry.1)
      let expectedNames := ["PRIORITY", "SYSLOG_IDENTIFIER", "MESSAGE"] ++
        cases.map (fun c => "OTEL_ATTR_" ++ c.key)
      ensure (names == expectedNames)
        s!"structured attribute field order: {names} != {expectedNames}"
      checkAll cases fun c => do
        let fieldName := "OTEL_ATTR_" ++ c.key
        let v ← match findField fs fieldName with
          | some value => .ok value
          | none => .error s!"structured values: missing field {fieldName}"
        expectBytes s!"attribute {c.key} exact bytes" v c.encoded
        let decoded ← decodeSingle v.toList
        ensure (decoded == c.decoded)
          s!"attribute {c.key} decoded {repr decoded} != {repr c.decoded}"

private def checkWireEncoding : Except String Unit := do
  let multi := strBytes "a\nb"
  let method2Expected := bytes (
    "MESSAGE".toUTF8.toList ++ [0x0A] ++ (u64le 3).toList ++ [0x61, 0x0A, 0x62] ++ [0x0A])
  expectBytes "multi-line MESSAGE method 2"
    (Otel.Journald.encodeField "MESSAGE" multi) method2Expected

  let nulValue := bytes [0x41, 0x00, 0x42, 0xFF]
  let method1Expected := bytes (
    "MESSAGE".toUTF8.toList ++ [0x3D] ++ nulValue.toList ++ [0x0A])
  expectBytes "NUL non-newline MESSAGE method 1"
    (Otel.Journald.encodeField "MESSAGE" nulValue) method1Expected

  let attrTagged := tagString "x\ny"
  ensure (attrTagged.toList.any (fun b => b == 0x0A))
    "tagged newline string must contain a newline byte"
  let attrMethod2Expected := bytes (
    "OTEL_ATTR_S".toUTF8.toList ++ [0x0A] ++ (u64le attrTagged.size).toList ++
      attrTagged.toList ++ [0x0A])
  expectBytes "newline attribute method 2"
    (Otel.Journald.encodeField "OTEL_ATTR_S" attrTagged) attrMethod2Expected

  let attrRecord := {
    recordWith 9 (.string "m") with
    attributes := [("S", .string "x\ny")] }
  let fs ← match Otel.Journald.fields attrRecord with
    | .error err =>
        .error s!"newline attribute: fields error operation={err.operation} message={err.message}"
    | .ok fs => .ok fs
  let stored ← match findField fs "OTEL_ATTR_S" with
    | some v => .ok v
    | none => .error "newline attribute: missing field"
  expectBytes "newline attribute stored bytes" stored attrTagged
  match Otel.Journald.encodeRecord attrRecord with
  | .error err =>
      .error s!"newline attribute: encodeRecord error operation={err.operation} message={err.message}"
  | .ok data =>
      expectBytes "newline attribute datagram" data (expectedDatagram fs)

private def allValueAttributes : List (String × Value) := [
  ("S", .string "hi"),
  ("B", .bool true),
  ("I", .int (-7)),
  ("D", .double 1.5),
  ("Y", .bytes [0x00, 0xFF]),
  ("A", .array [.int 1, .bool false]),
  ("K", .kvlist [("k", .string "v")])
]

private def checkCombinedRecord : Except String Unit := do
  let ctx : SpanContext := {
    traceId := { hi := 0x0123456789abcdef, lo := 0xfedcba9876543210 }
    spanId := { value := 0x0123456789abcdef } }
  let record := {
    recordWith 13 (.string "combined\nmessage") with
    spanContext := some ctx
    attributes := allValueAttributes
    resource := { attributes := [
      ("service.name", .string "svc"),
      ("other", .string "ignored")
    ] }
    scope := { name := "scope-name" } }
  let expected : List (String × ByteArray) := [
    ("PRIORITY", strBytes "4"),
    ("SYSLOG_IDENTIFIER", strBytes "svc"),
    ("MESSAGE", strBytes "combined\nmessage"),
    ("TRACE_ID", strBytes "0123456789abcdeffedcba9876543210"),
    ("SPAN_ID", strBytes "0123456789abcdef"),
    ("OTEL_ATTR_S", tagString "hi"),
    ("OTEL_ATTR_B", tagBool true),
    ("OTEL_ATTR_I", tagInt (-7)),
    ("OTEL_ATTR_D", tagDouble 1.5),
    ("OTEL_ATTR_Y", tagBytes [0x00, 0xFF]),
    ("OTEL_ATTR_A", tagArray [tagInt 1, tagBool false]),
    ("OTEL_ATTR_K", tagKvlist [("k", tagString "v")])
  ]
  expectFields "combined record fields" (Otel.Journald.fields record) expected
  match Otel.Journald.encodeRecord record with
  | .error err =>
      .error s!"combined record: encodeRecord error operation={err.operation} message={err.message}"
  | .ok data =>
      let expectedData := expectedDatagram expected
      expectBytes "combined record exact datagram" data expectedData
      match parseFieldsList data.toList with
      | .error e => .error s!"combined record parse: {e}"
      | .ok parsed =>
          ensure (parsed == expected)
            s!"combined record parsed fields differ: [{showFields parsed}]"
      match Otel.Journald.fields record with
      | .error err =>
          .error s!"combined record: fields error operation={err.operation} message={err.message}"
      | .ok fs =>
          let concat := fs.foldl (fun acc (name, value) =>
            acc ++ Otel.Journald.encodeField name value) ByteArray.empty
          expectBytes "encodeRecord equals encodeField concatenation" data concat

private def checkInvalidRecords : Except String Unit := do
  let expectError (label : String) (record : LogRecord) : Except String Unit := do
    match Otel.Journald.fields record with
    | .error err =>
        ensure (err.operation == "encode")
          s!"{label}: fields error operation {err.operation} != encode"
    | .ok _ => .error s!"{label}: fields unexpectedly succeeded"
    match Otel.Journald.encodeRecord record with
    | .error err =>
        ensure (err.operation == "encode")
          s!"{label}: encodeRecord error operation {err.operation} != encode"
    | .ok _ => .error s!"{label}: encodeRecord unexpectedly succeeded"
  let emptyKey := {
    recordWith 9 (.string "m") with
    attributes := [("S", .string "ok"), ("", .string "bad")] }
  expectError "empty attribute key" emptyKey
  let longKey19 := {
    recordWith 9 (.string "m") with
    attributes := [("S", .string "ok"), ("aaaaaaaaaaaaaaaaaaa", .string "bad")] }
  expectError "19-character lowercase key" longKey19
  let longKey28 := {
    recordWith 9 (.string "m") with
    attributes := [("S", .string "ok"), ("aaaaaaaaaaaaaaaaaaaaaaaaaaaa", .string "bad")] }
  expectError "28-character lowercase key" longKey28

private def runChecks : Except String Unit :=
  sequenceRows [
    ("priority", checkPriority),
    ("syslog identifier", checkSyslogIdentifier),
    ("attribute field names", checkAttributeFieldNames),
    ("field order and duplicates", checkOrderAndDuplicates),
    ("span context", checkSpanContext),
    ("body mapping", checkBodyMapping),
    ("structured attribute values", checkStructuredValues),
    ("wire encoding", checkWireEncoding),
    ("combined record", checkCombinedRecord),
    ("invalid attribute records", checkInvalidRecords)
  ]

end EncodeSmoke

def main : IO UInt32 := do
  match EncodeSmoke.runChecks with
  | .ok () =>
      IO.println "PASS JRD1"
      pure 0
  | .error detail =>
      IO.println s!"FAIL JRD1: {detail}"
      pure 1
