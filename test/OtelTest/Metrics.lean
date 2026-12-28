import OtelTest.Foundation
import Otel
import Otel.Metrics
import Otel.Metrics.Provider
import Otel.Testing
import Otel.Export

namespace OtelTest

private def awaitTaskM {α : Type} (t : Task α) (timeoutMs : Nat := 3000) : IO (Option α) := do
  let mut waited := 0
  while !(← IO.hasFinished t) && waited < timeoutMs do
    IO.sleep 5
    waited := waited + 5
  if ← IO.hasFinished t then
    pure (some t.get)
  else
    pure none

private def runBoundedM {α : Type} (act : IO α) (timeoutMs : Nat := 3000) :
    IO (Option α) := do
  let t ← IO.asTask act
  match ← awaitTaskM t timeoutMs with
  | some (Except.ok a) => pure (some a)
  | some (Except.error _) => pure none
  | none => pure none

private def shutdownProviderBounded (provider : Otel.MeterProvider) : IO Unit := do
  let _ ← runBoundedM provider.shutdown 3000
  pure ()

private def shutdownQueueBounded (queue : Otel.ExportQueue Otel.MetricData) : IO Unit := do
  let _ ← runBoundedM queue.shutdown 3000
  pure ()

private def waitUntilBounded (cond : IO Bool) (timeoutMs : Nat := 3000) : IO Bool := do
  let mut waited := 0
  let mut satisfied ← cond
  while !satisfied && waited < timeoutMs do
    IO.sleep 5
    waited := waited + 5
    let next ← cond
    satisfied := next
  pure satisfied

private def awaitTasksBounded {α : Type} (tasks : List (Task α)) (timeoutMs : Nat := 3000) :
    IO (Option (List α)) := do
  let mut waited := 0
  let mut allDone := false
  while !allDone && waited < timeoutMs do
    allDone := true
    for t in tasks do
      if !(← IO.hasFinished t) then
        allDone := false
    if !allDone then
      IO.sleep 5
      waited := waited + 5
  if allDone then
    pure (some (tasks.map (fun t => t.get)))
  else
    pure none

private def metricScope : Otel.Scope := { name := "metrics-test", version := "1.0" }

private def metricResource : Otel.Resource :=
  { attributes := [("service.name", (("checkout" : String) : Otel.Value))] }

private def onlyMetric? (records : List Otel.MetricData) : Option Otel.MetricData :=
  match records with
  | [m] => some m
  | _ => none

private def at? (points : List Otel.NumberPoint) (i : Nat) : Option Otel.NumberPoint :=
  match points.drop i with
  | p :: _ => some p
  | [] => none

private def checkM1 (h : Harness) : IO Unit := do
  let clock ← Otel.Testing.ManualClock.new 1000 0
  let exporter ← Otel.Testing.InMemoryExporter.new (α := Otel.MetricData) "metrics-m1"
  let queue ← Otel.ExportQueue.create .metrics exporter.exporter
    { capacity := 64, batchSize := 1, batchDelayMillis := 0 }
  let provider ← Otel.MeterProvider.create
    { scope := metricScope, resource := metricResource, clock := clock.clock,
      temporality := .cumulative, exportIntervalMs := 0, queue := some queue }
  try
    let counter ← provider.meter.counter "requests"
      { description := "total requests", unit := "1" }
    let a : Otel.Attributes := [("route", Otel.Value.string "/a")]
    let b : Otel.Attributes := [("route", Otel.Value.string "/b")]
    counter.addInt 3 a
    counter.addInt 4 a
    counter.add 1.5 a
    counter.addInt 2 b
    clock.setUnixNanos 2000
    provider.flush
    let records ← exporter.records
    let sumOpt : Option Otel.SumData :=
      match onlyMetric? records with
      | some (.sum d) => some d
      | _ => none
    check h "M1 counter emits one cumulative sum with monotonic true"
      (match onlyMetric? records with
       | some (.sum d) => d.monotonic
       | _ => false)
    check h "M1 sum metadata matches instrument and provider"
      (match sumOpt with
       | some d =>
           d.name == "requests" && d.description == "total requests" &&
           d.unit == "1" && d.monotonic == true &&
           d.temporality == .cumulative &&
           d.resource == metricResource && d.scope == metricScope
       | none => false)
    let points := match sumOpt with | some d => d.points | none => []
    let p0 := at? points 0
    let p1 := at? points 1
    check h "M1 int additions aggregate to exact int value"
      (match p1 with
       | some p =>
           p.attributes == [("route", Otel.Value.string "/b")] &&
           p.value == Otel.MetricNumber.int 2
       | none => false)
    check h "M1 mixed additions aggregate to exact double value"
      (match p0 with
       | some p =>
           p.attributes == [("route", Otel.Value.string "/a")] &&
           p.value == Otel.MetricNumber.double 8.5
       | none => false)
    check h "M1 separate attribute group produces its own point"
      (points.length == 2 &&
       (match p0, p1 with
        | some a, some b =>
            a.attributes == [("route", Otel.Value.string "/a")] &&
            b.attributes == [("route", Otel.Value.string "/b")]
        | _, _ => false))
    check h "M1 sum point start is provider creation time"
      (points.length == 2 && points.all (fun p => p.startUnixNano == 1000))
    check h "M1 sum point time is collection time"
      (points.length == 2 && points.all (fun p => p.timeUnixNano == 2000))
  finally
    shutdownProviderBounded provider
    shutdownQueueBounded queue

private def checkM2 (h : Harness) : IO Unit := do
  let clock ← Otel.Testing.ManualClock.new 1000 0
  let exporter ← Otel.Testing.InMemoryExporter.new (α := Otel.MetricData) "metrics-m2"
  let queue ← Otel.ExportQueue.create .metrics exporter.exporter
    { capacity := 64, batchSize := 1, batchDelayMillis := 0 }
  let provider ← Otel.MeterProvider.create
    { scope := metricScope, resource := metricResource, clock := clock.clock,
      temporality := .cumulative, exportIntervalMs := 0, queue := some queue }
  try
    let updown ← provider.meter.upDownCounter "active"
      { description := "active leases", unit := "{lease}" }
    let p1Attrs : Otel.Attributes := [("pool", Otel.Value.string "p1")]
    let p2Attrs : Otel.Attributes := [("pool", Otel.Value.string "p2")]
    updown.addInt 5 p1Attrs
    updown.addInt (-2) p1Attrs
    updown.add (-0.5) p1Attrs
    updown.addInt (-5) p2Attrs
    clock.setUnixNanos 2000
    provider.flush
    let records ← exporter.records
    let sumOpt : Option Otel.SumData :=
      match onlyMetric? records with
      | some (.sum d) => some d
      | _ => none
    check h "M2 updown emits one non-monotonic cumulative sum"
      (match onlyMetric? records with
       | some (.sum d) => !d.monotonic && d.temporality == .cumulative
       | _ => false)
    check h "M2 updown metadata matches instrument and provider"
      (match sumOpt with
       | some d =>
           d.name == "active" && d.description == "active leases" &&
           d.unit == "{lease}" && d.monotonic == false &&
           d.temporality == .cumulative &&
           d.resource == metricResource && d.scope == metricScope
       | none => false)
    let points := match sumOpt with | some d => d.points | none => []
    let p0 := at? points 0
    let p1 := at? points 1
    check h "M2 signed int additions aggregate to exact int value"
      (match p1 with
       | some p =>
           p.attributes == [("pool", Otel.Value.string "p2")] &&
           p.value == Otel.MetricNumber.int (-5)
       | none => false)
    check h "M2 mixed signed additions aggregate to exact double value"
      (match p0 with
       | some p =>
           p.attributes == [("pool", Otel.Value.string "p1")] &&
           p.value == Otel.MetricNumber.double 2.5
       | none => false)
    check h "M2 updown point timestamps match provider start and collection time"
      (points.length == 2 &&
       (match p0, p1 with
        | some a, some b =>
            a.attributes == [("pool", Otel.Value.string "p1")] &&
            b.attributes == [("pool", Otel.Value.string "p2")] &&
            a.startUnixNano == 1000 && a.timeUnixNano == 2000 &&
            b.startUnixNano == 1000 && b.timeUnixNano == 2000
        | _, _ => false))
  finally
    shutdownProviderBounded provider
    shutdownQueueBounded queue

private def checkM3 (h : Harness) : IO Unit := do
  let clock ← Otel.Testing.ManualClock.new 1000 0
  let exporter ← Otel.Testing.InMemoryExporter.new (α := Otel.MetricData) "metrics-m3"
  let queue ← Otel.ExportQueue.create .metrics exporter.exporter
    { capacity := 64, batchSize := 1, batchDelayMillis := 0 }
  let provider ← Otel.MeterProvider.create
    { scope := metricScope, resource := metricResource, clock := clock.clock,
      temporality := .cumulative, exportIntervalMs := 0, queue := some queue }
  try
    let gauge ← provider.meter.gauge "temperature"
      { description := "room temperature", unit := "Cel" }
    let a : Otel.Attributes := [("room", Otel.Value.string "a")]
    let b : Otel.Attributes := [("room", Otel.Value.string "b")]
    gauge.recordInt 10 a
    gauge.recordInt 20 a
    gauge.recordFloat 1.5 b
    clock.setUnixNanos 2000
    provider.flush
    let firstBatches ← exporter.batches
    let gaugeOpt : Option Otel.GaugeData :=
      match firstBatches with
      | [batch] =>
          match batch with
          | [.gauge d] => some d
          | _ => none
      | _ => none
    check h "M3 gauge emits one point per observed attribute group"
      (match gaugeOpt with
       | some d =>
           d.points.length == 2 &&
           (match at? d.points 0, at? d.points 1 with
            | some pa, some pb =>
                pa.attributes == [("room", Otel.Value.string "a")] &&
                pb.attributes == [("room", Otel.Value.string "b")] &&
                pb.value == Otel.MetricNumber.double 1.5
            | _, _ => false)
       | none => false)
    check h "M3 later record before collection replaces earlier value"
      (match gaugeOpt with
       | some d =>
           match at? d.points 0 with
           | some pa =>
               pa.attributes == [("room", Otel.Value.string "a")] &&
               pa.value == Otel.MetricNumber.int 20
           | none => false
       | none => false)
    check h "M3 gauge point start is zero and time is collection time"
      (match gaugeOpt with
       | some d =>
           d.points.length == 2 &&
           d.points.all (fun p => p.startUnixNano == 0 && p.timeUnixNano == 2000)
       | none => false)
    check h "M3 gauge metadata matches instrument and provider"
      (match gaugeOpt with
       | some d =>
           d.name == "temperature" && d.description == "room temperature" &&
           d.unit == "Cel" && d.resource == metricResource && d.scope == metricScope
       | none => false)
    clock.setUnixNanos 3000
    provider.flush
    let batches ← exporter.batches
    let records ← exporter.records
    check h "M3 second collection without observations emits no gauge metric"
      (batches.length == 1 && records.length == 1)
    checkEq h "M3 exporter retains exactly the first gauge batch"
      batches firstBatches
  finally
    shutdownProviderBounded provider
    shutdownQueueBounded queue

private def checkM5 (h : Harness) : IO Unit := do
  let clock ← Otel.Testing.ManualClock.new 1000 0
  let exporter ← Otel.Testing.InMemoryExporter.new (α := Otel.MetricData) "metrics-m5"
  let queue ← Otel.ExportQueue.create .metrics exporter.exporter
    { capacity := 64, batchSize := 1, batchDelayMillis := 0 }
  let provider ← Otel.MeterProvider.create
    { scope := metricScope, resource := metricResource, clock := clock.clock,
      temporality := .cumulative, exportIntervalMs := 0, queue := some queue }
  try
    let counter ← provider.meter.counter "grouped" {}
    counter.addInt 1 [("b", Otel.Value.int 2), ("a", Otel.Value.int 1)]
    counter.addInt 2 [("a", Otel.Value.int 1), ("b", Otel.Value.int 2)]
    counter.addInt 4 [("k", Otel.Value.string "y"), ("k", Otel.Value.string "x")]
    counter.addInt 6 [("k", Otel.Value.string "x"), ("k", Otel.Value.string "y")]
    counter.addInt 7 [("a", Otel.Value.int 9), ("b", Otel.Value.int 2)]
    clock.setUnixNanos 2000
    provider.flush
    let records ← exporter.records
    let sumOpt : Option Otel.SumData :=
      match onlyMetric? records with
      | some (.sum d) => some d
      | _ => none
    let points := match sumOpt with | some d => d.points | none => []
    let p0 := at? points 0
    let p1 := at? points 1
    let p2 := at? points 2
    let abAttrs : Otel.Attributes :=
      [("a", Otel.Value.int 1), ("b", Otel.Value.int 2)]
    let kAttrs : Otel.Attributes :=
      [("k", Otel.Value.string "x"), ("k", Otel.Value.string "y")]
    let ab9Attrs : Otel.Attributes :=
      [("a", Otel.Value.int 9), ("b", Otel.Value.int 2)]
    check h "M5 permuted attribute orders produce one point"
      (points.length == 3 &&
       (points.filter (fun p => p.attributes == abAttrs)).length == 1 &&
       points.all (fun p => p.startUnixNano == 1000 && p.timeUnixNano == 2000))
    check h "M5 grouped counter sums both permuted records"
      (match sumOpt, p0 with
       | some d, some p =>
           d.name == "grouped" && d.monotonic == true &&
           d.temporality == .cumulative &&
           p.attributes == abAttrs && p.value == Otel.MetricNumber.int 3
       | _, _ => false)
    check h "M5 canonical attribute list is sorted by key then value"
      (match p0, p2 with
       | some pa, some pc =>
           pa.attributes == abAttrs && pc.attributes == ab9Attrs
       | _, _ => false)
    check h "M5 duplicate-key pairs in either order group into one point"
      (match p1 with
       | some p =>
           p.attributes == kAttrs && p.value == Otel.MetricNumber.int 10 &&
           (points.filter (fun q => q.attributes == kAttrs)).length == 1
       | none => false)
    check h "M5 duplicate-key canonical list retains all pairs"
      (match p1 with
       | some p => p.attributes == kAttrs
       | none => false)
    check h "M5 distinct attribute pairs produce separate points"
      (match p2 with
       | some p =>
           p.attributes == ab9Attrs && p.value == Otel.MetricNumber.int 7
       | none => false)
  finally
    shutdownProviderBounded provider
    shutdownQueueBounded queue

private def checkM8 (h : Harness) : IO Unit := do
  let clock ← Otel.Testing.ManualClock.new 1000 0
  let exporter ← Otel.Testing.InMemoryExporter.new (α := Otel.MetricData) "metrics-m8"
  let queue ← Otel.ExportQueue.create .metrics exporter.exporter
    { capacity := 64, batchSize := 1, batchDelayMillis := 0 }
  let provider ← Otel.MeterProvider.create
    { scope := metricScope, resource := metricResource, clock := clock.clock,
      temporality := .cumulative, exportIntervalMs := 0, queue := some queue }
  try
    let counter ← provider.meter.counter "flushes"
      { description := "flush check", unit := "1" }
    provider.flush
    let firstBatches ← exporter.batches
    let firstRecords ← exporter.records
    let st0 ← queue.stats
    check h "M8 flush with no records emits no metric batch"
      (firstBatches.isEmpty && firstRecords.isEmpty &&
       st0.accepted == 0 && st0.exportedRecords == 0 &&
       st0.pendingRecords == 0 && st0.inFlightRecords == 0)
    clock.setUnixNanos 2500
    counter.addInt 5 [("route", Otel.Value.string "/f")]
    provider.flush
    let batches ← exporter.batches
    let records ← exporter.records
    let st ← queue.stats
    check h "M8 flush delivers recorded metric to in-memory exporter"
      (batches.length == 1 &&
       (match batches with
        | [batch] => batch.length == 1
        | _ => false) &&
       records.length == 1)
    check h "M8 flush waits for queue export before returning"
      (st.exportedRecords == 1 && st.pendingRecords == 0 && st.inFlightRecords == 0)
    check h "M8 post-flush queue stats show one exported record with none pending or in flight"
      (st.accepted == 1 && st.exportedRecords == 1 &&
       st.pendingRecords == 0 && st.inFlightRecords == 0 &&
       st.overflowDrops == 0 && st.failedRecords == 0)
    check h "M8 exporter batch holds one cumulative sum for the instrument"
      (match onlyMetric? records with
       | some (.sum d) =>
           d.name == "flushes" && d.description == "flush check" &&
           d.unit == "1" && d.monotonic == true &&
           d.temporality == .cumulative &&
           d.resource == metricResource && d.scope == metricScope &&
           d.points ==
             [{ timeUnixNano := 2500, value := Otel.MetricNumber.int 5,
                startUnixNano := 1000,
                attributes := [("route", Otel.Value.string "/f")] }]
       | _ => false)
  finally
    shutdownProviderBounded provider
    shutdownQueueBounded queue

private def checkM11 (h : Harness) : IO Unit := do
  let clock ← Otel.Testing.ManualClock.new 42 7
  let scope : Otel.Scope := { name := "inert-scope", version := "2.0" }
  let resource : Otel.Resource :=
    { attributes := [("service.name", (("none" : String) : Otel.Value))] }
  let unrelatedExporter ←
    Otel.Testing.InMemoryExporter.new (α := Otel.MetricData) "unrelated"
  let unrelatedQueue ← Otel.ExportQueue.create .metrics unrelatedExporter.exporter
    { capacity := 64, batchSize := 1, batchDelayMillis := 0 }
  let created ← Otel.MeterProvider.create
    { scope := scope, resource := resource, clock := clock.clock,
      temporality := .delta, exportIntervalMs := 10, queue := none }
  let inertP := Otel.MeterProvider.inert scope resource
  try
    let createdWall ← created.clock.nowUnixNanos
    let createdMono ← created.clock.monoNanos
    check h "M11 create without queue returns inert provider preserving scope resource clock and temporality"
      (created.scope == scope && created.resource == resource &&
       created.temporality == .delta &&
       createdWall == 42 && createdMono == 7 &&
       created.meter.scope == scope)
    check h "M11 inert provider preserves scope resource and cumulative temporality"
      (inertP.scope == scope && inertP.resource == resource &&
       inertP.temporality == .cumulative && inertP.meter.scope == scope)
    let createInstruments (p : Otel.MeterProvider) :
        IO (Option (Otel.Counter × Otel.UpDownCounter × Otel.Gauge)) :=
      runBoundedM (do
        let c ← p.meter.counter "inert-counter" {}
        let u ← p.meter.upDownCounter "inert-updown" {}
        let g ← p.meter.gauge "inert-gauge" {}
        pure (c, u, g))
    let recInstruments
        (made : Option (Otel.Counter × Otel.UpDownCounter × Otel.Gauge)) : IO Bool := do
      match made with
      | none => pure false
      | some (c, u, g) =>
          let r ← runBoundedM (do
            c.addInt 1 []
            c.add 1.5 []
            u.addInt (-1) []
            u.add (-0.5) []
            g.recordInt 3 []
            g.recordFloat 2.5 [])
          pure r.isSome
    let madeCreated ← createInstruments created
    let madeInert ← createInstruments inertP
    check h "M11 inert provider creates instruments of every kind"
      (madeCreated.isSome && madeInert.isSome)
    let recCreated ← recInstruments madeCreated
    let recInert ← recInstruments madeInert
    check h "M11 recording on inert instruments completes safely"
      (recCreated && recInert)
    let lifeCreated ← runBoundedM (do
      created.collect
      created.flush
      created.shutdown)
    let lifeInert ← runBoundedM (do
      inertP.collect
      inertP.flush
      inertP.shutdown)
    check h "M11 inert collect flush and shutdown complete safely"
      (lifeCreated.isSome && lifeInert.isSome)
    let shutdownCreated ← runBoundedM created.shutdown
    let shutdownInert ← runBoundedM inertP.shutdown
    check h "M11 inert shutdown is idempotent"
      (shutdownCreated.isSome && shutdownInert.isSome)
    let batches ← unrelatedExporter.batches
    let records ← unrelatedExporter.records
    let st ← unrelatedQueue.stats
    check h "M11 inert operations do not export to an unrelated in-memory exporter"
      (batches.isEmpty && records.isEmpty &&
       st.accepted == 0 && st.exportedRecords == 0)
  finally
    shutdownQueueBounded unrelatedQueue

private def checkM4 (h : Harness) : IO Unit := do
  let clock ← Otel.Testing.ManualClock.new 1000 0
  let exporter ← Otel.Testing.InMemoryExporter.new (α := Otel.MetricData) "metrics-m4"
  let queue ← Otel.ExportQueue.create .metrics exporter.exporter
    { capacity := 64, batchSize := 1, batchDelayMillis := 0 }
  let provider ← Otel.MeterProvider.create
    { scope := metricScope, resource := metricResource, clock := clock.clock,
      temporality := .cumulative, exportIntervalMs := 0, queue := some queue }
  try
    let histogram ← provider.meter.histogram "latency"
      { description := "request latency", unit := "ms", explicitBounds := [0, 5, 10] }
    let _ ← provider.meter.histogram "unrecorded"
      { description := "unused histogram", unit := "ms", explicitBounds := [1, 2] }
    let a : Otel.Attributes := [("route", Otel.Value.string "/a")]
    let bInput : Otel.Attributes :=
      [("route", Otel.Value.string "/b"), ("method", Otel.Value.string "GET")]
    let bCanonical : Otel.Attributes :=
      [("method", Otel.Value.string "GET"), ("route", Otel.Value.string "/b")]
    histogram.record (-2.5) a
    histogram.record 0 a
    histogram.record 2.5 a
    histogram.record 5 a
    histogram.record 7.5 a
    histogram.record 10 a
    histogram.record 15.5 a
    histogram.record 1.5 bInput
    histogram.record 12 bInput
    clock.setUnixNanos 2000
    provider.flush
    let records ← exporter.records
    let batches ← exporter.batches
    let histOpt : Option Otel.HistogramData :=
      match onlyMetric? records with
      | some (.histogram d) => some d
      | _ => none
    check h "M4 histogram emits one cumulative histogram metric"
      (match onlyMetric? records with
       | some (.histogram d) =>
           d.temporality == .cumulative &&
           batches.length == 1 &&
           (match batches, records with
            | [batch], [m] => batch == [m]
            | _, _ => false)
       | _ => false)
    check h "M4 histogram with no records emits no metric"
      (records.length == 1 && batches.length == 1 &&
       (match onlyMetric? records with
        | some (.histogram d) => d.name == "latency"
        | _ => false))
    check h "M4 histogram metadata matches instrument and provider"
      (match histOpt with
       | some d =>
           d.name == "latency" && d.description == "request latency" &&
           d.unit == "ms" && d.temporality == .cumulative &&
           d.resource == metricResource && d.scope == metricScope
       | none => false)
    let points := match histOpt with | some d => d.points | none => []
    let pointFor (attrs : Otel.Attributes) : Option Otel.HistogramPoint :=
      points.find? (fun p => p.attributes == attrs)
    let paOpt := pointFor a
    let pbOpt := pointFor bCanonical
    check h "M4 histogram explicit bounds are preserved exactly"
      (points.length == 2 &&
       points.all (fun p => p.explicitBounds == ([0, 5, 10] : List Float)))
    check h "M4 histogram point buckets have length bounds plus one"
      (points.length == 2 && points.all (fun p => p.bucketCounts.length == 4))
    check h "M4 values below first bound and equal to bounds count inclusively"
      (match paOpt with
       | some p => p.attributes == a && p.bucketCounts == [2, 2, 2, 1]
       | none => false)
    check h "M4 value above last bound counts in the overflow bucket"
      (match paOpt with
       | some p =>
           (match p.bucketCounts.drop 3 with
            | n :: _ => n == 1
            | [] => false)
       | none => false)
    check h "M4 histogram count sum min and max are exact"
      (match paOpt with
       | some p =>
           p.count == 7 && p.sum == some 38.0 &&
           p.min == some (-2.5) && p.max == some 15.5
       | none => false)
    check h "M4 histogram has one point per attribute group"
      (points.length == 2 &&
       (points.filter (fun p => p.attributes == a)).length == 1 &&
       (points.filter (fun p => p.attributes == bCanonical)).length == 1)
    check h "M4 histogram canonical attributes retain all pairs"
      (match pbOpt with
       | some p => p.attributes == bCanonical
       | none => false)
    check h "M4 second group bucket counts and statistics are exact"
      (match pbOpt with
       | some p =>
           p.attributes == bCanonical &&
           p.bucketCounts == [0, 1, 0, 1] && p.count == 2 &&
           p.sum == some 13.5 && p.min == some 1.5 && p.max == some 12.0
       | none => false)
    check h "M4 histogram point timestamps match provider start and collection time"
      (points.length == 2 &&
       points.all (fun p => p.startUnixNano == 1000 && p.timeUnixNano == 2000))
  finally
    shutdownProviderBounded provider
    shutdownQueueBounded queue

private def checkM6 (h : Harness) : IO Unit := do
  let clock ← Otel.Testing.ManualClock.new 1000 0
  let exporter ← Otel.Testing.InMemoryExporter.new (α := Otel.MetricData) "metrics-m6"
  let queue ← Otel.ExportQueue.create .metrics exporter.exporter
    { capacity := 64, batchSize := 1, batchDelayMillis := 0 }
  let provider ← Otel.MeterProvider.create
    { scope := metricScope, resource := metricResource, clock := clock.clock,
      temporality := .cumulative, exportIntervalMs := 0, queue := some queue }
  try
    let counter ← provider.meter.counter "cumulative_requests"
      { description := "cumulative requests", unit := "1" }
    let histogram ← provider.meter.histogram "cumulative_latency"
      { description := "cumulative latency", unit := "ms", explicitBounds := [0, 5, 10] }
    let a : Otel.Attributes := [("route", Otel.Value.string "/a")]
    counter.addInt 3 a
    counter.add 1.5 a
    histogram.record 2.0 a
    histogram.record 7.5 a
    clock.setUnixNanos 2000
    provider.flush
    let records1 ← exporter.records
    let batches1 ← exporter.batches
    let sums1 := records1.filterMap fun m =>
      match m with
      | .sum d => if d.name == "cumulative_requests" then some d else none
      | _ => none
    let hists1 := records1.filterMap fun m =>
      match m with
      | .histogram d => if d.name == "cumulative_latency" then some d else none
      | _ => none
    let sum1Opt : Option Otel.SumData :=
      match sums1 with
      | [d] => some d
      | _ => none
    let hist1Opt : Option Otel.HistogramData :=
      match hists1 with
      | [d] => some d
      | _ => none
    check h "M6 first cumulative collection emits sum and histogram metrics"
      (records1.length == 2 && sums1.length == 1 && hists1.length == 1 &&
       batches1.length == 2 &&
       batches1.all (fun batch =>
         match batch with
         | [m] => records1.contains m
         | _ => false))
    check h "M6 first cumulative sum metadata and value are exact"
      (match sum1Opt with
       | some d =>
           d.name == "cumulative_requests" &&
           d.description == "cumulative requests" && d.unit == "1" &&
           d.monotonic == true && d.temporality == .cumulative &&
           d.resource == metricResource && d.scope == metricScope &&
           (match d.points with
            | [p] => p.attributes == a && p.value == Otel.MetricNumber.double 4.5
            | _ => false)
       | none => false)
    check h "M6 first cumulative histogram statistics and buckets are exact"
      (match hist1Opt with
       | some d =>
           d.name == "cumulative_latency" &&
           d.description == "cumulative latency" && d.unit == "ms" &&
           d.temporality == .cumulative &&
           d.resource == metricResource && d.scope == metricScope &&
           (match d.points with
            | [p] =>
                p.attributes == a &&
                p.explicitBounds == ([0, 5, 10] : List Float) &&
                p.bucketCounts == [0, 1, 1, 0] && p.count == 2 &&
                p.sum == some 9.5 && p.min == some 2.0 && p.max == some 7.5
            | _ => false)
       | none => false)
    check h "M6 first collection points start at provider creation and time at collection"
      (match sum1Opt, hist1Opt with
       | some s, some d =>
           s.points.length == 1 && d.points.length == 1 &&
           s.points.all (fun p => p.startUnixNano == 1000 && p.timeUnixNano == 2000) &&
           d.points.all (fun p => p.startUnixNano == 1000 && p.timeUnixNano == 2000)
       | _, _ => false)
    counter.addInt 2 a
    histogram.record 1.0 a
    clock.setUnixNanos 3500
    provider.flush
    let records2 ← exporter.records
    let batches2 ← exporter.batches
    let sums2 := records2.filterMap fun m =>
      match m with
      | .sum d =>
          if d.name == "cumulative_requests" &&
             d.points.any (fun p => p.timeUnixNano == 3500) then some d else none
      | _ => none
    let hists2 := records2.filterMap fun m =>
      match m with
      | .histogram d =>
          if d.name == "cumulative_latency" &&
             d.points.any (fun p => p.timeUnixNano == 3500) then some d else none
      | _ => none
    let sum2Opt : Option Otel.SumData :=
      match sums2 with
      | [d] => some d
      | _ => none
    let hist2Opt : Option Otel.HistogramData :=
      match hists2 with
      | [d] => some d
      | _ => none
    check h "M6 second cumulative collection emits metrics for both instruments"
      (records2.length == 4 && batches2.length == 4 &&
       sums2.length == 1 && hists2.length == 1 &&
       batches2 == records2.map (fun m => [m]))
    check h "M6 second cumulative sum values include all measurements since provider creation"
      (match sum2Opt with
       | some d =>
           d.name == "cumulative_requests" &&
           d.description == "cumulative requests" && d.unit == "1" &&
           d.monotonic == true && d.temporality == .cumulative &&
           d.resource == metricResource && d.scope == metricScope &&
           (match d.points with
            | [p] =>
                p.attributes == a && p.value == Otel.MetricNumber.double 6.5
            | _ => false)
       | none => false)
    check h "M6 second cumulative histogram values include all measurements since provider creation"
      (match hist2Opt with
       | some d =>
           d.name == "cumulative_latency" &&
           d.description == "cumulative latency" && d.unit == "ms" &&
           d.temporality == .cumulative &&
           d.resource == metricResource && d.scope == metricScope &&
           (match d.points with
            | [p] =>
                p.attributes == a &&
                p.explicitBounds == ([0, 5, 10] : List Float) &&
                p.bucketCounts == [0, 2, 1, 0] && p.count == 3 &&
                p.sum == some 10.5 && p.min == some 1.0 && p.max == some 7.5
            | _ => false)
       | none => false)
    check h "M6 second collection points start at provider creation and time at second collection"
      (match sum2Opt, hist2Opt with
       | some s, some d =>
           s.points.length == 1 && d.points.length == 1 &&
           s.points.all (fun p => p.startUnixNano == 1000 && p.timeUnixNano == 3500) &&
           d.points.all (fun p => p.startUnixNano == 1000 && p.timeUnixNano == 3500)
       | _, _ => false)
    let sumsAt2000 := records2.filterMap fun m =>
      match m with
      | .sum d =>
          if d.name == "cumulative_requests" &&
             d.points.any (fun p => p.timeUnixNano == 2000) then some d else none
      | _ => none
    let histsAt2000 := records2.filterMap fun m =>
      match m with
      | .histogram d =>
          if d.name == "cumulative_latency" &&
             d.points.any (fun p => p.timeUnixNano == 2000) then some d else none
      | _ => none
    check h "M6 earlier cumulative collection metrics remain in exporter records"
      (records2.length == 4 && sumsAt2000.length == 1 && histsAt2000.length == 1 &&
       (match sumsAt2000, histsAt2000 with
        | [s], [d] =>
            s.points.length == 1 &&
            s.points.all (fun p =>
              p.attributes == a && p.value == Otel.MetricNumber.double 4.5 &&
              p.startUnixNano == 1000 && p.timeUnixNano == 2000) &&
            d.points.length == 1 &&
            d.points.all (fun p =>
              p.attributes == a && p.bucketCounts == [0, 1, 1, 0] &&
              p.count == 2 && p.sum == some 9.5 &&
              p.min == some 2.0 && p.max == some 7.5 &&
              p.startUnixNano == 1000 && p.timeUnixNano == 2000)
        | _, _ => false))
  finally
    shutdownProviderBounded provider
    shutdownQueueBounded queue

private def checkM7 (h : Harness) : IO Unit := do
  let clock ← Otel.Testing.ManualClock.new 1000 0
  let exporter ← Otel.Testing.InMemoryExporter.new (α := Otel.MetricData) "metrics-m7"
  let queue ← Otel.ExportQueue.create .metrics exporter.exporter
    { capacity := 64, batchSize := 1, batchDelayMillis := 0 }
  let provider ← Otel.MeterProvider.create
    { scope := metricScope, resource := metricResource, clock := clock.clock,
      temporality := .delta, exportIntervalMs := 0, queue := some queue }
  try
    let counter ← provider.meter.counter "delta_requests"
      { description := "delta requests", unit := "1" }
    let upDown ← provider.meter.upDownCounter "delta_active"
      { description := "delta active", unit := "{lease}" }
    let histogram ← provider.meter.histogram "delta_latency"
      { description := "delta latency", unit := "ms", explicitBounds := [0, 5, 10] }
    let a : Otel.Attributes := [("route", Otel.Value.string "/a")]
    counter.addInt 3 a
    counter.addInt 2 a
    upDown.addInt 4 a
    upDown.addInt (-1) a
    histogram.record 2.5 a
    histogram.record 7.5 a
    clock.setUnixNanos 2000
    provider.flush
    let records1 ← exporter.records
    let batches1 ← exporter.batches
    let sums1 := records1.filterMap fun m =>
      match m with
      | .sum d => some d
      | _ => none
    let hists1 := records1.filterMap fun m =>
      match m with
      | .histogram d => some d
      | _ => none
    let req1 := sums1.filter (fun d => d.name == "delta_requests")
    let up1 := sums1.filter (fun d => d.name == "delta_active")
    let hist1 := hists1.filter (fun d => d.name == "delta_latency")
    let req1Opt : Option Otel.SumData := match req1 with | [d] => some d | _ => none
    let up1Opt : Option Otel.SumData := match up1 with | [d] => some d | _ => none
    let hist1Opt : Option Otel.HistogramData := match hist1 with | [d] => some d | _ => none
    check h "M7 first delta collection emits metrics for all recorded instruments"
      (records1.length == 3 && req1.length == 1 && up1.length == 1 &&
       hist1.length == 1 && batches1.length == 3 &&
       batches1.all (fun batch =>
         match batch with
         | [m] => records1.contains m
         | _ => false))
    check h "M7 delta sum metadata marks delta temporality and monotonicity"
      (match req1Opt, up1Opt with
       | some r, some u =>
           r.name == "delta_requests" && r.description == "delta requests" &&
           r.unit == "1" && r.monotonic == true &&
           r.temporality == .delta && r.resource == metricResource &&
           r.scope == metricScope &&
           u.name == "delta_active" && u.description == "delta active" &&
           u.unit == "{lease}" && u.monotonic == false &&
           u.temporality == .delta && u.resource == metricResource &&
           u.scope == metricScope
       | _, _ => false)
    check h "M7 first delta counter value is only recorded increments"
      (match req1Opt with
       | some d =>
           (match d.points with
            | [p] => p.attributes == a && p.value == Otel.MetricNumber.int 5
            | _ => false)
       | none => false)
    check h "M7 first delta updown value is only recorded signed increments"
      (match up1Opt with
       | some d =>
           (match d.points with
            | [p] => p.attributes == a && p.value == Otel.MetricNumber.int 3
            | _ => false)
       | none => false)
    check h "M7 first delta histogram statistics and buckets are exact"
      (match hist1Opt with
       | some d =>
           d.name == "delta_latency" && d.description == "delta latency" &&
           d.unit == "ms" && d.temporality == .delta &&
           d.resource == metricResource && d.scope == metricScope &&
           (match d.points with
            | [p] =>
                p.attributes == a &&
                p.explicitBounds == ([0, 5, 10] : List Float) &&
                p.bucketCounts == [0, 1, 1, 0] && p.count == 2 &&
                p.sum == some 10.0 && p.min == some 2.5 && p.max == some 7.5
            | _ => false)
       | none => false)
    check h "M7 first delta collection points start at provider creation and time at collection"
      (match req1Opt, up1Opt, hist1Opt with
       | some r, some u, some d =>
           r.points.length == 1 && u.points.length == 1 && d.points.length == 1 &&
           r.points.all (fun p => p.startUnixNano == 1000 && p.timeUnixNano == 2000) &&
           u.points.all (fun p => p.startUnixNano == 1000 && p.timeUnixNano == 2000) &&
           d.points.all (fun p => p.startUnixNano == 1000 && p.timeUnixNano == 2000)
       | _, _, _ => false)
    clock.setUnixNanos 3000
    provider.flush
    let records2 ← exporter.records
    let batches2 ← exporter.batches
    let hasTime3000 (m : Otel.MetricData) : Bool :=
      match m with
      | .sum d => d.points.any (fun p => p.timeUnixNano == 3000)
      | .gauge d => d.points.any (fun p => p.timeUnixNano == 3000)
      | .histogram d => d.points.any (fun p => p.timeUnixNano == 3000)
    check h "M7 empty delta interval emits no metrics and keeps exporter records unchanged"
      (records2.length == 3 && batches2.length == 3 &&
       records2 == records1 && batches2 == batches1 &&
       !(records2.any hasTime3000))
    counter.addInt 2 a
    upDown.addInt 7 a
    histogram.record 1.5 a
    clock.setUnixNanos 4500
    provider.flush
    let records3 ← exporter.records
    let batches3 ← exporter.batches
    let req3 := records3.filterMap fun m =>
      match m with
      | .sum d =>
          if d.name == "delta_requests" &&
             d.points.any (fun p => p.timeUnixNano == 4500) then some d else none
      | _ => none
    let up3 := records3.filterMap fun m =>
      match m with
      | .sum d =>
          if d.name == "delta_active" &&
             d.points.any (fun p => p.timeUnixNano == 4500) then some d else none
      | _ => none
    let hist3 := records3.filterMap fun m =>
      match m with
      | .histogram d =>
          if d.name == "delta_latency" &&
             d.points.any (fun p => p.timeUnixNano == 4500) then some d else none
      | _ => none
    let req3Opt : Option Otel.SumData := match req3 with | [d] => some d | _ => none
    let up3Opt : Option Otel.SumData := match up3 with | [d] => some d | _ => none
    let hist3Opt : Option Otel.HistogramData := match hist3 with | [d] => some d | _ => none
    let req1In3 := records3.filterMap fun m =>
      match m with
      | .sum d =>
          if d.name == "delta_requests" &&
             d.points.any (fun p => p.timeUnixNano == 2000) then some d else none
      | _ => none
    let up1In3 := records3.filterMap fun m =>
      match m with
      | .sum d =>
          if d.name == "delta_active" &&
             d.points.any (fun p => p.timeUnixNano == 2000) then some d else none
      | _ => none
    let hist1In3 := records3.filterMap fun m =>
      match m with
      | .histogram d =>
          if d.name == "delta_latency" &&
             d.points.any (fun p => p.timeUnixNano == 2000) then some d else none
      | _ => none
    check h "M7 third delta collection emits only instruments with new records"
      (records3.length == 6 && batches3.length == 6 &&
       req3.length == 1 && up3.length == 1 && hist3.length == 1 &&
       req1In3.length == 1 && up1In3.length == 1 && hist1In3.length == 1 &&
       batches3 == records3.map (fun m => [m]) &&
       (match req1In3, up1In3, hist1In3 with
        | [r], [u], [d] =>
            (match r.points, u.points, d.points with
             | [rp], [up], [hp] =>
                 rp.value == Otel.MetricNumber.int 5 &&
                 up.value == Otel.MetricNumber.int 3 &&
                 hp.count == 2 && hp.sum == some 10.0
             | _, _, _ => false)
        | _, _, _ => false))
    check h "M7 delta counter value excludes previous window values"
      (match req3Opt with
       | some d =>
           d.name == "delta_requests" && d.description == "delta requests" &&
           d.unit == "1" && d.monotonic == true &&
           d.resource == metricResource && d.scope == metricScope &&
           (match d.points with
            | [p] => p.attributes == a && p.value == Otel.MetricNumber.int 2
            | _ => false)
       | none => false)
    check h "M7 delta updown value excludes previous window values"
      (match up3Opt with
       | some d =>
           d.name == "delta_active" && d.description == "delta active" &&
           d.unit == "{lease}" && d.monotonic == false &&
           d.resource == metricResource && d.scope == metricScope &&
           (match d.points with
            | [p] => p.attributes == a && p.value == Otel.MetricNumber.int 7
            | _ => false)
       | none => false)
    check h "M7 delta histogram statistics exclude previous window values"
      (match hist3Opt with
       | some d =>
           d.name == "delta_latency" && d.description == "delta latency" &&
           d.unit == "ms" && d.resource == metricResource &&
           d.scope == metricScope &&
           (match d.points with
            | [p] =>
                p.attributes == a &&
                p.explicitBounds == ([0, 5, 10] : List Float) &&
                p.bucketCounts == [0, 1, 0, 0] && p.count == 1 &&
                p.sum == some 1.5 && p.min == some 1.5 && p.max == some 1.5
            | _ => false)
       | none => false)
    check h "M7 third delta window starts at previous collection time"
      (match req3Opt, up3Opt, hist3Opt with
       | some r, some u, some d =>
           r.points.length == 1 && u.points.length == 1 && d.points.length == 1 &&
           r.points.all (fun p => p.startUnixNano == 3000) &&
           u.points.all (fun p => p.startUnixNano == 3000) &&
           d.points.all (fun p => p.startUnixNano == 3000)
       | _, _, _ => false)
    check h "M7 third delta points have current collection time"
      (match req3Opt, up3Opt, hist3Opt with
       | some r, some u, some d =>
           r.points.length == 1 && u.points.length == 1 && d.points.length == 1 &&
           r.points.all (fun p => p.timeUnixNano == 4500) &&
           u.points.all (fun p => p.timeUnixNano == 4500) &&
           d.points.all (fun p => p.timeUnixNano == 4500)
       | _, _, _ => false)
    check h "M7 delta collection points are delta temporality"
      (records3.all fun m =>
        match m with
        | .sum d => d.temporality == .delta
        | .gauge _ => false
        | .histogram d => d.temporality == .delta)
  finally
    shutdownProviderBounded provider
    shutdownQueueBounded queue

private def checkM9 (h : Harness) : IO Unit := do
  let clock ← Otel.Testing.ManualClock.new 1000 0
  let exporter ← Otel.Testing.InMemoryExporter.new (α := Otel.MetricData) "metrics-m9"
  let queue ← Otel.ExportQueue.create .metrics exporter.exporter
    { capacity := 64, batchSize := 1, batchDelayMillis := 0 }
  let provider ← Otel.MeterProvider.create
    { scope := metricScope, resource := metricResource, clock := clock.clock,
      temporality := .cumulative, exportIntervalMs := 10, queue := some queue }
  try
    let counter ← provider.meter.counter "periodic_requests"
      { description := "periodic requests", unit := "1" }
    let a : Otel.Attributes := [("route", Otel.Value.string "/p")]
    counter.addInt 3 a
    clock.setUnixNanos 2000
    clock.setMonoNanos 10_000_000
    let exported ← waitUntilBounded (do
      let records ← exporter.records
      let batches ← exporter.batches
      pure (!records.isEmpty && !batches.isEmpty)) 3000
    let records1 ← exporter.records
    let batches1 ← exporter.batches
    let sum1Opt : Option Otel.SumData :=
      match onlyMetric? records1 with
      | some (.sum d) => some d
      | _ => none
    check h "M9 periodic worker exports recorded metric without explicit collect or flush"
      (exported && records1.length == 1 && batches1.length == 1 &&
       (match onlyMetric? records1, batches1 with
        | some m, [batch] => batch == [m]
        | _, _ => false))
    check h "M9 periodic export batch holds one cumulative sum"
      (match onlyMetric? records1 with
       | some (.sum d) => d.monotonic && d.temporality == .cumulative
       | _ => false)
    check h "M9 periodic sum metadata matches instrument and provider"
      (match sum1Opt with
       | some d =>
           d.name == "periodic_requests" &&
           d.description == "periodic requests" && d.unit == "1" &&
           d.monotonic == true && d.temporality == .cumulative &&
           d.resource == metricResource && d.scope == metricScope
       | none => false)
    check h "M9 periodic point value attributes and timestamps are exact"
      (match sum1Opt with
       | some d =>
           match d.points with
           | [p] =>
               p.attributes == a && p.value == Otel.MetricNumber.int 3 &&
               p.startUnixNano == 1000 && p.timeUnixNano == 2000
           | _ => false
       | none => false)
    counter.addInt 2 a
    clock.setUnixNanos 2500
    let shut1 ← runBoundedM provider.shutdown 3000
    let shut2 ← runBoundedM provider.shutdown 3000
    check h "M9 shutdown completes twice idempotently"
      (shut1 == some () && shut2 == some ())
    queue.flush
    let records2 ← exporter.records
    let batches2 ← exporter.batches
    let sumAt (t : Nat) : List Otel.SumData :=
      records2.filterMap fun m =>
        match m with
        | .sum d =>
            if d.points.any (fun p => p.timeUnixNano == t) then some d else none
        | _ => none
    let periodicMetas := sumAt 2000
    let shutdownMetas := sumAt 2500
    let periodicOpt : Option Otel.SumData :=
      match periodicMetas with | [d] => some d | _ => none
    let shutdownOpt : Option Otel.SumData :=
      match shutdownMetas with | [d] => some d | _ => none
    check h "M9 shutdown final collect emits updated cumulative value at shutdown time"
      (match shutdownOpt with
       | some d =>
           d.name == "periodic_requests" &&
           d.description == "periodic requests" && d.unit == "1" &&
           d.monotonic == true && d.temporality == .cumulative &&
           d.resource == metricResource && d.scope == metricScope &&
           (match d.points with
            | [p] =>
                p.attributes == a && p.value == Otel.MetricNumber.int 5 &&
                p.startUnixNano == 1000 && p.timeUnixNano == 2500
            | _ => false)
       | none => false)
    check h "M9 after queue flush two batches hold periodic and shutdown metrics"
      (records2.length == 2 && batches2.length == 2 &&
       batches2 == records2.map (fun m => [m]) &&
       periodicMetas.length == 1 && shutdownMetas.length == 1 &&
       records2.all (fun m =>
         match m with
         | .sum d =>
             d.points.all (fun p =>
               p.value == Otel.MetricNumber.int 3 ||
               p.value == Otel.MetricNumber.int 5)
         | _ => false) &&
       (match periodicOpt with
        | some d =>
            d.name == "periodic_requests" &&
            d.description == "periodic requests" && d.unit == "1" &&
            d.monotonic == true && d.temporality == .cumulative &&
            d.resource == metricResource && d.scope == metricScope &&
            (match d.points with
             | [p] =>
                 p.attributes == a && p.value == Otel.MetricNumber.int 3 &&
                 p.startUnixNano == 1000 && p.timeUnixNano == 2000
             | _ => false)
        | none => false))
    clock.setMonoNanos 40_000_000
    clock.setUnixNanos 3000
    let appeared ← waitUntilBounded (do
      let records ← exporter.records
      let stats ← queue.stats
      pure (records.length > 2 || stats.accepted > 2)) 200
    let records3 ← exporter.records
    let batches3 ← exporter.batches
    let st3 ← queue.stats
    let hasTime3000 (m : Otel.MetricData) : Bool :=
      match m with
      | .sum d => d.points.any (fun p => p.timeUnixNano == 3000)
      | .gauge d => d.points.any (fun p => p.timeUnixNano == 3000)
      | .histogram d => d.points.any (fun p => p.timeUnixNano == 3000)
    check h "M9 shutdown stops further periodic export after clock advance"
      (!appeared && records3.length == 2 && batches3.length == 2 &&
       st3.accepted == 2 && st3.exportedRecords == 2 &&
       !(records3.any hasTime3000))
    check h "M9 periodic provider queue stats show two exports without drops"
      (st3.accepted == 2 && st3.exportedRecords == 2 &&
       st3.pendingRecords == 0 && st3.inFlightRecords == 0 &&
       st3.overflowDrops == 0 && st3.failedRecords == 0 &&
       st3.shutdownDrops == 0)
  finally
    shutdownProviderBounded provider
    shutdownQueueBounded queue
  let zClock ← Otel.Testing.ManualClock.new 500 0
  let zExporter ←
    Otel.Testing.InMemoryExporter.new (α := Otel.MetricData) "metrics-m9-zero"
  let zQueue ← Otel.ExportQueue.create .metrics zExporter.exporter
    { capacity := 64, batchSize := 1, batchDelayMillis := 0 }
  let zProvider ← Otel.MeterProvider.create
    { scope := metricScope, resource := metricResource, clock := zClock.clock,
      temporality := .cumulative, exportIntervalMs := 0, queue := some zQueue }
  try
    let zCounter ← zProvider.meter.counter "zero_interval_requests"
      { description := "zero interval requests", unit := "1" }
    let z : Otel.Attributes := [("route", Otel.Value.string "/z")]
    zCounter.addInt 4 z
    zClock.setUnixNanos 600
    zClock.setMonoNanos 100_000_000
    let zeroAppeared ← waitUntilBounded (do
      let records ← zExporter.records
      let stats ← zQueue.stats
      pure (!records.isEmpty || stats.accepted > 0)) 200
    let zRecords0 ← zExporter.records
    let zBatches0 ← zExporter.batches
    let zSt0 ← zQueue.stats
    check h "M9 zero interval starts no periodic worker before shutdown"
      (!zeroAppeared && zRecords0.isEmpty && zBatches0.isEmpty &&
       zSt0.accepted == 0 && zSt0.exportedRecords == 0 &&
       zSt0.pendingRecords == 0 && zSt0.inFlightRecords == 0)
    let zShut1 ← runBoundedM zProvider.shutdown 3000
    let zShut2 ← runBoundedM zProvider.shutdown 3000
    let zStShut ← zQueue.stats
    check h "M9 zero interval repeated shutdown enqueues only one final collect"
      (zShut1 == some () && zShut2 == some () && zStShut.accepted == 1)
    zQueue.flush
    let zRecords ← zExporter.records
    let zBatches ← zExporter.batches
    let zSt ← zQueue.stats
    let zSumOpt : Option Otel.SumData :=
      match onlyMetric? zRecords with
      | some (.sum d) => some d
      | _ => none
    check h "M9 zero interval shutdown performs one final collect observed after flush"
      (zRecords.length == 1 && zBatches.length == 1 &&
       (match onlyMetric? zRecords, zBatches with
        | some m, [batch] => batch == [m]
        | _, _ => false) &&
       zSt.accepted == 1 && zSt.exportedRecords == 1 &&
       zSt.pendingRecords == 0 && zSt.inFlightRecords == 0 &&
       zSt.overflowDrops == 0 && zSt.failedRecords == 0 &&
       zSt.shutdownDrops == 0 &&
       (match zSumOpt with
        | some d =>
            d.name == "zero_interval_requests" &&
            d.description == "zero interval requests" && d.unit == "1" &&
            d.monotonic == true && d.temporality == .cumulative &&
            d.resource == metricResource && d.scope == metricScope &&
            (match d.points with
             | [p] =>
                 p.attributes == z && p.value == Otel.MetricNumber.int 4 &&
                 p.startUnixNano == 500 && p.timeUnixNano == 600
             | _ => false)
        | none => false))
  finally
    shutdownProviderBounded zProvider
    shutdownQueueBounded zQueue

private def checkM10 (h : Harness) : IO Unit := do
  let clock ← Otel.Testing.ManualClock.new 1000 0
  let exporter ← Otel.Testing.InMemoryExporter.new (α := Otel.MetricData) "metrics-m10"
  let queue ← Otel.ExportQueue.create .metrics exporter.exporter
    { capacity := 64, batchSize := 1, batchDelayMillis := 0 }
  let provider ← Otel.MeterProvider.create
    { scope := metricScope, resource := metricResource, clock := clock.clock,
      temporality := .cumulative, exportIntervalMs := 0, queue := some queue }
  try
    let counter ← provider.meter.counter "concurrent_counter"
      { description := "concurrent counter", unit := "1" }
    let updown ← provider.meter.upDownCounter "concurrent_updown"
      { description := "concurrent updown", unit := "{item}" }
    let histogram ← provider.meter.histogram "concurrent_histogram"
      { description := "concurrent histogram", unit := "ms", explicitBounds := [0, 5, 10] }
    let A : Otel.Attributes := [("route", Otel.Value.string "/a")]
    let B : Otel.Attributes :=
      [("route", Otel.Value.string "/b"), ("method", Otel.Value.string "POST")]
    let Bc : Otel.Attributes :=
      [("method", Otel.Value.string "POST"), ("route", Otel.Value.string "/b")]
    let worker : IO Unit := do
      for _ in List.range 25 do
        counter.addInt 2 A
        counter.addInt 1 B
        updown.addInt (-1) A
        updown.addInt 3 B
        histogram.record 2.5 A
        histogram.record 7.5 A
        histogram.record 1.5 B
    let tasks ← (List.range 4).mapM (fun _ => IO.asTask worker)
    let outcomes ← awaitTasksBounded tasks 3000
    check h "M10 concurrent recording tasks all complete without error"
      (match outcomes with
       | some results =>
           results.length == 4 &&
           results.all (fun r =>
             match r with
             | .ok () => true
             | .error _ => false)
       | none => false)
    clock.setUnixNanos 2000
    provider.flush
    let records ← exporter.records
    let batches ← exporter.batches
    let sums := records.filterMap fun m =>
      match m with
      | .sum d => some d
      | .histogram _ => none
      | .gauge _ => none
    let hists := records.filterMap fun m =>
      match m with
      | .histogram d => some d
      | _ => none
    let counterMetrics := sums.filter (fun d => d.name == "concurrent_counter")
    let updownMetrics := sums.filter (fun d => d.name == "concurrent_updown")
    let histogramMetrics := hists.filter (fun d => d.name == "concurrent_histogram")
    let counterOpt : Option Otel.SumData :=
      match counterMetrics with | [d] => some d | _ => none
    let updownOpt : Option Otel.SumData :=
      match updownMetrics with | [d] => some d | _ => none
    let histogramOpt : Option Otel.HistogramData :=
      match histogramMetrics with | [d] => some d | _ => none
    check h "M10 concurrent flush exports counter updown and histogram metrics"
      (records.length == 3 && batches.length == 3 &&
       batches == records.map (fun m => [m]) &&
       counterMetrics.length == 1 && updownMetrics.length == 1 &&
       histogramMetrics.length == 1)
    let cPoints := match counterOpt with | some d => d.points | none => []
    let cA := cPoints.filter (fun p => p.attributes == A)
    let cB := cPoints.filter (fun p => p.attributes == Bc)
    check h "M10 concurrent counter metadata and point totals are exact"
      (match counterOpt with
       | some d =>
           d.name == "concurrent_counter" &&
           d.description == "concurrent counter" && d.unit == "1" &&
           d.monotonic == true && d.temporality == .cumulative &&
           d.resource == metricResource && d.scope == metricScope &&
           d.points.length == 2 &&
           (match cA, cB with
            | [pa], [pb] =>
                pa.value == Otel.MetricNumber.int 200 &&
                pa.startUnixNano == 1000 && pa.timeUnixNano == 2000 &&
                pb.value == Otel.MetricNumber.int 100 &&
                pb.startUnixNano == 1000 && pb.timeUnixNano == 2000
            | _, _ => false)
       | none => false)
    check h "M10 concurrent counter groups have no lost updates"
      (cPoints.length == 2 && cA.length == 1 && cB.length == 1 &&
       (match cA, cB with
        | [pa], [pb] =>
            pa.attributes == A && pa.value == Otel.MetricNumber.int 200 &&
            pb.attributes == Bc && pb.value == Otel.MetricNumber.int 100
        | _, _ => false))
    let uPoints := match updownOpt with | some d => d.points | none => []
    let uA := uPoints.filter (fun p => p.attributes == A)
    let uB := uPoints.filter (fun p => p.attributes == Bc)
    check h "M10 concurrent updown metadata and signed totals are exact"
      (match updownOpt with
       | some d =>
           d.name == "concurrent_updown" &&
           d.description == "concurrent updown" && d.unit == "{item}" &&
           d.monotonic == false && d.temporality == .cumulative &&
           d.resource == metricResource && d.scope == metricScope &&
           d.points.length == 2 &&
           (match uA, uB with
            | [pa], [pb] =>
                pa.value == Otel.MetricNumber.int (-100) &&
                pa.startUnixNano == 1000 && pa.timeUnixNano == 2000 &&
                pb.value == Otel.MetricNumber.int 300 &&
                pb.startUnixNano == 1000 && pb.timeUnixNano == 2000
            | _, _ => false)
       | none => false)
    check h "M10 concurrent updown groups have no lost updates"
      (uPoints.length == 2 && uA.length == 1 && uB.length == 1 &&
       (match uA, uB with
        | [pa], [pb] =>
            pa.attributes == A && pa.value == Otel.MetricNumber.int (-100) &&
            pb.attributes == Bc && pb.value == Otel.MetricNumber.int 300
        | _, _ => false))
    let hPoints := match histogramOpt with | some d => d.points | none => []
    let hA := hPoints.filter (fun p => p.attributes == A)
    let hB := hPoints.filter (fun p => p.attributes == Bc)
    check h "M10 concurrent histogram metadata and statistics are exact"
      (match histogramOpt with
       | some d =>
           d.name == "concurrent_histogram" &&
           d.description == "concurrent histogram" && d.unit == "ms" &&
           d.temporality == .cumulative &&
           d.resource == metricResource && d.scope == metricScope &&
           d.points.length == 2 &&
           (match hA, hB with
            | [pa], [pb] =>
                pa.explicitBounds == ([0, 5, 10] : List Float) &&
                pa.count == 200 && pa.sum == some 1000.0 &&
                pa.min == some 2.5 && pa.max == some 7.5 &&
                pa.startUnixNano == 1000 && pa.timeUnixNano == 2000 &&
                pb.explicitBounds == ([0, 5, 10] : List Float) &&
                pb.count == 100 && pb.sum == some 150.0 &&
                pb.min == some 1.5 && pb.max == some 1.5 &&
                pb.startUnixNano == 1000 && pb.timeUnixNano == 2000
            | _, _ => false)
       | none => false)
    check h "M10 concurrent histogram bucket counts are exact per group"
      (hPoints.length == 2 && hA.length == 1 && hB.length == 1 &&
       (match hA, hB with
        | [pa], [pb] =>
            pa.attributes == A &&
            pa.explicitBounds == ([0, 5, 10] : List Float) &&
            pa.bucketCounts == [0, 100, 100, 0] &&
            pb.attributes == Bc &&
            pb.explicitBounds == ([0, 5, 10] : List Float) &&
            pb.bucketCounts == [0, 100, 0, 0]
        | _, _ => false))
    check h "M10 concurrent points carry provider start and collection timestamps"
      (match counterOpt, updownOpt, histogramOpt with
       | some c, some u, some d =>
           c.points.length == 2 && u.points.length == 2 &&
           d.points.length == 2 &&
           c.points.all (fun p => p.startUnixNano == 1000 && p.timeUnixNano == 2000) &&
           u.points.all (fun p => p.startUnixNano == 1000 && p.timeUnixNano == 2000) &&
           d.points.all (fun p => p.startUnixNano == 1000 && p.timeUnixNano == 2000)
       | _, _, _ => false)
    let st ← queue.stats
    check h "M10 concurrent queue stats reflect three exported metrics without drops"
      (st.accepted == 3 && st.exportedRecords == 3 &&
       st.pendingRecords == 0 && st.inFlightRecords == 0 &&
       st.overflowDrops == 0 && st.failedRecords == 0 &&
       st.shutdownDrops == 0)
  finally
    shutdownProviderBounded provider
    shutdownQueueBounded queue

def checkMetrics (h : Harness) : IO Unit := do
  checkM1 h
  checkM2 h
  checkM3 h
  checkM5 h
  checkM8 h
  checkM11 h
  checkM4 h
  checkM6 h
  checkM7 h
  checkM9 h
  checkM10 h

end OtelTest
