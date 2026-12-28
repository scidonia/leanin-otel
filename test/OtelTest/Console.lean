import OtelTest.Foundation
import Otel
import Otel.Json
import Otel.Otlp
import Otel.Export.Flat
import Otel.Export.Console
import Lean.Data.Json

namespace OtelTest

private def jObj? (j : Lean.Json) (k : String) : Option Lean.Json :=
  match j.getObjVal? k with
  | .ok v => some v
  | .error _ => none

private def jStr? (j : Lean.Json) : Option String :=
  match j.getStr? with
  | .ok s => some s
  | .error _ => none

private def jArr? (j : Lean.Json) : Option (List Lean.Json) :=
  match j.getArr? with
  | .ok a => some a.toList
  | .error _ => none

private def parseObj? (s : String) : Option Lean.Json :=
  match Lean.Json.parse s with
  | .ok j => some j
  | .error _ => none

private def fieldStr? (j : Lean.Json) (k : String) : Option String :=
  (jObj? j k).bind jStr?

private def nestedStr? (j : Lean.Json) (path : List String) : Option String :=
  match path with
  | [] => jStr? j
  | k :: rest => (jObj? j k).bind (fun v => nestedStr? v rest)

private def tid : Otel.TraceId := ⟨0x0102030405060708, 0x090a0b0c0d0e0f10⟩
private def sid : Otel.SpanId := ⟨0x0001020304050607⟩
private def parentId : Otel.SpanId := ⟨0x00000000000000aa⟩
private def linkTid : Otel.TraceId := ⟨0x1112131415161718, 0x191a1b1c1d1e1f20⟩
private def linkSid : Otel.SpanId := ⟨0x2122232425262728⟩
private def logTid : Otel.TraceId := ⟨0x0101010101010101, 0x0202020202020202⟩
private def logSid : Otel.SpanId := ⟨0x0303030303030303⟩

private def richSpan : Otel.SpanData :=
  { ctx := { traceId := tid, spanId := sid, flags := 1, traceState := "vendor=abc" }
    name := "GET /cart"
    startUnixNano := 1700000000000000000
    endUnixNano := 1700000000000000999
    parentSpanId := some parentId
    kind := .server
    attributes := [
      ("str", Otel.Value.string "hi there"),
      ("bool", Otel.Value.bool true),
      ("neg", Otel.Value.int (-7)),
      ("dbl", Otel.Value.double 1.5),
      ("nan", Otel.Value.double (0.0 / 0.0)),
      ("inf", Otel.Value.double (1.0 / 0.0)),
      ("ninf", Otel.Value.double ((0.0 - 1.0) / 0.0)),
      ("bin", Otel.Value.bytes [1, 2, 255]),
      ("arr", Otel.Value.array
        [Otel.Value.string "a", Otel.Value.int 2, Otel.Value.bool true,
         Otel.Value.bytes [1, 2]]),
      ("kv", Otel.Value.kvlist [("k", Otel.Value.string "v"), ("n", Otel.Value.int 3)]),
      ("dup", Otel.Value.string "first"),
      ("dup", Otel.Value.string "second")
    ]
    events := [
      { name := "evt"
        timeUnixNano := 1700000000000000100
        attributes := [("attempt", Otel.Value.int 1)] }
    ]
    links := [
      { traceId := linkTid
        spanId := linkSid
        flags := 3
        traceState := "vendor=abc"
        attributes := [("rel", Otel.Value.string "follows")] }
    ]
    status := { code := .error, message := "failed" }
    resource := { attributes :=
      [("service.name", Otel.Value.string "checkout"), ("env", Otel.Value.string "prod")] }
    scope := { name := "demo.tracer", version := "1.2.3" } }

private def plainSpan : Otel.SpanData :=
  { ctx := { traceId := tid, spanId := sid }
    name := "plain"
    startUnixNano := 5
    endUnixNano := 6 }

private def escapedSpan : Otel.SpanData :=
  { ctx := { traceId := tid, spanId := sid }
    name := "a\\b\"c\nd\re\tf"
    startUnixNano := 10
    endUnixNano := 20
    attributes := [
      ("esc", Otel.Value.string "x\\y\"z\nq\rr\tt"),
      ("arr", Otel.Value.array [Otel.Value.string "a\"b", Otel.Value.bytes [10]]) ]
    resource := { attributes := [("note", Otel.Value.string "line\nnext")] } }

private def richLog : Otel.LogRecord :=
  { timeUnixNano := 1700000001000000000
    observedTimeUnixNano := 1700000001000000123
    severityNumber := 17
    severityText := "ERROR"
    body := Otel.Value.string "log body"
    attributes := [
      ("str", Otel.Value.string "hi"),
      ("bool", Otel.Value.bool false),
      ("int", Otel.Value.int (-3)),
      ("double", Otel.Value.double 0.5),
      ("bin", Otel.Value.bytes [10, 255]) ]
    spanContext := some
      { traceId := logTid, spanId := logSid, flags := 3, traceState := "vendor=abc" }
    resource := { attributes := [("service.name", Otel.Value.string "checkout")] }
    scope := { name := "demo.logger", version := "1.2.3" } }

private def plainLog : Otel.LogRecord :=
  { timeUnixNano := 1700000002000000000
    observedTimeUnixNano := 1700000002000000001
    severityNumber := 9
    severityText := "INFO"
    body := Otel.Value.kvlist [("msg", Otel.Value.string "failed"), ("code", Otel.Value.int 500)] }

private def sumData : Otel.SumData :=
  { name := "requests"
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
    scope := { name := "demo.meter", version := "1.2.3" } }

private def gaugeData : Otel.GaugeData :=
  { name := "temperature"
    points := [
      { timeUnixNano := 1700000004000000000
        startUnixNano := 1700000003000000000
        value := .double 2.5
        attributes := [("room", Otel.Value.string "a")] }
    ]
    description := "gauge"
    unit := "C"
    resource := { attributes := [("service.name", Otel.Value.string "checkout")] }
    scope := { name := "demo.meter", version := "1.2.3" } }

private def histData : Otel.HistogramData :=
  { name := "latency"
    points := [
      { timeUnixNano := 1700000005000000000
        startUnixNano := 1700000004000000000
        count := 5
        explicitBounds := [10.5, 100.25]
        bucketCounts := [1, 2, 2]
        attributes := [("route", Otel.Value.string "/checkout")]
        sum := some 123.5
        min := some 0.5
        max := some 50.25 },
      { timeUnixNano := 1700000005000000001
        startUnixNano := 1700000004000000001
        count := 3
        explicitBounds := [10.5]
        bucketCounts := [3]
        attributes := [] }
    ]
    description := "request latency"
    unit := "ms"
    temporality := .cumulative
    resource := { attributes := [("service.name", Otel.Value.string "checkout")] }
    scope := { name := "demo.meter", version := "1.2.3" } }

private def sumMetric : Otel.MetricData := .sum sumData
private def gaugeMetric : Otel.MetricData := .gauge gaugeData
private def histMetric : Otel.MetricData := .histogram histData

private def flatTraceGolden : String :=
  "{\"signal\":\"trace\",\"timestamp_unix_nano\":\"1700000000000000000\",\"name\":\"GET /cart\",\"trace_id\":\"0102030405060708090a0b0c0d0e0f10\",\"span_id\":\"0001020304050607\",\"parent_span_id\":\"00000000000000aa\",\"start_unix_nano\":\"1700000000000000000\",\"end_unix_nano\":\"1700000000000000999\",\"kind\":\"server\",\"status_code\":\"error\",\"status_message\":\"failed\",\"events\":[{\"name\":\"evt\",\"time_unix_nano\":\"1700000000000000100\",\"attributes\":{\"attempt\":\"1\"}}],\"links\":[{\"trace_id\":\"1112131415161718191a1b1c1d1e1f20\",\"span_id\":\"2122232425262728\",\"flags\":3,\"trace_state\":\"vendor=abc\",\"attributes\":{\"rel\":\"follows\"}}],\"resource\":{\"service.name\":\"checkout\",\"env\":\"prod\"},\"scope\":{\"name\":\"demo.tracer\",\"version\":\"1.2.3\"},\"attributes\":{\"str\":\"hi there\",\"bool\":\"true\",\"neg\":\"-7\",\"dbl\":\"1.500000\",\"nan\":\"NaN\",\"inf\":\"Infinity\",\"ninf\":\"-Infinity\",\"bin\":\"0102ff\",\"arr\":\"[\\\"a\\\",2,true,\\\"0102\\\"]\",\"kv\":\"{\\\"k\\\":\\\"v\\\",\\\"n\\\":3}\",\"dup\":\"first\",\"dup\":\"second\"}}"

private def flatPlainSpanGolden : String :=
  "{\"signal\":\"trace\",\"timestamp_unix_nano\":\"5\",\"name\":\"plain\",\"trace_id\":\"0102030405060708090a0b0c0d0e0f10\",\"span_id\":\"0001020304050607\",\"start_unix_nano\":\"5\",\"end_unix_nano\":\"6\",\"kind\":\"internal\",\"status_code\":\"unset\",\"status_message\":\"\",\"events\":[],\"links\":[],\"resource\":{},\"scope\":{\"name\":\"\",\"version\":\"\"},\"attributes\":{}}"

private def flatLogGolden : String :=
  "{\"signal\":\"log\",\"timestamp_unix_nano\":\"1700000001000000000\",\"time_unix_nano\":\"1700000001000000000\",\"observed_time_unix_nano\":\"1700000001000000123\",\"severity_number\":17,\"severity_text\":\"ERROR\",\"body\":\"log body\",\"trace_id\":\"01010101010101010202020202020202\",\"span_id\":\"0303030303030303\",\"flags\":3,\"resource\":{\"service.name\":\"checkout\"},\"scope\":{\"name\":\"demo.logger\",\"version\":\"1.2.3\"},\"attributes\":{\"str\":\"hi\",\"bool\":\"false\",\"int\":\"-3\",\"double\":\"0.500000\",\"bin\":\"0aff\"}}"

private def flatPlainLogGolden : String :=
  "{\"signal\":\"log\",\"timestamp_unix_nano\":\"1700000002000000000\",\"time_unix_nano\":\"1700000002000000000\",\"observed_time_unix_nano\":\"1700000002000000001\",\"severity_number\":9,\"severity_text\":\"INFO\",\"body\":\"{\\\"msg\\\":\\\"failed\\\",\\\"code\\\":500}\",\"resource\":{},\"scope\":{\"name\":\"\",\"version\":\"\"},\"attributes\":{}}"

private def flatSumP0Golden : String :=
  "{\"signal\":\"metric\",\"metric_kind\":\"sum\",\"name\":\"requests\",\"description\":\"request count\",\"unit\":\"1\",\"timestamp_unix_nano\":\"1700000003000000000\",\"start_unix_nano\":\"1700000002000000000\",\"time_unix_nano\":\"1700000003000000000\",\"attributes\":{\"route\":\"/checkout\"},\"value\":\"42\",\"temporality\":\"delta\",\"monotonic\":false,\"resource\":{\"service.name\":\"checkout\"},\"scope\":{\"name\":\"demo.meter\",\"version\":\"1.2.3\"}}"

private def flatSumP1Golden : String :=
  "{\"signal\":\"metric\",\"metric_kind\":\"sum\",\"name\":\"requests\",\"description\":\"request count\",\"unit\":\"1\",\"timestamp_unix_nano\":\"1700000003000000001\",\"start_unix_nano\":\"0\",\"time_unix_nano\":\"1700000003000000001\",\"attributes\":{},\"value\":1.500000,\"temporality\":\"delta\",\"monotonic\":false,\"resource\":{\"service.name\":\"checkout\"},\"scope\":{\"name\":\"demo.meter\",\"version\":\"1.2.3\"}}"

private def flatGaugeGolden : String :=
  "{\"signal\":\"metric\",\"metric_kind\":\"gauge\",\"name\":\"temperature\",\"description\":\"gauge\",\"unit\":\"C\",\"timestamp_unix_nano\":\"1700000004000000000\",\"start_unix_nano\":\"1700000003000000000\",\"time_unix_nano\":\"1700000004000000000\",\"attributes\":{\"room\":\"a\"},\"value\":2.500000,\"resource\":{\"service.name\":\"checkout\"},\"scope\":{\"name\":\"demo.meter\",\"version\":\"1.2.3\"}}"

private def flatHistP0Golden : String :=
  "{\"signal\":\"metric\",\"metric_kind\":\"histogram\",\"name\":\"latency\",\"description\":\"request latency\",\"unit\":\"ms\",\"timestamp_unix_nano\":\"1700000005000000000\",\"start_unix_nano\":\"1700000004000000000\",\"time_unix_nano\":\"1700000005000000000\",\"attributes\":{\"route\":\"/checkout\"},\"count\":\"5\",\"bucket_counts\":[\"1\",\"2\",\"2\"],\"explicit_bounds\":[10.500000,100.250000],\"sum\":123.500000,\"min\":0.500000,\"max\":50.250000,\"temporality\":\"cumulative\",\"resource\":{\"service.name\":\"checkout\"},\"scope\":{\"name\":\"demo.meter\",\"version\":\"1.2.3\"}}"

private def flatHistP1Golden : String :=
  "{\"signal\":\"metric\",\"metric_kind\":\"histogram\",\"name\":\"latency\",\"description\":\"request latency\",\"unit\":\"ms\",\"timestamp_unix_nano\":\"1700000005000000001\",\"start_unix_nano\":\"1700000004000000001\",\"time_unix_nano\":\"1700000005000000001\",\"attributes\":{},\"count\":\"3\",\"bucket_counts\":[\"3\"],\"explicit_bounds\":[10.500000],\"temporality\":\"cumulative\",\"resource\":{\"service.name\":\"checkout\"},\"scope\":{\"name\":\"demo.meter\",\"version\":\"1.2.3\"}}"

private def prettyTraceGolden : String :=
  "signal=trace timestamp_unix_nano=1700000000000000000 name=\"GET /cart\" trace_id=0102030405060708090a0b0c0d0e0f10 span_id=0001020304050607 parent_span_id=00000000000000aa start_unix_nano=1700000000000000000 end_unix_nano=1700000000000000999 kind=server status_code=error status_message=\"failed\" resource=[service.name=\"checkout\",env=\"prod\"] scope_name=\"demo.tracer\" scope_version=\"1.2.3\" attributes=[str=\"hi there\",bool=true,neg=-7,dbl=1.500000,nan=NaN,inf=Infinity,ninf=-Infinity,bin=\"0102ff\",arr=[\"a\",2,true,\"0102\"],kv={k=\"v\",n=3},dup=\"first\",dup=\"second\"] events=[name=\"evt\",time_unix_nano=1700000000000000100,attributes=[attempt=1]] links=[trace_id=1112131415161718191a1b1c1d1e1f20,span_id=2122232425262728,flags=3,trace_state=\"vendor=abc\",attributes=[rel=\"follows\"]]"

private def prettyEscapedGolden : String :=
  "signal=trace timestamp_unix_nano=10 name=\"a\\\\b\\\"c\\nd\\re\\tf\" trace_id=0102030405060708090a0b0c0d0e0f10 span_id=0001020304050607 start_unix_nano=10 end_unix_nano=20 kind=internal status_code=unset status_message=\"\" resource=[note=\"line\\nnext\"] scope_name=\"\" scope_version=\"\" attributes=[esc=\"x\\\\y\\\"z\\nq\\rr\\tt\",arr=[\"a\\\"b\",\"0a\"]] events=[] links=[]"
private def cn4Span : Otel.SpanData :=
  { ctx := { traceId := tid, spanId := sid }
    name := "two-each"
    startUnixNano := 30
    endUnixNano := 40
    events := [
      { name := "e1"
        timeUnixNano := 31
        attributes := [("a", Otel.Value.int 1)] },
      { name := "e2"
        timeUnixNano := 32
        attributes := [] } ]
    links := [
      { traceId := linkTid
        spanId := linkSid
        flags := 1
        traceState := "s1"
        attributes := [("rel", Otel.Value.string "first")] },
      { traceId := tid
        spanId := parentId
        flags := 0
        traceState := ""
        attributes := [] } ] }

private def prettyCn4Golden : String :=
  "signal=trace timestamp_unix_nano=30 name=\"two-each\" trace_id=0102030405060708090a0b0c0d0e0f10 span_id=0001020304050607 start_unix_nano=30 end_unix_nano=40 kind=internal status_code=unset status_message=\"\" resource=[] scope_name=\"\" scope_version=\"\" attributes=[] events=[name=\"e1\",time_unix_nano=31,attributes=[a=1]|name=\"e2\",time_unix_nano=32,attributes=[]] links=[trace_id=1112131415161718191a1b1c1d1e1f20,span_id=2122232425262728,flags=1,trace_state=\"s1\",attributes=[rel=\"first\"]|trace_id=0102030405060708090a0b0c0d0e0f10,span_id=00000000000000aa,flags=0,trace_state=\"\",attributes=[]]"

private def prettyRichLogGolden : String :=
  "signal=log timestamp_unix_nano=1700000001000000000 time_unix_nano=1700000001000000000 observed_time_unix_nano=1700000001000000123 severity_number=17 severity_text=\"ERROR\" body=\"log body\" trace_id=01010101010101010202020202020202 span_id=0303030303030303 flags=3 resource=[service.name=\"checkout\"] scope_name=\"demo.logger\" scope_version=\"1.2.3\" attributes=[str=\"hi\",bool=false,int=-3,double=0.500000,bin=\"0aff\"]"

private def prettyPlainLogGolden : String :=
  "signal=log timestamp_unix_nano=1700000002000000000 time_unix_nano=1700000002000000000 observed_time_unix_nano=1700000002000000001 severity_number=9 severity_text=\"INFO\" body={msg=\"failed\",code=500} resource=[] scope_name=\"\" scope_version=\"\" attributes=[]"

private def prettySumP0Golden : String :=
  "signal=metric metric_kind=sum name=\"requests\" description=\"request count\" unit=\"1\" timestamp_unix_nano=1700000003000000000 start_unix_nano=1700000002000000000 time_unix_nano=1700000003000000000 attributes=[route=\"/checkout\"] value=42 temporality=delta monotonic=false resource=[service.name=\"checkout\"] scope_name=\"demo.meter\" scope_version=\"1.2.3\""

private def prettySumP1Golden : String :=
  "signal=metric metric_kind=sum name=\"requests\" description=\"request count\" unit=\"1\" timestamp_unix_nano=1700000003000000001 start_unix_nano=0 time_unix_nano=1700000003000000001 attributes=[] value=1.500000 temporality=delta monotonic=false resource=[service.name=\"checkout\"] scope_name=\"demo.meter\" scope_version=\"1.2.3\""

private def prettyGaugeGolden : String :=
  "signal=metric metric_kind=gauge name=\"temperature\" description=\"gauge\" unit=\"C\" timestamp_unix_nano=1700000004000000000 start_unix_nano=1700000003000000000 time_unix_nano=1700000004000000000 attributes=[room=\"a\"] value=2.500000 resource=[service.name=\"checkout\"] scope_name=\"demo.meter\" scope_version=\"1.2.3\""

private def prettyHistP0Golden : String :=
  "signal=metric metric_kind=histogram name=\"latency\" description=\"request latency\" unit=\"ms\" timestamp_unix_nano=1700000005000000000 start_unix_nano=1700000004000000000 time_unix_nano=1700000005000000000 attributes=[route=\"/checkout\"] count=5 bucket_counts=[1,2,2] explicit_bounds=[10.500000,100.250000] sum=123.500000 min=0.500000 max=50.250000 temporality=cumulative resource=[service.name=\"checkout\"] scope_name=\"demo.meter\" scope_version=\"1.2.3\""

private def prettyHistP1Golden : String :=
  "signal=metric metric_kind=histogram name=\"latency\" description=\"request latency\" unit=\"ms\" timestamp_unix_nano=1700000005000000001 start_unix_nano=1700000004000000001 time_unix_nano=1700000005000000001 attributes=[] count=3 bucket_counts=[3] explicit_bounds=[10.500000] temporality=cumulative resource=[service.name=\"checkout\"] scope_name=\"demo.meter\" scope_version=\"1.2.3\""

private def formatConfig (format : Otel.ConsoleFormat) : Otel.Config :=
  { console := { format := format } }

private def captureExport {α : Type} (mkExporter : (String → IO Unit) → Otel.Exporter α)
    (records : List α) : IO (Except Otel.ExportError Unit × List String) := do
  let writes ← IO.mkRef ([] : List String)
  let exporter := mkExporter (fun s => writes.modify (· ++ [s]))
  let result ← exporter.export records
  pure (result, ← writes.get)

private def errText (e : Otel.ExportError) : String :=
  s!"{e.operation}: {e.message} ({e.details})"

private def checkExportOk (h : Harness) (label : String)
    (r : Except Otel.ExportError Unit) : IO Unit :=
  match r with
  | Except.ok () => check h label true
  | Except.error e => check h label false (errText e)

private def checkCn1 (h : Harness) : IO Unit := do
  let rows := Otel.Export.Flat.traceRows [richSpan]
  checkEq h "CN1 rich span renders one row" rows.length 1
  match rows with
  | [row] =>
      checkEq h "CN1 rich trace row golden" row flatTraceGolden
      match parseObj? row with
      | none => check h "CN1 rich trace row parses as JSON" false "parse failed"
      | some j =>
          checkEq h "CN1 trace_id binds to fixture trace id"
            (fieldStr? j "trace_id") (some tid.toHex)
          checkEq h "CN1 span_id binds to fixture span id"
            (fieldStr? j "span_id") (some sid.toHex)
          checkEq h "CN1 parent_span_id binds to fixture parent id"
            (fieldStr? j "parent_span_id") (some parentId.toHex)
          checkEq h "CN1 attributes neg value binds to fixture int"
            (nestedStr? j ["attributes", "neg"]) (some "-7")
          checkEq h "CN1 attributes nan value binds to fixture double"
            (nestedStr? j ["attributes", "nan"]) (some "NaN")
          checkEq h "CN1 attributes bytes value binds to fixture bytes"
            (nestedStr? j ["attributes", "bin"]) (some "0102ff")
          checkEq h "CN1 event name binds to fixture event"
            (((jObj? j "events").bind jArr?).bind
              (fun es => es[0]?.bind (fun e => fieldStr? e "name")))
            (some "evt")
          checkEq h "CN1 link trace_id binds to fixture link"
            (((jObj? j "links").bind jArr?).bind
              (fun ls => ls[0]?.bind (fun l => fieldStr? l "trace_id")))
            (some linkTid.toHex)
  | _ => pure ()
  let plainRows := Otel.Export.Flat.traceRows [plainSpan]
  checkEq h "CN1 parentless span golden" plainRows [flatPlainSpanGolden]
  match plainRows with
  | [row] =>
      match parseObj? row with
      | some j =>
          checkEq h "CN1 parent_span_id absent when no parent" (jObj? j "parent_span_id").isNone true
      | none => check h "CN1 parentless row parses as JSON" false "parse failed"
  | _ => pure ()

private def checkCn2 (h : Harness) : IO Unit := do
  let rows := Otel.Export.Flat.logRows [richLog]
  checkEq h "CN2 rich log renders one row" rows.length 1
  match rows with
  | [row] =>
      checkEq h "CN2 rich log row golden" row flatLogGolden
      match parseObj? row with
      | none => check h "CN2 rich log row parses as JSON" false "parse failed"
      | some j =>
          checkEq h "CN2 log time binds to fixture"
            (fieldStr? j "time_unix_nano") (some "1700000001000000000")
          match jObj? j "severity_number" with
          | some v =>
              match v.getInt? with
              | .ok n => checkEq h "CN2 log severity_number binds to fixture" n 17
              | .error _ => check h "CN2 log severity_number binds to fixture" false "not an integer"
          | none => check h "CN2 log severity_number binds to fixture" false "missing"
          checkEq h "CN2 log trace_id binds to span context"
            (fieldStr? j "trace_id") (some logTid.toHex)
          checkEq h "CN2 log span_id binds to span context"
            (fieldStr? j "span_id") (some logSid.toHex)
          checkEq h "CN2 log body binds to fixture"
            (fieldStr? j "body") (some "log body")
          checkEq h "CN2 log attribute double binds to fixture"
            (nestedStr? j ["attributes", "double"]) (some "0.500000")
  | _ => pure ()
  let plainRows := Otel.Export.Flat.logRows [plainLog]
  checkEq h "CN2 plain log row golden" plainRows [flatPlainLogGolden]
  match plainRows with
  | [row] =>
      match parseObj? row with
      | some j =>
          checkEq h "CN2 trace_id absent without span context" (jObj? j "trace_id").isNone true
          checkEq h "CN2 span_id absent without span context" (jObj? j "span_id").isNone true
          checkEq h "CN2 flags absent without span context" (jObj? j "flags").isNone true
          checkEq h "CN2 non-string body binds to canonical value text"
            (fieldStr? j "body") (some "{\"msg\":\"failed\",\"code\":500}")
      | none => check h "CN2 plain log row parses as JSON" false "parse failed"
  | _ => pure ()

private def checkCn3 (h : Harness) : IO Unit := do
  let sumRows := Otel.Export.Flat.metricRows [sumMetric]
  checkEq h "CN3 sum expands to one row per point" sumRows.length 2
  checkEq h "CN3 sum rows golden" sumRows [flatSumP0Golden, flatSumP1Golden]
  let gaugeRows := Otel.Export.Flat.metricRows [gaugeMetric]
  checkEq h "CN3 gauge renders one row" gaugeRows [flatGaugeGolden]
  let histRows := Otel.Export.Flat.metricRows [histMetric]
  checkEq h "CN3 histogram expands to one row per point" histRows.length 2
  checkEq h "CN3 histogram rows golden" histRows [flatHistP0Golden, flatHistP1Golden]
  checkEq h "CN3 metric with no points produces no rows"
    (Otel.Export.Flat.metricRows [.sum { name := "empty", points := [] }]) ([] : List String)
  match sumRows with
  | [row0, row1] =>
      match parseObj? row0, parseObj? row1 with
      | some j0, some j1 =>
          checkEq h "CN3 int sum point value binds to fixture"
            (nestedStr? j0 ["value"]) (some "42")
          checkEq h "CN3 sum temporality binds to fixture"
            (fieldStr? j0 "temporality") (some "delta")
          match jObj? j0 "monotonic" with
          | some (.bool b) => checkEq h "CN3 sum monotonic binds to fixture" b false
          | _ => check h "CN3 sum monotonic binds to fixture" false "not a boolean"
          match jObj? j1 "value" with
          | some (.num _) => check h "CN3 double sum point value is a JSON number" true
          | _ => check h "CN3 double sum point value is a JSON number" false "not a number"
      | _, _ => check h "CN3 sum rows parse as JSON" false "parse failed"
  | _ => pure ()
  match gaugeRows with
  | [row] =>
      match parseObj? row with
      | some j =>
          checkEq h "CN3 gauge metric_kind binds to fixture"
            (fieldStr? j "metric_kind") (some "gauge")
          checkEq h "CN3 gauge name binds to fixture"
            (fieldStr? j "name") (some "temperature")
          match jObj? j "value" with
          | some (.num _) => check h "CN3 gauge value is a JSON number" true
          | _ => check h "CN3 gauge value is a JSON number" false "not a number"
      | none => check h "CN3 gauge row parses as JSON" false "parse failed"
  | _ => pure ()
  match histRows with
  | [row0, row1] =>
      match parseObj? row0, parseObj? row1 with
      | some j0, some j1 =>
          checkEq h "CN3 histogram point 0 metric_kind binds to fixture"
            (fieldStr? j0 "metric_kind") (some "histogram")
          checkEq h "CN3 histogram point 0 name binds to fixture"
            (fieldStr? j0 "name") (some "latency")
          checkEq h "CN3 histogram point 0 count binds to fixture"
            (fieldStr? j0 "count") (some "5")
          checkEq h "CN3 histogram point 0 bucket_counts bind to fixture"
            (((jObj? j0 "bucket_counts").bind jArr?).bind (fun arr => arr.mapM jStr?))
            (some ["1", "2", "2"])
          check h "CN3 histogram point 0 explicit_bounds match fixture length"
            (((jObj? j0 "explicit_bounds").bind jArr?).map List.length == some 2)
            "bounds were missing or wrong length"
          check h "CN3 histogram point 0 explicit_bounds are JSON numbers"
            (match (jObj? j0 "explicit_bounds").bind jArr? with
             | some arr => arr.all (fun v => match v with | .num _ => true | _ => false)
             | none => false)
            "explicit_bounds were missing or non-numeric"
          check h "CN3 histogram point 0 sum is present" ((jObj? j0 "sum").isSome)
          check h "CN3 histogram point 0 min is present" ((jObj? j0 "min").isSome)
          check h "CN3 histogram point 0 max is present" ((jObj? j0 "max").isSome)
          checkEq h "CN3 histogram point 1 metric_kind binds to fixture"
            (fieldStr? j1 "metric_kind") (some "histogram")
          checkEq h "CN3 histogram point 1 name binds to fixture"
            (fieldStr? j1 "name") (some "latency")
          checkEq h "CN3 histogram point 1 count binds to fixture"
            (fieldStr? j1 "count") (some "3")
          checkEq h "CN3 histogram point 1 bucket_counts bind to fixture"
            (((jObj? j1 "bucket_counts").bind jArr?).bind (fun arr => arr.mapM jStr?))
            (some ["3"])
          check h "CN3 histogram point 1 explicit_bounds match fixture length"
            (((jObj? j1 "explicit_bounds").bind jArr?).map List.length == some 1)
            "bounds were missing or wrong length"
          check h "CN3 histogram point 1 explicit_bounds are JSON numbers"
            (match (jObj? j1 "explicit_bounds").bind jArr? with
             | some arr => arr.all (fun v => match v with | .num _ => true | _ => false)
             | none => false)
            "explicit_bounds were missing or non-numeric"
          check h "CN3 histogram point 1 sum is absent" ((jObj? j1 "sum").isNone)
          check h "CN3 histogram point 1 min is absent" ((jObj? j1 "min").isNone)
          check h "CN3 histogram point 1 max is absent" ((jObj? j1 "max").isNone)
      | _, _ => check h "CN3 histogram rows parse as JSON" false "parse failed"
  | _ => pure ()

private def checkCn4 (h : Harness) : IO Unit := do
  let cfg := formatConfig .pretty
  let traceResult ← captureExport
    (fun write => Otel.Export.Console.tracesExporter cfg write)
    [richSpan, escapedSpan]
  match traceResult.1 with
  | Except.error e => check h "CN4 pretty trace export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN4 pretty traces emit one write per record"
    traceResult.2.length 2
  checkEq h "CN4 pretty trace golden"
    traceResult.2 [prettyTraceGolden ++ "\n", prettyEscapedGolden ++ "\n"]
  let multiEventResult ← captureExport
    (fun write => Otel.Export.Console.tracesExporter cfg write) [cn4Span]
  match multiEventResult.1 with
  | Except.error e =>
      check h "CN4 pretty trace multi-event export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN4 pretty trace multiple events and links use pipe separators"
    multiEventResult.2 [prettyCn4Golden ++ "\n"]
  let traceExporter := Otel.Export.Console.tracesExporter cfg (fun _ => pure ())
  checkEq h "CN4 pretty traces exporter name" traceExporter.name "console-pretty"
  let emptyTrace ← captureExport
    (fun write => Otel.Export.Console.tracesExporter cfg write) ([] : List Otel.SpanData)
  checkEq h "CN4 pretty traces empty batch writes nothing" emptyTrace.2 ([] : List String)
  checkExportOk h "CN4 pretty traces empty batch returns ok" emptyTrace.1
  let logResult ← captureExport
    (fun write => Otel.Export.Console.logsExporter cfg write)
    [richLog, plainLog]
  match logResult.1 with
  | Except.error e => check h "CN4 pretty log export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN4 pretty logs emit one write per record" logResult.2.length 2
  checkEq h "CN4 pretty log golden"
    logResult.2 [prettyRichLogGolden ++ "\n", prettyPlainLogGolden ++ "\n"]
  checkEq h "CN4 pretty logs exporter name"
    (Otel.Export.Console.logsExporter cfg (fun _ => pure ())).name "console-pretty"
  let emptyLog ← captureExport
    (fun write => Otel.Export.Console.logsExporter cfg write) ([] : List Otel.LogRecord)
  checkEq h "CN4 pretty logs empty batch writes nothing" emptyLog.2 ([] : List String)
  checkExportOk h "CN4 pretty logs empty batch returns ok" emptyLog.1
  let metricResult ← captureExport
    (fun write => Otel.Export.Console.metricsExporter cfg write)
    [sumMetric, gaugeMetric, histMetric]
  match metricResult.1 with
  | Except.error e => check h "CN4 pretty metric export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN4 pretty metrics emit one write per point"
    metricResult.2.length 5
  checkEq h "CN4 pretty metric golden"
    metricResult.2 [
      prettySumP0Golden ++ "\n",
      prettySumP1Golden ++ "\n",
      prettyGaugeGolden ++ "\n",
      prettyHistP0Golden ++ "\n",
      prettyHistP1Golden ++ "\n" ]
  checkEq h "CN4 pretty metrics exporter name"
    (Otel.Export.Console.metricsExporter cfg (fun _ => pure ())).name "console-pretty"
  let emptyMetric ← captureExport
    (fun write => Otel.Export.Console.metricsExporter cfg write) ([] : List Otel.MetricData)
  checkEq h "CN4 pretty metrics empty batch writes nothing" emptyMetric.2 ([] : List String)
  checkExportOk h "CN4 pretty metrics empty batch returns ok" emptyMetric.1

private def checkCn5 (h : Harness) : IO Unit := do
  let cfg := formatConfig .otlp
  let traceResult ← captureExport
    (fun write => Otel.Export.Console.tracesExporter cfg write) [richSpan]
  match traceResult.1 with
  | Except.error e => check h "CN5 otlp trace export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN5 otlp traces write one payload"
    traceResult.2 [Otel.Otlp.encodeTraces [richSpan] ++ "\n"]
  checkEq h "CN5 otlp traces exporter name"
    (Otel.Export.Console.tracesExporter cfg (fun _ => pure ())).name "console-otlp"
  let emptyTrace ← captureExport
    (fun write => Otel.Export.Console.tracesExporter cfg write) ([] : List Otel.SpanData)
  checkEq h "CN5 otlp traces empty batch writes nothing" emptyTrace.2 ([] : List String)
  checkExportOk h "CN5 otlp traces empty batch returns ok" emptyTrace.1
  let logResult ← captureExport
    (fun write => Otel.Export.Console.logsExporter cfg write) [richLog, plainLog]
  match logResult.1 with
  | Except.error e => check h "CN5 otlp log export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN5 otlp logs write one payload"
    logResult.2 [Otel.Otlp.encodeLogs [richLog, plainLog] ++ "\n"]
  checkEq h "CN5 otlp logs exporter name"
    (Otel.Export.Console.logsExporter cfg (fun _ => pure ())).name "console-otlp"
  let emptyLog ← captureExport
    (fun write => Otel.Export.Console.logsExporter cfg write) ([] : List Otel.LogRecord)
  checkEq h "CN5 otlp logs empty batch writes nothing" emptyLog.2 ([] : List String)
  checkExportOk h "CN5 otlp logs empty batch returns ok" emptyLog.1
  let metricResult ← captureExport
    (fun write => Otel.Export.Console.metricsExporter cfg write)
    [sumMetric, gaugeMetric, histMetric]
  match metricResult.1 with
  | Except.error e => check h "CN5 otlp metric export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN5 otlp metrics write one payload"
    metricResult.2 [Otel.Otlp.encodeMetrics [sumMetric, gaugeMetric, histMetric] ++ "\n"]
  checkEq h "CN5 otlp metrics exporter name"
    (Otel.Export.Console.metricsExporter cfg (fun _ => pure ())).name "console-otlp"
  let emptyMetric ← captureExport
    (fun write => Otel.Export.Console.metricsExporter cfg write) ([] : List Otel.MetricData)
  checkEq h "CN5 otlp metrics empty batch writes nothing" emptyMetric.2 ([] : List String)
  checkExportOk h "CN5 otlp metrics empty batch returns ok" emptyMetric.1

private def checkCn6 (h : Harness) : IO Unit := do
  let cfg := formatConfig .flat
  let traceResult ← captureExport
    (fun write => Otel.Export.Console.tracesExporter cfg write) [richSpan, plainSpan]
  match traceResult.1 with
  | Except.error e => check h "CN6 flat trace export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN6 flat traces emit one write per row"
    traceResult.2 [flatTraceGolden ++ "\n", flatPlainSpanGolden ++ "\n"]
  checkEq h "CN6 flat traces exporter name"
    (Otel.Export.Console.tracesExporter cfg (fun _ => pure ())).name "console-flat"
  let emptyTrace ← captureExport
    (fun write => Otel.Export.Console.tracesExporter cfg write) ([] : List Otel.SpanData)
  checkEq h "CN6 flat traces empty batch writes nothing" emptyTrace.2 ([] : List String)
  checkExportOk h "CN6 flat traces empty batch returns ok" emptyTrace.1
  let logResult ← captureExport
    (fun write => Otel.Export.Console.logsExporter cfg write) [richLog, plainLog]
  match logResult.1 with
  | Except.error e => check h "CN6 flat log export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN6 flat logs emit one write per row"
    logResult.2 [flatLogGolden ++ "\n", flatPlainLogGolden ++ "\n"]
  checkEq h "CN6 flat logs exporter name"
    (Otel.Export.Console.logsExporter cfg (fun _ => pure ())).name "console-flat"
  let emptyLog ← captureExport
    (fun write => Otel.Export.Console.logsExporter cfg write) ([] : List Otel.LogRecord)
  checkEq h "CN6 flat logs empty batch writes nothing" emptyLog.2 ([] : List String)
  checkExportOk h "CN6 flat logs empty batch returns ok" emptyLog.1
  let metricResult ← captureExport
    (fun write => Otel.Export.Console.metricsExporter cfg write)
    [sumMetric, gaugeMetric, histMetric]
  match metricResult.1 with
  | Except.error e => check h "CN6 flat metric export succeeds" false (errText e)
  | Except.ok () => pure ()
  checkEq h "CN6 flat metrics emit one write per point"
    metricResult.2 [
      flatSumP0Golden ++ "\n",
      flatSumP1Golden ++ "\n",
      flatGaugeGolden ++ "\n",
      flatHistP0Golden ++ "\n",
      flatHistP1Golden ++ "\n" ]
  checkEq h "CN6 flat metrics exporter name"
    (Otel.Export.Console.metricsExporter cfg (fun _ => pure ())).name "console-flat"
  let emptyMetric ← captureExport
    (fun write => Otel.Export.Console.metricsExporter cfg write) ([] : List Otel.MetricData)
  checkEq h "CN6 flat metrics empty batch writes nothing" emptyMetric.2 ([] : List String)
  checkExportOk h "CN6 flat metrics empty batch returns ok" emptyMetric.1

private def checkCn7 (h : Harness) : IO Unit := do
  let throwing : String → IO Unit := fun _ => throw (IO.userError "sink failed")
  for format in [Otel.ConsoleFormat.pretty, .otlp, .flat] do
    let cfg := formatConfig format
    let formatName :=
      match format with
      | .pretty => "pretty"
      | .otlp => "otlp"
      | .flat => "flat"
    let traceResults ← (Otel.Export.Console.tracesExporter cfg throwing).export [richSpan]
    match traceResults with
    | Except.ok () =>
        check h s!"CN7 {formatName} traces sink failure surfaces" false "returned ok"
    | Except.error e =>
        checkEq h s!"CN7 {formatName} traces operation is export" e.operation "export"
        checkEq h s!"CN7 {formatName} traces status is none" e.status (none : Option Nat)
        check h s!"CN7 {formatName} traces message names console failure"
          (e.message.contains "console" && e.message.contains "failed")
          s!"message was '{e.message}'"
        check h s!"CN7 {formatName} traces details include sink error"
          (e.details.contains "sink failed") s!"details was '{e.details}'"
    let logResults ← (Otel.Export.Console.logsExporter cfg throwing).export [richLog]
    match logResults with
    | Except.ok () =>
        check h s!"CN7 {formatName} logs sink failure surfaces" false "returned ok"
    | Except.error e =>
        checkEq h s!"CN7 {formatName} logs operation is export" e.operation "export"
        checkEq h s!"CN7 {formatName} logs status is none" e.status (none : Option Nat)
        check h s!"CN7 {formatName} logs message names console failure"
          (e.message.contains "console" && e.message.contains "failed")
          s!"message was '{e.message}'"
        check h s!"CN7 {formatName} logs details include sink error"
          (e.details.contains "sink failed") s!"details was '{e.details}'"
    let metricResults ←
      (Otel.Export.Console.metricsExporter cfg throwing).export [sumMetric]
    match metricResults with
    | Except.ok () =>
        check h s!"CN7 {formatName} metrics sink failure surfaces" false "returned ok"
    | Except.error e =>
        checkEq h s!"CN7 {formatName} metrics operation is export" e.operation "export"
        checkEq h s!"CN7 {formatName} metrics status is none" e.status (none : Option Nat)
        check h s!"CN7 {formatName} metrics message names console failure"
          (e.message.contains "console" && e.message.contains "failed")
          s!"message was '{e.message}'"
        check h s!"CN7 {formatName} metrics details include sink error"
          (e.details.contains "sink failed") s!"details was '{e.details}'"

def checkConsole (h : Harness) : IO Unit := do
  checkCn1 h
  checkCn2 h
  checkCn3 h
  checkCn4 h
  checkCn5 h
  checkCn6 h
  checkCn7 h

end OtelTest
