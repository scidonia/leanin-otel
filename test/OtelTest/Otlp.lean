import OtelTest.Foundation
import Otel
import Otel.Json
import Otel.Otlp
import Lean.Data.Json

namespace OtelTest

private def jObj? (j : Lean.Json) (k : String) : Option Lean.Json :=
  match j.getObjVal? k with
  | .ok v => some v
  | .error _ => none

private def jArr? (j : Lean.Json) : Option (List Lean.Json) :=
  match j.getArr? with
  | .ok a => some a.toList
  | .error _ => none

private def jStr? (j : Lean.Json) : Option String :=
  match j.getStr? with
  | .ok s => some s
  | .error _ => none

private def jBool? (j : Lean.Json) : Option Bool :=
  match j with
  | .bool b => some b
  | _ => none

private def parseObj? (s : String) : Option Lean.Json :=
  match Lean.Json.parse s with
  | .ok j => some j
  | .error _ => none

private def nestedStr? (j : Lean.Json) (path : List String) : Option String :=
  match path with
  | [] => jStr? j
  | k :: rest => (jObj? j k).bind (fun v => nestedStr? v rest)

private def firstSpan? (sp : Otel.SpanData) : Option Lean.Json := do
  let j ← parseObj? (Otel.Otlp.encodeTraces [sp])
  let resSpans ← jObj? j "resourceSpans" >>= jArr?
  let resSpan ← resSpans[0]?
  let scopeSpans ← jObj? resSpan "scopeSpans" >>= jArr?
  let scopeSpan ← scopeSpans[0]?
  let spans ← jObj? scopeSpan "spans" >>= jArr?
  spans[0]?

private def firstEvent? (s : Lean.Json) : Option Lean.Json :=
  ((jObj? s "events").bind jArr?).bind (fun es => es[0]?)

private def firstLink? (s : Lean.Json) : Option Lean.Json :=
  ((jObj? s "links").bind jArr?).bind (fun ls => ls[0]?)

private def findAttr? (attrs : List Lean.Json) (key : String) : Option Lean.Json :=
  match attrs with
  | [] => none
  | a :: rest =>
    if ((jObj? a "key").bind jStr?) == some key then jObj? a "value"
    else findAttr? rest key

private def attrValue? (sp : Lean.Json) (key : String) : Option Lean.Json :=
  ((jObj? sp "attributes").bind jArr?).bind (fun attrs => findAttr? attrs key)

private def groupingSummary? (spans : List Otel.SpanData) :
    Option (List (String × List (String × List String))) := do
  let j ← parseObj? (Otel.Otlp.encodeTraces spans)
  let resSpans ← jObj? j "resourceSpans" >>= jArr?
  resSpans.mapM fun rs => do
    let attrs ← ((jObj? rs "resource").bind (fun r => jObj? r "attributes")) >>= jArr?
    let firstAttr ← attrs[0]?
    let resName ← (jObj? firstAttr "value").bind (fun v => (jObj? v "stringValue").bind jStr?)
    let scopeSpans ← jObj? rs "scopeSpans" >>= jArr?
    let scopes ← scopeSpans.mapM fun sc => do
      let scName ← ((jObj? sc "scope").bind (fun s => jObj? s "name")) >>= jStr?
      let spanList ← jObj? sc "spans" >>= jArr?
      let names ← spanList.mapM fun s => jObj? s "name" >>= jStr?
      pure (scName, names)
    pure (resName, scopes)

private def checkTraceEncoding (h : Harness) : IO Unit := do
  let tid : Otel.TraceId := ⟨0x0000000000000001, 0x0000000000000002⟩
  let sid : Otel.SpanId := ⟨0x000000000000000a⟩
  let pid : Otel.SpanId := ⟨0x000000000000000f⟩
  checkEq h "trace empty input" (Otel.Otlp.encodeTraces []) "{\"resourceSpans\":[]}"
  let emptySpan : Otel.SpanData :=
    { ctx := { traceId := tid, spanId := sid }
      name := "empty"
      startUnixNano := 1700000000000000000
      endUnixNano := 1700000000000000001 }
  checkEq h "trace empty envelope golden"
    (Otel.Otlp.encodeTraces [emptySpan])
    "{\"resourceSpans\":[{\"resource\":{\"attributes\":[]},\"scopeSpans\":[{\"scope\":{\"name\":\"\",\"version\":\"\",\"attributes\":[]},\"spans\":[{\"traceId\":\"00000000000000010000000000000002\",\"spanId\":\"000000000000000a\",\"traceState\":\"\",\"flags\":0,\"name\":\"empty\",\"kind\":\"SPAN_KIND_INTERNAL\",\"startTimeUnixNano\":\"1700000000000000000\",\"endTimeUnixNano\":\"1700000000000000001\",\"attributes\":[],\"events\":[],\"links\":[],\"status\":{\"code\":\"STATUS_CODE_UNSET\",\"message\":\"\"}}]}]}]}"
  checkEq h "trace missing parentSpanId omitted"
    ((firstSpan? emptySpan).bind (fun s => jObj? s "parentSpanId")).isNone
    true
  let richSpan : Otel.SpanData :=
    { ctx := { traceId := tid, spanId := sid, flags := 3, traceState := "vendor=abc" }
      name := "GET /checkout"
      startUnixNano := 1700000000000000123
      endUnixNano := 1700000000000000456
      parentSpanId := some pid
      kind := .server
      attributes := [
        ("str", Otel.Value.string "hi"),
        ("bool", Otel.Value.bool false),
        ("int", Otel.Value.int (-42)),
        ("dbl", Otel.Value.double 2.5),
        ("nan", Otel.Value.double (0.0 / 0.0)),
        ("pinf", Otel.Value.double (1.0 / 0.0)),
        ("ninf", Otel.Value.double (-1.0 / 0.0)),
        ("arr", Otel.Value.array [Otel.Value.string "x", Otel.Value.int 1]),
        ("kv", Otel.Value.kvlist [("k", Otel.Value.double (0.0 / 0.0))]),
        ("bin", Otel.Value.bytes [1, 2, 3]),
        ("pad", Otel.Value.bytes [1, 2])
      ]
      events := [
        { name := "evt"
          timeUnixNano := 1700000000000000300
          attributes := [("ok", Otel.Value.bool true)] }
      ]
      links := [
        { traceId := tid
          spanId := ⟨0x000000000000000b⟩
          flags := 1
          traceState := "l=1"
          attributes := [("rel", Otel.Value.string "child")] }
      ]
      status := { code := .error, message := "boom" }
      resource := { attributes := [("service.name", Otel.Value.string "checkout")] }
      scope := { name := "demo.scope", version := "1.2.3",
                 attributes := [("lib", Otel.Value.string "otel")] } }
  checkEq h "trace rich golden"
    (Otel.Otlp.encodeTraces [richSpan])
    "{\"resourceSpans\":[{\"resource\":{\"attributes\":[{\"key\":\"service.name\",\"value\":{\"stringValue\":\"checkout\"}}]},\"scopeSpans\":[{\"scope\":{\"name\":\"demo.scope\",\"version\":\"1.2.3\",\"attributes\":[{\"key\":\"lib\",\"value\":{\"stringValue\":\"otel\"}}]},\"spans\":[{\"traceId\":\"00000000000000010000000000000002\",\"spanId\":\"000000000000000a\",\"parentSpanId\":\"000000000000000f\",\"traceState\":\"vendor=abc\",\"flags\":3,\"name\":\"GET /checkout\",\"kind\":\"SPAN_KIND_SERVER\",\"startTimeUnixNano\":\"1700000000000000123\",\"endTimeUnixNano\":\"1700000000000000456\",\"attributes\":[{\"key\":\"str\",\"value\":{\"stringValue\":\"hi\"}},{\"key\":\"bool\",\"value\":{\"boolValue\":false}},{\"key\":\"int\",\"value\":{\"intValue\":\"-42\"}},{\"key\":\"dbl\",\"value\":{\"doubleValue\":2.500000}},{\"key\":\"nan\",\"value\":{\"doubleValue\":\"NaN\"}},{\"key\":\"pinf\",\"value\":{\"doubleValue\":\"Infinity\"}},{\"key\":\"ninf\",\"value\":{\"doubleValue\":\"-Infinity\"}},{\"key\":\"arr\",\"value\":{\"arrayValue\":{\"values\":[{\"stringValue\":\"x\"},{\"intValue\":\"1\"}]}}},{\"key\":\"kv\",\"value\":{\"kvlistValue\":{\"values\":[{\"key\":\"k\",\"value\":{\"doubleValue\":\"NaN\"}}]}}},{\"key\":\"bin\",\"value\":{\"bytesValue\":\"AQID\"}},{\"key\":\"pad\",\"value\":{\"bytesValue\":\"AQI=\"}}],\"events\":[{\"timeUnixNano\":\"1700000000000000300\",\"name\":\"evt\",\"attributes\":[{\"key\":\"ok\",\"value\":{\"boolValue\":true}}]}],\"links\":[{\"traceId\":\"00000000000000010000000000000002\",\"spanId\":\"000000000000000b\",\"traceState\":\"l=1\",\"flags\":1,\"attributes\":[{\"key\":\"rel\",\"value\":{\"stringValue\":\"child\"}}]}],\"status\":{\"code\":\"STATUS_CODE_ERROR\",\"message\":\"boom\"}}]}]}]}"
  let richFirst := firstSpan? richSpan
  checkEq h "trace id lowercase hex"
    (richFirst.bind (fun s => nestedStr? s ["traceId"]))
    (some "00000000000000010000000000000002")
  checkEq h "span id lowercase hex"
    (richFirst.bind (fun s => nestedStr? s ["spanId"]))
    (some "000000000000000a")
  checkEq h "parent span id lowercase hex"
    (richFirst.bind (fun s => nestedStr? s ["parentSpanId"]))
    (some "000000000000000f")
  checkEq h "start timestamp decimal string"
    (richFirst.bind (fun s => nestedStr? s ["startTimeUnixNano"]))
    (some "1700000000000000123")
  checkEq h "end timestamp decimal string"
    (richFirst.bind (fun s => nestedStr? s ["endTimeUnixNano"]))
    (some "1700000000000000456")
  checkEq h "span kind server"
    (richFirst.bind (fun s => nestedStr? s ["kind"]))
    (some "SPAN_KIND_SERVER")
  checkEq h "status error code"
    (richFirst.bind (fun s => nestedStr? s ["status", "code"]))
    (some "STATUS_CODE_ERROR")
  checkEq h "status message"
    (richFirst.bind (fun s => nestedStr? s ["status", "message"]))
    (some "boom")
  checkEq h "event name"
    ((richFirst.bind firstEvent?).bind (fun e => nestedStr? e ["name"]))
    (some "evt")
  checkEq h "event timestamp decimal string"
    ((richFirst.bind firstEvent?).bind (fun e => nestedStr? e ["timeUnixNano"]))
    (some "1700000000000000300")
  checkEq h "event attribute bool"
    (((richFirst.bind firstEvent?).bind (fun e => attrValue? e "ok")).bind
      (fun v => (jObj? v "boolValue").bind jBool?))
    (some true)
  checkEq h "link trace id"
    ((richFirst.bind firstLink?).bind (fun l => nestedStr? l ["traceId"]))
    (some "00000000000000010000000000000002")
  checkEq h "link span id"
    ((richFirst.bind firstLink?).bind (fun l => nestedStr? l ["spanId"]))
    (some "000000000000000b")
  checkEq h "link trace state"
    ((richFirst.bind firstLink?).bind (fun l => nestedStr? l ["traceState"]))
    (some "l=1")
  checkEq h "link attribute string"
    (((richFirst.bind firstLink?).bind (fun l => attrValue? l "rel")).bind
      (fun v => (jObj? v "stringValue").bind jStr?))
    (some "child")
  let attr? (key : String) : Option Lean.Json :=
    richFirst.bind (fun s => attrValue? s key)
  checkEq h "anyvalue string"
    ((attr? "str").bind (fun v => (jObj? v "stringValue").bind jStr?))
    (some "hi")
  checkEq h "anyvalue bool"
    ((attr? "bool").bind (fun v => (jObj? v "boolValue").bind jBool?))
    (some false)
  checkEq h "anyvalue int string"
    ((attr? "int").bind (fun v => (jObj? v "intValue").bind jStr?))
    (some "-42")
  checkEq h "anyvalue nan double string"
    ((attr? "nan").bind (fun v => (jObj? v "doubleValue").bind jStr?))
    (some "NaN")
  checkEq h "anyvalue infinity double string"
    ((attr? "pinf").bind (fun v => (jObj? v "doubleValue").bind jStr?))
    (some "Infinity")
  checkEq h "anyvalue negative infinity double string"
    ((attr? "ninf").bind (fun v => (jObj? v "doubleValue").bind jStr?))
    (some "-Infinity")
  checkEq h "anyvalue array length"
    ((attr? "arr").bind (fun v =>
      (((jObj? v "arrayValue").bind (fun av => jObj? av "values")).bind jArr?).map List.length))
    (some 2)
  checkEq h "anyvalue array first string"
    ((attr? "arr").bind (fun v =>
      (((((jObj? v "arrayValue").bind (fun av => jObj? av "values")) >>= jArr?) >>=
        fun vs => vs[0]?) >>= fun e => (jObj? e "stringValue").bind jStr?)))
    (some "x")
  checkEq h "anyvalue kvlist first key"
    ((attr? "kv").bind (fun v =>
      (((((jObj? v "kvlistValue").bind (fun kv => jObj? kv "values")) >>= jArr?) >>=
        fun vs => vs[0]?) >>= fun e => (jObj? e "key").bind jStr?)))
    (some "k")
  checkEq h "anyvalue kvlist nested double"
    ((attr? "kv").bind (fun v =>
      (((((jObj? v "kvlistValue").bind (fun kv => jObj? kv "values")) >>= jArr?) >>=
        fun vs => vs[0]?) >>= fun e =>
          (jObj? e "value").bind (fun nv => (jObj? nv "doubleValue").bind jStr?))))
    (some "NaN")
  checkEq h "anyvalue bytes base64"
    ((attr? "bin").bind (fun v => (jObj? v "bytesValue").bind jStr?))
    (some "AQID")
  checkEq h "anyvalue bytes padded base64"
    ((attr? "pad").bind (fun v => (jObj? v "bytesValue").bind jStr?))
    (some "AQI=")
  let richParsed := parseObj? (Otel.Otlp.encodeTraces [richSpan])
  let firstResourceSpan? : Option Lean.Json :=
    richParsed >>= (fun j => (jObj? j "resourceSpans").bind jArr?) >>= (fun rs => rs[0]?)
  let firstScopeSpan? : Option Lean.Json :=
    firstResourceSpan? >>= (fun rs => (jObj? rs "scopeSpans").bind jArr?) >>= (fun scs => scs[0]?)
  checkEq h "resource envelope attribute"
    ((firstResourceSpan? >>= (fun rs =>
      (jObj? rs "resource").bind (fun r => (jObj? r "attributes").bind jArr?))) >>=
        (fun attrs => findAttr? attrs "service.name") >>=
        (fun v => (jObj? v "stringValue").bind jStr?))
    (some "checkout")
  checkEq h "scope envelope name"
    (firstScopeSpan?.bind (fun sc =>
      (jObj? sc "scope").bind (fun s => (jObj? s "name").bind jStr?)))
    (some "demo.scope")
  checkEq h "scope envelope version"
    (firstScopeSpan?.bind (fun sc =>
      (jObj? sc "scope").bind (fun s => (jObj? s "version").bind jStr?)))
    (some "1.2.3")
  let kindSpan (k : Otel.SpanKind) : Otel.SpanData :=
    { ctx := { traceId := tid, spanId := sid }
      name := "k"
      startUnixNano := 0
      endUnixNano := 0
      kind := k }
  let kindName (k : Otel.SpanKind) : Option String :=
    (firstSpan? (kindSpan k)).bind (fun s => nestedStr? s ["kind"])
  checkEq h "kind internal" (kindName .internal) (some "SPAN_KIND_INTERNAL")
  checkEq h "kind server" (kindName .server) (some "SPAN_KIND_SERVER")
  checkEq h "kind client" (kindName .client) (some "SPAN_KIND_CLIENT")
  checkEq h "kind producer" (kindName .producer) (some "SPAN_KIND_PRODUCER")
  checkEq h "kind consumer" (kindName .consumer) (some "SPAN_KIND_CONSUMER")
  let statusSpan (c : Otel.StatusCode) : Otel.SpanData :=
    { ctx := { traceId := tid, spanId := sid }
      name := "s"
      startUnixNano := 0
      endUnixNano := 0
      status := { code := c, message := "" } }
  let statusName (c : Otel.StatusCode) : Option String :=
    (firstSpan? (statusSpan c)).bind (fun s => nestedStr? s ["status", "code"])
  checkEq h "status unset" (statusName .unset) (some "STATUS_CODE_UNSET")
  checkEq h "status ok" (statusName .ok) (some "STATUS_CODE_OK")
  checkEq h "status error" (statusName .error) (some "STATUS_CODE_ERROR")
  let resOne : Otel.Resource := { attributes := [("r", Otel.Value.string "one")] }
  let resTwo : Otel.Resource := { attributes := [("r", Otel.Value.string "two")] }
  let scopeS1 : Otel.Scope := { name := "s1" }
  let scopeS2 : Otel.Scope := { name := "s2" }
  let groupSpan (name : String) (res : Otel.Resource) (scope : Otel.Scope) : Otel.SpanData :=
    { ctx := { traceId := tid, spanId := sid }
      name := name
      startUnixNano := 1
      endUnixNano := 2
      resource := res
      scope := scope }
  checkEq h "resource and scope grouping order"
    (groupingSummary? [
      groupSpan "a" resOne scopeS1,
      groupSpan "b" resTwo scopeS2,
      groupSpan "d" resOne scopeS2,
      groupSpan "c" resOne scopeS1
    ])
    (some [("one", [("s1", ["a", "c"]), ("s2", ["d"])]), ("two", [("s2", ["b"])])])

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
  checkTraceEncoding h

end OtelTest
