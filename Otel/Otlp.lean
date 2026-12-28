module

public import Otel.Json
public import Otel.Data
public import Otel.Otlp.Protobuf

public section

namespace Otel.Otlp

private def b64Char (n : Nat) : Char :=
  if n < 26 then Char.ofNat (65 + n)
  else if n < 52 then Char.ofNat (71 + n)
  else if n < 62 then Char.ofNat (n - 4)
  else if n == 62 then '+'
  else '/'

private def base64Chars : List UInt8 → List Char
  | [] => []
  | a :: [] =>
    let a := a.toNat
    [b64Char (a >>> 2), b64Char ((a &&& 3) <<< 4), '=', '=']
  | a :: b :: [] =>
    let a := a.toNat
    let b := b.toNat
    [b64Char (a >>> 2), b64Char (((a &&& 3) <<< 4) ||| (b >>> 4)),
     b64Char ((b &&& 15) <<< 2), '=']
  | a :: b :: c :: rest =>
    let a := a.toNat
    let b := b.toNat
    let c := c.toNat
    b64Char (a >>> 2) ::
    b64Char (((a &&& 3) <<< 4) ||| (b >>> 4)) ::
    b64Char (((b &&& 15) <<< 2) ||| (c >>> 6)) ::
    b64Char (c &&& 63) :: base64Chars rest

/-- Standard padded RFC 4648 base64 using the `A-Za-z0-9+/` alphabet. -/
private def base64 (bytes : List UInt8) : String :=
  String.ofList (base64Chars bytes)

mutual
/-- Encode an OTLP `AnyValue` as a single-key object. -/
private def anyValue : Value → Json
  | .string s => .object [("stringValue", .string s)]
  | .bool b => .object [("boolValue", .bool b)]
  | .int i => .object [("intValue", .string (toString i))]
  | .double f => .object [("doubleValue", .float f)]
  | .array elems =>
    .object [("arrayValue", .object [("values", .array (anyValueList elems))])]
  | .kvlist entries =>
    .object [("kvlistValue", .object [("values", .array (kvlistEntries entries))])]
  | .bytes bs => .object [("bytesValue", .string (base64 bs))]

private def anyValueList : List Value → List Json
  | [] => []
  | x :: xs => anyValue x :: anyValueList xs

private def kvlistEntries : List (String × Value) → List Json
  | [] => []
  | (k, v) :: rest =>
    .object [("key", .string k), ("value", anyValue v)] :: kvlistEntries rest
end

/-- Encode attributes as `{key, value}` objects in input order, duplicates preserved. -/
private def attributesJson (attrs : Attributes) : Json :=
  .array (attrs.map (fun (k, v) =>
    .object [("key", .string k), ("value", anyValue v)]))

/-- Encode a resource envelope; an empty resource still carries `attributes`. -/
private def resourceJson (r : Resource) : Json :=
  .object [("attributes", attributesJson r.attributes)]

/-- Encode a scope envelope with name, version and attributes always present. -/
private def scopeJson (s : Scope) : Json :=
  .object [
    ("name", .string s.name),
    ("version", .string s.version),
    ("attributes", attributesJson s.attributes)
  ]

private def spanKindName : SpanKind → String
  | .internal => "SPAN_KIND_INTERNAL"
  | .server => "SPAN_KIND_SERVER"
  | .client => "SPAN_KIND_CLIENT"
  | .producer => "SPAN_KIND_PRODUCER"
  | .consumer => "SPAN_KIND_CONSUMER"

private def statusCodeName : StatusCode → String
  | .unset => "STATUS_CODE_UNSET"
  | .ok => "STATUS_CODE_OK"
  | .error => "STATUS_CODE_ERROR"

private def temporalityName : AggregationTemporality → String
  | .delta => "AGGREGATION_TEMPORALITY_DELTA"
  | .cumulative => "AGGREGATION_TEMPORALITY_CUMULATIVE"

private def eventJson (e : Event) : Json :=
  .object [
    ("timeUnixNano", .string (toString e.timeUnixNano)),
    ("name", .string e.name),
    ("attributes", attributesJson e.attributes)
  ]

private def linkJson (l : Link) : Json :=
  .object [
    ("traceId", .string l.traceId.toHex),
    ("spanId", .string l.spanId.toHex),
    ("traceState", .string l.traceState),
    ("flags", .int (Int.ofNat l.flags.toNat)),
    ("attributes", attributesJson l.attributes)
  ]

private def spanJson (s : SpanData) : Json :=
  let parentFields :=
    match s.parentSpanId with
    | some id => [("parentSpanId", .string id.toHex)]
    | none => []
  let fields :=
    [("traceId", .string s.ctx.traceId.toHex),
     ("spanId", .string s.ctx.spanId.toHex)] ++
    parentFields ++
    [("traceState", .string s.ctx.traceState),
     ("flags", .int (Int.ofNat s.ctx.flags.toNat)),
     ("name", .string s.name),
     ("kind", .string (spanKindName s.kind)),
     ("startTimeUnixNano", .string (toString s.startUnixNano)),
     ("endTimeUnixNano", .string (toString s.endUnixNano)),
     ("attributes", attributesJson s.attributes),
     ("events", .array (s.events.map eventJson)),
     ("links", .array (s.links.map linkJson)),
     ("status", .object [
       ("code", .string (statusCodeName s.status.code)),
       ("message", .string s.status.message)])]
  .object fields

private def logRecordJson (l : LogRecord) : Json :=
  let spanFields :=
    match l.spanContext with
    | some ctx =>
      [("traceId", .string ctx.traceId.toHex),
       ("spanId", .string ctx.spanId.toHex),
       ("flags", .int (Int.ofNat ctx.flags.toNat))]
    | none => []
  let fields :=
    [("timeUnixNano", .string (toString l.timeUnixNano)),
     ("observedTimeUnixNano", .string (toString l.observedTimeUnixNano)),
     ("severityNumber", .int (Int.ofNat l.severityNumber)),
     ("severityText", .string l.severityText),
     ("body", anyValue l.body),
     ("attributes", attributesJson l.attributes)] ++
    spanFields
  .object fields

private def addToScope {α : Type} (scopes : List (Scope × List α)) (scope : Scope) (item : α) :
    List (Scope × List α) :=
  match scopes with
  | [] => [(scope, [item])]
  | (s, items) :: rest =>
    if s == scope then (s, item :: items) :: rest
    else (s, items) :: addToScope rest scope item

private def addToResource {α : Type} (groups : List (Resource × List (Scope × List α)))
    (resource : Resource) (scope : Scope) (item : α) :
    List (Resource × List (Scope × List α)) :=
  match groups with
  | [] => [(resource, [(scope, [item])])]
  | (r, scopes) :: rest =>
    if r == resource then (r, addToScope scopes scope item) :: rest
    else (r, scopes) :: addToResource rest resource scope item

/-- Group records by resource then scope, preserving first-appearance order and record order. -/
private def groupRecords {α : Type} (items : List α) (resourceOf : α → Resource)
    (scopeOf : α → Scope) : List (Resource × List (Scope × List α)) :=
  let raw := items.foldl (fun acc item =>
    addToResource acc (resourceOf item) (scopeOf item) item) []
  raw.map (fun (r, scopes) =>
    (r, scopes.map (fun (s, xs) => (s, xs.reverse))))

/-- Encode spans as an OTLP/JSON `ExportTraceServiceRequest`. -/
def encodeTraces (spans : List SpanData) : String :=
  let groups := groupRecords spans (fun s => s.resource) (fun s => s.scope)
  let resourceSpans := groups.map (fun (r, scopes) =>
    .object [
      ("resource", resourceJson r),
      ("scopeSpans", .array (scopes.map (fun (sc, items) =>
        .object [
          ("scope", scopeJson sc),
          ("spans", .array (items.map spanJson))
        ])))
    ])
  Json.render (.object [("resourceSpans", .array resourceSpans)])

/-- Encode log records as an OTLP/JSON `ExportLogsServiceRequest`. -/
def encodeLogs (logs : List LogRecord) : String :=
  let groups := groupRecords logs (fun l => l.resource) (fun l => l.scope)
  let resourceLogs := groups.map (fun (r, scopes) =>
    .object [
      ("resource", resourceJson r),
      ("scopeLogs", .array (scopes.map (fun (sc, items) =>
        .object [
          ("scope", scopeJson sc),
          ("logRecords", .array (items.map logRecordJson))
        ])))
    ])
  Json.render (.object [("resourceLogs", .array resourceLogs)])

private def numberPointJson (p : NumberPoint) : Json :=
  let valueField :=
    match p.value with
    | .int i => ("asInt", .string (toString i))
    | .double f => ("asDouble", .float f)
  .object [
    ("attributes", attributesJson p.attributes),
    ("startTimeUnixNano", .string (toString p.startUnixNano)),
    ("timeUnixNano", .string (toString p.timeUnixNano)),
    valueField
  ]

private def histogramPointJson (p : HistogramPoint) : Json :=
  let sumFields :=
    match p.sum with
    | some f => [("sum", .float f)]
    | none => []
  let minFields :=
    match p.min with
    | some f => [("min", .float f)]
    | none => []
  let maxFields :=
    match p.max with
    | some f => [("max", .float f)]
    | none => []
  let fields :=
    [("attributes", attributesJson p.attributes),
     ("startTimeUnixNano", .string (toString p.startUnixNano)),
     ("timeUnixNano", .string (toString p.timeUnixNano)),
     ("count", .string (toString p.count))] ++
    sumFields ++
    [("bucketCounts", .array (p.bucketCounts.map (fun n => .string (toString n)))),
     ("explicitBounds", .array (p.explicitBounds.map (fun f => .float f)))] ++
    minFields ++
    maxFields
  .object fields

private def metricJson : MetricData → Json
  | .sum d =>
    .object [
      ("name", .string d.name),
      ("description", .string d.description),
      ("unit", .string d.unit),
      ("sum", .object [
        ("dataPoints", .array (d.points.map numberPointJson)),
        ("aggregationTemporality", .string (temporalityName d.temporality)),
        ("isMonotonic", .bool d.monotonic)])]
  | .gauge d =>
    .object [
      ("name", .string d.name),
      ("description", .string d.description),
      ("unit", .string d.unit),
      ("gauge", .object [
        ("dataPoints", .array (d.points.map numberPointJson))])]
  | .histogram d =>
    .object [
      ("name", .string d.name),
      ("description", .string d.description),
      ("unit", .string d.unit),
      ("histogram", .object [
        ("dataPoints", .array (d.points.map histogramPointJson)),
        ("aggregationTemporality", .string (temporalityName d.temporality))])]

private def metricResource : MetricData → Resource
  | .sum d => d.resource
  | .gauge d => d.resource
  | .histogram d => d.resource

private def metricScope : MetricData → Scope
  | .sum d => d.scope
  | .gauge d => d.scope
  | .histogram d => d.scope

/-- Encode metrics as an OTLP/JSON `ExportMetricsServiceRequest`. -/
def encodeMetrics (metrics : List MetricData) : String :=
  let groups := groupRecords metrics metricResource metricScope
  let resourceMetrics := groups.map (fun (r, scopes) =>
    .object [
      ("resource", resourceJson r),
      ("scopeMetrics", .array (scopes.map (fun (sc, items) =>
        .object [
          ("scope", scopeJson sc),
          ("metrics", .array (items.map metricJson))
        ])))
    ])
  Json.render (.object [("resourceMetrics", .array resourceMetrics)])

end Otel.Otlp
