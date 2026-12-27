import OtelTest.Foundation
import Otel
import Otel.Json

namespace OtelTest

/-- JSON wire-shape checks for the public `Otel.Json.render` encoder. -/
def checkOtlp (h : Harness) : IO Unit := do
  checkEq h "json null" (Otel.Json.render .null) "null"
  checkEq h "json bool true" (Otel.Json.render (.bool true)) "true"
  checkEq h "json bool false" (Otel.Json.render (.bool false)) "false"
  checkEq h "json int zero" (Otel.Json.render (.int 0)) "0"
  checkEq h "json int negative" (Otel.Json.render (.int (-42))) "-42"
  checkEq h "json int large" (Otel.Json.render (.int 1234567890123)) "1234567890123"
  checkEq h "json float 1.5" (Otel.Json.render (.float 1.5)) "1.500000"
  checkEq h "json float 0.5" (Otel.Json.render (.float 0.5)) "0.500000"
  checkEq h "json float negative" (Otel.Json.render (.float (-1.5))) "-1.500000"
  checkEq h "json float zero" (Otel.Json.render (.float 0.0)) "0.000000"
  checkEq h "json float 3.14" (Otel.Json.render (.float 3.14)) "3.140000"
  checkEq h "json float NaN" (Otel.Json.render (.float (0.0 / 0.0))) "\"NaN\""
  checkEq h "json float infinity" (Otel.Json.render (.float (1.0 / 0.0))) "\"Infinity\""
  checkEq h "json float negative infinity"
    (Otel.Json.render (.float (-1.0 / 0.0))) "\"-Infinity\""
  checkEq h "json string quote and backslash"
    (Otel.Json.render (.string "a\"b\\c")) "\"a\\\"b\\\\c\""
  checkEq h "json string newline carriage tab"
    (Otel.Json.render (.string "\n\r\t")) "\"\\n\\r\\t\""
  checkEq h "json string control escapes"
    (Otel.Json.render
      (.string (String.ofList [Char.ofNat 8, Char.ofNat 12, Char.ofNat 1, Char.ofNat 31])))
    "\"\\b\\f\\u0001\\u001f\""
  checkEq h "json string non-ASCII and slash"
    (Otel.Json.render (.string "héllo/世界")) "\"héllo/世界\""
  checkEq h "json array"
    (Otel.Json.render (.array [.null, .bool true, .int 1])) "[null,true,1]"
  checkEq h "json empty array" (Otel.Json.render (.array [])) "[]"
  checkEq h "json object preserves order and duplicate keys"
    (Otel.Json.render (.object [("z", .int 1), ("a", .bool false), ("z", .null)]))
    "{\"z\":1,\"a\":false,\"z\":null}"
  checkEq h "json empty object" (Otel.Json.render (.object [])) "{}"
  checkEq h "json object escapes keys"
    (Otel.Json.render (.object [("a\"b", .int 1)])) "{\"a\\\"b\":1}"
  checkEq h "json nested array and float"
    (Otel.Json.render (.object [("k", .array [.string "x", .float 0.5])]))
    "{\"k\":[\"x\",0.500000]}"

end OtelTest
