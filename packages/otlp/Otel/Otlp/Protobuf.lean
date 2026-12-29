module

public import Otel.Data

namespace Otel.Otlp.Protobuf

/-- Append-only byte buffer for proto3 wire encoding. -/
private structure Builder where
  data : Array UInt8 := #[]

namespace Builder

private def push (b : Builder) (x : UInt8) : Builder :=
  { data := b.data.push x }

private def appendArray (b : Builder) (arr : Array UInt8) : Builder :=
  arr.foldl (fun acc x => push acc x) b

private def appendBytes (b : Builder) (bs : ByteArray) : Builder :=
  appendArray b bs.data

/-- Proto3 base-128 varint (UInt64 is two's complement, so negative int64 yields 10 bytes). -/
private def varintAux (b : Builder) (v : UInt64) : Nat → Builder
  | 0 => b
  | fuel + 1 =>
    if v < (0x80 : UInt64) then push b v.toUInt8
    else
      let byte := ((v &&& (0x7f : UInt64)).toUInt8) ||| (0x80 : UInt8)
      varintAux (push b byte) (v >>> 7) fuel

private def varint (b : Builder) (v : UInt64) : Builder :=
  varintAux b v 10

private def pushLE (b : Builder) (v : UInt64) : Nat → Builder
  | 0 => b
  | n + 1 => pushLE (push b (v &&& (0xff : UInt64)).toUInt8) (v >>> 8) n

private def pushBE64 (b : Builder) (v : UInt64) : Builder :=
  let b := push b (v >>> 56).toUInt8
  let b := push b ((v >>> 48) &&& 0xff).toUInt8
  let b := push b ((v >>> 40) &&& 0xff).toUInt8
  let b := push b ((v >>> 32) &&& 0xff).toUInt8
  let b := push b ((v >>> 24) &&& 0xff).toUInt8
  let b := push b ((v >>> 16) &&& 0xff).toUInt8
  let b := push b ((v >>> 8) &&& 0xff).toUInt8
  push b (v &&& 0xff).toUInt8

private def tag (b : Builder) (field wire : Nat) : Builder :=
  varint b ((UInt64.ofNat field <<< 3) ||| UInt64.ofNat wire)

end Builder

private def fieldVarint (b : Builder) (field : Nat) (v : UInt64) : Builder :=
  let b := Builder.tag b field 0
  Builder.varint b v

private def fieldFixed64 (b : Builder) (field : Nat) (v : UInt64) : Builder :=
  let b := Builder.tag b field 1
  Builder.pushLE b v 8

private def fieldFixed32 (b : Builder) (field : Nat) (v : UInt32) : Builder :=
  let b := Builder.tag b field 5
  Builder.pushLE b (UInt64.ofNat v.toNat) 4

private def fieldDouble (b : Builder) (field : Nat) (f : Float) : Builder :=
  fieldFixed64 b field f.toBits

private def fieldString (b : Builder) (field : Nat) (s : String) : Builder :=
  if s.isEmpty then b
  else
    let bytes := s.toUTF8
    let b := Builder.tag b field 2
    let b := Builder.varint b (UInt64.ofNat bytes.size)
    Builder.appendBytes b bytes

private def fieldRawBytes (b : Builder) (field : Nat) (bytes : ByteArray) : Builder :=
  let b := Builder.tag b field 2
  let b := Builder.varint b (UInt64.ofNat bytes.size)
  Builder.appendBytes b bytes

private def fieldRawByteList (b : Builder) (field : Nat) (bytes : List UInt8) : Builder :=
  let b := Builder.tag b field 2
  let b := Builder.varint b (UInt64.ofNat bytes.length)
  bytes.foldl (fun acc x => Builder.push acc x) b

private def fieldMessage (b : Builder) (field : Nat) (payload : Builder) : Builder :=
  let b := Builder.tag b field 2
  let b := Builder.varint b (UInt64.ofNat payload.data.size)
  Builder.appendArray b payload.data

private def traceIdBytes (id : TraceId) : ByteArray :=
  let b := Builder.pushBE64 {} id.hi
  let b := Builder.pushBE64 b id.lo
  ByteArray.mk b.data

private def spanIdBytes (id : SpanId) : ByteArray :=
  ByteArray.mk (Builder.pushBE64 {} id.value).data

mutual
/-- AnyValue oneof: the chosen field is always emitted, even at its default value. -/
private def encodeAnyValue (v : Value) : Builder :=
  match v with
  | .string s => fieldRawBytes {} 1 s.toUTF8
  | .bool b => fieldVarint {} 2 (if b then 1 else 0)
  | .int i => fieldVarint {} 3 (Int.toInt64 i).toUInt64
  | .double f => fieldDouble {} 4 f
  | .array elems =>
    fieldMessage {} 5 (encodeAnyValueList {} elems)
  | .kvlist entries =>
    fieldMessage {} 6 (encodeKeyValueList {} entries)
  | .bytes bs => fieldRawByteList {} 7 bs

private def encodeAnyValueList (acc : Builder) : List Value → Builder
  | [] => acc
  | v :: rest => encodeAnyValueList (fieldMessage acc 1 (encodeAnyValue v)) rest

private def encodeKeyValue (key : String) (value : Value) : Builder :=
  let b := fieldString {} 1 key
  fieldMessage b 2 (encodeAnyValue value)

private def encodeKeyValueList (acc : Builder) : List (String × Value) → Builder
  | [] => acc
  | (k, v) :: rest =>
    encodeKeyValueList (fieldMessage acc 1 (encodeKeyValue k v)) rest
end

private def encodeAttributes (b : Builder) (field : Nat) (attrs : Attributes) : Builder :=
  attrs.foldl (fun acc (k, v) => fieldMessage acc field (encodeKeyValue k v)) b

private def encodeResource (r : Resource) : Builder :=
  encodeAttributes {} 1 r.attributes

private def encodeScope (s : Scope) : Builder :=
  let b := fieldString {} 1 s.name
  let b := fieldString b 2 s.version
  encodeAttributes b 3 s.attributes

private def spanKindCode : SpanKind → UInt64
  | .internal => 1
  | .server => 2
  | .client => 3
  | .producer => 4
  | .consumer => 5

private def statusCodeValue : StatusCode → UInt64
  | .unset => 0
  | .ok => 1
  | .error => 2

private def encodeStatus (s : Status) : Builder :=
  let b := fieldString {} 2 s.message
  let code := statusCodeValue s.code
  if code == 0 then b else fieldVarint b 3 code

private def encodeEvent (e : Event) : Builder :=
  let b := if e.timeUnixNano == 0 then {} else fieldFixed64 {} 1 (UInt64.ofNat e.timeUnixNano)
  let b := fieldString b 2 e.name
  encodeAttributes b 3 e.attributes

private def encodeLink (l : Link) : Builder :=
  let b := fieldRawBytes {} 1 (traceIdBytes l.traceId)
  let b := fieldRawBytes b 2 (spanIdBytes l.spanId)
  let b := fieldString b 3 l.traceState
  let b := encodeAttributes b 4 l.attributes
  if l.flags == 0 then b else fieldFixed32 b 6 (UInt32.ofNat l.flags.toNat)

private def encodeSpan (s : SpanData) : Builder :=
  let b := fieldRawBytes {} 1 (traceIdBytes s.ctx.traceId)
  let b := fieldRawBytes b 2 (spanIdBytes s.ctx.spanId)
  let b := fieldString b 3 s.ctx.traceState
  let b := match s.parentSpanId with
    | some id => fieldRawBytes b 4 (spanIdBytes id)
    | none => b
  let b := fieldString b 5 s.name
  let kind := spanKindCode s.kind
  let b := if kind == 0 then b else fieldVarint b 6 kind
  let b := if s.startUnixNano == 0 then b else fieldFixed64 b 7 (UInt64.ofNat s.startUnixNano)
  let b := if s.endUnixNano == 0 then b else fieldFixed64 b 8 (UInt64.ofNat s.endUnixNano)
  let b := encodeAttributes b 9 s.attributes
  let b := s.events.foldl (fun acc e => fieldMessage acc 11 (encodeEvent e)) b
  let b := s.links.foldl (fun acc l => fieldMessage acc 13 (encodeLink l)) b
  let b := fieldMessage b 15 (encodeStatus s.status)
  if s.ctx.flags == 0 then b else fieldFixed32 b 16 (UInt32.ofNat s.ctx.flags.toNat)

private def encodeLogRecord (l : LogRecord) : Builder :=
  let b := if l.timeUnixNano == 0 then {} else fieldFixed64 {} 1 (UInt64.ofNat l.timeUnixNano)
  let b := if l.severityNumber == 0 then b else fieldVarint b 2 (UInt64.ofNat l.severityNumber)
  let b := fieldString b 3 l.severityText
  let b := fieldMessage b 5 (encodeAnyValue l.body)
  let b := encodeAttributes b 6 l.attributes
  let b := match l.spanContext with
    | none => b
    | some ctx =>
      let b := if ctx.flags == 0 then b else fieldFixed32 b 8 (UInt32.ofNat ctx.flags.toNat)
      let b := fieldRawBytes b 9 (traceIdBytes ctx.traceId)
      fieldRawBytes b 10 (spanIdBytes ctx.spanId)
  if l.observedTimeUnixNano == 0 then b else fieldFixed64 b 11 (UInt64.ofNat l.observedTimeUnixNano)

private def temporalityCode : AggregationTemporality → UInt64
  | .delta => 1
  | .cumulative => 2

private def encodeNumberPoint (p : NumberPoint) : Builder :=
  let b := if p.startUnixNano == 0 then {} else fieldFixed64 {} 2 (UInt64.ofNat p.startUnixNano)
  let b := if p.timeUnixNano == 0 then b else fieldFixed64 b 3 (UInt64.ofNat p.timeUnixNano)
  let b := match p.value with
    | .double f => fieldDouble b 4 f
    | .int i => fieldFixed64 b 6 (Int.toInt64 i).toUInt64
  encodeAttributes b 7 p.attributes

private def encodeHistogramPoint (p : HistogramPoint) : Builder :=
  let b := if p.startUnixNano == 0 then {} else fieldFixed64 {} 2 (UInt64.ofNat p.startUnixNano)
  let b := if p.timeUnixNano == 0 then b else fieldFixed64 b 3 (UInt64.ofNat p.timeUnixNano)
  let b := if p.count == 0 then b else fieldFixed64 b 4 (UInt64.ofNat p.count)
  let b := match p.sum with
    | some f => fieldDouble b 5 f
    | none => b
  let b := if p.bucketCounts.isEmpty then b
    else
      let packed := p.bucketCounts.foldl (fun acc n =>
        Builder.pushLE acc (UInt64.ofNat n) 8) {}
      fieldMessage b 6 packed
  let b := if p.explicitBounds.isEmpty then b
    else
      let packed := p.explicitBounds.foldl (fun acc f =>
        Builder.pushLE acc f.toBits 8) {}
      fieldMessage b 7 packed
  let b := encodeAttributes b 9 p.attributes
  let b := match p.min with
    | some f => fieldDouble b 11 f
    | none => b
  match p.max with
  | some f => fieldDouble b 12 f
  | none => b

private def encodeSum (d : SumData) : Builder :=
  let b := d.points.foldl (fun acc p => fieldMessage acc 1 (encodeNumberPoint p)) {}
  let b := fieldVarint b 2 (temporalityCode d.temporality)
  if d.monotonic then fieldVarint b 3 1 else b

private def encodeGauge (d : GaugeData) : Builder :=
  d.points.foldl (fun acc p => fieldMessage acc 1 (encodeNumberPoint p)) {}

private def encodeHistogram (d : HistogramData) : Builder :=
  let b := d.points.foldl (fun acc p => fieldMessage acc 1 (encodeHistogramPoint p)) {}
  fieldVarint b 2 (temporalityCode d.temporality)

private def encodeMetric (m : MetricData) : Builder :=
  let (name, description, unit, payload) :=
    match m with
    | .sum d =>
      (d.name, d.description, d.unit, fieldMessage {} 7 (encodeSum d))
    | .gauge d =>
      (d.name, d.description, d.unit, fieldMessage {} 5 (encodeGauge d))
    | .histogram d =>
      (d.name, d.description, d.unit, fieldMessage {} 9 (encodeHistogram d))
  let b := fieldString {} 1 name
  let b := fieldString b 2 description
  let b := fieldString b 3 unit
  Builder.appendArray b payload.data

private def metricResource : MetricData → Resource
  | .sum d => d.resource
  | .gauge d => d.resource
  | .histogram d => d.resource

private def metricScope : MetricData → Scope
  | .sum d => d.scope
  | .gauge d => d.scope
  | .histogram d => d.scope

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

private def groupRecords {α : Type} (items : List α) (resourceOf : α → Resource)
    (scopeOf : α → Scope) : List (Resource × List (Scope × List α)) :=
  let raw := items.foldl (fun acc item =>
    addToResource acc (resourceOf item) (scopeOf item) item) []
  raw.map (fun (r, scopes) =>
    (r, scopes.map (fun (s, xs) => (s, xs.reverse))))

private def encodeScoped {α : Type} (encodeItem : α → Builder) (sc : Scope)
    (items : List α) : Builder :=
  let b := fieldMessage {} 1 (encodeScope sc)
  items.foldl (fun acc item => fieldMessage acc 2 (encodeItem item)) b

private def encodeResourceGroup {α : Type} (encodeItem : α → Builder)
    (r : Resource) (scopes : List (Scope × List α)) : Builder :=
  let b := fieldMessage {} 1 (encodeResource r)
  scopes.foldl (fun acc (sc, items) =>
    fieldMessage acc 2 (encodeScoped encodeItem sc items)) b

public section

/-- Encode spans as an OTLP/protobuf `ExportTraceServiceRequest`. -/
def encodeTraces (spans : List SpanData) : ByteArray :=
  let groups := groupRecords spans (fun s => s.resource) (fun s => s.scope)
  let b := groups.foldl (fun acc (r, scopes) =>
    fieldMessage acc 1 (encodeResourceGroup encodeSpan r scopes)) {}
  ByteArray.mk b.data

/-- Encode log records as an OTLP/protobuf `ExportLogsServiceRequest`. -/
def encodeLogs (logs : List LogRecord) : ByteArray :=
  let groups := groupRecords logs (fun l => l.resource) (fun l => l.scope)
  let b := groups.foldl (fun acc (r, scopes) =>
    fieldMessage acc 1 (encodeResourceGroup encodeLogRecord r scopes)) {}
  ByteArray.mk b.data

/-- Encode metrics as an OTLP/protobuf `ExportMetricsServiceRequest`. -/
def encodeMetrics (metrics : List MetricData) : ByteArray :=
  let groups := groupRecords metrics metricResource metricScope
  let b := groups.foldl (fun acc (r, scopes) =>
    fieldMessage acc 1 (encodeResourceGroup encodeMetric r scopes)) {}
  ByteArray.mk b.data

end

end Otel.Otlp.Protobuf
