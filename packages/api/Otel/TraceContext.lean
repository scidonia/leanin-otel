module

public section

namespace Otel

private def hexDigit (n : Nat) : Char :=
  if n < 10 then Char.ofNat (48 + n) else Char.ofNat (87 + n)

private def hexVal (c : Char) : Option UInt64 :=
  if '0' <= c && c <= '9' then
    some (UInt64.ofNat (c.toNat - 48))
  else if 'a' <= c && c <= 'f' then
    some (UInt64.ofNat (c.toNat - 87))
  else
    none

private def parseHexAux : List Char → UInt64 → Option UInt64
  | [], acc => some acc
  | c :: rest, acc =>
      match hexVal c with
      | none => none
      | some d => parseHexAux rest ((acc <<< 4) ||| d)

private def parseHexU64 (cs : List Char) : Option UInt64 :=
  if cs.length == 16 then parseHexAux cs 0 else none

private def parseHexByte? (cs : List Char) : Option UInt8 :=
  if cs.length == 2 then
    match parseHexAux cs 0 with
    | none => none
    | some v => some v.toUInt8
  else
    none

private def hexU64Aux : Nat → UInt64 → List Char → List Char
  | 0, _, acc => acc
  | k + 1, n, acc =>
      let d := hexDigit (n &&& 0xf).toNat
      hexU64Aux k (n >>> 4) (d :: acc)

private def hexU64 (n : UInt64) : String :=
  String.ofList (hexU64Aux 16 n [])

private def bytesToU64 (bytes : List UInt8) : UInt64 :=
  bytes.foldl (fun acc b => (acc <<< 8) ||| UInt64.ofNat b.toNat) 0

/-- A fixed-width 128-bit W3C trace identifier. -/
structure TraceId where
  /-- The high 64 bits. -/
  hi : UInt64
  /-- The low 64 bits. -/
  lo : UInt64
  deriving Repr, BEq, DecidableEq, Inhabited

namespace TraceId

/-- The all-zero identifier. -/
def zero : TraceId := ⟨0, 0⟩

/-- Whether the identifier is all-zero. -/
def isZero (id : TraceId) : Bool := id.hi == 0 && id.lo == 0

/-- Render the identifier as exactly 32 lowercase hexadecimal characters. -/
def toHex (id : TraceId) : String := hexU64 id.hi ++ hexU64 id.lo

/-- Parse exactly 32 lowercase hexadecimal characters, rejecting all-zero ids. -/
def ofHex? (s : String) : Option TraceId :=
  let cs := s.toList
  if cs.length != 32 then none
  else
    match parseHexU64 (cs.take 16), parseHexU64 (cs.drop 16) with
    | some hi, some lo =>
        if hi == 0 && lo == 0 then none else some ⟨hi, lo⟩
    | _, _ => none

/-- Parse exactly 16 big-endian bytes, rejecting all-zero ids. -/
def fromBytes? (bytes : List UInt8) : Option TraceId :=
  if bytes.length != 16 then none
  else
    let hi := bytesToU64 (bytes.take 8)
    let lo := bytesToU64 (bytes.drop 8)
    if hi == 0 && lo == 0 then none else some ⟨hi, lo⟩

/-- Draw bytes until a valid nonzero identifier is obtained. -/
partial def randomWith (draw : IO (List UInt8)) : IO TraceId := do
  match TraceId.fromBytes? (← draw) with
  | some id => pure id
  | none => TraceId.randomWith draw

/-- Generate a nonzero identifier from the system random source. -/
def random : IO TraceId :=
  TraceId.randomWith (do
    let bytes ← IO.getRandomBytes 16
    pure bytes.toList)

end TraceId

/-- A fixed-width 64-bit W3C span identifier. -/
structure SpanId where
  /-- The 64-bit value. -/
  value : UInt64
  deriving Repr, BEq, DecidableEq, Inhabited

namespace SpanId

/-- The all-zero identifier. -/
def zero : SpanId := ⟨0⟩

/-- Whether the identifier is all-zero. -/
def isZero (id : SpanId) : Bool := id.value == 0

/-- Render the identifier as exactly 16 lowercase hexadecimal characters. -/
def toHex (id : SpanId) : String := hexU64 id.value

/-- Parse exactly 16 lowercase hexadecimal characters, rejecting the all-zero id. -/
def ofHex? (s : String) : Option SpanId :=
  let cs := s.toList
  if cs.length != 16 then none
  else
    match parseHexU64 cs with
    | some value =>
        if value == 0 then none else some ⟨value⟩
    | none => none

/-- Parse exactly 8 big-endian bytes, rejecting the all-zero id. -/
def fromBytes? (bytes : List UInt8) : Option SpanId :=
  if bytes.length != 8 then none
  else
    let value := bytesToU64 bytes
    if value == 0 then none else some ⟨value⟩

/-- Draw bytes until a valid nonzero identifier is obtained. -/
partial def randomWith (draw : IO (List UInt8)) : IO SpanId := do
  match SpanId.fromBytes? (← draw) with
  | some id => pure id
  | none => SpanId.randomWith draw

/-- Generate a nonzero identifier from the system random source. -/
def random : IO SpanId :=
  SpanId.randomWith (do
    let bytes ← IO.getRandomBytes 8
    pure bytes.toList)

end SpanId

/-- A W3C trace context: fixed-width ids, trace flags and an optional tracestate list. -/
structure SpanContext where
  traceId : TraceId
  spanId : SpanId
  flags : UInt8 := 0
  traceState : String := ""
  deriving Repr, BEq, DecidableEq, Inhabited

namespace SpanContext

/-- The absent context: all-zero ids and empty state. -/
def invalid : SpanContext :=
  { traceId := TraceId.zero, spanId := SpanId.zero }

/-- Whether both ids are present (nonzero). -/
def isValid (ctx : SpanContext) : Bool :=
  !ctx.traceId.isZero && !ctx.spanId.isZero

/-- Whether bit 0 of the trace flags marks the context as sampled. -/
def isSampled (ctx : SpanContext) : Bool :=
  (ctx.flags &&& 1) != 0

/-- Set or clear bit 0 of the trace flags, preserving the other bits. -/
def withSampled (ctx : SpanContext) (sampled : Bool) : SpanContext :=
  { ctx with
    flags := if sampled then ctx.flags ||| 1 else ctx.flags &&& 0xFE }

/-- Parse a strict W3C `traceparent`: exact 55-character version `00` form with lowercase hex. -/
def parseTraceparent? (s : String) : Option SpanContext :=
  let cs := s.toList
  if cs.length != 55 then none
  else if (cs.drop 2).head? != some '-' || (cs.drop 35).head? != some '-' ||
      (cs.drop 52).head? != some '-' then none
  else if cs.take 2 != ['0', '0'] then none
  else
    match TraceId.ofHex? (String.ofList ((cs.drop 3).take 32)),
          SpanId.ofHex? (String.ofList ((cs.drop 36).take 16)),
          parseHexByte? ((cs.drop 53).take 2) with
    | some traceId, some spanId, some flags =>
        some { traceId := traceId, spanId := spanId, flags := flags, traceState := "" }
    | _, _, _ => none

/-- Format a valid context as lowercase `00-<32hex>-<16hex>-<2hex>`; `none` for invalid ids. -/
def formatTraceparent? (ctx : SpanContext) : Option String :=
  if !ctx.isValid then none
  else
    let flagsHex := String.ofList [hexDigit (ctx.flags.toNat / 16), hexDigit (ctx.flags.toNat % 16)]
    some s!"00-{ctx.traceId.toHex}-{ctx.spanId.toHex}-{flagsHex}"

private def isOws (c : Char) : Bool :=
  c == ' ' || c == '\t'

private def dropOwsFront : List Char → List Char
  | c :: rest => if isOws c then dropOwsFront rest else c :: rest
  | [] => []

private def trimOws (cs : List Char) : List Char :=
  dropOwsFront (List.reverse (dropOwsFront (List.reverse cs)))

private def splitCommaAux : List Char → List Char → List (List Char) → List (List Char)
  | [], cur, acc => List.reverse (List.reverse cur :: acc)
  | ',' :: rest, cur, acc => splitCommaAux rest [] (List.reverse cur :: acc)
  | c :: rest, cur, acc => splitCommaAux rest (c :: cur) acc

private def splitComma (cs : List Char) : List (List Char) :=
  splitCommaAux cs [] []

private def splitFirstEq : List Char → Option (List Char × List Char)
  | [] => none
  | '=' :: rest => some ([], rest)
  | c :: rest =>
      match splitFirstEq rest with
      | none => none
      | some (l, r) => some (c :: l, r)

private def splitFirstAt : List Char → Option (List Char × List Char)
  | [] => none
  | '@' :: rest => some ([], rest)
  | c :: rest =>
      match splitFirstAt rest with
      | none => none
      | some (l, r) => some (c :: l, r)

private def isLowerAlpha (c : Char) : Bool :=
  'a' <= c && c <= 'z'

private def isLowerAlphaDigit (c : Char) : Bool :=
  isLowerAlpha c || ('0' <= c && c <= '9')

private def isKeyChar (c : Char) : Bool :=
  isLowerAlphaDigit c || c == '_' || c == '-' || c == '*' || c == '/'

private def validSimpleKey (k : List Char) : Bool :=
  match k with
  | [] => false
  | c :: rest => isLowerAlpha c && rest.length <= 255 && rest.all isKeyChar

private def validMultiTenantKey (k : List Char) : Bool :=
  match splitFirstAt k with
  | none => false
  | some (tenant, system) =>
      match tenant, system with
      | t :: tRest, s :: sRest =>
          isLowerAlphaDigit t && tRest.length <= 240 && tRest.all isKeyChar &&
          isLowerAlpha s && sRest.length <= 13 && sRest.all isKeyChar
      | _, _ => false

private def validKey (k : List Char) : Bool :=
  if k.any (fun c => c == '@') then validMultiTenantKey k else validSimpleKey k

private def isValidValueChar (c : Char) : Bool :=
  let n := c.toNat
  (0x20 <= n && n <= 0x2B) || (0x2D <= n && n <= 0x3C) || (0x3E <= n && n <= 0x7E)

private def validValue (v : List Char) : Bool :=
  !v.isEmpty && v.length <= 255 && v.all isValidValueChar

private def parseMember (m : List Char) : Option (String × String) :=
  match splitFirstEq m with
  | none => none
  | some (k, v) =>
      if validKey k && validValue v then
        some (String.ofList k, String.ofList v)
      else
        none

private def parseMembers : List (List Char) → List (String × String) → Option (List (String × String))
  | [], acc => some acc.reverse
  | m :: rest, acc =>
      match parseMember (trimOws m) with
      | none => none
      | some (k, v) =>
          if acc.any (fun entry => entry.1 == k) then none
          else parseMembers rest ((k, v) :: acc)

private def joinMembers : List (String × String) → String
  | [] => ""
  | [(k, v)] => k ++ "=" ++ v
  | (k, v) :: rest => k ++ "=" ++ v ++ "," ++ joinMembers rest

/-- Validate and canonicalize a W3C `tracestate` list; `some ""` for empty input. -/
def parseTracestate? (s : String) : Option String :=
  if s.toList.length > 512 then none
  else
    let cs := trimOws s.toList
    if cs.isEmpty then some ""
    else
      let members := splitComma cs
      if members.length > 32 then none
      else
        match parseMembers members [] with
        | none => none
        | some pairs =>
            let normalized := joinMembers pairs
            if normalized.length <= 512 then some normalized else none

/-- Validate and canonicalize a W3C `tracestate` value. -/
def formatTracestate? (s : String) : Option String :=
  parseTracestate? s

/-- Parse a combined `traceparent` and optional `tracestate` into a context. -/
def parse? (traceparent : String) (tracestate : String := "") : Option SpanContext := do
  let ctx ← parseTraceparent? traceparent
  let ts ← parseTracestate? tracestate
  pure { ctx with traceState := ts }

/-- Format a valid context as canonical `(traceparent, tracestate)`; `none` when invalid. -/
def format? (ctx : SpanContext) : Option (String × String) := do
  let tp ← formatTraceparent? ctx
  let ts ← formatTracestate? ctx.traceState
  pure (tp, ts)

end SpanContext

end Otel
