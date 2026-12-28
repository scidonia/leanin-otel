module

public import Otel.Value
public import Otel.Data
public import Otel.Clock
public import Otel.Export
import Std.Sync

/-!
Synchronous metric instruments and a meter provider.

Instruments group measurements by attributes independent of attribute order. Counters and
up-down counters aggregate sums, gauges retain the last value observed since the previous
collection, and every collection offers the resulting `MetricData` to the provider's export
queue without blocking the recorder.
-/

public section

namespace Otel

/-- Description, unit and creation options for an instrument. -/
structure InstrumentOptions where
  description : String := ""
  unit : String := ""
  deriving Repr, BEq, Inhabited

/-- Description, unit and creation options for a histogram. -/
structure HistogramOptions where
  description : String := ""
  unit : String := ""
  explicitBounds : List Float :=
    [0, 5, 10, 25, 50, 100, 250, 500, 1000, 2500, 5000, 10000]
  deriving Repr, BEq, Inhabited

/-- Synchronous monotonic counter. Records non-negative increments. -/
structure Counter where
  record : MetricNumber → Attributes → IO Unit

namespace Counter

/-- Add a floating-point increment. -/
def add (c : Counter) (value : Float) (attributes : Attributes := []) : IO Unit :=
  c.record (.double value) attributes

/-- Add an integer increment. -/
def addInt (c : Counter) (value : Int) (attributes : Attributes := []) : IO Unit :=
  c.record (.int value) attributes

end Counter

/-- Synchronous up-down counter. Records positive and negative increments; monotonic=false. -/
structure UpDownCounter where
  record : MetricNumber → Attributes → IO Unit

namespace UpDownCounter

/-- Add a floating-point increment. -/
def add (c : UpDownCounter) (value : Float) (attributes : Attributes := []) : IO Unit :=
  c.record (.double value) attributes

/-- Add an integer increment. -/
def addInt (c : UpDownCounter) (value : Int) (attributes : Attributes := []) : IO Unit :=
  c.record (.int value) attributes

end UpDownCounter

/-- Synchronous gauge. Records a last-value observation. -/
structure Gauge where
  record : MetricNumber → Attributes → IO Unit

namespace Gauge

/-- Record a floating-point observation. -/
def recordFloat (g : Gauge) (value : Float) (attributes : Attributes := []) : IO Unit :=
  g.record (.double value) attributes

/-- Record an integer observation. -/
def recordInt (g : Gauge) (value : Int) (attributes : Attributes := []) : IO Unit :=
  g.record (.int value) attributes

end Gauge

/-- Synchronous histogram with explicit bucket bounds. -/
structure Histogram where
  record : Float → Attributes → IO Unit

/-- Instrument factory bound to one provider and scope. -/
structure Meter where
  scope : Scope
  counter : String → InstrumentOptions → IO Counter
  upDownCounter : String → InstrumentOptions → IO UpDownCounter
  gauge : String → InstrumentOptions → IO Gauge
  histogram : String → HistogramOptions → IO Histogram

/-- Provider configuration. `queue = none` selects the inert no-op provider. -/
structure MeterProviderConfig where
  scope : Scope := {}
  resource : Resource := {}
  clock : Clock := Clock.system
  temporality : AggregationTemporality := .cumulative
  exportIntervalMs : Nat := 60000
  queue : Option (ExportQueue MetricData) := none

/-- Metrics provider bound to scope, resource, clock, temporality and export queue. -/
structure MeterProvider where
  scope : Scope
  resource : Resource
  clock : Clock
  temporality : AggregationTemporality
  meter : Meter
  /-- Collect all instruments once and offer resulting MetricData to the queue. -/
  collect : IO Unit
  /-- Collect once, then wait for the export queue to settle (`collect` + `queue.flush`). -/
  flush : IO Unit
  /-- Stop the periodic collector (idempotent); performs a final collect when configured. -/
  shutdown : IO Unit

private def attrCompare (a b : String × Value) : Ordering :=
  match compare a.1 b.1 with
  | .eq => compare (reprStr a.2) (reprStr b.2)
  | ord => ord

private def attrLE (a b : String × Value) : Bool :=
  match attrCompare a b with
  | .gt => false
  | _ => true

private def insertAttribute (entry : String × Value) :
    List (String × Value) → List (String × Value)
  | [] => [entry]
  | x :: xs =>
      if attrLE entry x then entry :: x :: xs else x :: insertAttribute entry xs

/-- Sort attributes by key, then by the value's representation, so any order yields one list. -/
private def canonicalAttributes (attributes : Attributes) : Attributes :=
  attributes.foldl (fun acc entry => insertAttribute entry acc) []

private def numberToFloat : MetricNumber → Float
  | .int i => i.toFloat
  | .double f => f

private def addNumber (a b : MetricNumber) : MetricNumber :=
  match a, b with
  | .int x, .int y => .int (x + y)
  | _, _ => .double (numberToFloat a + numberToFloat b)

private def addGroup (groups : List (Attributes × MetricNumber)) (attrs : Attributes)
    (value : MetricNumber) : List (Attributes × MetricNumber) :=
  let rec go : List (Attributes × MetricNumber) → List (Attributes × MetricNumber)
    | [] => [(attrs, value)]
    | (key, current) :: rest =>
        if key == attrs then
          (key, addNumber current value) :: rest
        else
          (key, current) :: go rest
  go groups

private structure HistogramGroup where
  count : Nat := 0
  sum : Float := 0
  min : Option Float := none
  max : Option Float := none
  bucketCounts : List Nat := []

private def emptyBuckets (bounds : List Float) : List Nat :=
  List.replicate (bounds.length + 1) 0

private def bucketIndex (bounds : List Float) (value : Float) : Nat :=
  let rec go : List Float → Nat → Nat
    | [], i => i
    | bound :: rest, i => if value ≤ bound then i else go rest (i + 1)
  go bounds 0

private def bumpBucket (index : Nat) : List Nat → List Nat
  | [] => []
  | count :: rest =>
      if index == 0 then (count + 1) :: rest
      else count :: bumpBucket (index - 1) rest

private def recordHistogramGroup (group : HistogramGroup) (value : Float)
    (bucket : Nat) : HistogramGroup :=
  { count := group.count + 1
    sum := group.sum + value
    min := some (match group.min with
      | none => value
      | some current => if value < current then value else current)
    max := some (match group.max with
      | none => value
      | some current => if value > current then value else current)
    bucketCounts := bumpBucket bucket group.bucketCounts }

private def addHistogramGroup (groups : List (Attributes × HistogramGroup))
    (attrs : Attributes) (value : Float) (bounds : List Float) :
    List (Attributes × HistogramGroup) :=
  let bucket := bucketIndex bounds value
  let rec go : List (Attributes × HistogramGroup) →
      List (Attributes × HistogramGroup)
    | [] =>
        [(attrs, recordHistogramGroup
          { bucketCounts := emptyBuckets bounds } value bucket)]
    | (key, group) :: rest =>
        if key == attrs then
          (key, recordHistogramGroup group value bucket) :: rest
        else
          (key, group) :: go rest
  go groups

private def putGroup (groups : List (Attributes × MetricNumber)) (attrs : Attributes)
    (value : MetricNumber) : List (Attributes × MetricNumber) :=
  let rec go : List (Attributes × MetricNumber) → List (Attributes × MetricNumber)
    | [] => [(attrs, value)]
    | (key, current) :: rest =>
        if key == attrs then
          (key, value) :: rest
        else
          (key, current) :: go rest
  go groups

private structure ProviderState where
  collectors : List (IO (Option MetricData)) := []
  startUnixNano : Nat := 0
  stopped : Bool := false
  workerTask : Option (Task (Except IO.Error Unit)) := none

private def registerCollector (providerState : Std.Mutex ProviderState)
    (collector : IO (Option MetricData)) : IO Unit := do
  providerState.atomically do
    modify fun st => { st with collectors := st.collectors ++ [collector] }

private structure SumState where
  windowStart : Nat := 0
  groups : List (Attributes × MetricNumber) := []

private structure HistogramState where
  windowStart : Nat := 0
  groups : List (Attributes × HistogramGroup) := []

private def sumCollector (name : String) (options : InstrumentOptions) (monotonic : Bool)
    (scope : Scope) (resource : Resource) (temporality : AggregationTemporality)
    (clock : Clock) (state : Std.Mutex SumState) : IO (Option MetricData) := do
  let now ← clock.nowUnixNanos
  let (startUnixNano, groups) ← state.atomically do
    let current ← get
    match temporality with
    | .cumulative =>
        pure (current.windowStart, current.groups)
    | .delta =>
        set ({ windowStart := now, groups := [] } : SumState)
        pure (current.windowStart, current.groups)
  if groups.isEmpty then
    pure none
  else
    let points := groups.map fun (attrs, value) =>
      ({ timeUnixNano := now
         value := value
         startUnixNano := startUnixNano
         attributes := attrs } : NumberPoint)
    pure (some (.sum {
      name := name
      points := points
      description := options.description
      unit := options.unit
      temporality := temporality
      monotonic := monotonic
      resource := resource
      scope := scope }))

private def gaugeCollector (name : String) (options : InstrumentOptions)
    (scope : Scope) (resource : Resource) (clock : Clock)
    (state : Std.Mutex (List (Attributes × MetricNumber))) : IO (Option MetricData) := do
  let groups ← state.atomically do
    let current ← get
    set ([] : List (Attributes × MetricNumber))
    pure current
  if groups.isEmpty then
    pure none
  else
    let now ← clock.nowUnixNanos
    let points := groups.map fun (attrs, value) =>
      ({ timeUnixNano := now
         value := value
         startUnixNano := 0
         attributes := attrs } : NumberPoint)
    pure (some (.gauge {
      name := name
      points := points
      description := options.description
      unit := options.unit
      resource := resource
      scope := scope }))

private def histogramCollector (name : String) (options : HistogramOptions)
    (scope : Scope) (resource : Resource) (temporality : AggregationTemporality)
    (clock : Clock) (state : Std.Mutex HistogramState) :
    IO (Option MetricData) := do
  let now ← clock.nowUnixNanos
  let (startUnixNano, groups) ← state.atomically do
    let current ← get
    match temporality with
    | .cumulative =>
        pure (current.windowStart, current.groups)
    | .delta =>
        set ({ windowStart := now, groups := [] } : HistogramState)
        pure (current.windowStart, current.groups)
  if groups.isEmpty then
    pure none
  else
    let points := groups.map fun (attrs, group) =>
      ({ timeUnixNano := now
         count := group.count
         explicitBounds := options.explicitBounds
         bucketCounts := group.bucketCounts
         startUnixNano := startUnixNano
         attributes := attrs
         sum := some group.sum
         min := group.min
         max := group.max } : HistogramPoint)
    pure (some (.histogram {
      name := name
      points := points
      description := options.description
      unit := options.unit
      temporality := temporality
      resource := resource
      scope := scope }))

private def sumRecorder (state : Std.Mutex SumState) :
    MetricNumber → Attributes → IO Unit := fun value attributes => do
  let attrs := canonicalAttributes attributes
  state.atomically do
    modify fun st => { st with groups := addGroup st.groups attrs value }

private def makeCounter (providerState : Std.Mutex ProviderState) (scope : Scope)
    (resource : Resource) (clock : Clock) (temporality : AggregationTemporality)
    (startUnixNano : Nat) (name : String)
    (options : InstrumentOptions) : IO Counter := do
  let state ← Std.Mutex.new
    ({ windowStart := startUnixNano, groups := [] } : SumState)
  registerCollector providerState
    (sumCollector name options true scope resource temporality clock state)
  pure { record := sumRecorder state }

private def makeUpDownCounter (providerState : Std.Mutex ProviderState) (scope : Scope)
    (resource : Resource) (clock : Clock) (temporality : AggregationTemporality)
    (startUnixNano : Nat) (name : String)
    (options : InstrumentOptions) : IO UpDownCounter := do
  let state ← Std.Mutex.new
    ({ windowStart := startUnixNano, groups := [] } : SumState)
  registerCollector providerState
    (sumCollector name options false scope resource temporality clock state)
  pure { record := sumRecorder state }

private def makeHistogram (providerState : Std.Mutex ProviderState) (scope : Scope)
    (resource : Resource) (clock : Clock) (temporality : AggregationTemporality)
    (startUnixNano : Nat) (name : String)
    (options : HistogramOptions) : IO Histogram := do
  let state ← Std.Mutex.new
    ({ windowStart := startUnixNano, groups := [] } : HistogramState)
  registerCollector providerState
    (histogramCollector name options scope resource temporality clock state)
  pure {
    record := fun value attributes => do
      let attrs := canonicalAttributes attributes
      state.atomically do
        modify fun st =>
          { st with
            groups := addHistogramGroup st.groups attrs value options.explicitBounds } }

private def makeGauge (providerState : Std.Mutex ProviderState) (scope : Scope)
    (resource : Resource) (clock : Clock) (name : String)
    (options : InstrumentOptions) : IO Gauge := do
  let state ← Std.Mutex.new ([] : List (Attributes × MetricNumber))
  registerCollector providerState (gaugeCollector name options scope resource clock state)
  pure {
    record := fun value attributes => do
      let attrs := canonicalAttributes attributes
      state.atomically do
        modify fun groups => putGroup groups attrs value }

private def meterWithQueue (providerState : Std.Mutex ProviderState) (scope : Scope)
    (resource : Resource) (clock : Clock) (temporality : AggregationTemporality)
    (startUnixNano : Nat) : Meter :=
  {
    scope := scope
    counter := fun name options =>
      makeCounter providerState scope resource clock temporality startUnixNano name options
    upDownCounter := fun name options =>
      makeUpDownCounter providerState scope resource clock temporality startUnixNano name options
    gauge := fun name options =>
      makeGauge providerState scope resource clock name options
    histogram := fun name options =>
      makeHistogram providerState scope resource clock temporality startUnixNano name options }

private def inertMeter (scope : Scope) : Meter :=
  {
    scope := scope
    counter := fun _ _ => pure { record := fun _ _ => pure () }
    upDownCounter := fun _ _ => pure { record := fun _ _ => pure () }
    gauge := fun _ _ => pure { record := fun _ _ => pure () }
    histogram := fun _ _ => pure { record := fun _ _ => pure () } }

private def inertProvider (scope : Scope) (resource : Resource) (clock : Clock)
    (temporality : AggregationTemporality) : MeterProvider :=
  {
    scope := scope
    resource := resource
    clock := clock
    temporality := temporality
    meter := inertMeter scope
    collect := pure ()
    flush := pure ()
    shutdown := pure () }

private partial def periodicWorker (state : Std.Mutex ProviderState) (clock : Clock)
    (intervalNanos : Nat) (initialDeadline : Nat) (collect : IO Unit) : IO Unit := do
  let mut deadline := initialDeadline
  let mut running := true
  while running do
    let stopped ← state.atomically do
      pure (← get).stopped
    if stopped then
      running := false
    else
      let now ← clock.monoNanos
      if now >= deadline then
        collect
        deadline := now + intervalNanos
      else
        IO.sleep 5

namespace MeterProvider

/-- Create a configured provider. A `none` queue yields the inert no-op provider. -/
def create (config : MeterProviderConfig := {}) : IO MeterProvider := do
  match config.queue with
  | none =>
      pure (inertProvider config.scope config.resource config.clock config.temporality)
  | some queue =>
      let startUnixNano ← config.clock.nowUnixNanos
      let state ← Std.Mutex.new
        ({ collectors := [], startUnixNano := startUnixNano, stopped := false } : ProviderState)
      let collectMutex ← Std.Mutex.new (() : Unit)
      let meter := meterWithQueue state config.scope config.resource config.clock
        config.temporality startUnixNano
      let collect : IO Unit := do
        collectMutex.atomically do
          let collectors ← state.atomically do pure (← get).collectors
          for collector in collectors do
            match (← collector) with
            | some data => do
                let _ ← queue.enqueue data
                pure ()
            | none => pure ()
      let flush : IO Unit := do
        collect
        queue.flush
      if config.exportIntervalMs > 0 then
        let creationMono ← config.clock.monoNanos
        let intervalNanos := config.exportIntervalMs * 1_000_000
        let worker ← IO.asTask
          (periodicWorker state config.clock intervalNanos
            (creationMono + intervalNanos) collect)
          Task.Priority.dedicated
        state.atomically do
          modify fun st => { st with workerTask := some worker }
      let shutdown : IO Unit := do
        let (stoppedAlready, workerTask) ← state.atomically do
          let current ← get
          if current.stopped then
            pure (true, current.workerTask)
          else
            set { current with stopped := true }
            pure (false, current.workerTask)
        match workerTask with
        | some task =>
            let _ := task.get
            pure ()
        | none => pure ()
        if !stoppedAlready then
          collect
      pure {
        scope := config.scope
        resource := config.resource
        clock := config.clock
        temporality := config.temporality
        meter := meter
        collect := collect
        flush := flush
        shutdown := shutdown }

/-- Inert provider with no-op instruments, no collection and no export. -/
def inert (scope : Scope := {}) (resource : Resource := {}) : MeterProvider :=
  inertProvider scope resource Clock.system .cumulative

end MeterProvider

end Otel
