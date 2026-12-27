module

public section

namespace Otel

/-- A JSON value; objects preserve field insertion order and duplicate keys. -/
inductive Json where
  | null
  | bool (b : Bool)
  | int (i : Int)
  | float (f : Float)
  | string (s : String)
  | array (elems : List Json)
  | object (fields : List (String × Json))
  deriving Repr, BEq, Inhabited

namespace Json

private def hexDigit (n : Nat) : Char :=
  if n < 10 then Char.ofNat (48 + n) else Char.ofNat (87 + n)

/-- Escape one character for a double-quoted JSON string; non-ASCII code points pass through. -/
private def escapeChar (c : Char) : String :=
  let n := c.toNat
  if c == '"' then "\\\""
  else if c == '\\' then "\\\\"
  else if n == 0x0A then "\\n"
  else if n == 0x0D then "\\r"
  else if n == 0x09 then "\\t"
  else if n == 0x08 then "\\b"
  else if n == 0x0C then "\\f"
  else if n < 0x20 then
    "\\u00" ++ String.push "" (hexDigit (n / 16)) ++ String.push "" (hexDigit (n % 16))
  else String.push "" c

private def renderString (s : String) : String :=
  "\"" ++ String.join (s.toList.map escapeChar) ++ "\""

/-- Finite floats use `Float.toString`; non-finite floats use the proto-JSON string form. -/
private def renderFloat (f : Float) : String :=
  if f.isNaN then "\"NaN\""
  else if f.isInf then if f < 0 then "\"-Infinity\"" else "\"Infinity\""
  else f.toString

mutual
/-- Serialize a value as compact JSON with no trailing newline. -/
def render : Json → String
  | .null => "null"
  | .bool b => if b then "true" else "false"
  | .int i => toString i
  | .float f => renderFloat f
  | .string s => renderString s
  | .array elems => "[" ++ renderElements elems ++ "]"
  | .object fields => "{" ++ renderFields fields ++ "}"

private def renderElements : List Json → String
  | [] => ""
  | x :: rest =>
    match rest with
    | [] => render x
    | _ => render x ++ "," ++ renderElements rest

private def renderFields : List (String × Json) → String
  | [] => ""
  | (k, v) :: rest =>
    match rest with
    | [] => renderString k ++ ":" ++ render v
    | _ => renderString k ++ ":" ++ render v ++ "," ++ renderFields rest
end

end Json

end Otel
