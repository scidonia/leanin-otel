module

public import Otel.Export
public import Otel.Config
public import Otel.Otlp
public import Otel.Export.Flat

/-!
Console exporters for traces, logs and metrics with an injectable output sink.

`tracesExporter`, `logsExporter` and `metricsExporter` always construct an exporter for the
configured `ConsoleConfig.format` and `write` sink (default `IO.println`). The exporter `name` is
`console-<format>` where `<format>` is `pretty`, `otlp` or `flat`.

Emission rules per export batch (all three signals):

- An empty batch writes nothing and returns `ok ()`.
- `.otlp` calls `write` once with the OTLP/JSON payload from `Otel.Otlp.encodeTraces`,
  `encodeLogs` or `encodeMetrics` followed by a single `\n`.
- `.flat` calls `write` once per row from `Otel.Export.Flat.traceRows`, `logRows` or
  `metricRows`, each followed by `\n`.
- `.pretty` calls `write` once per record for traces and logs, and once per metric point for
  metrics (one write per pretty line), with the pretty line described below followed by `\n`.

If `write` throws, the export returns `ExportError` with `operation = "export"`, a message naming
the console failure, and the exception text as `details`.

Pretty grammar (one line per record, or one line per metric point, with fields separated by a
single space, in the exact order below):

- Strings are double-quoted with minimal escaping: `\` -> `\\`, `"` -> `\"`, newline -> `\n`,
  carriage return -> `\r`, tab -> `\t`; all other characters are literal. This is written
  `quote(...)` below.
- Attribute lists render as `[k=v,k=v]` in input order (duplicate keys preserved), with no
  spaces; an empty list is `[]`. A value renders as: string `quote(s)`, bool `true`/`false`,
  integer in decimal, double with the same text form as `Otel.Export.Flat.valueText`, bytes as
  `quote(hex)` using the flat hex form, array as `[v,v]`, and kvlist as `{k=v,k=v}` with keys
  raw and values recursively formatted. Resource attributes use the same `[k=v,...]` form.
- Trace line:
  `signal=trace timestamp_unix_nano=<n> name=<quote> trace_id=<hex> span_id=<hex>`
  `[parent_span_id=<hex>] start_unix_nano=<n> end_unix_nano=<n> kind=<kind>`
  `status_code=<code> status_message=<quote> resource=<attrs> scope_name=<quote>`
  `scope_version=<quote> attributes=<attrs> events=[<events>] links=[<links>]`
  where `<kind>` is lowercase `internal`/`server`/`client`/`producer`/`consumer`, `<code>` is
  lowercase `unset`/`ok`/`error`, events are separated by `|` and each is
  `name=<quote>,time_unix_nano=<n>,attributes=<attrs>`, and links are separated by `|` and each
  is `trace_id=<hex>,span_id=<hex>,flags=<n>,trace_state=<quote>,attributes=<attrs>`.
- Log line:
  `signal=log timestamp_unix_nano=<n> time_unix_nano=<n> observed_time_unix_nano=<n>`
  `severity_number=<n> severity_text=<quote> body=<value>`
  `[trace_id=<hex> span_id=<hex> flags=<n>] resource=<attrs> scope_name=<quote>`
  `scope_version=<quote> attributes=<attrs>`
  where the bracketed span-context fields appear only when the record has a span context, and
  `body=<value>` uses the value formatting above.
- Sum metric point line:
  `signal=metric metric_kind=sum name=<quote> description=<quote> unit=<quote>`
  `timestamp_unix_nano=<n> start_unix_nano=<n> time_unix_nano=<n> attributes=<attrs>`
  `value=<number> temporality=<temporality> monotonic=<bool> resource=<attrs>`
  `scope_name=<quote> scope_version=<quote>`
- Gauge metric point line:
  `signal=metric metric_kind=gauge name=<quote> description=<quote> unit=<quote>`
  `timestamp_unix_nano=<n> start_unix_nano=<n> time_unix_nano=<n> attributes=<attrs>`
  `value=<number> resource=<attrs> scope_name=<quote> scope_version=<quote>`
- Histogram metric point line:
  `signal=metric metric_kind=histogram name=<quote> description=<quote> unit=<quote>`
  `timestamp_unix_nano=<n> start_unix_nano=<n> time_unix_nano=<n> attributes=<attrs>`
  `count=<n> bucket_counts=[n,n] explicit_bounds=[f,f] [sum=<f>] [min=<f>] [max=<f>]`
  `temporality=<temporality> resource=<attrs> scope_name=<quote> scope_version=<quote>`
  where `sum`, `min` and `max` appear only when present, in that order.
  `<temporality>` is lowercase `delta`/`cumulative`; `<number>` is a decimal integer for an
  integer point and the flat double text form for a double point; `<bool>` is `true`/`false`.
-/

public section

namespace Otel.Export.Console

private def join (sep : String) : List String → String
  | [] => ""
  | [x] => x
  | x :: rest => x ++ sep ++ join sep rest

private def quote (s : String) : String :=
  let escape : Char → String
    | '\\' => "\\\\"
    | '"' => "\\\""
    | '\n' => "\\n"
    | '\r' => "\\r"
    | '\t' => "\\t"
    | c => String.push "" c
  "\"" ++ String.join (s.toList.map escape) ++ "\""

private partial def prettyValue : Value → String
  | .string s => quote s
  | .bool b => if b then "true" else "false"
  | .int i => toString i
  | .double f => Otel.Export.Flat.valueText (.double f)
  | .bytes bs => quote (Otel.Export.Flat.valueText (.bytes bs))
  | .array elems => "[" ++ join "," (elems.map prettyValue) ++ "]"
  | .kvlist entries =>
      "{" ++ join "," (entries.map fun (k, v) => s!"{k}={prettyValue v}") ++ "}"

private def attributesText (attrs : Attributes) : String :=
  "[" ++ join "," (attrs.map fun (k, v) => s!"{k}={prettyValue v}") ++ "]"

private def resourceText (r : Resource) : String :=
  attributesText r.attributes

private def spanKindName : SpanKind → String
  | .internal => "internal"
  | .server => "server"
  | .client => "client"
  | .producer => "producer"
  | .consumer => "consumer"

private def statusCodeName : StatusCode → String
  | .unset => "unset"
  | .ok => "ok"
  | .error => "error"

private def temporalityName : AggregationTemporality → String
  | .delta => "delta"
  | .cumulative => "cumulative"

private def numberText : MetricNumber → String
  | .int i => toString i
  | .double f => Otel.Export.Flat.valueText (.double f)

private def floatText (f : Float) : String :=
  Otel.Export.Flat.valueText (.double f)

private def prettyTrace (s : SpanData) : String :=
  let eventText (e : Event) : String :=
    s!"name={quote e.name},time_unix_nano={e.timeUnixNano},attributes={attributesText e.attributes}"
  let linkText (l : Link) : String :=
    s!"trace_id={l.traceId.toHex},span_id={l.spanId.toHex},flags={l.flags.toNat},trace_state={quote l.traceState},attributes={attributesText l.attributes}"
  let parentFields :=
    match s.parentSpanId with
    | some id => [s!"parent_span_id={id.toHex}"]
    | none => []
  let fields :=
    [ "signal=trace"
    , s!"timestamp_unix_nano={s.startUnixNano}"
    , s!"name={quote s.name}"
    , s!"trace_id={s.ctx.traceId.toHex}"
    , s!"span_id={s.ctx.spanId.toHex}" ] ++
    parentFields ++
    [ s!"start_unix_nano={s.startUnixNano}"
    , s!"end_unix_nano={s.endUnixNano}"
    , s!"kind={spanKindName s.kind}"
    , s!"status_code={statusCodeName s.status.code}"
    , s!"status_message={quote s.status.message}"
    , s!"resource={resourceText s.resource}"
    , s!"scope_name={quote s.scope.name}"
    , s!"scope_version={quote s.scope.version}"
    , s!"attributes={attributesText s.attributes}"
    , s!"events=[{join "|" (s.events.map eventText)}]"
    , s!"links=[{join "|" (s.links.map linkText)}]" ]
  join " " fields

private def prettyLog (l : LogRecord) : String :=
  let spanFields :=
    match l.spanContext with
    | some ctx =>
        [ s!"trace_id={ctx.traceId.toHex}"
        , s!"span_id={ctx.spanId.toHex}"
        , s!"flags={ctx.flags.toNat}" ]
    | none => []
  let fields :=
    [ "signal=log"
    , s!"timestamp_unix_nano={l.timeUnixNano}"
    , s!"time_unix_nano={l.timeUnixNano}"
    , s!"observed_time_unix_nano={l.observedTimeUnixNano}"
    , s!"severity_number={l.severityNumber}"
    , s!"severity_text={quote l.severityText}"
    , s!"body={prettyValue l.body}" ] ++
    spanFields ++
    [ s!"resource={resourceText l.resource}"
    , s!"scope_name={quote l.scope.name}"
    , s!"scope_version={quote l.scope.version}"
    , s!"attributes={attributesText l.attributes}" ]
  join " " fields

private def prettySum (d : SumData) (p : NumberPoint) : String :=
  join " " [
    "signal=metric",
    "metric_kind=sum",
    s!"name={quote d.name}",
    s!"description={quote d.description}",
    s!"unit={quote d.unit}",
    s!"timestamp_unix_nano={p.timeUnixNano}",
    s!"start_unix_nano={p.startUnixNano}",
    s!"time_unix_nano={p.timeUnixNano}",
    s!"attributes={attributesText p.attributes}",
    s!"value={numberText p.value}",
    s!"temporality={temporalityName d.temporality}",
    s!"monotonic={if d.monotonic then "true" else "false"}",
    s!"resource={resourceText d.resource}",
    s!"scope_name={quote d.scope.name}",
    s!"scope_version={quote d.scope.version}"
  ]

private def prettyGauge (d : GaugeData) (p : NumberPoint) : String :=
  join " " [
    "signal=metric",
    "metric_kind=gauge",
    s!"name={quote d.name}",
    s!"description={quote d.description}",
    s!"unit={quote d.unit}",
    s!"timestamp_unix_nano={p.timeUnixNano}",
    s!"start_unix_nano={p.startUnixNano}",
    s!"time_unix_nano={p.timeUnixNano}",
    s!"attributes={attributesText p.attributes}",
    s!"value={numberText p.value}",
    s!"resource={resourceText d.resource}",
    s!"scope_name={quote d.scope.name}",
    s!"scope_version={quote d.scope.version}"
  ]

private def prettyHistogram (d : HistogramData) (p : HistogramPoint) : String :=
  let sumFields :=
    match p.sum with
    | some f => [s!"sum={floatText f}"]
    | none => []
  let minFields :=
    match p.min with
    | some f => [s!"min={floatText f}"]
    | none => []
  let maxFields :=
    match p.max with
    | some f => [s!"max={floatText f}"]
    | none => []
  join " " <|
    [ "signal=metric"
    , "metric_kind=histogram"
    , s!"name={quote d.name}"
    , s!"description={quote d.description}"
    , s!"unit={quote d.unit}"
    , s!"timestamp_unix_nano={p.timeUnixNano}"
    , s!"start_unix_nano={p.startUnixNano}"
    , s!"time_unix_nano={p.timeUnixNano}"
    , s!"attributes={attributesText p.attributes}"
    , s!"count={p.count}"
    , s!"bucket_counts=[{join "," (p.bucketCounts.map toString)}]"
    , s!"explicit_bounds=[{join "," (p.explicitBounds.map floatText)}]" ] ++
    sumFields ++ minFields ++ maxFields ++
    [ s!"temporality={temporalityName d.temporality}"
    , s!"resource={resourceText d.resource}"
    , s!"scope_name={quote d.scope.name}"
    , s!"scope_version={quote d.scope.version}" ]

private def prettyMetric (m : MetricData) : List String :=
  match m with
  | .sum d => d.points.map (prettySum d)
  | .gauge d => d.points.map (prettyGauge d)
  | .histogram d => d.points.map (prettyHistogram d)

private def formatName : ConsoleFormat → String
  | .pretty => "pretty"
  | .otlp => "otlp"
  | .flat => "flat"

private def writeError (e : IO.Error) : ExportError :=
  { operation := "export"
    message := s!"console export failed: {e}"
    details := toString e
    status := none }

private def writeLines (write : String → IO Unit) (lines : List String) :
    IO (Except ExportError Unit) := do
  try
    for line in lines do
      write (line ++ "\n")
    pure (Except.ok ())
  catch e =>
    pure (Except.error (writeError e))

private def writeOne (write : String → IO Unit) (text : String) :
    IO (Except ExportError Unit) := do
  try
    write text
    pure (Except.ok ())
  catch e =>
    pure (Except.error (writeError e))

/-- Build a console traces exporter for the configured format and sink. -/
def tracesExporter (config : Config) (write : String → IO Unit := IO.println) : SpanExporter :=
  let format := config.console.format
  { name := s!"console-{formatName format}"
    «export» := fun records => do
      if records.isEmpty then
        pure (Except.ok ())
      else
        match format with
        | .otlp => writeOne write (Otel.Otlp.encodeTraces records ++ "\n")
        | .flat => writeLines write (Otel.Export.Flat.traceRows records)
        | .pretty => writeLines write (records.map prettyTrace) }

/-- Build a console logs exporter for the configured format and sink. -/
def logsExporter (config : Config) (write : String → IO Unit := IO.println) : LogExporter :=
  let format := config.console.format
  { name := s!"console-{formatName format}"
    «export» := fun records => do
      if records.isEmpty then
        pure (Except.ok ())
      else
        match format with
        | .otlp => writeOne write (Otlp.encodeLogs records ++ "\n")
        | .flat => writeLines write (Otel.Export.Flat.logRows records)
        | .pretty => writeLines write (records.map prettyLog) }

/-- Build a console metrics exporter for the configured format and sink. -/
def metricsExporter (config : Config) (write : String → IO Unit := IO.println) : MetricExporter :=
  let format := config.console.format
  { name := s!"console-{formatName format}"
    «export» := fun records => do
      if records.isEmpty then
        pure (Except.ok ())
      else
        match format with
        | .otlp => writeOne write (Otlp.encodeMetrics records ++ "\n")
        | .flat => writeLines write (Otel.Export.Flat.metricRows records)
        | .pretty => writeLines write (records.flatMap prettyMetric) }

end Otel.Export.Console

end
