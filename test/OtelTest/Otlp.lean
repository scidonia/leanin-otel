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

end OtelTest
