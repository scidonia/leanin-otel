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

private def firstLog? (rec : Otel.LogRecord) : Option Lean.Json := do
  let j ← parseObj? (Otel.Otlp.encodeLogs [rec])
  let resLogs ← jObj? j "resourceLogs" >>= jArr?
  let resLog ← resLogs[0]?
  let scopeLogs ← jObj? resLog "scopeLogs" >>= jArr?
  let scopeLog ← scopeLogs[0]?
  let logs ← jObj? scopeLog "logRecords" >>= jArr?
  logs[0]?

private def logGroupingSummary? (logs : List Otel.LogRecord) :
    Option (List (String × List (String × List String))) := do
  let j ← parseObj? (Otel.Otlp.encodeLogs logs)
  let resLogs ← jObj? j "resourceLogs" >>= jArr?
  resLogs.mapM fun rs => do
    let attrs ← ((jObj? rs "resource").bind (fun r => jObj? r "attributes")) >>= jArr?
    let firstAttr ← attrs[0]?
    let resName ← (jObj? firstAttr "value").bind (fun v => (jObj? v "stringValue").bind jStr?)
    let scopeLogs ← jObj? rs "scopeLogs" >>= jArr?
    let scopes ← scopeLogs.mapM fun sc => do
      let scName ← ((jObj? sc "scope").bind (fun s => jObj? s "name")) >>= jStr?
      let logList ← jObj? sc "logRecords" >>= jArr?
      let names ← logList.mapM fun l => jObj? l "severityText" >>= jStr?
      pure (scName, names)
    pure (resName, scopes)

private def checkLogEncoding (h : Harness) : IO Unit := do
  let tid : Otel.TraceId := ⟨0x0000000000000001, 0x0000000000000002⟩
  let sid : Otel.SpanId := ⟨0x000000000000000a⟩
  checkEq h "log empty input" (Otel.Otlp.encodeLogs []) "{\"resourceLogs\":[]}"
  let emptyLog : Otel.LogRecord :=
    { timeUnixNano := 1700000001000000000
      observedTimeUnixNano := 1700000001000000001
      severityNumber := 9
      severityText := "INFO"
      body := Otel.Value.string "hello" }
  checkEq h "log empty envelope golden"
    (Otel.Otlp.encodeLogs [emptyLog])
    "{\"resourceLogs\":[{\"resource\":{\"attributes\":[]},\"scopeLogs\":[{\"scope\":{\"name\":\"\",\"version\":\"\",\"attributes\":[]},\"logRecords\":[{\"timeUnixNano\":\"1700000001000000000\",\"observedTimeUnixNano\":\"1700000001000000001\",\"severityNumber\":9,\"severityText\":\"INFO\",\"body\":{\"stringValue\":\"hello\"},\"attributes\":[]}]}]}]}"
  let emptyFirst := firstLog? emptyLog
  checkEq h "log absent span context omits traceId"
    ((emptyFirst.bind (fun l => jObj? l "traceId")).isNone) true
  checkEq h "log absent span context omits spanId"
    ((emptyFirst.bind (fun l => jObj? l "spanId")).isNone) true
  checkEq h "log absent span context omits flags"
    ((emptyFirst.bind (fun l => jObj? l "flags")).isNone) true
  checkEq h "log time decimal string"
    (emptyFirst.bind (fun l => nestedStr? l ["timeUnixNano"]))
    (some "1700000001000000000")
  checkEq h "log observed time decimal string"
    (emptyFirst.bind (fun l => nestedStr? l ["observedTimeUnixNano"]))
    (some "1700000001000000001")
  checkEq h "log severity text"
    (emptyFirst.bind (fun l => nestedStr? l ["severityText"]))
    (some "INFO")
  let richLog : Otel.LogRecord :=
    { timeUnixNano := 1700000002000000123
      observedTimeUnixNano := 1700000002000000456
      severityNumber := 17
      severityText := "ERROR"
      body := Otel.Value.kvlist [
        ("msg", Otel.Value.string "failed"),
        ("code", Otel.Value.int 500),
        ("ratio", Otel.Value.double 0.5),
        ("ok", Otel.Value.bool false),
        ("inf", Otel.Value.double (1.0 / 0.0)),
        ("arr", Otel.Value.array [Otel.Value.string "a", Otel.Value.int 2]),
        ("bin", Otel.Value.bytes [1, 2, 3])
      ]
      attributes := [
        ("str", Otel.Value.string "hi"),
        ("bool", Otel.Value.bool true),
        ("int", Otel.Value.int (-7)),
        ("double", Otel.Value.double 1.5),
        ("nan", Otel.Value.double (0.0 / 0.0)),
        ("arr", Otel.Value.array [Otel.Value.string "x"]),
        ("kv", Otel.Value.kvlist [("k", Otel.Value.string "v")]),
        ("bin", Otel.Value.bytes [1, 2])
      ]
      spanContext := some { traceId := tid, spanId := sid, flags := 3,
                            traceState := "vendor=abc" }
      resource := { attributes := [("service.name", Otel.Value.string "checkout")] }
      scope := { name := "demo.logger", version := "1.2.3",
                 attributes := [("lib", Otel.Value.string "otel")] } }
  checkEq h "log rich golden"
    (Otel.Otlp.encodeLogs [richLog])
    "{\"resourceLogs\":[{\"resource\":{\"attributes\":[{\"key\":\"service.name\",\"value\":{\"stringValue\":\"checkout\"}}]},\"scopeLogs\":[{\"scope\":{\"name\":\"demo.logger\",\"version\":\"1.2.3\",\"attributes\":[{\"key\":\"lib\",\"value\":{\"stringValue\":\"otel\"}}]},\"logRecords\":[{\"timeUnixNano\":\"1700000002000000123\",\"observedTimeUnixNano\":\"1700000002000000456\",\"severityNumber\":17,\"severityText\":\"ERROR\",\"body\":{\"kvlistValue\":{\"values\":[{\"key\":\"msg\",\"value\":{\"stringValue\":\"failed\"}},{\"key\":\"code\",\"value\":{\"intValue\":\"500\"}},{\"key\":\"ratio\",\"value\":{\"doubleValue\":0.500000}},{\"key\":\"ok\",\"value\":{\"boolValue\":false}},{\"key\":\"inf\",\"value\":{\"doubleValue\":\"Infinity\"}},{\"key\":\"arr\",\"value\":{\"arrayValue\":{\"values\":[{\"stringValue\":\"a\"},{\"intValue\":\"2\"}]}}},{\"key\":\"bin\",\"value\":{\"bytesValue\":\"AQID\"}}]}},\"attributes\":[{\"key\":\"str\",\"value\":{\"stringValue\":\"hi\"}},{\"key\":\"bool\",\"value\":{\"boolValue\":true}},{\"key\":\"int\",\"value\":{\"intValue\":\"-7\"}},{\"key\":\"double\",\"value\":{\"doubleValue\":1.500000}},{\"key\":\"nan\",\"value\":{\"doubleValue\":\"NaN\"}},{\"key\":\"arr\",\"value\":{\"arrayValue\":{\"values\":[{\"stringValue\":\"x\"}]}}},{\"key\":\"kv\",\"value\":{\"kvlistValue\":{\"values\":[{\"key\":\"k\",\"value\":{\"stringValue\":\"v\"}}]}}},{\"key\":\"bin\",\"value\":{\"bytesValue\":\"AQI=\"}}],\"traceId\":\"00000000000000010000000000000002\",\"spanId\":\"000000000000000a\",\"flags\":3}]}]}]}"
  let richFirst := firstLog? richLog
  checkEq h "log severity number field present"
    ((richFirst.bind (fun l => jObj? l "severityNumber")).isSome) true
  checkEq h "log trace id lowercase hex"
    (richFirst.bind (fun l => nestedStr? l ["traceId"]))
    (some "00000000000000010000000000000002")
  checkEq h "log span id lowercase hex"
    (richFirst.bind (fun l => nestedStr? l ["spanId"]))
    (some "000000000000000a")
  checkEq h "log flags field present"
    ((richFirst.bind (fun l => jObj? l "flags")).isSome) true
  checkEq h "log start timestamp decimal string"
    (richFirst.bind (fun l => nestedStr? l ["timeUnixNano"]))
    (some "1700000002000000123")
  checkEq h "log observed timestamp decimal string"
    (richFirst.bind (fun l => nestedStr? l ["observedTimeUnixNano"]))
    (some "1700000002000000456")
  checkEq h "log severity text rich"
    (richFirst.bind (fun l => nestedStr? l ["severityText"]))
    (some "ERROR")
  checkEq h "log attributes length"
    ((richFirst.bind (fun l => (jObj? l "attributes").bind jArr?)).map List.length)
    (some 8)
  checkEq h "log attribute string"
    ((richFirst.bind (fun l => attrValue? l "str")).bind
      (fun v => (jObj? v "stringValue").bind jStr?))
    (some "hi")
  checkEq h "log attribute bool"
    ((richFirst.bind (fun l => attrValue? l "bool")).bind
      (fun v => (jObj? v "boolValue").bind jBool?))
    (some true)
  checkEq h "log attribute int string"
    ((richFirst.bind (fun l => attrValue? l "int")).bind
      (fun v => (jObj? v "intValue").bind jStr?))
    (some "-7")
  checkEq h "log attribute non-finite double"
    ((richFirst.bind (fun l => attrValue? l "nan")).bind
      (fun v => (jObj? v "doubleValue").bind jStr?))
    (some "NaN")
  let bodyLog (v : Otel.Value) : Otel.LogRecord :=
    { timeUnixNano := 0
      observedTimeUnixNano := 0
      severityNumber := 0
      severityText := ""
      body := v }
  let bodyOf? (v : Otel.Value) : Option Lean.Json :=
    (firstLog? (bodyLog v)).bind (fun l => jObj? l "body")
  checkEq h "log body string"
    ((bodyOf? (Otel.Value.string "x")).bind
      (fun b => (jObj? b "stringValue").bind jStr?))
    (some "x")
  checkEq h "log body bool"
    ((bodyOf? (Otel.Value.bool true)).bind
      (fun b => (jObj? b "boolValue").bind jBool?))
    (some true)
  checkEq h "log body int string"
    ((bodyOf? (Otel.Value.int (-5))).bind
      (fun b => (jObj? b "intValue").bind jStr?))
    (some "-5")
  checkEq h "log body non-finite double"
    ((bodyOf? (Otel.Value.double (1.0 / 0.0))).bind
      (fun b => (jObj? b "doubleValue").bind jStr?))
    (some "Infinity")
  checkEq h "log body array length"
    ((bodyOf? (Otel.Value.array [Otel.Value.string "x", Otel.Value.int 1])).bind
      (fun b => (((jObj? b "arrayValue").bind (fun av => jObj? av "values")).bind jArr?).map
        List.length))
    (some 2)
  checkEq h "log body array first string"
    ((bodyOf? (Otel.Value.array [Otel.Value.string "x", Otel.Value.int 1])).bind (fun b =>
      ((((jObj? b "arrayValue").bind (fun av => jObj? av "values")) >>= jArr?) >>=
        fun vs => vs[0]?) >>= fun e => (jObj? e "stringValue").bind jStr?))
    (some "x")
  checkEq h "log body kvlist first key"
    ((bodyOf? (Otel.Value.kvlist [("k", Otel.Value.string "v")])).bind (fun b =>
      ((((jObj? b "kvlistValue").bind (fun kv => jObj? kv "values")) >>= jArr?) >>=
        fun vs => vs[0]?) >>= fun e => (jObj? e "key").bind jStr?))
    (some "k")
  checkEq h "log body kvlist first value"
    ((bodyOf? (Otel.Value.kvlist [("k", Otel.Value.string "v")])).bind (fun b =>
      ((((jObj? b "kvlistValue").bind (fun kv => jObj? kv "values")) >>= jArr?) >>=
        fun vs => vs[0]?) >>= fun e =>
          (jObj? e "value").bind (fun nv => (jObj? nv "stringValue").bind jStr?)))
    (some "v")
  checkEq h "log body bytes padded base64"
    ((bodyOf? (Otel.Value.bytes [1, 2])).bind
      (fun b => (jObj? b "bytesValue").bind jStr?))
    (some "AQI=")
  let logParsed := parseObj? (Otel.Otlp.encodeLogs [richLog])
  let firstResourceLog? : Option Lean.Json :=
    logParsed >>= (fun j => (jObj? j "resourceLogs").bind jArr?) >>= (fun rs => rs[0]?)
  let firstScopeLog? : Option Lean.Json :=
    firstResourceLog? >>= (fun rs => (jObj? rs "scopeLogs").bind jArr?) >>= (fun scs => scs[0]?)
  checkEq h "log resource envelope attribute"
    ((firstResourceLog? >>= (fun rs =>
      (jObj? rs "resource").bind (fun r => (jObj? r "attributes").bind jArr?))) >>=
        (fun attrs => findAttr? attrs "service.name") >>=
        (fun v => (jObj? v "stringValue").bind jStr?))
    (some "checkout")
  checkEq h "log scope envelope name"
    (firstScopeLog?.bind (fun sc =>
      (jObj? sc "scope").bind (fun s => (jObj? s "name").bind jStr?)))
    (some "demo.logger")
  checkEq h "log scope envelope version"
    (firstScopeLog?.bind (fun sc =>
      (jObj? sc "scope").bind (fun s => (jObj? s "version").bind jStr?)))
    (some "1.2.3")
  let resOne : Otel.Resource := { attributes := [("r", Otel.Value.string "one")] }
  let resTwo : Otel.Resource := { attributes := [("r", Otel.Value.string "two")] }
  let scopeS1 : Otel.Scope := { name := "s1" }
  let scopeS2 : Otel.Scope := { name := "s2" }
  let groupLog (name : String) (res : Otel.Resource) (scope : Otel.Scope) : Otel.LogRecord :=
    { timeUnixNano := 1
      observedTimeUnixNano := 1
      severityNumber := 0
      severityText := name
      body := Otel.Value.string ""
      resource := res
      scope := scope }
  checkEq h "log resource and scope grouping order"
    (logGroupingSummary? [
      groupLog "a" resOne scopeS1,
      groupLog "b" resTwo scopeS2,
      groupLog "d" resOne scopeS2,
      groupLog "c" resOne scopeS1
    ])
    (some [("one", [("s1", ["a", "c"]), ("s2", ["d"])]), ("two", [("s2", ["b"])])])

private def nested? (j : Lean.Json) (path : List String) : Option Lean.Json :=
  match path with
  | [] => some j
  | k :: rest => (jObj? j k).bind (fun v => nested? v rest)

private def arrStr? (j : Lean.Json) : Option (List String) :=
  (jArr? j).bind (fun xs => xs.mapM jStr?)

private def firstMetric? (m : Otel.MetricData) : Option Lean.Json := do
  let j ← parseObj? (Otel.Otlp.encodeMetrics [m])
  let resMetrics ← jObj? j "resourceMetrics" >>= jArr?
  let resMetric ← resMetrics[0]?
  let scopeMetrics ← jObj? resMetric "scopeMetrics" >>= jArr?
  let scopeMetric ← scopeMetrics[0]?
  let metrics ← jObj? scopeMetric "metrics" >>= jArr?
  metrics[0]?

private def metricPoint? (m : Otel.MetricData) (kind : String) (idx : Nat) : Option Lean.Json :=
  (firstMetric? m).bind (fun j =>
    ((nested? j [kind, "dataPoints"]).bind jArr?).bind (fun ps => ps[idx]?))

private def firstResourceMetricOf? (m : Otel.MetricData) : Option Lean.Json := do
  let j ← parseObj? (Otel.Otlp.encodeMetrics [m])
  let rs ← jObj? j "resourceMetrics" >>= jArr?
  rs[0]?

private def firstScopeMetricOf? (m : Otel.MetricData) : Option Lean.Json := do
  let r ← firstResourceMetricOf? m
  let scs ← jObj? r "scopeMetrics" >>= jArr?
  scs[0]?

private def metricGroupingSummary? (metrics : List Otel.MetricData) :
    Option (List (String × List (String × List String))) := do
  let j ← parseObj? (Otel.Otlp.encodeMetrics metrics)
  let resMetrics ← jObj? j "resourceMetrics" >>= jArr?
  resMetrics.mapM fun rs => do
    let attrs ← ((jObj? rs "resource").bind (fun r => jObj? r "attributes")) >>= jArr?
    let firstAttr ← attrs[0]?
    let resName ← (jObj? firstAttr "value").bind (fun v => (jObj? v "stringValue").bind jStr?)
    let scopeMetrics ← jObj? rs "scopeMetrics" >>= jArr?
    let scopes ← scopeMetrics.mapM fun sc => do
      let scName ← ((jObj? sc "scope").bind (fun s => jObj? s "name")) >>= jStr?
      let metricList ← jObj? sc "metrics" >>= jArr?
      let names ← metricList.mapM fun m => jObj? m "name" >>= jStr?
      pure (scName, names)
    pure (resName, scopes)

private def checkMetricEncoding (h : Harness) : IO Unit := do
  checkEq h "metric empty input" (Otel.Otlp.encodeMetrics []) "{\"resourceMetrics\":[]}"
  let sumData : Otel.MetricData := .sum {
    name := "requests"
    points := [
      { timeUnixNano := 1700000003000000000
        startUnixNano := 1700000002000000000
        value := .int 42
        attributes := [("route", Otel.Value.string "/checkout")] },
      { timeUnixNano := 1700000003000000001
        value := .double 1.5
        attributes := [] }
    ]
    description := "request count"
    unit := "1"
    temporality := .delta
    monotonic := false
    resource := { attributes := [("service.name", Otel.Value.string "checkout")] }
    scope := { name := "demo.meter", version := "1.2.3",
               attributes := [("lib", Otel.Value.string "otel")] } }
  checkEq h "metric sum golden"
    (Otel.Otlp.encodeMetrics [sumData])
    "{\"resourceMetrics\":[{\"resource\":{\"attributes\":[{\"key\":\"service.name\",\"value\":{\"stringValue\":\"checkout\"}}]},\"scopeMetrics\":[{\"scope\":{\"name\":\"demo.meter\",\"version\":\"1.2.3\",\"attributes\":[{\"key\":\"lib\",\"value\":{\"stringValue\":\"otel\"}}]},\"metrics\":[{\"name\":\"requests\",\"description\":\"request count\",\"unit\":\"1\",\"sum\":{\"dataPoints\":[{\"attributes\":[{\"key\":\"route\",\"value\":{\"stringValue\":\"/checkout\"}}],\"startTimeUnixNano\":\"1700000002000000000\",\"timeUnixNano\":\"1700000003000000000\",\"asInt\":\"42\"},{\"attributes\":[],\"startTimeUnixNano\":\"0\",\"timeUnixNano\":\"1700000003000000001\",\"asDouble\":1.500000}],\"aggregationTemporality\":\"AGGREGATION_TEMPORALITY_DELTA\",\"isMonotonic\":false}}]}]}]}"
  let sumMetric := firstMetric? sumData
  checkEq h "metric sum name"
    (sumMetric.bind (fun m => nestedStr? m ["name"])) (some "requests")
  checkEq h "metric sum description"
    (sumMetric.bind (fun m => nestedStr? m ["description"])) (some "request count")
  checkEq h "metric sum unit"
    (sumMetric.bind (fun m => nestedStr? m ["unit"])) (some "1")
  checkEq h "metric sum data present"
    ((sumMetric.bind (fun m => jObj? m "sum")).isSome) true
  checkEq h "metric sum temporality delta"
    (sumMetric.bind (fun m => nestedStr? m ["sum", "aggregationTemporality"]))
    (some "AGGREGATION_TEMPORALITY_DELTA")
  checkEq h "metric sum monotonic false"
    ((sumMetric.bind (fun m => (nested? m ["sum", "isMonotonic"]).bind jBool?)))
    (some false)
  let sumP0 := metricPoint? sumData "sum" 0
  let sumP1 := metricPoint? sumData "sum" 1
  checkEq h "metric sum point int asInt"
    (sumP0.bind (fun p => nestedStr? p ["asInt"])) (some "42")
  checkEq h "metric sum point int start timestamp"
    (sumP0.bind (fun p => nestedStr? p ["startTimeUnixNano"]))
    (some "1700000002000000000")
  checkEq h "metric sum point int time timestamp"
    (sumP0.bind (fun p => nestedStr? p ["timeUnixNano"]))
    (some "1700000003000000000")
  checkEq h "metric sum point int attribute"
    ((sumP0.bind (fun p => attrValue? p "route")).bind
      (fun v => (jObj? v "stringValue").bind jStr?))
    (some "/checkout")
  checkEq h "metric sum point double asDouble present"
    ((sumP1.bind (fun p => jObj? p "asDouble")).isSome) true
  checkEq h "metric sum point double no asInt"
    ((sumP1.bind (fun p => jObj? p "asInt")).isNone) true
  checkEq h "metric sum point empty attributes"
    ((sumP1.bind (fun p => (jObj? p "attributes").bind jArr?)).map List.length)
    (some 0)
  let cumSum : Otel.MetricData := .sum {
    name := "cum"
    points := []
    temporality := .cumulative
    monotonic := true }
  checkEq h "metric cumulative sum golden"
    (Otel.Otlp.encodeMetrics [cumSum])
    "{\"resourceMetrics\":[{\"resource\":{\"attributes\":[]},\"scopeMetrics\":[{\"scope\":{\"name\":\"\",\"version\":\"\",\"attributes\":[]},\"metrics\":[{\"name\":\"cum\",\"description\":\"\",\"unit\":\"\",\"sum\":{\"dataPoints\":[],\"aggregationTemporality\":\"AGGREGATION_TEMPORALITY_CUMULATIVE\",\"isMonotonic\":true}}]}]}]}"
  checkEq h "metric cumulative sum temporality"
    ((firstMetric? cumSum).bind (fun m => nestedStr? m ["sum", "aggregationTemporality"]))
    (some "AGGREGATION_TEMPORALITY_CUMULATIVE")
  checkEq h "metric cumulative sum monotonic true"
    ((firstMetric? cumSum).bind (fun m => (nested? m ["sum", "isMonotonic"]).bind jBool?))
    (some true)
  let gaugeData : Otel.MetricData := .gauge {
    name := "temperature"
    points := [
      { timeUnixNano := 1700000004000000000
        value := .double (1.0 / 0.0)
        attributes := [] },
      { timeUnixNano := 1700000004000000001
        value := .double (0.0 / 0.0)
        attributes := [] }
    ]
    description := ""
    unit := "Cel" }
  checkEq h "metric gauge golden"
    (Otel.Otlp.encodeMetrics [gaugeData])
    "{\"resourceMetrics\":[{\"resource\":{\"attributes\":[]},\"scopeMetrics\":[{\"scope\":{\"name\":\"\",\"version\":\"\",\"attributes\":[]},\"metrics\":[{\"name\":\"temperature\",\"description\":\"\",\"unit\":\"Cel\",\"gauge\":{\"dataPoints\":[{\"attributes\":[],\"startTimeUnixNano\":\"0\",\"timeUnixNano\":\"1700000004000000000\",\"asDouble\":\"Infinity\"},{\"attributes\":[],\"startTimeUnixNano\":\"0\",\"timeUnixNano\":\"1700000004000000001\",\"asDouble\":\"NaN\"}]}}]}]}]}"
  let gaugeMetric := firstMetric? gaugeData
  checkEq h "metric gauge data present"
    ((gaugeMetric.bind (fun m => jObj? m "gauge")).isSome) true
  checkEq h "metric gauge unit"
    (gaugeMetric.bind (fun m => nestedStr? m ["unit"])) (some "Cel")
  checkEq h "metric gauge dataPoints length"
    (((gaugeMetric.bind (fun m => nested? m ["gauge", "dataPoints"])).bind jArr?).map List.length)
    (some 2)
  let gaugeP0 := metricPoint? gaugeData "gauge" 0
  let gaugeP1 := metricPoint? gaugeData "gauge" 1
  checkEq h "metric gauge point infinity asDouble"
    (gaugeP0.bind (fun p => nestedStr? p ["asDouble"])) (some "Infinity")
  checkEq h "metric gauge point NaN asDouble"
    (gaugeP1.bind (fun p => nestedStr? p ["asDouble"])) (some "NaN")
  checkEq h "metric gauge point time timestamp"
    (gaugeP0.bind (fun p => nestedStr? p ["timeUnixNano"])) (some "1700000004000000000")
  checkEq h "metric gauge point attributes empty"
    ((gaugeP0.bind (fun p => (jObj? p "attributes").bind jArr?)).map List.length) (some 0)
  let histData : Otel.MetricData := .histogram {
    name := "latency"
    points := [
      { timeUnixNano := 1700000005000000000
        startUnixNano := 1700000004000000000
        count := 7
        explicitBounds := [1.0, 5.0, 10.0]
        bucketCounts := [2, 3, 1, 1]
        sum := some 12.5
        min := some 0.5
        max := some 9.0
        attributes := [("kind", Otel.Value.string "fast")] },
      { timeUnixNano := 1700000005000000001
        count := 0
        explicitBounds := [1.0]
        bucketCounts := [0, 0] }
    ]
    description := "req latency"
    unit := "ms"
    temporality := .cumulative
    resource := {}
    scope := { name := "demo.hist" } }
  checkEq h "metric histogram golden"
    (Otel.Otlp.encodeMetrics [histData])
    "{\"resourceMetrics\":[{\"resource\":{\"attributes\":[]},\"scopeMetrics\":[{\"scope\":{\"name\":\"demo.hist\",\"version\":\"\",\"attributes\":[]},\"metrics\":[{\"name\":\"latency\",\"description\":\"req latency\",\"unit\":\"ms\",\"histogram\":{\"dataPoints\":[{\"attributes\":[{\"key\":\"kind\",\"value\":{\"stringValue\":\"fast\"}}],\"startTimeUnixNano\":\"1700000004000000000\",\"timeUnixNano\":\"1700000005000000000\",\"count\":\"7\",\"sum\":12.500000,\"bucketCounts\":[\"2\",\"3\",\"1\",\"1\"],\"explicitBounds\":[1.000000,5.000000,10.000000],\"min\":0.500000,\"max\":9.000000},{\"attributes\":[],\"startTimeUnixNano\":\"0\",\"timeUnixNano\":\"1700000005000000001\",\"count\":\"0\",\"bucketCounts\":[\"0\",\"0\"],\"explicitBounds\":[1.000000]}],\"aggregationTemporality\":\"AGGREGATION_TEMPORALITY_CUMULATIVE\"}}]}]}]}"
  let histMetric := firstMetric? histData
  checkEq h "metric histogram data present"
    ((histMetric.bind (fun m => jObj? m "histogram")).isSome) true
  checkEq h "metric histogram name"
    (histMetric.bind (fun m => nestedStr? m ["name"])) (some "latency")
  checkEq h "metric histogram description"
    (histMetric.bind (fun m => nestedStr? m ["description"])) (some "req latency")
  checkEq h "metric histogram unit"
    (histMetric.bind (fun m => nestedStr? m ["unit"])) (some "ms")
  checkEq h "metric histogram temporality cumulative"
    (histMetric.bind (fun m => nestedStr? m ["histogram", "aggregationTemporality"]))
    (some "AGGREGATION_TEMPORALITY_CUMULATIVE")
  let histP0 := metricPoint? histData "histogram" 0
  let histP1 := metricPoint? histData "histogram" 1
  checkEq h "metric histogram point count string"
    (histP0.bind (fun p => nestedStr? p ["count"])) (some "7")
  checkEq h "metric histogram point start timestamp"
    (histP0.bind (fun p => nestedStr? p ["startTimeUnixNano"]))
    (some "1700000004000000000")
  checkEq h "metric histogram point time timestamp"
    (histP0.bind (fun p => nestedStr? p ["timeUnixNano"]))
    (some "1700000005000000000")
  checkEq h "metric histogram point bucketCounts strings"
    (histP0.bind (fun p => (nested? p ["bucketCounts"]).bind arrStr?))
    (some ["2", "3", "1", "1"])
  checkEq h "metric histogram point explicitBounds length"
    ((histP0.bind (fun p => (nested? p ["explicitBounds"]).bind jArr?)).map List.length)
    (some 3)
  checkEq h "metric histogram point sum present"
    ((histP0.bind (fun p => jObj? p "sum")).isSome) true
  checkEq h "metric histogram point min present"
    ((histP0.bind (fun p => jObj? p "min")).isSome) true
  checkEq h "metric histogram point max present"
    ((histP0.bind (fun p => jObj? p "max")).isSome) true
  checkEq h "metric histogram point attribute"
    ((histP0.bind (fun p => attrValue? p "kind")).bind
      (fun v => (jObj? v "stringValue").bind jStr?))
    (some "fast")
  checkEq h "metric histogram second point count string"
    (histP1.bind (fun p => nestedStr? p ["count"])) (some "0")
  checkEq h "metric histogram second point bucketCounts strings"
    (histP1.bind (fun p => (nested? p ["bucketCounts"]).bind arrStr?))
    (some ["0", "0"])
  checkEq h "metric histogram second point explicitBounds length"
    ((histP1.bind (fun p => (nested? p ["explicitBounds"]).bind jArr?)).map List.length)
    (some 1)
  checkEq h "metric histogram second point sum omitted"
    ((histP1.bind (fun p => jObj? p "sum")).isNone) true
  checkEq h "metric histogram second point min omitted"
    ((histP1.bind (fun p => jObj? p "min")).isNone) true
  checkEq h "metric histogram second point max omitted"
    ((histP1.bind (fun p => jObj? p "max")).isNone) true
  checkEq h "metric histogram second point attributes empty"
    ((histP1.bind (fun p => (jObj? p "attributes").bind jArr?)).map List.length) (some 0)
  checkEq h "metric resource envelope attribute"
    ((firstResourceMetricOf? sumData >>= (fun rs =>
      (jObj? rs "resource").bind (fun r => (jObj? r "attributes").bind jArr?))) >>=
        (fun attrs => findAttr? attrs "service.name") >>=
        (fun v => (jObj? v "stringValue").bind jStr?))
    (some "checkout")
  checkEq h "metric scope envelope name"
    ((firstScopeMetricOf? sumData).bind (fun sc =>
      (jObj? sc "scope").bind (fun s => (jObj? s "name").bind jStr?)))
    (some "demo.meter")
  checkEq h "metric scope envelope version"
    ((firstScopeMetricOf? sumData).bind (fun sc =>
      (jObj? sc "scope").bind (fun s => (jObj? s "version").bind jStr?)))
    (some "1.2.3")
  checkEq h "metric gauge empty resource attributes"
    (((firstResourceMetricOf? gaugeData).bind (fun r =>
      (jObj? r "resource").bind (fun res => (jObj? res "attributes").bind jArr?))).map
        List.length)
    (some 0)
  checkEq h "metric gauge empty scope name"
    ((firstScopeMetricOf? gaugeData).bind (fun sc =>
      (jObj? sc "scope").bind (fun s => (jObj? s "name").bind jStr?)))
    (some "")
  checkEq h "metric gauge empty scope attributes"
    (((firstScopeMetricOf? gaugeData).bind (fun sc =>
      (jObj? sc "scope").bind (fun s => (jObj? s "attributes").bind jArr?))).map
        List.length)
    (some 0)
  let resOne : Otel.Resource := { attributes := [("r", Otel.Value.string "one")] }
  let resTwo : Otel.Resource := { attributes := [("r", Otel.Value.string "two")] }
  let scopeS1 : Otel.Scope := { name := "s1" }
  let scopeS2 : Otel.Scope := { name := "s2" }
  let sumM (name : String) (res : Otel.Resource) (sc : Otel.Scope) : Otel.MetricData :=
    .sum { name := name, points := [], resource := res, scope := sc }
  let gaugeM (name : String) (res : Otel.Resource) (sc : Otel.Scope) : Otel.MetricData :=
    .gauge { name := name, points := [], resource := res, scope := sc }
  let histM (name : String) (res : Otel.Resource) (sc : Otel.Scope) : Otel.MetricData :=
    .histogram { name := name, points := [], resource := res, scope := sc }
  checkEq h "metric resource and scope grouping order"
    (metricGroupingSummary? [
      sumM "sumA" resOne scopeS1,
      gaugeM "gaugeB" resTwo scopeS2,
      histM "histD" resOne scopeS2,
      sumM "sumC" resOne scopeS1
    ])
    (some [("one", [("s1", ["sumA", "sumC"]), ("s2", ["histD"])]), ("two", [("s2", ["gaugeB"])])])

private def checkOtlpEdgeEncoding (h : Harness) : IO Unit := do
  let edgeSpan : Otel.SpanData :=
    { ctx := { traceId := Otel.TraceId.zero, spanId := Otel.SpanId.zero }
      name := "edge"
      startUnixNano := 0
      endUnixNano := 0
      attributes := [
        ("arr", Otel.Value.array []),
        ("kv", Otel.Value.kvlist []),
        ("bin0", Otel.Value.bytes []),
        ("bin1", Otel.Value.bytes [1])
      ] }
  checkEq h "trace edge empty containers golden"
    (Otel.Otlp.encodeTraces [edgeSpan])
    "{\"resourceSpans\":[{\"resource\":{\"attributes\":[]},\"scopeSpans\":[{\"scope\":{\"name\":\"\",\"version\":\"\",\"attributes\":[]},\"spans\":[{\"traceId\":\"00000000000000000000000000000000\",\"spanId\":\"0000000000000000\",\"traceState\":\"\",\"flags\":0,\"name\":\"edge\",\"kind\":\"SPAN_KIND_INTERNAL\",\"startTimeUnixNano\":\"0\",\"endTimeUnixNano\":\"0\",\"attributes\":[{\"key\":\"arr\",\"value\":{\"arrayValue\":{\"values\":[]}}},{\"key\":\"kv\",\"value\":{\"kvlistValue\":{\"values\":[]}}},{\"key\":\"bin0\",\"value\":{\"bytesValue\":\"\"}},{\"key\":\"bin1\",\"value\":{\"bytesValue\":\"AQ==\"}}],\"events\":[],\"links\":[],\"status\":{\"code\":\"STATUS_CODE_UNSET\",\"message\":\"\"}}]}]}]}"
  let edgeFirst := firstSpan? edgeSpan
  checkEq h "trace zero trace id hex"
    (edgeFirst.bind (fun s => nestedStr? s ["traceId"]))
    (some "00000000000000000000000000000000")
  checkEq h "trace zero span id hex"
    (edgeFirst.bind (fun s => nestedStr? s ["spanId"]))
    (some "0000000000000000")
  let edgeAttr? (key : String) : Option Lean.Json :=
    edgeFirst.bind (fun s => attrValue? s key)
  checkEq h "anyvalue empty array values length"
    ((((edgeAttr? "arr").bind (fun v =>
      (jObj? v "arrayValue").bind (fun av => jObj? av "values"))).bind jArr?).map List.length)
    (some 0)
  checkEq h "anyvalue empty kvlist values length"
    ((((edgeAttr? "kv").bind (fun v =>
      (jObj? v "kvlistValue").bind (fun kv => jObj? kv "values"))).bind jArr?).map List.length)
    (some 0)
  let valueSpan (v : Otel.Value) : Otel.SpanData :=
    { ctx := { traceId := Otel.TraceId.zero, spanId := Otel.SpanId.zero }
      name := "v"
      startUnixNano := 0
      endUnixNano := 0
      attributes := [("v", v)] }
  let valueJson? (v : Otel.Value) : Option Lean.Json :=
    (firstSpan? (valueSpan v)).bind (fun s => attrValue? s "v")
  let bytesValue? (bs : List UInt8) : Option String :=
    (valueJson? (Otel.Value.bytes bs)).bind (fun v => (jObj? v "bytesValue").bind jStr?)
  checkEq h "bytes value length 0 base64" (bytesValue? []) (some "")
  checkEq h "bytes value length 1 base64" (bytesValue? [1]) (some "AQ==")
  checkEq h "bytes value length 2 base64" (bytesValue? [1, 2]) (some "AQI=")
  checkEq h "bytes value length 3 base64" (bytesValue? [1, 2, 3]) (some "AQID")
  let zeroLog : Otel.LogRecord :=
    { timeUnixNano := 0
      observedTimeUnixNano := 0
      severityNumber := 0
      severityText := "z"
      body := Otel.Value.string ""
      spanContext := some { traceId := Otel.TraceId.zero, spanId := Otel.SpanId.zero } }
  checkEq h "log zero trace id hex"
    ((firstLog? zeroLog).bind (fun l => nestedStr? l ["traceId"]))
    (some "00000000000000000000000000000000")
  checkEq h "log zero span id hex"
    ((firstLog? zeroLog).bind (fun l => nestedStr? l ["spanId"]))
    (some "0000000000000000")
  checkEq h "log zero flags present"
    (((firstLog? zeroLog).bind (fun l => jObj? l "flags")).isSome) true

/-! Independent test-side protobuf wire oracle (does not call production encoders
to decode or verify the bytes it inspects). -/

private inductive PbValue where
  | varint (v : UInt64) (len : Nat)
  | fixed32 (bits : UInt32)
  | fixed64 (bits : UInt64)
  | bytes (bs : List UInt8)
  deriving BEq, Repr, Inhabited

private structure PbField where
  number : Nat
  wire : Nat
  value : PbValue
  deriving BEq, Repr, Inhabited

private inductive PbAny where
  | str (s : String)
  | boolean (b : Bool)
  | integer (i : Int)
  | doubleBits (bits : UInt64)
  | arr (xs : List PbAny)
  | kv (entries : List (String × PbAny))
  | rawBytes (bs : List UInt8)
  deriving BEq, Repr, Inhabited

private def pbReadVarint (data : Array UInt8) (idx : Nat) : Option (UInt64 × Nat) :=
  let rec go (i : Nat) (mul : UInt64) (acc : UInt64) (count : Nat) :
      Option (UInt64 × Nat) :=
    if count >= 10 then none
    else if i >= data.size then none
    else
      let b := data[i]!.toNat
      if count == 9 && b > 1 then none
      else
        let acc := acc ||| (UInt64.ofNat (b &&& 0x7f) * mul)
        if b < 0x80 then some (acc, i + 1)
        else go (i + 1) (mul * 128) acc (count + 1)
  go idx 1 0 0

private def pbReadLE (data : Array UInt8) (idx : Nat) (width : Nat) :
    Option (UInt64 × Nat) :=
  if idx + width > data.size then none
  else
    let rec go (j : Nat) (pow : UInt64) (acc : UInt64) : UInt64 :=
      if j >= width then acc
      else
        let byte := UInt64.ofNat data[idx + j]!.toNat
        go (j + 1) (pow * 256) (acc ||| byte * pow)
    some (go 0 1 0, idx + width)

private partial def pbDecodeAux (data : Array UInt8) (idx : Nat) (acc : List PbField) :
    Option (List PbField) :=
  if idx >= data.size then some acc.reverse
  else
    match pbReadVarint data idx with
    | none => none
    | some (tag, i1) =>
      let number := tag.toNat >>> 3
      let wire := tag.toNat &&& 7
      if number == 0 then none
      else
        match wire with
        | 0 =>
          match pbReadVarint data i1 with
          | none => none
          | some (v, i2) =>
            pbDecodeAux data i2
              ({ number := number, wire := 0, value := .varint v (i2 - i1) } :: acc)
        | 1 =>
          match pbReadLE data i1 8 with
          | none => none
          | some (v, i2) =>
            pbDecodeAux data i2
              ({ number := number, wire := 1, value := .fixed64 v } :: acc)
        | 2 =>
          match pbReadVarint data i1 with
          | none => none
          | some (len, i2) =>
            let n := len.toNat
            if i2 + n > data.size then none
            else
              let payload := data.extract i2 (i2 + n)
              pbDecodeAux data (i2 + n)
                ({ number := number, wire := 2, value := .bytes payload.toList } :: acc)
        | 5 =>
          match pbReadLE data i1 4 with
          | none => none
          | some (v, i2) =>
            pbDecodeAux data i2
              ({ number := number, wire := 5, value := .fixed32 v.toUInt32 } :: acc)
        | _ => none

private def pbDecode (bytes : ByteArray) : Option (List PbField) :=
  pbDecodeAux bytes.data 0 []

private def pbDecodeList (bytes : List UInt8) : Option (List PbField) :=
  pbDecode (ByteArray.mk bytes.toArray)

private def pbFields (fs : List PbField) (number : Nat) : List PbField :=
  fs.filter (fun f => f.number == number)

private def pbSingleField? (fs : List PbField) (number : Nat) : Option PbField :=
  match pbFields fs number with
  | [f] => some f
  | _ => none

private def pbAllFieldNumbers (fs : List PbField) : List Nat :=
  fs.map (fun f => f.number)

private def pbHasField (fs : List PbField) (number : Nat) : Bool :=
  !(pbFields fs number).isEmpty

private def pbAsBytes (f : PbField) : Option (List UInt8) :=
  match f.wire, f.value with
  | 2, .bytes bs => some bs
  | _, _ => none

private def pbSubFields (f : PbField) : Option (List PbField) :=
  match pbAsBytes f with
  | none => none
  | some bs => pbDecodeList bs

private def pbGetVarint? (fs : List PbField) (number : Nat) : Option UInt64 :=
  match pbSingleField? fs number with
  | some f =>
    match f.wire, f.value with
    | 0, .varint v _ => some v
    | _, _ => none
  | none => none

private def pbGetVarintLen? (fs : List PbField) (number : Nat) : Option Nat :=
  match pbSingleField? fs number with
  | some f =>
    match f.wire, f.value with
    | 0, .varint _ len => some len
    | _, _ => none
  | none => none

private def pbGetFixed32? (fs : List PbField) (number : Nat) : Option UInt32 :=
  match pbSingleField? fs number with
  | some f =>
    match f.wire, f.value with
    | 5, .fixed32 bits => some bits
    | _, _ => none
  | none => none

private def pbGetFixed64? (fs : List PbField) (number : Nat) : Option UInt64 :=
  match pbSingleField? fs number with
  | some f =>
    match f.wire, f.value with
    | 1, .fixed64 bits => some bits
    | _, _ => none
  | none => none

private def pbGetBytes? (fs : List PbField) (number : Nat) : Option (List UInt8) :=
  match pbSingleField? fs number with
  | some f => pbAsBytes f
  | none => none

private def pbBytesToString? (bs : List UInt8) : Option String :=
  String.fromUTF8? (ByteArray.mk bs.toArray)

private def pbGetString? (fs : List PbField) (number : Nat) : Option String :=
  match pbGetBytes? fs number with
  | none => none
  | some bs => pbBytesToString? bs

private def pbGetSub? (fs : List PbField) (number : Nat) : Option (List PbField) :=
  match pbSingleField? fs number with
  | none => none
  | some f => pbSubFields f

private def pbSubFieldsList? (fs : List PbField) (number : Nat) :
    Option (List (List PbField)) := do
  let bsList ← (pbFields fs number).mapM pbAsBytes
  bsList.mapM pbDecodeList

private def pbU64BE (v : UInt64) : List UInt8 :=
  let rec go (v : UInt64) (n : Nat) (acc : List UInt8) : List UInt8 :=
    match n with
    | 0 => acc
    | n' + 1 => go (v >>> 8) n' ((v &&& 0xff).toUInt8 :: acc)
  go v 8 []

private def pbTraceIdBytes (id : Otel.TraceId) : List UInt8 :=
  pbU64BE id.hi ++ pbU64BE id.lo

private def pbSpanIdBytes (id : Otel.SpanId) : List UInt8 :=
  pbU64BE id.value

private def pbU64Signed (v : UInt64) : Int :=
  if v < (0x8000000000000000 : UInt64) then Int.ofNat v.toNat
  else Int.negSucc ((0xffffffffffffffff : UInt64) - v).toNat

private def pbPackedU64 (bs : List UInt8) : Option (List UInt64) :=
  if bs.length % 8 != 0 then none
  else
    let data := bs.toArray
    let rec go (n : Nat) (idx : Nat) (acc : List UInt64) : Option (List UInt64) :=
      match n with
      | 0 => some acc.reverse
      | n' + 1 =>
        match pbReadLE data idx 8 with
        | none => none
        | some (v, idx') => go n' idx' (v :: acc)
    go (bs.length / 8) 0 []

private partial def pbDecodeAny (fs : List PbField) : Option PbAny :=
  match fs with
  | [f] =>
    match f.number, f.wire, f.value with
    | 1, 2, .bytes bs =>
      match pbBytesToString? bs with
      | none => none
      | some s => some (.str s)
    | 2, 0, .varint v _ =>
      if v == 0 then some (.boolean false)
      else if v == 1 then some (.boolean true)
      else none
    | 3, 0, .varint v _ => some (.integer (pbU64Signed v))
    | 4, 1, .fixed64 bits => some (.doubleBits bits)
    | 5, 2, .bytes bs =>
      match pbDecodeList bs with
      | none => none
      | some sub =>
        if sub.any (fun x => x.number != 1) then none
        else
          match sub.mapM (fun x =>
            match pbAsBytes x with
            | none => none
            | some inner =>
              match pbDecodeList inner with
              | none => none
              | some innerFs => pbDecodeAny innerFs) with
          | none => none
          | some xs => some (.arr xs)
    | 6, 2, .bytes bs =>
      match pbDecodeList bs with
      | none => none
      | some sub =>
        if sub.any (fun x => x.number != 1) then none
        else
          match sub.mapM (fun x =>
            match pbAsBytes x with
            | none => none
            | some kbs =>
              match pbDecodeList kbs with
              | none => none
              | some kfs =>
                if kfs.any (fun kf => kf.number != 1 && kf.number != 2) then none
                else
                  let keyOpt : Option String :=
                    match pbSingleField? kfs 1 with
                    | none => some ""
                    | some kf =>
                      match pbAsBytes kf with
                      | none => none
                      | some kkbs => pbBytesToString? kkbs
                  match keyOpt with
                  | none => none
                  | some key =>
                    match pbSingleField? kfs 2 with
                    | none => none
                    | some vf =>
                      match pbAsBytes vf with
                      | none => none
                      | some vbs =>
                        match pbDecodeList vbs with
                        | none => none
                        | some vfs =>
                          match pbDecodeAny vfs with
                          | none => none
                          | some v => some (key, v)) with
          | none => none
          | some kvs => some (.kv kvs)
    | 7, 2, .bytes bs => some (.rawBytes bs)
    | _, _, _ => none
  | _ => none

private def pbDecodeKeyValueField (f : PbField) : Option (String × PbAny) := do
  let bs ← pbAsBytes f
  let fs ← pbDecodeList bs
  if fs.any (fun x => x.number != 1 && x.number != 2) then none else
  let key ← match pbSingleField? fs 1 with
    | none => some ""
    | some kf => do
      let kbs ← pbAsBytes kf
      pbBytesToString? kbs
  let vf ← pbSingleField? fs 2
  let vbs ← pbAsBytes vf
  let vfs ← pbDecodeList vbs
  let v ← pbDecodeAny vfs
  some (key, v)

private def pbDecodeAttributes (fs : List PbField) (number : Nat) :
    Option (List (String × PbAny)) :=
  (pbFields fs number).mapM pbDecodeKeyValueField

private def pbFindAttrValueFields? : List PbField → String → Option (List PbField)
  | [], _ => none
  | f :: rest, key =>
    match pbAsBytes f with
    | none => pbFindAttrValueFields? rest key
    | some bs =>
      match pbDecodeList bs with
      | none => pbFindAttrValueFields? rest key
      | some kfs =>
        match pbSingleField? kfs 1 with
        | none => pbFindAttrValueFields? rest key
        | some kf =>
          match pbAsBytes kf with
          | none => pbFindAttrValueFields? rest key
          | some kbs =>
            match pbBytesToString? kbs with
            | none => pbFindAttrValueFields? rest key
            | some k =>
              if k == key then
                match pbSingleField? kfs 2 with
                | none => none
                | some vf =>
                  match pbAsBytes vf with
                  | none => none
                  | some vbs => pbDecodeList vbs
              else pbFindAttrValueFields? rest key

/-! Message-structure projections over the wire oracle. -/

private def pbTraceResourceSpansList (bytes : ByteArray) :
    Option (List (List PbField)) := do
  let top ← pbDecode bytes
  pbSubFieldsList? top 1

private def pbTraceFirstResourceSpans (bytes : ByteArray) : Option (List PbField) :=
  (pbTraceResourceSpansList bytes).bind (fun xs => xs[0]?)

private def pbTraceResourceFs (bytes : ByteArray) : Option (List PbField) := do
  let rs ← pbTraceFirstResourceSpans bytes
  pbGetSub? rs 1

private def pbTraceFirstScopeSpans (bytes : ByteArray) : Option (List PbField) := do
  let rs ← pbTraceFirstResourceSpans bytes
  let scs ← pbSubFieldsList? rs 2
  scs[0]?

private def pbTraceScopeFs (bytes : ByteArray) : Option (List PbField) := do
  let scs ← pbTraceFirstScopeSpans bytes
  pbGetSub? scs 1

private def pbTraceFirstSpan (bytes : ByteArray) : Option (List PbField) := do
  let scs ← pbTraceFirstScopeSpans bytes
  let spans ← pbSubFieldsList? scs 2
  spans[0]?

private def pbTraceFirstSpanEvents (bytes : ByteArray) : Option (List (List PbField)) := do
  let sp ← pbTraceFirstSpan bytes
  pbSubFieldsList? sp 11

private def pbTraceFirstSpanLinks (bytes : ByteArray) : Option (List (List PbField)) := do
  let sp ← pbTraceFirstSpan bytes
  pbSubFieldsList? sp 13

private def pbLogResourceLogsList (bytes : ByteArray) :
    Option (List (List PbField)) := do
  let top ← pbDecode bytes
  pbSubFieldsList? top 1

private def pbLogFirstResourceLogs (bytes : ByteArray) : Option (List PbField) :=
  (pbLogResourceLogsList bytes).bind (fun xs => xs[0]?)

private def pbLogResourceFs (bytes : ByteArray) : Option (List PbField) := do
  let rl ← pbLogFirstResourceLogs bytes
  pbGetSub? rl 1

private def pbLogFirstScopeLogs (bytes : ByteArray) : Option (List PbField) := do
  let rl ← pbLogFirstResourceLogs bytes
  let sls ← pbSubFieldsList? rl 2
  sls[0]?

private def pbLogScopeFs (bytes : ByteArray) : Option (List PbField) := do
  let sl ← pbLogFirstScopeLogs bytes
  pbGetSub? sl 1

private def pbLogFirstRecord (bytes : ByteArray) : Option (List PbField) := do
  let sl ← pbLogFirstScopeLogs bytes
  let recs ← pbSubFieldsList? sl 2
  recs[0]?

private def pbMetricResourceMetricsList (bytes : ByteArray) :
    Option (List (List PbField)) := do
  let top ← pbDecode bytes
  pbSubFieldsList? top 1

private def pbMetricFirstResourceMetrics (bytes : ByteArray) : Option (List PbField) :=
  (pbMetricResourceMetricsList bytes).bind (fun xs => xs[0]?)

private def pbMetricResourceFs (bytes : ByteArray) : Option (List PbField) := do
  let rm ← pbMetricFirstResourceMetrics bytes
  pbGetSub? rm 1

private def pbMetricFirstScopeMetrics (bytes : ByteArray) : Option (List PbField) := do
  let rm ← pbMetricFirstResourceMetrics bytes
  let sms ← pbSubFieldsList? rm 2
  sms[0]?

private def pbMetricScopeFs (bytes : ByteArray) : Option (List PbField) := do
  let sm ← pbMetricFirstScopeMetrics bytes
  pbGetSub? sm 1

private def pbMetricFirstMetric (bytes : ByteArray) : Option (List PbField) := do
  let sm ← pbMetricFirstScopeMetrics bytes
  let ms ← pbSubFieldsList? sm 2
  ms[0]?

private def pbResourceName? (resourceFs : List PbField) : Option String := do
  let attrs ← pbDecodeAttributes resourceFs 1
  match attrs with
  | (_, .str s) :: _ => some s
  | _ => none

private def pbScopeName? (scopeFs : List PbField) : Option String :=
  pbGetString? scopeFs 1

private def pbTraceGroupingSummary (bytes : ByteArray) :
    Option (List (String × List (String × List String))) := do
  let rss ← pbTraceResourceSpansList bytes
  rss.mapM fun rs => do
    let rfs ← pbGetSub? rs 1
    let resName ← pbResourceName? rfs
    let scsList ← pbSubFieldsList? rs 2
    let scopes ← scsList.mapM fun scs => do
      let scfs ← pbGetSub? scs 1
      let scName ← pbScopeName? scfs
      let spansList ← pbSubFieldsList? scs 2
      let names ← spansList.mapM fun sp => pbGetString? sp 5
      pure (scName, names)
    pure (resName, scopes)

private def pbLogGroupingSummary (bytes : ByteArray) :
    Option (List (String × List (String × List String))) := do
  let rls ← pbLogResourceLogsList bytes
  rls.mapM fun rl => do
    let rfs ← pbGetSub? rl 1
    let resName ← pbResourceName? rfs
    let sls ← pbSubFieldsList? rl 2
    let scopes ← sls.mapM fun sl => do
      let scfs ← pbGetSub? sl 1
      let scName ← pbScopeName? scfs
      let recs ← pbSubFieldsList? sl 2
      let names ← recs.mapM fun rec => pbGetString? rec 3
      pure (scName, names)
    pure (resName, scopes)

private def pbMetricGroupingSummary (bytes : ByteArray) :
    Option (List (String × List (String × List String))) := do
  let rms ← pbMetricResourceMetricsList bytes
  rms.mapM fun rm => do
    let rfs ← pbGetSub? rm 1
    let resName ← pbResourceName? rfs
    let sms ← pbSubFieldsList? rm 2
    let scopes ← sms.mapM fun sm => do
      let smfs ← pbGetSub? sm 1
      let scName ← pbScopeName? smfs
      let metrics ← pbSubFieldsList? sm 2
      let names ← metrics.mapM fun m => pbGetString? m 1
      pure (scName, names)
    pure (resName, scopes)

private def pbCheckTraces (h : Harness) : IO Unit := do
  let tid : Otel.TraceId := ⟨0x0102030405060708, 0x090a0b0c0d0e0f10⟩
  let sid : Otel.SpanId := ⟨0x1112131415161718⟩
  let pid : Otel.SpanId := ⟨0x2122232425262728⟩
  let nanF : Float := 0.0 / 0.0
  let pinfF : Float := 1.0 / 0.0
  let ninfF : Float := -1.0 / 0.0
  checkEq h "pb trace empty input zero bytes"
    (Otel.Otlp.Protobuf.encodeTraces []).data.toList ([] : List UInt8)
  checkEq h "pb trace empty input size"
    (Otel.Otlp.Protobuf.encodeTraces []).size 0
  checkEq h "pb oracle rejects truncated varint" (pbDecodeList [0x80]).isNone true
  checkEq h "pb oracle rejects truncated fixed64" (pbDecodeList [0x09, 0x01]).isNone true
  checkEq h "pb oracle rejects invalid wire type" (pbDecodeList [0x0e]).isNone true
  let richSpan : Otel.SpanData :=
    { ctx := { traceId := tid, spanId := sid, flags := 3, traceState := "vendor=abc" }
      name := "GET /checkout"
      startUnixNano := 1700000000000000123
      endUnixNano := 1700000000000000456
      parentSpanId := some pid
      kind := .server
      attributes := [
        ("str", Otel.Value.string "hi"),
        ("utf8", Otel.Value.string "héllo/世界"),
        ("emptyStr", Otel.Value.string ""),
        ("boolF", Otel.Value.bool false),
        ("boolT", Otel.Value.bool true),
        ("intNeg", Otel.Value.int (-42)),
        ("intZero", Otel.Value.int 0),
        ("intBig", Otel.Value.int (Int.ofNat 5000000000)),
        ("dbl", Otel.Value.double 2.5),
        ("dblZero", Otel.Value.double 0.0),
        ("nan", Otel.Value.double nanF),
        ("pinf", Otel.Value.double pinfF),
        ("ninf", Otel.Value.double ninfF),
        ("arr", Otel.Value.array [Otel.Value.string "x", Otel.Value.int 1]),
        ("arrEmpty", Otel.Value.array []),
        ("kv", Otel.Value.kvlist [("k", Otel.Value.double nanF), ("k2", Otel.Value.bool true)]),
        ("kvEmpty", Otel.Value.kvlist []),
        ("bin", Otel.Value.bytes [1, 2, 3]),
        ("binEmpty", Otel.Value.bytes []),
        ("str", Otel.Value.string "dup")
      ]
      events := [
        { name := "evt"
          timeUnixNano := 1700000000000000300
          attributes := [("ok", Otel.Value.bool true), ("s", Otel.Value.string "é")] },
        { name := "evt0"
          timeUnixNano := 0
          attributes := [] }
      ]
      links := [
        { traceId := tid
          spanId := ⟨0x3132333435363738⟩
          flags := 1
          traceState := "l=1"
          attributes := [("rel", Otel.Value.string "child")] },
        { traceId := tid
          spanId := ⟨0x4142434445464748⟩
          flags := 0
          traceState := ""
          attributes := [] }
      ]
      status := { code := .error, message := "boom" }
      resource := { attributes := [
        ("service.name", Otel.Value.string "checkout"),
        ("service.name", Otel.Value.string "dup")] }
      scope := { name := "demo.scope", version := "1.2.3",
                 attributes := [("lib", Otel.Value.string "otel")] } }
  let traceBytes := Otel.Otlp.Protobuf.encodeTraces [richSpan]
  let top? := pbDecode traceBytes
  checkEq h "pb trace top-level fields are resourceSpans only"
    (top?.map pbAllFieldNumbers) (some [1])
  checkEq h "pb trace top-level resourceSpans count"
    (top?.map (fun fs => (pbFields fs 1).length)) (some 1)
  let rsFs? := pbTraceFirstResourceSpans traceBytes
  checkEq h "pb trace ResourceSpans fields resource and scopeSpans"
    (rsFs?.map pbAllFieldNumbers) (some [1, 2])
  checkEq h "pb trace resource attributes exact ordered"
    ((pbTraceResourceFs traceBytes).bind (fun fs => pbDecodeAttributes fs 1))
    (some [("service.name", PbAny.str "checkout"), ("service.name", PbAny.str "dup")])
  let scsFs? := pbTraceFirstScopeSpans traceBytes
  checkEq h "pb trace ScopeSpans fields scope and spans"
    (scsFs?.map pbAllFieldNumbers) (some [1, 2])
  let scopeFs? := pbTraceScopeFs traceBytes
  checkEq h "pb trace scope name" (scopeFs?.bind (fun fs => pbGetString? fs 1))
    (some "demo.scope")
  checkEq h "pb trace scope version" (scopeFs?.bind (fun fs => pbGetString? fs 2))
    (some "1.2.3")
  checkEq h "pb trace scope attributes exact ordered"
    (scopeFs?.bind (fun fs => pbDecodeAttributes fs 3))
    (some [("lib", PbAny.str "otel")])
  let sp? := pbTraceFirstSpan traceBytes
  checkEq h "pb trace span traceId exact 16 BE bytes"
    (sp?.bind (fun fs => pbGetBytes? fs 1)) (some (pbTraceIdBytes tid))
  checkEq h "pb trace span spanId exact 8 BE bytes"
    (sp?.bind (fun fs => pbGetBytes? fs 2)) (some (pbSpanIdBytes sid))
  checkEq h "pb trace span traceState present"
    (sp?.bind (fun fs => pbGetString? fs 3)) (some "vendor=abc")
  checkEq h "pb trace span parentSpanId present exact bytes"
    (sp?.bind (fun fs => pbGetBytes? fs 4)) (some (pbSpanIdBytes pid))
  checkEq h "pb trace span name"
    (sp?.bind (fun fs => pbGetString? fs 5)) (some "GET /checkout")
  checkEq h "pb trace span kind server code 2"
    (sp?.bind (fun fs => pbGetVarint? fs 6)) (some 2)
  checkEq h "pb trace span startTimeUnixNano exact fixed64"
    ((sp?.bind (fun fs => pbGetFixed64? fs 7)).map UInt64.toNat)
    (some 1700000000000000123)
  checkEq h "pb trace span endTimeUnixNano exact fixed64"
    ((sp?.bind (fun fs => pbGetFixed64? fs 8)).map UInt64.toNat)
    (some 1700000000000000456)
  checkEq h "pb trace span attributes exact ordered with duplicates"
    (sp?.bind (fun fs => pbDecodeAttributes fs 9))
    (some [
      ("str", PbAny.str "hi"),
      ("utf8", PbAny.str "héllo/世界"),
      ("emptyStr", PbAny.str ""),
      ("boolF", PbAny.boolean false),
      ("boolT", PbAny.boolean true),
      ("intNeg", PbAny.integer (-42)),
      ("intZero", PbAny.integer 0),
      ("intBig", PbAny.integer (Int.ofNat 5000000000)),
      ("dbl", PbAny.doubleBits (2.5 : Float).toBits),
      ("dblZero", PbAny.doubleBits (0.0 : Float).toBits),
      ("nan", PbAny.doubleBits nanF.toBits),
      ("pinf", PbAny.doubleBits pinfF.toBits),
      ("ninf", PbAny.doubleBits ninfF.toBits),
      ("arr", PbAny.arr [PbAny.str "x", PbAny.integer 1]),
      ("arrEmpty", PbAny.arr []),
      ("kv", PbAny.kv [("k", PbAny.doubleBits nanF.toBits), ("k2", PbAny.boolean true)]),
      ("kvEmpty", PbAny.kv []),
      ("bin", PbAny.rawBytes [1, 2, 3]),
      ("binEmpty", PbAny.rawBytes []),
      ("str", PbAny.str "dup")
    ])
  let attrFields? := sp?.map (fun fs => pbFields fs 9)
  let attrValueFields (key : String) : Option (List PbField) :=
    attrFields?.bind (fun afs => pbFindAttrValueFields? afs key)
  checkEq h "pb trace anyvalue int -42 varint payload is 10 bytes"
    ((attrValueFields "intNeg").bind (fun vfs => pbGetVarintLen? vfs 3)) (some 10)
  checkEq h "pb trace anyvalue int 0 varint payload is 1 byte"
    ((attrValueFields "intZero").bind (fun vfs => pbGetVarintLen? vfs 3)) (some 1)
  checkEq h "pb trace anyvalue bool false varint present payload 1 byte"
    ((attrValueFields "boolF").bind (fun vfs => pbGetVarintLen? vfs 2)) (some 1)
  checkEq h "pb trace anyvalue oneof field numbers string"
    ((attrValueFields "emptyStr").map pbAllFieldNumbers) (some [1])
  checkEq h "pb trace anyvalue oneof field numbers bool false"
    ((attrValueFields "boolF").map pbAllFieldNumbers) (some [2])
  checkEq h "pb trace anyvalue oneof field numbers int"
    ((attrValueFields "intNeg").map pbAllFieldNumbers) (some [3])
  checkEq h "pb trace anyvalue oneof field numbers double"
    ((attrValueFields "dblZero").map pbAllFieldNumbers) (some [4])
  checkEq h "pb trace anyvalue oneof field numbers array empty"
    ((attrValueFields "arrEmpty").map pbAllFieldNumbers) (some [5])
  checkEq h "pb trace anyvalue oneof field numbers kvlist empty"
    ((attrValueFields "kvEmpty").map pbAllFieldNumbers) (some [6])
  checkEq h "pb trace anyvalue oneof field numbers bytes empty"
    ((attrValueFields "binEmpty").map pbAllFieldNumbers) (some [7])
  checkEq h "pb trace span events count"
    ((pbTraceFirstSpanEvents traceBytes).map List.length) (some 2)
  let eventFs? := pbTraceFirstSpanEvents traceBytes
  let ev0? := eventFs?.bind (fun xs => xs[0]?)
  let ev1? := eventFs?.bind (fun xs => xs[1]?)
  checkEq h "pb trace event0 time fixed64 present"
    ((ev0?.bind (fun fs => pbGetFixed64? fs 1)).map UInt64.toNat)
    (some 1700000000000000300)
  checkEq h "pb trace event0 name"
    (ev0?.bind (fun fs => pbGetString? fs 2)) (some "evt")
  checkEq h "pb trace event0 attributes exact ordered"
    (ev0?.bind (fun fs => pbDecodeAttributes fs 3))
    (some [("ok", PbAny.boolean true), ("s", PbAny.str "é")])
  checkEq h "pb trace event1 zero time omitted"
    (ev1?.map (fun fs => pbHasField fs 1)) (some false)
  checkEq h "pb trace event1 name"
    (ev1?.bind (fun fs => pbGetString? fs 2)) (some "evt0")
  checkEq h "pb trace event1 empty attributes omitted"
    (ev1?.map (fun fs => pbHasField fs 3)) (some false)
  let linkFs? := pbTraceFirstSpanLinks traceBytes
  checkEq h "pb trace links count" (linkFs?.map List.length) (some 2)
  let lk0? := linkFs?.bind (fun xs => xs[0]?)
  let lk1? := linkFs?.bind (fun xs => xs[1]?)
  checkEq h "pb trace link0 traceId exact BE bytes"
    (lk0?.bind (fun fs => pbGetBytes? fs 1)) (some (pbTraceIdBytes tid))
  checkEq h "pb trace link0 spanId exact BE bytes"
    (lk0?.bind (fun fs => pbGetBytes? fs 2)) (some (pbSpanIdBytes ⟨0x3132333435363738⟩))
  checkEq h "pb trace link0 traceState"
    (lk0?.bind (fun fs => pbGetString? fs 3)) (some "l=1")
  checkEq h "pb trace link0 attributes exact ordered"
    (lk0?.bind (fun fs => pbDecodeAttributes fs 4))
    (some [("rel", PbAny.str "child")])
  checkEq h "pb trace link0 flags fixed32 exact value"
    (lk0?.bind (fun fs => pbGetFixed32? fs 6)) (some 1)
  checkEq h "pb trace link0 flags wire type is 5"
    (lk0?.bind (fun fs => (pbSingleField? fs 6).map (fun f => f.wire))) (some 5)
  checkEq h "pb trace link1 zero flags omitted"
    (lk1?.map (fun fs => pbHasField fs 6)) (some false)
  checkEq h "pb trace link1 empty traceState omitted"
    (lk1?.map (fun fs => pbHasField fs 3)) (some false)
  checkEq h "pb trace link1 traceId still present"
    (lk1?.bind (fun fs => pbGetBytes? fs 1)) (some (pbTraceIdBytes tid))
  let statusFs? := sp?.bind (fun fs => pbGetSub? fs 15)
  checkEq h "pb trace status always present" statusFs?.isSome true
  checkEq h "pb trace status fields message and code only"
    (statusFs?.map pbAllFieldNumbers) (some [2, 3])
  checkEq h "pb trace status message"
    (statusFs?.bind (fun fs => pbGetString? fs 2)) (some "boom")
  checkEq h "pb trace status code error is 2"
    (statusFs?.bind (fun fs => pbGetVarint? fs 3)) (some 2)
  checkEq h "pb trace status emits no field 1"
    (statusFs?.map (fun fs => pbHasField fs 1)) (some false)
  checkEq h "pb trace span flags fixed32 exact value"
    (sp?.bind (fun fs => pbGetFixed32? fs 16)) (some 3)
  checkEq h "pb trace span flags wire type is 5"
    (sp?.bind (fun fs => (pbSingleField? fs 16).map (fun f => f.wire))) (some 5)
  let kindSpan (k : Otel.SpanKind) : Otel.SpanData :=
    { ctx := { traceId := tid, spanId := sid }
      name := "k"
      startUnixNano := 0
      endUnixNano := 0
      kind := k }
  let kindCode (k : Otel.SpanKind) : Option UInt64 :=
    (pbTraceFirstSpan (Otel.Otlp.Protobuf.encodeTraces [kindSpan k])).bind
      (fun fs => pbGetVarint? fs 6)
  checkEq h "pb trace kind internal code 1" (kindCode .internal) (some 1)
  checkEq h "pb trace kind server code 2" (kindCode .server) (some 2)
  checkEq h "pb trace kind client code 3" (kindCode .client) (some 3)
  checkEq h "pb trace kind producer code 4" (kindCode .producer) (some 4)
  checkEq h "pb trace kind consumer code 5" (kindCode .consumer) (some 5)
  let statusSpan (c : Otel.StatusCode) (m : String) : Otel.SpanData :=
    { ctx := { traceId := tid, spanId := sid }
      name := "s"
      startUnixNano := 0
      endUnixNano := 0
      status := { code := c, message := m } }
  let statusOf (c : Otel.StatusCode) (m : String) : Option (List PbField) := do
    let sp ← pbTraceFirstSpan (Otel.Otlp.Protobuf.encodeTraces [statusSpan c m])
    pbGetSub? sp 15
  checkEq h "pb trace status unset empty payload still emitted"
    ((statusOf .unset "").map pbAllFieldNumbers) (some ([] : List Nat))
  checkEq h "pb trace status unset code omitted"
    ((statusOf .unset "").map (fun fs => pbHasField fs 3)) (some false)
  checkEq h "pb trace status ok code 1"
    ((statusOf .ok "").bind (fun fs => pbGetVarint? fs 3)) (some 1)
  checkEq h "pb trace status ok empty message omitted"
    ((statusOf .ok "").map (fun fs => pbHasField fs 2)) (some false)
  checkEq h "pb trace status error code 2"
    ((statusOf .error "boom").bind (fun fs => pbGetVarint? fs 3)) (some 2)
  checkEq h "pb trace status error message present"
    ((statusOf .error "boom").bind (fun fs => pbGetString? fs 2)) (some "boom")
  checkEq h "pb trace status error has no field 1"
    ((statusOf .error "boom").map (fun fs => pbHasField fs 1)) (some false)
  let bareSpan : Otel.SpanData :=
    { ctx := { traceId := tid, spanId := sid }
      name := ""
      startUnixNano := 0
      endUnixNano := 0
      parentSpanId := none
      kind := .internal
      status := {} }
  let bareBytes := Otel.Otlp.Protobuf.encodeTraces [bareSpan]
  let bare? := pbTraceFirstSpan bareBytes
  checkEq h "pb trace bare parentSpanId none omitted"
    (bare?.map (fun fs => pbHasField fs 4)) (some false)
  checkEq h "pb trace bare traceState empty omitted"
    (bare?.map (fun fs => pbHasField fs 3)) (some false)
  checkEq h "pb trace bare name empty omitted"
    (bare?.map (fun fs => pbHasField fs 5)) (some false)
  checkEq h "pb trace bare startTime zero omitted"
    (bare?.map (fun fs => pbHasField fs 7)) (some false)
  checkEq h "pb trace bare endTime zero omitted"
    (bare?.map (fun fs => pbHasField fs 8)) (some false)
  checkEq h "pb trace bare span flags zero omitted"
    (bare?.map (fun fs => pbHasField fs 16)) (some false)
  checkEq h "pb trace bare traceId always present"
    (bare?.bind (fun fs => pbGetBytes? fs 1)) (some (pbTraceIdBytes tid))
  checkEq h "pb trace bare status submessage present with empty payload"
    ((bare?.bind (fun fs => pbGetSub? fs 15)).map List.isEmpty) (some true)
  checkEq h "pb trace bare resource envelope always emitted empty"
    ((pbTraceResourceFs bareBytes).map pbAllFieldNumbers)
    (some ([] : List Nat))
  checkEq h "pb trace bare scope envelope always emitted empty"
    ((pbTraceScopeFs bareBytes).map pbAllFieldNumbers)
    (some ([] : List Nat))
  let resOne : Otel.Resource := { attributes := [("r", Otel.Value.string "one")] }
  let resTwo : Otel.Resource := { attributes := [("r", Otel.Value.string "two")] }
  let scopeS1 : Otel.Scope := { name := "s1" }
  let scopeS2 : Otel.Scope := { name := "s2" }
  let groupSpan (name : String) (res : Otel.Resource) (scope : Otel.Scope) :
      Otel.SpanData :=
    { ctx := { traceId := tid, spanId := sid }
      name := name
      startUnixNano := 1
      endUnixNano := 2
      resource := res
      scope := scope }
  checkEq h "pb trace resource and scope grouping order"
    (pbTraceGroupingSummary (Otel.Otlp.Protobuf.encodeTraces [
      groupSpan "a" resOne scopeS1,
      groupSpan "b" resTwo scopeS2,
      groupSpan "d" resOne scopeS2,
      groupSpan "c" resOne scopeS1
    ]))
    (some [("one", [("s1", ["a", "c"]), ("s2", ["d"])]), ("two", [("s2", ["b"])])])

private def pbCheckLogs (h : Harness) : IO Unit := do
  let tid : Otel.TraceId := ⟨0x0102030405060708, 0x090a0b0c0d0e0f10⟩
  let sid : Otel.SpanId := ⟨0x1112131415161718⟩
  let nanF : Float := 0.0 / 0.0
  let pinfF : Float := 1.0 / 0.0
  let ninfF : Float := -1.0 / 0.0
  checkEq h "pb log empty input zero bytes"
    (Otel.Otlp.Protobuf.encodeLogs []).data.toList ([] : List UInt8)
  checkEq h "pb log empty input size"
    (Otel.Otlp.Protobuf.encodeLogs []).size 0
  let logWithBody (v : Otel.Value) : Otel.LogRecord :=
    { timeUnixNano := 0
      observedTimeUnixNano := 0
      severityNumber := 0
      severityText := ""
      body := v }
  let bodyOf (v : Otel.Value) : Option (List PbField) := do
    let recFs ← pbLogFirstRecord (Otel.Otlp.Protobuf.encodeLogs [logWithBody v])
    pbGetSub? recFs 5
  let anyCases : List (String × Otel.Value × Nat × PbAny) := [
    ("string", Otel.Value.string "x", 1, PbAny.str "x"),
    ("string empty", Otel.Value.string "", 1, PbAny.str ""),
    ("bool false", Otel.Value.bool false, 2, PbAny.boolean false),
    ("bool true", Otel.Value.bool true, 2, PbAny.boolean true),
    ("int negative", Otel.Value.int (-42), 3, PbAny.integer (-42)),
    ("int zero", Otel.Value.int 0, 3, PbAny.integer 0),
    ("int large", Otel.Value.int (Int.ofNat 5000000000), 3,
      PbAny.integer (Int.ofNat 5000000000)),
    ("double 2.5", Otel.Value.double 2.5, 4,
      PbAny.doubleBits (2.5 : Float).toBits),
    ("double 0.0", Otel.Value.double 0.0, 4, PbAny.doubleBits (0.0 : Float).toBits),
    ("double NaN", Otel.Value.double nanF, 4, PbAny.doubleBits nanF.toBits),
    ("double +Inf", Otel.Value.double pinfF, 4, PbAny.doubleBits pinfF.toBits),
    ("double -Inf", Otel.Value.double ninfF, 4, PbAny.doubleBits ninfF.toBits),
    ("array", Otel.Value.array [Otel.Value.string "x", Otel.Value.int 1], 5,
      PbAny.arr [PbAny.str "x", PbAny.integer 1]),
    ("array empty", Otel.Value.array [], 5, PbAny.arr []),
    ("kvlist", Otel.Value.kvlist [("k", Otel.Value.double nanF),
        ("k2", Otel.Value.bool true)], 6,
      PbAny.kv [("k", PbAny.doubleBits nanF.toBits), ("k2", PbAny.boolean true)]),
    ("kvlist empty", Otel.Value.kvlist [], 6, PbAny.kv []),
    ("bytes", Otel.Value.bytes [1, 2, 3], 7, PbAny.rawBytes [1, 2, 3]),
    ("bytes empty", Otel.Value.bytes [], 7, PbAny.rawBytes [])
  ]
  for (label, v, num, expected) in anyCases do
    let bodyFs := bodyOf v
    checkEq h s!"pb log body oneof field number {label}"
      (bodyFs.map pbAllFieldNumbers) (some [num])
    checkEq h s!"pb log body decoded {label}"
      (bodyFs.bind pbDecodeAny) (some expected)
  checkEq h "pb log body int -42 varint payload is 10 bytes"
    ((bodyOf (Otel.Value.int (-42))).bind (fun fs => pbGetVarintLen? fs 3)) (some 10)
  let noCtxLog : Otel.LogRecord :=
    { timeUnixNano := 1700000002000000001
      observedTimeUnixNano := 1700000002000000002
      severityNumber := 9
      severityText := "INFO"
      body := Otel.Value.string "hello"
      spanContext := none }
  let noCtxBytes := Otel.Otlp.Protobuf.encodeLogs [noCtxLog]
  checkEq h "pb log empty resource envelope always emitted"
    ((pbLogResourceFs noCtxBytes).map pbAllFieldNumbers) (some ([] : List Nat))
  checkEq h "pb log empty scope envelope always emitted"
    ((pbLogScopeFs noCtxBytes).map pbAllFieldNumbers) (some ([] : List Nat))
  let richLog : Otel.LogRecord :=
    { timeUnixNano := 1700000002000000123
      observedTimeUnixNano := 1700000002000000456
      severityNumber := 17
      severityText := "ERROR"
      body := Otel.Value.kvlist [
        ("msg", Otel.Value.string "failed"),
        ("code", Otel.Value.int 500)
      ]
      attributes := [
        ("str", Otel.Value.string "hi"),
        ("bool", Otel.Value.bool true),
        ("int", Otel.Value.int (-7)),
        ("double", Otel.Value.double 1.5),
        ("nan", Otel.Value.double nanF),
        ("arr", Otel.Value.array [Otel.Value.string "x"]),
        ("kv", Otel.Value.kvlist [("k", Otel.Value.string "v")]),
        ("bin", Otel.Value.bytes [1, 2])
      ]
      spanContext := some { traceId := tid, spanId := sid, flags := 3,
                            traceState := "vendor=abc" }
      resource := { attributes := [("service.name", Otel.Value.string "checkout")] }
      scope := { name := "demo.logger", version := "1.2.3",
                 attributes := [("lib", Otel.Value.string "otel")] } }
  let richBytes := Otel.Otlp.Protobuf.encodeLogs [richLog]
  let top? := pbDecode richBytes
  checkEq h "pb log top-level fields are resourceLogs only"
    (top?.map pbAllFieldNumbers) (some [1])
  checkEq h "pb log top-level resourceLogs count"
    (top?.map (fun fs => (pbFields fs 1).length)) (some 1)
  checkEq h "pb log ResourceLogs fields resource and scopeLogs"
    ((pbLogFirstResourceLogs richBytes).map pbAllFieldNumbers) (some [1, 2])
  checkEq h "pb log resource attributes exact ordered"
    ((pbLogResourceFs richBytes).bind (fun fs => pbDecodeAttributes fs 1))
    (some [("service.name", PbAny.str "checkout")])
  checkEq h "pb log ScopeLogs fields scope and logRecords"
    ((pbLogFirstScopeLogs richBytes).map pbAllFieldNumbers) (some [1, 2])
  let scopeFs? := pbLogScopeFs richBytes
  checkEq h "pb log scope name" (scopeFs?.bind (fun fs => pbGetString? fs 1))
    (some "demo.logger")
  checkEq h "pb log scope version" (scopeFs?.bind (fun fs => pbGetString? fs 2))
    (some "1.2.3")
  checkEq h "pb log scope attributes exact ordered"
    (scopeFs?.bind (fun fs => pbDecodeAttributes fs 3))
    (some [("lib", PbAny.str "otel")])
  let recFs? := pbLogFirstRecord richBytes
  checkEq h "pb log record timeUnixNano exact fixed64"
    ((recFs?.bind (fun fs => pbGetFixed64? fs 1)).map UInt64.toNat)
    (some 1700000002000000123)
  checkEq h "pb log record observedTimeUnixNano exact fixed64"
    ((recFs?.bind (fun fs => pbGetFixed64? fs 11)).map UInt64.toNat)
    (some 1700000002000000456)
  checkEq h "pb log record severityNumber varint 17"
    (recFs?.bind (fun fs => pbGetVarint? fs 2)) (some 17)
  checkEq h "pb log record severityText"
    (recFs?.bind (fun fs => pbGetString? fs 3)) (some "ERROR")
  checkEq h "pb log record body kvlist exact"
    ((recFs?.bind (fun fs => pbGetSub? fs 5)).bind pbDecodeAny)
    (some (PbAny.kv [("msg", PbAny.str "failed"), ("code", PbAny.integer 500)]))
  checkEq h "pb log record attributes exact ordered"
    (recFs?.bind (fun fs => pbDecodeAttributes fs 6))
    (some [
      ("str", PbAny.str "hi"),
      ("bool", PbAny.boolean true),
      ("int", PbAny.integer (-7)),
      ("double", PbAny.doubleBits (1.5 : Float).toBits),
      ("nan", PbAny.doubleBits nanF.toBits),
      ("arr", PbAny.arr [PbAny.str "x"]),
      ("kv", PbAny.kv [("k", PbAny.str "v")]),
      ("bin", PbAny.rawBytes [1, 2])
    ])
  checkEq h "pb log record spanContext flags fixed32 exact"
    (recFs?.bind (fun fs => pbGetFixed32? fs 8)) (some 3)
  checkEq h "pb log record spanContext flags wire type is 5"
    (recFs?.bind (fun fs => (pbSingleField? fs 8).map (fun f => f.wire))) (some 5)
  checkEq h "pb log record spanContext traceId exact BE bytes"
    (recFs?.bind (fun fs => pbGetBytes? fs 9)) (some (pbTraceIdBytes tid))
  checkEq h "pb log record spanContext spanId exact BE bytes"
    (recFs?.bind (fun fs => pbGetBytes? fs 10)) (some (pbSpanIdBytes sid))
  checkEq h "pb log record emits only allowed LogRecord fields (no traceState field)"
    (recFs?.map (fun fs => fs.all (fun f =>
      [1, 2, 3, 5, 6, 8, 9, 10, 11].contains f.number))) (some true)
  let noCtxRec? := pbLogFirstRecord noCtxBytes
  checkEq h "pb log absent spanContext omits flags field 8"
    (noCtxRec?.map (fun fs => pbHasField fs 8)) (some false)
  checkEq h "pb log absent spanContext omits traceId field 9"
    (noCtxRec?.map (fun fs => pbHasField fs 9)) (some false)
  checkEq h "pb log absent spanContext omits spanId field 10"
    (noCtxRec?.map (fun fs => pbHasField fs 10)) (some false)
  let ctxFlagsLog (flags : UInt8) : Otel.LogRecord :=
    { timeUnixNano := 1
      observedTimeUnixNano := 2
      severityNumber := 0
      severityText := ""
      body := Otel.Value.string "b"
      spanContext := some { traceId := tid, spanId := sid, flags := flags } }
  let zeroFlagsRec? := pbLogFirstRecord
    (Otel.Otlp.Protobuf.encodeLogs [ctxFlagsLog 0])
  checkEq h "pb log spanContext zero flags omitted"
    (zeroFlagsRec?.map (fun fs => pbHasField fs 8)) (some false)
  checkEq h "pb log spanContext zero flags still emits traceId"
    (zeroFlagsRec?.bind (fun fs => pbGetBytes? fs 9)) (some (pbTraceIdBytes tid))
  checkEq h "pb log spanContext zero flags still emits spanId"
    (zeroFlagsRec?.bind (fun fs => pbGetBytes? fs 10)) (some (pbSpanIdBytes sid))
  let nonzeroFlagsRec? := pbLogFirstRecord
    (Otel.Otlp.Protobuf.encodeLogs [ctxFlagsLog 5])
  checkEq h "pb log spanContext nonzero flags present fixed32"
    (nonzeroFlagsRec?.bind (fun fs => pbGetFixed32? fs 8)) (some 5)
  let zeroLog : Otel.LogRecord :=
    { timeUnixNano := 0
      observedTimeUnixNano := 0
      severityNumber := 0
      severityText := ""
      body := Otel.Value.string "" }
  let zeroRec? := pbLogFirstRecord (Otel.Otlp.Protobuf.encodeLogs [zeroLog])
  checkEq h "pb log zero timeUnixNano omitted"
    (zeroRec?.map (fun fs => pbHasField fs 1)) (some false)
  checkEq h "pb log zero observedTimeUnixNano omitted"
    (zeroRec?.map (fun fs => pbHasField fs 11)) (some false)
  checkEq h "pb log zero severityNumber omitted"
    (zeroRec?.map (fun fs => pbHasField fs 2)) (some false)
  checkEq h "pb log empty severityText omitted"
    (zeroRec?.map (fun fs => pbHasField fs 3)) (some false)
  checkEq h "pb log empty attributes omitted"
    (zeroRec?.map (fun fs => pbHasField fs 6)) (some false)
  checkEq h "pb log body empty string still present as field 5 AnyValue string field 1"
    ((zeroRec?.bind (fun fs => pbGetSub? fs 5)).map pbAllFieldNumbers) (some [1])
  checkEq h "pb log body empty string decodes as empty string"
    ((zeroRec?.bind (fun fs => pbGetSub? fs 5)).bind pbDecodeAny) (some (PbAny.str ""))
  let resOne : Otel.Resource := { attributes := [("r", Otel.Value.string "one")] }
  let resTwo : Otel.Resource := { attributes := [("r", Otel.Value.string "two")] }
  let scopeS1 : Otel.Scope := { name := "s1" }
  let scopeS2 : Otel.Scope := { name := "s2" }
  let groupLog (name : String) (res : Otel.Resource) (scope : Otel.Scope) :
      Otel.LogRecord :=
    { timeUnixNano := 1
      observedTimeUnixNano := 1
      severityNumber := 0
      severityText := name
      body := Otel.Value.string ""
      resource := res
      scope := scope }
  checkEq h "pb log resource and scope grouping order"
    (pbLogGroupingSummary (Otel.Otlp.Protobuf.encodeLogs [
      groupLog "a" resOne scopeS1,
      groupLog "b" resTwo scopeS2,
      groupLog "d" resOne scopeS2,
      groupLog "c" resOne scopeS1
    ]))
    (some [("one", [("s1", ["a", "c"]), ("s2", ["d"])]), ("two", [("s2", ["b"])])])

private def pbCheckMetrics (h : Harness) : IO Unit := do
  let nanF : Float := 0.0 / 0.0
  let pinfF : Float := 1.0 / 0.0
  let ninfF : Float := -1.0 / 0.0
  checkEq h "pb metric empty input zero bytes"
    (Otel.Otlp.Protobuf.encodeMetrics []).data.toList ([] : List UInt8)
  checkEq h "pb metric empty input size"
    (Otel.Otlp.Protobuf.encodeMetrics []).size 0
  let sumData : Otel.MetricData := .sum {
    name := "requests"
    points := [
      { timeUnixNano := 1700000003000000000
        startUnixNano := 1700000002000000000
        value := .int 42
        attributes := [("route", Otel.Value.string "/checkout")] },
      { timeUnixNano := 1700000003000000001
        value := .double 1.5
        attributes := [] }
    ]
    description := "request count"
    unit := "1"
    temporality := .delta
    monotonic := false
    resource := { attributes := [("service.name", Otel.Value.string "checkout")] }
    scope := { name := "demo.meter", version := "1.2.3",
               attributes := [("lib", Otel.Value.string "otel")] } }
  let sumBytes := Otel.Otlp.Protobuf.encodeMetrics [sumData]
  let top? := pbDecode sumBytes
  checkEq h "pb metric top-level fields are resourceMetrics only"
    (top?.map pbAllFieldNumbers) (some [1])
  checkEq h "pb metric top-level resourceMetrics count"
    (top?.map (fun fs => (pbFields fs 1).length)) (some 1)
  checkEq h "pb metric ResourceMetrics fields resource and scopeMetrics"
    ((pbMetricFirstResourceMetrics sumBytes).map pbAllFieldNumbers) (some [1, 2])
  checkEq h "pb metric resource attributes exact ordered"
    ((pbMetricResourceFs sumBytes).bind (fun fs => pbDecodeAttributes fs 1))
    (some [("service.name", PbAny.str "checkout")])
  checkEq h "pb metric ScopeMetrics fields scope and metrics"
    ((pbMetricFirstScopeMetrics sumBytes).map pbAllFieldNumbers) (some [1, 2])
  let scopeFs? := pbMetricScopeFs sumBytes
  checkEq h "pb metric scope name" (scopeFs?.bind (fun fs => pbGetString? fs 1))
    (some "demo.meter")
  checkEq h "pb metric scope version" (scopeFs?.bind (fun fs => pbGetString? fs 2))
    (some "1.2.3")
  checkEq h "pb metric scope attributes exact ordered"
    (scopeFs?.bind (fun fs => pbDecodeAttributes fs 3))
    (some [("lib", PbAny.str "otel")])
  let metricFs? := pbMetricFirstMetric sumBytes
  checkEq h "pb metric name" (metricFs?.bind (fun fs => pbGetString? fs 1))
    (some "requests")
  checkEq h "pb metric description" (metricFs?.bind (fun fs => pbGetString? fs 2))
    (some "request count")
  checkEq h "pb metric unit" (metricFs?.bind (fun fs => pbGetString? fs 3))
    (some "1")
  checkEq h "pb metric sum selected oneof field 7"
    (metricFs?.map (fun fs => pbHasField fs 7)) (some true)
  checkEq h "pb metric sum has no gauge field 5"
    (metricFs?.map (fun fs => pbHasField fs 5)) (some false)
  checkEq h "pb metric sum has no histogram field 9"
    (metricFs?.map (fun fs => pbHasField fs 9)) (some false)
  let sumFs? := metricFs?.bind (fun fs => pbGetSub? fs 7)
  checkEq h "pb metric sum dataPoints count"
    ((sumFs?.bind (fun fs => pbSubFieldsList? fs 1)).map List.length) (some 2)
  checkEq h "pb metric sum temporality delta is 1"
    (sumFs?.bind (fun fs => pbGetVarint? fs 2)) (some 1)
  checkEq h "pb metric sum monotonic false omitted"
    (sumFs?.map (fun fs => pbHasField fs 3)) (some false)
  let sumPts? := sumFs?.bind (fun fs => pbSubFieldsList? fs 1)
  let sumP0? := sumPts?.bind (fun ps => ps[0]?)
  let sumP1? := sumPts?.bind (fun ps => ps[1]?)
  checkEq h "pb metric number point startTime fixed64 exact"
    ((sumP0?.bind (fun fs => pbGetFixed64? fs 2)).map UInt64.toNat)
    (some 1700000002000000000)
  checkEq h "pb metric number point time fixed64 exact"
    ((sumP0?.bind (fun fs => pbGetFixed64? fs 3)).map UInt64.toNat)
    (some 1700000003000000000)
  checkEq h "pb metric number point int 42 sfixed64 decoded signed"
    ((sumP0?.bind (fun fs => pbGetFixed64? fs 6)).map pbU64Signed) (some 42)
  checkEq h "pb metric number point int field 6 wire type is 1"
    (sumP0?.bind (fun fs => (pbSingleField? fs 6).map (fun f => f.wire))) (some 1)
  checkEq h "pb metric number point int has no double field 4"
    (sumP0?.map (fun fs => pbHasField fs 4)) (some false)
  checkEq h "pb metric number point attributes exact ordered"
    (sumP0?.bind (fun fs => pbDecodeAttributes fs 7))
    (some [("route", PbAny.str "/checkout")])
  checkEq h "pb metric number point zero startTime omitted"
    (sumP1?.map (fun fs => pbHasField fs 2)) (some false)
  checkEq h "pb metric number point double 1.5 field 4 fixed64 bits"
    (sumP1?.bind (fun fs => pbGetFixed64? fs 4))
    (some (1.5 : Float).toBits)
  checkEq h "pb metric number point double has no int field 6"
    (sumP1?.map (fun fs => pbHasField fs 6)) (some false)
  checkEq h "pb metric number point emits no exemplar/flag fields"
    (sumP0?.map (fun fs => fs.all (fun f => [2, 3, 4, 6, 7].contains f.number)))
    (some true)
  let numPoint (v : Otel.MetricNumber) (start : Nat) : Otel.NumberPoint :=
    { timeUnixNano := 123, startUnixNano := start, value := v, attributes := [] }
  let numberPointFs (v : Otel.MetricNumber) (start : Nat := 0) :
      Option (List PbField) := do
    let mfs ← pbMetricFirstMetric (Otel.Otlp.Protobuf.encodeMetrics [
      .gauge { name := "p", points := [numPoint v start] }])
    let gfs ← pbGetSub? mfs 5
    let dps ← pbSubFieldsList? gfs 1
    dps[0]?
  let doubleCases : List (String × Float) :=
    [("1.5", 1.5), ("0.0", 0.0), ("NaN", nanF), ("+Inf", pinfF), ("-Inf", ninfF)]
  for (label, f) in doubleCases do
    let pfs := numberPointFs (.double f)
    checkEq h s!"pb metric point double {label} field 4 fixed64 bits"
      (pfs.bind (fun fs => pbGetFixed64? fs 4)) (some f.toBits)
    checkEq h s!"pb metric point double {label} field 4 present and field 6 absent"
      (pfs.map (fun fs => pbHasField fs 4 && !(pbHasField fs 6))) (some true)
  let intCases : List (String × Int) :=
    [("42", 42), ("-42", -42), ("0", 0)]
  for (label, i) in intCases do
    let pfs := numberPointFs (.int i)
    checkEq h s!"pb metric point int {label} field 6 sfixed64 decoded signed"
      ((pfs.bind (fun fs => pbGetFixed64? fs 6)).map pbU64Signed) (some i)
    checkEq h s!"pb metric point int {label} field 6 wire type 1"
      (pfs.bind (fun fs => (pbSingleField? fs 6).map (fun f => f.wire))) (some 1)
    checkEq h s!"pb metric point int {label} field 6 present and field 4 absent"
      (pfs.map (fun fs => pbHasField fs 6 && !(pbHasField fs 4))) (some true)
  checkEq h "pb metric point int 0 sfixed64 is eight zero bytes"
    ((numberPointFs (.int 0)).bind (fun fs => pbGetFixed64? fs 6)) (some 0)
  checkEq h "pb metric point startTime zero omitted in gauge"
    ((numberPointFs (.int 1)).map (fun fs => pbHasField fs 2)) (some false)
  checkEq h "pb metric point startTime nonzero present in gauge"
    (((numberPointFs (.int 1) 1700000000000000000).bind
      (fun fs => pbGetFixed64? fs 2)).map UInt64.toNat) (some 1700000000000000000)
  let cumSum : Otel.MetricData := .sum {
    name := "cum"
    points := []
    temporality := .cumulative
    monotonic := true }
  let cumBytes := Otel.Otlp.Protobuf.encodeMetrics [cumSum]
  let cumMetric? := pbMetricFirstMetric cumBytes
  let cumSumFs? := cumMetric?.bind (fun fs => pbGetSub? fs 7)
  checkEq h "pb metric cumulative sum selected field 7 present"
    (cumMetric?.map (fun fs => pbHasField fs 7)) (some true)
  checkEq h "pb metric cumulative sum temporality cumulative is 2"
    (cumSumFs?.bind (fun fs => pbGetVarint? fs 2)) (some 2)
  checkEq h "pb metric cumulative sum monotonic true is 1"
    (cumSumFs?.bind (fun fs => pbGetVarint? fs 3)) (some 1)
  checkEq h "pb metric sum emitted even with empty points"
    (cumSumFs?.isSome) true
  checkEq h "pb metric sum empty points has no dataPoints"
    (cumSumFs?.map (fun fs => pbHasField fs 1)) (some false)
  let gaugeData : Otel.MetricData := .gauge {
    name := "temperature"
    points := [
      { timeUnixNano := 1700000004000000000
        value := .double pinfF
        attributes := [] },
      { timeUnixNano := 1700000004000000001
        value := .double nanF
        attributes := [] }
    ]
    description := ""
    unit := "Cel" }
  let gaugeBytes := Otel.Otlp.Protobuf.encodeMetrics [gaugeData]
  let gaugeMetric? := pbMetricFirstMetric gaugeBytes
  checkEq h "pb metric gauge selected oneof field 5 present"
    (gaugeMetric?.map (fun fs => pbHasField fs 5)) (some true)
  checkEq h "pb metric gauge has no sum field 7"
    (gaugeMetric?.map (fun fs => pbHasField fs 7)) (some false)
  checkEq h "pb metric gauge has no histogram field 9"
    (gaugeMetric?.map (fun fs => pbHasField fs 9)) (some false)
  checkEq h "pb metric gauge name present"
    (gaugeMetric?.bind (fun fs => pbGetString? fs 1)) (some "temperature")
  checkEq h "pb metric gauge empty description omitted"
    (gaugeMetric?.map (fun fs => pbHasField fs 2)) (some false)
  checkEq h "pb metric gauge unit present"
    (gaugeMetric?.bind (fun fs => pbGetString? fs 3)) (some "Cel")
  let gaugeFs? := gaugeMetric?.bind (fun fs => pbGetSub? fs 5)
  checkEq h "pb metric gauge has no temporality field 2"
    (gaugeFs?.map (fun fs => pbHasField fs 2)) (some false)
  checkEq h "pb metric gauge dataPoints count"
    ((gaugeFs?.bind (fun fs => pbSubFieldsList? fs 1)).map List.length) (some 2)
  let gaugePts? := gaugeFs?.bind (fun fs => pbSubFieldsList? fs 1)
  let gaugeP0? := gaugePts?.bind (fun ps => ps[0]?)
  let gaugeP1? := gaugePts?.bind (fun ps => ps[1]?)
  checkEq h "pb metric gauge point infinity fixed64 bits"
    (gaugeP0?.bind (fun fs => pbGetFixed64? fs 4)) (some pinfF.toBits)
  checkEq h "pb metric gauge point NaN fixed64 bits"
    (gaugeP1?.bind (fun fs => pbGetFixed64? fs 4)) (some nanF.toBits)
  let emptyGaugeM : Otel.MetricData := .gauge { name := "", points := [] }
  let emptyGaugeBytes := Otel.Otlp.Protobuf.encodeMetrics [emptyGaugeM]
  let emptyGaugeMetric? := pbMetricFirstMetric emptyGaugeBytes
  checkEq h "pb metric empty gauge emits only gauge field 5 (name/desc/unit omitted)"
    (emptyGaugeMetric?.map pbAllFieldNumbers) (some [5])
  checkEq h "pb metric gauge emitted even with empty points"
    ((emptyGaugeMetric?.bind (fun fs => pbGetSub? fs 5)).map List.isEmpty) (some true)
  checkEq h "pb metric empty gauge resource envelope always emitted"
    ((pbMetricResourceFs emptyGaugeBytes).map pbAllFieldNumbers)
    (some ([] : List Nat))
  checkEq h "pb metric empty gauge scope envelope always emitted"
    ((pbMetricScopeFs emptyGaugeBytes).map pbAllFieldNumbers)
    (some ([] : List Nat))
  let histData : Otel.MetricData := .histogram {
    name := "latency"
    points := [
      { timeUnixNano := 1700000005000000000
        startUnixNano := 1700000004000000000
        count := 7
        explicitBounds := [1.0, 5.0, 10.0]
        bucketCounts := [2, 3, 1, 1]
        sum := some 12.5
        min := some 0.5
        max := some 9.0
        attributes := [("kind", Otel.Value.string "fast")] },
      { timeUnixNano := 1700000005000000001
        count := 0
        explicitBounds := []
        bucketCounts := []
        sum := none
        min := none
        max := none
        attributes := [] }
    ]
    description := "req latency"
    unit := "ms"
    temporality := .cumulative
    resource := {}
    scope := { name := "demo.hist" } }
  let histBytes := Otel.Otlp.Protobuf.encodeMetrics [histData]
  let histMetric? := pbMetricFirstMetric histBytes
  checkEq h "pb metric histogram selected oneof field 9 present"
    (histMetric?.map (fun fs => pbHasField fs 9)) (some true)
  checkEq h "pb metric histogram has no gauge field 5"
    (histMetric?.map (fun fs => pbHasField fs 5)) (some false)
  checkEq h "pb metric histogram has no sum field 7"
    (histMetric?.map (fun fs => pbHasField fs 7)) (some false)
  checkEq h "pb metric histogram name"
    (histMetric?.bind (fun fs => pbGetString? fs 1)) (some "latency")
  checkEq h "pb metric histogram description"
    (histMetric?.bind (fun fs => pbGetString? fs 2)) (some "req latency")
  checkEq h "pb metric histogram unit"
    (histMetric?.bind (fun fs => pbGetString? fs 3)) (some "ms")
  let histFs? := histMetric?.bind (fun fs => pbGetSub? fs 9)
  checkEq h "pb metric histogram temporality cumulative is 2"
    (histFs?.bind (fun fs => pbGetVarint? fs 2)) (some 2)
  let histPts? := histFs?.bind (fun fs => pbSubFieldsList? fs 1)
  checkEq h "pb metric histogram dataPoints count"
    (histPts?.map List.length) (some 2)
  let histP0? := histPts?.bind (fun ps => ps[0]?)
  let histP1? := histPts?.bind (fun ps => ps[1]?)
  checkEq h "pb metric histogram point startTime fixed64"
    ((histP0?.bind (fun fs => pbGetFixed64? fs 2)).map UInt64.toNat)
    (some 1700000004000000000)
  checkEq h "pb metric histogram point time fixed64"
    ((histP0?.bind (fun fs => pbGetFixed64? fs 3)).map UInt64.toNat)
    (some 1700000005000000000)
  checkEq h "pb metric histogram point count fixed64"
    ((histP0?.bind (fun fs => pbGetFixed64? fs 4)).map UInt64.toNat) (some 7)
  checkEq h "pb metric histogram point sum 12.5 bits"
    (histP0?.bind (fun fs => pbGetFixed64? fs 5)) (some (12.5 : Float).toBits)
  checkEq h "pb metric histogram point bucketCounts packed values"
    ((histP0?.bind (fun fs => pbGetBytes? fs 6)).bind pbPackedU64)
    (some [2, 3, 1, 1])
  checkEq h "pb metric histogram point bucketCounts packed length"
    ((histP0?.bind (fun fs => pbGetBytes? fs 6)).map List.length) (some 32)
  checkEq h "pb metric histogram point bucketCounts wire type 2"
    (histP0?.bind (fun fs => (pbSingleField? fs 6).map (fun f => f.wire))) (some 2)
  checkEq h "pb metric histogram point explicitBounds packed bits"
    ((histP0?.bind (fun fs => pbGetBytes? fs 7)).bind pbPackedU64)
    (some [(1.0 : Float).toBits, (5.0 : Float).toBits, (10.0 : Float).toBits])
  checkEq h "pb metric histogram point explicitBounds packed length"
    ((histP0?.bind (fun fs => pbGetBytes? fs 7)).map List.length) (some 24)
  checkEq h "pb metric histogram point explicitBounds wire type 2"
    (histP0?.bind (fun fs => (pbSingleField? fs 7).map (fun f => f.wire))) (some 2)
  checkEq h "pb metric histogram point attributes exact ordered"
    (histP0?.bind (fun fs => pbDecodeAttributes fs 9))
    (some [("kind", PbAny.str "fast")])
  checkEq h "pb metric histogram point min 0.5 bits"
    (histP0?.bind (fun fs => pbGetFixed64? fs 11)) (some (0.5 : Float).toBits)
  checkEq h "pb metric histogram point max 9.0 bits"
    (histP0?.bind (fun fs => pbGetFixed64? fs 12)) (some (9.0 : Float).toBits)
  checkEq h "pb metric histogram point emits no exemplar/flag fields 8 or 10"
    (histP0?.map (fun fs => fs.all (fun f => f.number != 8 && f.number != 10)))
    (some true)
  checkEq h "pb metric histogram point2 zero startTime omitted"
    (histP1?.map (fun fs => pbHasField fs 2)) (some false)
  checkEq h "pb metric histogram point2 zero count omitted"
    (histP1?.map (fun fs => pbHasField fs 4)) (some false)
  checkEq h "pb metric histogram point2 none sum omitted"
    (histP1?.map (fun fs => pbHasField fs 5)) (some false)
  checkEq h "pb metric histogram point2 empty bucketCounts omitted"
    (histP1?.map (fun fs => pbHasField fs 6)) (some false)
  checkEq h "pb metric histogram point2 empty explicitBounds omitted"
    (histP1?.map (fun fs => pbHasField fs 7)) (some false)
  checkEq h "pb metric histogram point2 empty attributes omitted"
    (histP1?.map (fun fs => pbHasField fs 9)) (some false)
  checkEq h "pb metric histogram point2 none min omitted"
    (histP1?.map (fun fs => pbHasField fs 11)) (some false)
  checkEq h "pb metric histogram point2 none max omitted"
    (histP1?.map (fun fs => pbHasField fs 12)) (some false)
  let histPacked : Otel.MetricData := .histogram {
    name := "packed"
    points := [
      { timeUnixNano := 1
        count := 1
        explicitBounds := [1.0, 5.0, 10.0, nanF, pinfF]
        bucketCounts := [2, 5000000000, 1, 1] }
    ]
    temporality := .delta }
  let packedFs? := do
    let mfs ← pbMetricFirstMetric (Otel.Otlp.Protobuf.encodeMetrics [histPacked])
    let hfs ← pbGetSub? mfs 9
    let ps ← pbSubFieldsList? hfs 1
    ps[0]?
  checkEq h "pb metric histogram packed bucketCounts value > 2^32"
    ((packedFs?.bind (fun fs => pbGetBytes? fs 6)).bind pbPackedU64)
    (some [2, 5000000000, 1, 1])
  checkEq h "pb metric histogram packed explicitBounds NaN/Inf bits"
    ((packedFs?.bind (fun fs => pbGetBytes? fs 7)).bind pbPackedU64)
    (some [(1.0 : Float).toBits, (5.0 : Float).toBits, (10.0 : Float).toBits,
      nanF.toBits, pinfF.toBits])
  let packedHistFs? := do
    let mfs ← pbMetricFirstMetric (Otel.Otlp.Protobuf.encodeMetrics [histPacked])
    pbGetSub? mfs 9
  checkEq h "pb metric histogram delta temporality field 2 equals 1"
    (packedHistFs?.bind (fun fs => pbGetVarint? fs 2)) (some 1)
  let histSumMinMax (sum min max : Option Float) : Otel.MetricData := .histogram {
    name := "h"
    points := [
      { timeUnixNano := 1
        count := 1
        explicitBounds := []
        bucketCounts := []
        sum := sum
        min := min
        max := max }
    ] }
  let histPointFs (sum min max : Option Float) : Option (List PbField) := do
    let mfs ← pbMetricFirstMetric
      (Otel.Otlp.Protobuf.encodeMetrics [histSumMinMax sum min max])
    let hfs ← pbGetSub? mfs 9
    let ps ← pbSubFieldsList? hfs 1
    ps[0]?
  checkEq h "pb metric histogram sum some 0.0 present as 8 zero bytes"
    ((histPointFs (some 0.0) none none).bind (fun fs => pbGetFixed64? fs 5))
    (some (0.0 : Float).toBits)
  checkEq h "pb metric histogram sum some 0.0 field 5 present"
    ((histPointFs (some 0.0) none none).map (fun fs => pbHasField fs 5)) (some true)
  checkEq h "pb metric histogram sum none field 5 absent"
    ((histPointFs none none none).map (fun fs => pbHasField fs 5)) (some false)
  checkEq h "pb metric histogram min some 0.0 present as 8 zero bytes"
    ((histPointFs none (some 0.0) none).bind (fun fs => pbGetFixed64? fs 11))
    (some (0.0 : Float).toBits)
  checkEq h "pb metric histogram min some 0.0 field 11 present"
    ((histPointFs none (some 0.0) none).map (fun fs => pbHasField fs 11)) (some true)
  checkEq h "pb metric histogram min some 0.5 bits"
    ((histPointFs none (some 0.5) none).bind (fun fs => pbGetFixed64? fs 11))
    (some (0.5 : Float).toBits)
  checkEq h "pb metric histogram min none field 11 absent"
    ((histPointFs none none none).map (fun fs => pbHasField fs 11)) (some false)
  checkEq h "pb metric histogram max some 0.0 present as 8 zero bytes"
    ((histPointFs none none (some 0.0)).bind (fun fs => pbGetFixed64? fs 12))
    (some (0.0 : Float).toBits)
  checkEq h "pb metric histogram max some 0.0 field 12 present"
    ((histPointFs none none (some 0.0)).map (fun fs => pbHasField fs 12)) (some true)
  checkEq h "pb metric histogram max some 9.0 bits"
    ((histPointFs none none (some 9.0)).bind (fun fs => pbGetFixed64? fs 12))
    (some (9.0 : Float).toBits)
  checkEq h "pb metric histogram max none field 12 absent"
    ((histPointFs none none none).map (fun fs => pbHasField fs 12)) (some false)
  let emptyHistM : Otel.MetricData := .histogram { name := "", points := [] }
  let emptyHistBytes := Otel.Otlp.Protobuf.encodeMetrics [emptyHistM]
  let emptyHistMetric? := pbMetricFirstMetric emptyHistBytes
  checkEq h "pb metric empty histogram emits only histogram field 9"
    (emptyHistMetric?.map pbAllFieldNumbers) (some [9])
  let emptyHistFs? := emptyHistMetric?.bind (fun fs => pbGetSub? fs 9)
  checkEq h "pb metric empty histogram emitted with temporality field only"
    (emptyHistFs?.map pbAllFieldNumbers) (some [2])
  checkEq h "pb metric empty histogram default cumulative temporality 2"
    (emptyHistFs?.bind (fun fs => pbGetVarint? fs 2)) (some 2)
  let resOne : Otel.Resource := { attributes := [("r", Otel.Value.string "one")] }
  let resTwo : Otel.Resource := { attributes := [("r", Otel.Value.string "two")] }
  let scopeS1 : Otel.Scope := { name := "s1" }
  let scopeS2 : Otel.Scope := { name := "s2" }
  let sumM (name : String) (res : Otel.Resource) (sc : Otel.Scope) : Otel.MetricData :=
    .sum { name := name, points := [], resource := res, scope := sc }
  let gaugeM (name : String) (res : Otel.Resource) (sc : Otel.Scope) : Otel.MetricData :=
    .gauge { name := name, points := [], resource := res, scope := sc }
  let histM (name : String) (res : Otel.Resource) (sc : Otel.Scope) : Otel.MetricData :=
    .histogram { name := name, points := [], resource := res, scope := sc }
  checkEq h "pb metric resource and scope grouping order"
    (pbMetricGroupingSummary (Otel.Otlp.Protobuf.encodeMetrics [
      sumM "sumA" resOne scopeS1,
      gaugeM "gaugeB" resTwo scopeS2,
      histM "histD" resOne scopeS2,
      sumM "sumC" resOne scopeS1
    ]))
    (some [("one", [("s1", ["sumA", "sumC"]), ("s2", ["histD"])]),
      ("two", [("s2", ["gaugeB"])])])

private def pbRepoRoot : IO System.FilePath := do
  let parent := System.FilePath.mk ".."
  if ← System.FilePath.pathExists (parent / "lakefile.lean") then
    pure parent
  else
    pure (System.FilePath.mk ".")

private def pbTrimStr (s : String) : String :=
  (s.trimAscii).toString

private def pbWords (s : String) : List String :=
  ((s.splitOn " ").flatMap (fun w => w.splitOn "\t")).map pbTrimStr |>.filter
    (fun w => !w.isEmpty)

private def pbImportTarget? (line : String) : Option String :=
  match pbWords line with
  | "import" :: m :: _ => some m
  | "public" :: "import" :: m :: _ => some m
  | "private" :: "import" :: m :: _ => some m
  | "meta" :: "import" :: m :: _ => some m
  | "public" :: "meta" :: "import" :: m :: _ => some m
  | _ => none

private def pbLineImports (content : String) : List String :=
  (content.splitOn "\n").flatMap fun line =>
    match pbImportTarget? line with
    | none => []
    | some m => [m]

private def pbCheckC8 (h : Harness) : IO Unit := do
  let root ← pbRepoRoot
  let pbPath := root / "Otel" / "Otlp" / "Protobuf.lean"
  let otlpPath := root / "Otel" / "Otlp.lean"
  if ← System.FilePath.pathExists pbPath then
    let content ← IO.FS.readFile pbPath
    checkEq h "pb C8 protobuf module imports exactly [Otel.Data]"
      (pbLineImports content) ["Otel.Data"]
  else
    check h "pb C8 protobuf module exists" false s!"missing {pbPath}"
  if ← System.FilePath.pathExists otlpPath then
    let content ← IO.FS.readFile otlpPath
    checkEq h "pb C8 detector control: import extractor sees Otel.Otlp imports"
      (pbLineImports content) ["Otel.Json", "Otel.Data", "Otel.Otlp.Protobuf"]
  else
    check h "pb C8 detector control: Otel.Otlp exists" false s!"missing {otlpPath}"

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
  checkLogEncoding h
  checkMetricEncoding h
  checkOtlpEdgeEncoding h
  pbCheckTraces h
  pbCheckLogs h
  pbCheckMetrics h
  pbCheckC8 h

end OtelTest
