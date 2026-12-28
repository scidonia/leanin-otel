module

public section

namespace Otel

/-- An immutable attribute or body value, mirroring OTLP's `AnyValue` cases. -/
inductive Value where
  | string (s : String)
  | bool (b : Bool)
  | int (i : Int)
  | double (f : Float)
  | array (elems : List Value)
  | kvlist (entries : List (String × Value))
  | bytes (bs : List UInt8)
  deriving Repr, BEq, Inhabited

/-- Attribute lists are ordered key/value pairs; an empty list is the default. -/
abbrev Attributes := List (String × Value)

namespace Attributes

/-- Find the value associated with the first attribute having `key`. -/
def find? (attrs : Attributes) (key : String) : Option Value :=
  (List.find? (fun entry => entry.1 == key) attrs).map (fun entry => entry.2)

end Attributes

instance : Coe String Value := ⟨Value.string⟩
instance : Coe Bool Value := ⟨Value.bool⟩
instance : Coe Int Value := ⟨Value.int⟩
instance : Coe Nat Value := ⟨fun n => Value.int (Int.ofNat n)⟩
instance : Coe Float Value := ⟨Value.double⟩
instance : Coe (List Value) Value := ⟨Value.array⟩
instance : Coe (List (String × Value)) Value := ⟨Value.kvlist⟩

instance (n : Nat) : OfNat Value n := ⟨Value.int (Int.ofNat n)⟩

instance : OfScientific Value where
  ofScientific mantissa exponentSign decimalExponent :=
    Value.double (OfScientific.ofScientific mantissa exponentSign decimalExponent)

end Otel
