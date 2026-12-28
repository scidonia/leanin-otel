module

public import Otel.Data
public import Otel.Value
public import Otel.TraceContext
public import Otel.Log
public import Otel.Sink

/-!
Pure Lean encoding of an OTel `LogRecord` into the systemd native journal protocol.

Fields are emitted deterministically: `PRIORITY`, `SYSLOG_IDENTIFIER`, `MESSAGE`, optional
`TRACE_ID`/`SPAN_ID` for a valid span context, then one `OTEL_ATTR_<escaped key>` field per
record attribute in input order. Values are carried as raw bytes; field serialization selects the
native protocol's text form (`name=value\n`) unless the value contains a newline, in which case
it uses the binary form (`name\n` + little-endian u64 length + value + `\n`).
-/

public section

namespace Otel.Journald

/-- Map an OTel severity number to the syslog `PRIORITY` level (0..7). -/
def priority (severityNumber : Nat) : Nat :=
  if severityNumber == 0 then 6
  else if severityNumber <= 8 then 7
  else if severityNumber <= 12 then 6
  else if severityNumber <= 16 then 4
  else if severityNumber <= 20 then 3
  else 2

/-- Append the eight little-endian bytes of `UInt64.ofNat n` to `acc`. -/
private def pushLE64 (acc : ByteArray) (v : UInt64) : Nat → ByteArray
  | 0 => acc
  | k + 1 => pushLE64 (acc.push (v &&& 0xff).toUInt8) (v >>> 8) k

/-- Little-endian unsigned 64-bit integer encoding. -/
private def u64le (n : Nat) : ByteArray :=
  pushLE64 ByteArray.empty (UInt64.ofNat n) 8

/-- Uppercase hexadecimal digit value as an ASCII byte. -/
private def hexUpper (n : Nat) : UInt8 :=
  if n < 10 then UInt8.ofNat (48 + n) else UInt8.ofNat (55 + n)

/-- Escape one UTF-8 key byte: `A`–`Z` and `0`–`9` stay literal, every other byte becomes `_`
followed by two uppercase hex digits. -/
private def encodeKeyByte (byte : UInt8) : List UInt8 :=
  if ((0x41 : UInt8) <= byte && byte <= (0x5A : UInt8)) ||
      ((0x30 : UInt8) <= byte && byte <= (0x39 : UInt8)) then
    [byte]
  else
    let n := byte.toNat
    [0x5F, hexUpper (n / 16), hexUpper (n % 16)]

private def fieldFailure (message details : String) : Except SinkError String :=
  .error { operation := "encode", message := message, details := details, status := none }

/-- Encode an attribute key as a journald field name.

The name is `OTEL_ATTR_` followed by an injective byte-wise escape of the key's UTF-8 bytes:
`A`–`Z` and `0`–`9` are literal, and every other byte is `_` plus two uppercase hex digits.
An empty key or a resulting name longer than 64 bytes is an `encode` field failure. -/
def attributeFieldName (key : String) : Except SinkError String :=
  if key.isEmpty then
    fieldFailure "journald field failure: empty attribute key"
      "attribute key must not be empty"
  else
    let fieldPrefix := "OTEL_ATTR_"
    let escaped := key.toUTF8.toList.flatMap encodeKeyByte
    let name := fieldPrefix ++ String.ofList (escaped.map (fun byte => Char.ofNat byte.toNat))
    let fieldLength := fieldPrefix.length + escaped.length
    if fieldLength > 64 then
      fieldFailure "journald field failure: attribute field name too long"
        s!"field name for key {repr key} is {fieldLength} bytes (maximum 64)"
    else
      .ok name

/-- Encode a `Value` as the self-delimiting binary tagged attribute value. -/
partial def encodeAttributeValue (value : Value) : ByteArray :=
  match value with
  | .string s =>
      let bytes := s.toUTF8
      (ByteArray.empty.push 0x73) ++ u64le bytes.size ++ bytes
  | .bool b =>
      (ByteArray.empty.push 0x62) ++ (if b then "1".toUTF8 else "0".toUTF8)
  | .int i =>
      (ByteArray.empty.push 0x69) ++ (toString i).toUTF8
  | .double f =>
      (ByteArray.empty.push 0x66) ++ (toString f).toUTF8
  | .bytes bs =>
      let bytes := ByteArray.mk bs.toArray
      (ByteArray.empty.push 0x79) ++ u64le bytes.size ++ bytes
  | .array elems =>
      let payload := elems.foldl (fun acc elem => acc ++ encodeAttributeValue elem) ByteArray.empty
      (ByteArray.empty.push 0x61) ++ u64le elems.length ++ payload
  | .kvlist entries =>
      let payload := entries.foldl (fun acc (key, item) =>
        let keyBytes := key.toUTF8
        acc ++ u64le keyBytes.size ++ keyBytes ++ encodeAttributeValue item) ByteArray.empty
      (ByteArray.empty.push 0x6B) ++ u64le entries.length ++ payload

/-- Render the `MESSAGE` field bytes for a record body.

Strings and raw bytes are emitted verbatim; booleans, integers and doubles use their ASCII
representation; arrays and key/value lists use the binary tagged attribute value encoding. -/
def renderBody (body : Value) : ByteArray :=
  match body with
  | .string s => s.toUTF8
  | .bool b => (if b then "true" else "false").toUTF8
  | .int i => (toString i).toUTF8
  | .double f => (toString f).toUTF8
  | .array elems => encodeAttributeValue (.array elems)
  | .kvlist entries => encodeAttributeValue (.kvlist entries)
  | .bytes bs => ByteArray.mk bs.toArray

/-- Select `SYSLOG_IDENTIFIER`: first nonempty string `service.name` resource attribute, else
the nonempty scope name, else `"leanin-otel"`. -/
def identifier (record : LogRecord) : String :=
  let service? :=
    match List.find? (fun entry =>
      entry.1 == "service.name" &&
      match entry.2 with
      | .string s => !s.isEmpty
      | _ => false) record.resource.attributes with
    | some (_, .string s) => some s
    | _ => none
  match service? with
  | some s => s
  | none => if record.scope.name.isEmpty then "leanin-otel" else record.scope.name

/-- Encode the structured attributes in input order, preserving duplicates and failing on an
invalid field name. -/
private def attributeFields : List (String × Value) → Except SinkError (List (String × ByteArray))
  | [] => .ok []
  | (key, value) :: rest =>
      match attributeFieldName key with
      | .error err => .error err
      | .ok name =>
          match attributeFields rest with
          | .error err => .error err
          | .ok tail => .ok ((name, encodeAttributeValue value) :: tail)

/-- Serialize one journald field using method 1 (`name=value\n`) when the value has no newline,
and method 2 (`name\n` + little-endian u64 length + value + `\n`) when it contains `0x0A`. -/
def encodeField (name : String) (value : ByteArray) : ByteArray :=
  let nameBytes := name.toUTF8
  if value.toList.any (fun byte => byte == (0x0A : UInt8)) then
    nameBytes ++ (ByteArray.empty.push 0x0A) ++ u64le value.size ++ value ++
      (ByteArray.empty.push 0x0A)
  else
    nameBytes ++ (ByteArray.empty.push 0x3D) ++ value ++ (ByteArray.empty.push 0x0A)

/-- Produce the ordered journald fields for a record: `PRIORITY`, `SYSLOG_IDENTIFIER`,
`MESSAGE`, optional valid `TRACE_ID`/`SPAN_ID`, then structured `OTEL_ATTR_*` fields. -/
def fields (record : LogRecord) : Except SinkError (List (String × ByteArray)) :=
  let base : List (String × ByteArray) :=
    [("PRIORITY", (toString (priority record.severityNumber)).toUTF8),
     ("SYSLOG_IDENTIFIER", (identifier record).toUTF8),
     ("MESSAGE", renderBody record.body)]
  let spanFields : List (String × ByteArray) :=
    match record.spanContext with
    | some ctx =>
        if ctx.isValid then
          [("TRACE_ID", ctx.traceId.toHex.toUTF8),
           ("SPAN_ID", ctx.spanId.toHex.toUTF8)]
        else []
    | none => []
  match attributeFields record.attributes with
  | .error err => .error err
  | .ok attrs => .ok (base ++ spanFields ++ attrs)

/-- Encode a record into one native journald datagram, returning an `encode` failure on an
invalid attribute field rather than a partial byte array. -/
def encodeRecord (record : LogRecord) : Except SinkError ByteArray :=
  match fields record with
  | .error err => .error err
  | .ok fs =>
      .ok (fs.foldl (fun acc (name, value) => acc ++ encodeField name value) ByteArray.empty)

end Otel.Journald

end
