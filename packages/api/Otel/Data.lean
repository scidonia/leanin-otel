module

public import Otel.Value
public import Otel.TraceContext

public section

namespace Otel

/-- Resource attributes attached to exported records. -/
structure Resource where
  attributes : Attributes := []
  deriving Repr, BEq, Inhabited

/-- Instrumentation scope attached to exported records. -/
structure Scope where
  name : String := ""
  version : String := ""
  attributes : Attributes := []
  deriving Repr, BEq, Inhabited

/-- The kind of a span. -/
inductive SpanKind where
  | internal
  | server
  | client
  | producer
  | consumer
  deriving Repr, BEq, Inhabited

/-- The status code of a span. -/
inductive StatusCode where
  | unset
  | ok
  | error
  deriving Repr, BEq, Inhabited

/-- A span status code and optional message. -/
structure Status where
  code : StatusCode := .unset
  message : String := ""
  deriving Repr, BEq, Inhabited

/-- A point-in-time event recorded on a span. -/
structure Event where
  name : String
  timeUnixNano : Nat
  attributes : Attributes := []
  deriving Repr, BEq, Inhabited

/-- A link from a span to another trace context. -/
structure Link where
  traceId : TraceId
  spanId : SpanId
  flags : UInt8 := 0
  traceState : String := ""
  attributes : Attributes := []
  deriving Repr, BEq, Inhabited

/-- A completed span, ready for export. -/
structure SpanData where
  ctx : SpanContext
  name : String
  startUnixNano : Nat
  endUnixNano : Nat
  parentSpanId : Option SpanId := none
  kind : SpanKind := .internal
  attributes : Attributes := []
  events : List Event := []
  links : List Link := []
  status : Status := {}
  resource : Resource := {}
  scope : Scope := {}
  deriving Repr, BEq, Inhabited

/-- A log record, ready for export. -/
structure LogRecord where
  timeUnixNano : Nat
  observedTimeUnixNano : Nat
  severityNumber : Nat
  severityText : String
  body : Value
  attributes : Attributes := []
  spanContext : Option SpanContext := none
  resource : Resource := {}
  scope : Scope := {}
  deriving Repr, BEq, Inhabited

/-- How a metric's points relate in time. -/
inductive AggregationTemporality where
  | delta
  | cumulative
  deriving Repr, BEq, Inhabited

/-- A numeric metric point value. -/
inductive MetricNumber where
  | int (value : Int)
  | double (value : Float)
  deriving Repr, BEq, Inhabited

/-- A point in a sum or gauge metric. -/
structure NumberPoint where
  timeUnixNano : Nat
  value : MetricNumber
  startUnixNano : Nat := 0
  attributes : Attributes := []
  deriving Repr, BEq, Inhabited

/-- A point in a histogram metric. -/
structure HistogramPoint where
  timeUnixNano : Nat
  count : Nat
  explicitBounds : List Float
  bucketCounts : List Nat
  startUnixNano : Nat := 0
  attributes : Attributes := []
  sum : Option Float := none
  min : Option Float := none
  max : Option Float := none
  deriving Repr, BEq, Inhabited

/-- Sum metric data. -/
structure SumData where
  name : String
  points : List NumberPoint
  description : String := ""
  unit : String := ""
  temporality : AggregationTemporality := .cumulative
  monotonic : Bool := true
  resource : Resource := {}
  scope : Scope := {}
  deriving Repr, BEq, Inhabited

/-- Gauge metric data. -/
structure GaugeData where
  name : String
  points : List NumberPoint
  description : String := ""
  unit : String := ""
  resource : Resource := {}
  scope : Scope := {}
  deriving Repr, BEq, Inhabited

/-- Histogram metric data. -/
structure HistogramData where
  name : String
  points : List HistogramPoint
  description : String := ""
  unit : String := ""
  temporality : AggregationTemporality := .cumulative
  resource : Resource := {}
  scope : Scope := {}
  deriving Repr, BEq, Inhabited

/-- Any exported metric data. -/
inductive MetricData where
  | sum (data : SumData)
  | gauge (data : GaugeData)
  | histogram (data : HistogramData)
  deriving Repr, BEq, Inhabited

end Otel
