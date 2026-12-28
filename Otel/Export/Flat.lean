module

public import Otel.Json
public import Otel.Data

/-!
A flat JSON row vocabulary for traces, logs and metrics.

Each record becomes one compact JSON object per line when rendered (`traceRows`, `logRows` and
`metricRows` return the rendered lines without trailing newlines). Every row carries
`"signal"` (`"trace"`, `"log"` or `"metric"`), `"timestamp_unix_nano"` (a decimal JSON string;
for a span the span start time, for a log the log time, for a metric point the point time),
`"resource"`, `"scope"` and `"attributes"`.

Value text form (`valueText`): an attribute value or log body value is rendered with a single
canonical text form before being placed in a JSON string, so every non-string `Value` variant is
also represented as a JSON string in `"attributes"`, `"events"`, `"links"` and the log `"body"`.
The form is:

- `.string s` -> `s` (the raw string; JSON rendering supplies the quotes and escaping);
- `.bool b` -> `true` or `false`;
- `.int i` -> decimal digits (with a leading `-` when negative);
- `.double f` -> `f.toString` for finite values, or `NaN`, `Infinity`, `-Infinity`;
- `.bytes bs` -> lowercase hexadecimal digits, two per byte, no prefix;
- `.array elems` -> compact JSON array of the element values (strings quoted, numbers and
  booleans as JSON literals, nested composites recursively, bytes as a JSON string of hex);
- `.kvlist entries` -> compact JSON object of the entries in input order (duplicate keys
  preserved), with the same recursive JSON values.

`"resource"` is a JSON object in input attribute order whose values are JSON strings holding
`valueText` of each attribute value. `"scope"` is the object `{"name":...,"version":...}`
(scope attributes are not emitted). `"attributes"` is a JSON object in input attribute order
whose values are JSON strings holding `valueText` (duplicate keys preserved).

Row field order and fields:

- Trace row: `signal` (`"trace"`), `timestamp_unix_nano`, `name`, `trace_id`, `span_id`,
  `parent_span_id` (only when present), `start_unix_nano`, `end_unix_nano`, `kind` (lowercase
  `internal`, `server`, `client`, `producer`, `consumer`), `status_code` (lowercase `unset`,
  `ok`, `error`), `status_message`, `events` (array of `{name,time_unix_nano,attributes}`),
  `links` (array of `{trace_id,span_id,flags,trace_state,attributes}`), `resource`, `scope`,
  `attributes`. All `*_unix_nano` fields are decimal JSON strings; link `flags` is a JSON
  integer.
- Log row: `signal` (`"log"`), `timestamp_unix_nano`, `time_unix_nano`,
  `observed_time_unix_nano`, `severity_number` (JSON integer), `severity_text`, `body` (JSON
  string holding `valueText` of the body value), optional `trace_id`, `span_id`, `flags` (JSON
  integer, emitted only when the record has a span context), `resource`, `scope`, `attributes`.
- Metric rows: one row per point. Common prefix: `signal` (`"metric"`), `metric_kind` (`sum`,
  `gauge` or `histogram`), `name`, `description`, `unit`, `timestamp_unix_nano`,
  `start_unix_nano`, `time_unix_nano`, `attributes`.

  - Sum: after `attributes`, `value` (decimal JSON string for an integer point, JSON number for
    a double point), `temporality` (lowercase `delta` or `cumulative`), `monotonic` (JSON
    boolean), then `resource`, `scope`.
  - Gauge: after `attributes`, `value`, then `resource`, `scope`.
  - Histogram: after `attributes`, `count` (decimal JSON string), `bucket_counts` (array of
    decimal JSON strings), `explicit_bounds` (array of JSON numbers), optional `sum`, `min`,
    `max` (JSON numbers, each emitted only when present), `temporality`, then `resource`,
    `scope`.

A metric with no points produces no rows. The OTLP wire encoding in `Otel.Otlp` is unaffected.
-/

public section

namespace Otel.Export.Flat

private def hexDigit (n : Nat) : Char :=
  if n < 10 then Char.ofNat (48 + n) else Char.ofNat (87 + n)

private def hexByte (b : UInt8) : String :=
  String.ofList [hexDigit (b.toNat / 16), hexDigit (b.toNat % 16)]

private def hexBytes (bs : List UInt8) : String :=
  String.join (bs.map hexByte)

private partial def valueJson : Otel.Value → Otel.Json
  | .string s => .string s
  | .bool b => .bool b
  | .int i => .int i
  | .double f => .float f
  | .array elems => .array (elems.map valueJson)
  | .kvlist entries => .object (entries.map fun (k, v) => (k, valueJson v))
  | .bytes bs => .string (hexBytes bs)

/-- Render a value using the documented canonical flat text form. -/
def valueText : Otel.Value → String
  | .string s => s
  | .bool b => if b then "true" else "false"
  | .int i => toString i
  | .double f =>
      if f.isNaN then "NaN"
      else if f.isInf then if f < 0 then "-Infinity" else "Infinity"
      else f.toString
  | .array elems => Otel.Json.render (.array (elems.map valueJson))
  | .kvlist entries => Otel.Json.render (.object (entries.map fun (k, v) => (k, valueJson v)))
  | .bytes bs => hexBytes bs

private def attributesJson (attrs : Otel.Attributes) : Otel.Json :=
  .object (attrs.map fun (k, v) => (k, .string (valueText v)))

private def resourceJson (r : Otel.Resource) : Otel.Json :=
  .object (r.attributes.map fun (k, v) => (k, .string (valueText v)))

private def scopeJson (s : Otel.Scope) : Otel.Json :=
  .object [
    ("name", .string s.name),
    ("version", .string s.version)
  ]

private def timestampJson (n : Nat) : Otel.Json :=
  .string (toString n)

private def spanKindName : Otel.SpanKind → String
  | .internal => "internal"
  | .server => "server"
  | .client => "client"
  | .producer => "producer"
  | .consumer => "consumer"

private def statusCodeName : Otel.StatusCode → String
  | .unset => "unset"
  | .ok => "ok"
  | .error => "error"

private def temporalityName : Otel.AggregationTemporality → String
  | .delta => "delta"
  | .cumulative => "cumulative"

private def eventJson (e : Otel.Event) : Otel.Json :=
  .object [
    ("name", .string e.name),
    ("time_unix_nano", timestampJson e.timeUnixNano),
    ("attributes", attributesJson e.attributes)
  ]

private def linkJson (l : Otel.Link) : Otel.Json :=
  .object [
    ("trace_id", .string l.traceId.toHex),
    ("span_id", .string l.spanId.toHex),
    ("flags", .int (Int.ofNat l.flags.toNat)),
    ("trace_state", .string l.traceState),
    ("attributes", attributesJson l.attributes)
  ]

private def traceRowJson (s : Otel.SpanData) : Otel.Json :=
  let parentFields :=
    match s.parentSpanId with
    | some id => [("parent_span_id", .string id.toHex)]
    | none => []
  .object <|
    [ ("signal", .string "trace")
    , ("timestamp_unix_nano", timestampJson s.startUnixNano)
    , ("name", .string s.name)
    , ("trace_id", .string s.ctx.traceId.toHex)
    , ("span_id", .string s.ctx.spanId.toHex) ] ++
    parentFields ++
    [ ("start_unix_nano", timestampJson s.startUnixNano)
    , ("end_unix_nano", timestampJson s.endUnixNano)
    , ("kind", .string (spanKindName s.kind))
    , ("status_code", .string (statusCodeName s.status.code))
    , ("status_message", .string s.status.message)
    , ("events", .array (s.events.map eventJson))
    , ("links", .array (s.links.map linkJson))
    , ("resource", resourceJson s.resource)
    , ("scope", scopeJson s.scope)
    , ("attributes", attributesJson s.attributes) ]

private def logRowJson (l : Otel.LogRecord) : Otel.Json :=
  let spanFields :=
    match l.spanContext with
    | some ctx =>
        [ ("trace_id", .string ctx.traceId.toHex)
        , ("span_id", .string ctx.spanId.toHex)
        , ("flags", .int (Int.ofNat ctx.flags.toNat)) ]
    | none => []
  .object <|
    [ ("signal", .string "log")
    , ("timestamp_unix_nano", timestampJson l.timeUnixNano)
    , ("time_unix_nano", timestampJson l.timeUnixNano)
    , ("observed_time_unix_nano", timestampJson l.observedTimeUnixNano)
    , ("severity_number", .int (Int.ofNat l.severityNumber))
    , ("severity_text", .string l.severityText)
    , ("body", .string (valueText l.body)) ] ++
    spanFields ++
    [ ("resource", resourceJson l.resource)
    , ("scope", scopeJson l.scope)
    , ("attributes", attributesJson l.attributes) ]

private def metricNumberJson : Otel.MetricNumber → Otel.Json
  | .int i => .string (toString i)
  | .double f => .float f

private def sumRowJson (d : Otel.SumData) (p : Otel.NumberPoint) : Otel.Json :=
  .object [
    ("signal", .string "metric"),
    ("metric_kind", .string "sum"),
    ("name", .string d.name),
    ("description", .string d.description),
    ("unit", .string d.unit),
    ("timestamp_unix_nano", timestampJson p.timeUnixNano),
    ("start_unix_nano", timestampJson p.startUnixNano),
    ("time_unix_nano", timestampJson p.timeUnixNano),
    ("attributes", attributesJson p.attributes),
    ("value", metricNumberJson p.value),
    ("temporality", .string (temporalityName d.temporality)),
    ("monotonic", .bool d.monotonic),
    ("resource", resourceJson d.resource),
    ("scope", scopeJson d.scope)
  ]

private def gaugeRowJson (d : Otel.GaugeData) (p : Otel.NumberPoint) : Otel.Json :=
  .object [
    ("signal", .string "metric"),
    ("metric_kind", .string "gauge"),
    ("name", .string d.name),
    ("description", .string d.description),
    ("unit", .string d.unit),
    ("timestamp_unix_nano", timestampJson p.timeUnixNano),
    ("start_unix_nano", timestampJson p.startUnixNano),
    ("time_unix_nano", timestampJson p.timeUnixNano),
    ("attributes", attributesJson p.attributes),
    ("value", metricNumberJson p.value),
    ("resource", resourceJson d.resource),
    ("scope", scopeJson d.scope)
  ]

private def histogramRowJson (d : Otel.HistogramData) (p : Otel.HistogramPoint) : Otel.Json :=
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
  .object <|
    [ ("signal", .string "metric")
    , ("metric_kind", .string "histogram")
    , ("name", .string d.name)
    , ("description", .string d.description)
    , ("unit", .string d.unit)
    , ("timestamp_unix_nano", timestampJson p.timeUnixNano)
    , ("start_unix_nano", timestampJson p.startUnixNano)
    , ("time_unix_nano", timestampJson p.timeUnixNano)
    , ("attributes", attributesJson p.attributes)
    , ("count", .string (toString p.count))
    , ("bucket_counts", .array (p.bucketCounts.map fun n => .string (toString n)))
    , ("explicit_bounds", .array (p.explicitBounds.map fun f => .float f)) ] ++
    sumFields ++ minFields ++ maxFields ++
    [ ("temporality", .string (temporalityName d.temporality))
    , ("resource", resourceJson d.resource)
    , ("scope", scopeJson d.scope) ]

/-- Render each span as one compact flat JSON line (no trailing newline). -/
def traceRows (spans : List Otel.SpanData) : List String :=
  spans.map fun s => Otel.Json.render (traceRowJson s)

/-- Render each log record as one compact flat JSON line (no trailing newline). -/
def logRows (logs : List Otel.LogRecord) : List String :=
  logs.map fun l => Otel.Json.render (logRowJson l)

/-- Render each metric point as one compact flat JSON line (no trailing newline). -/
def metricRows (metrics : List Otel.MetricData) : List String :=
  metrics.flatMap fun
    | .sum d => d.points.map fun p => Otel.Json.render (sumRowJson d p)
    | .gauge d => d.points.map fun p => Otel.Json.render (gaugeRowJson d p)
    | .histogram d => d.points.map fun p => Otel.Json.render (histogramRowJson d p)

end Otel.Export.Flat

end
