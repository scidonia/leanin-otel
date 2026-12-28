import OtelTest.Foundation
import Otel
import Otel.Testing

namespace OtelTest

private def checkInMemory (h : Harness) : IO Unit := do
  let ctx1 : Otel.SpanContext :=
    { traceId := ⟨1, 2⟩, spanId := ⟨3⟩, flags := 1 }
  let ctx2 : Otel.SpanContext :=
    { traceId := ⟨5, 6⟩, spanId := ⟨7⟩, flags := 0, traceState := "vendor=abc" }
  let span1 : Otel.SpanData :=
    { ctx := ctx1, name := "first", startUnixNano := 10, endUnixNano := 20,
      kind := .server, attributes := [("route", (("/checkout" : String) : Otel.Value))] }
  let span2 : Otel.SpanData :=
    { ctx := ctx2, name := "second", startUnixNano := 30, endUnixNano := 40,
      status := { code := .error, message := "failed" } }
  let spanExporter ← Otel.Testing.InMemoryExporter.new (α := Otel.SpanData) "spans"
  let spanResult ← spanExporter.exporter.export [span1, span2]
  check h "T1 span export succeeds"
    (match spanResult with | Except.ok () => true | Except.error _ => false)
  checkEq h "T1 span batches preserve exact batch contents"
    (← spanExporter.batches) [[span1, span2]]
  checkEq h "T1 span records flatten batches oldest-first"
    (← spanExporter.records) [span1, span2]
  let span3 : Otel.SpanData :=
    { ctx := ctx1, name := "third", startUnixNano := 50, endUnixNano := 60 }
  let _ ← spanExporter.exporter.export [span3]
  checkEq h "T1 second span batch is appended after the first"
    (← spanExporter.batches) [[span1, span2], [span3]]
  checkEq h "T1 span records include appended batch"
    (← spanExporter.records) [span1, span2, span3]
  spanExporter.clear
  checkEq h "T1 clear resets span batches"
    (← spanExporter.batches) ([] : List (List Otel.SpanData))
  checkEq h "T1 clear resets span records"
    (← spanExporter.records) ([] : List Otel.SpanData)

  let log1 : Otel.LogRecord :=
    { timeUnixNano := 100, observedTimeUnixNano := 101, severityNumber := 9,
      severityText := "INFO", body := .string "hello",
      attributes := [("service", (("api" : String) : Otel.Value))] }
  let log2 : Otel.LogRecord :=
    { timeUnixNano := 200, observedTimeUnixNano := 201, severityNumber := 13,
      severityText := "WARN", body := .int (-7),
      attributes := [("key", (("value" : String) : Otel.Value))] }
  let logExporter ← Otel.Testing.InMemoryExporter.new (α := Otel.LogRecord)
  let logResult ← logExporter.exporter.export [log1, log2]
  check h "T1 log export succeeds"
    (match logResult with | Except.ok () => true | Except.error _ => false)
  checkEq h "T1 log batches capture exact records"
    (← logExporter.batches) [[log1, log2]]
  checkEq h "T1 log records flatten batches"
    (← logExporter.records) [log1, log2]
  let log3 : Otel.LogRecord :=
    { timeUnixNano := 300, observedTimeUnixNano := 301, severityNumber := 17,
      severityText := "ERROR", body := .bool true }
  let _ ← logExporter.exporter.export [log3]
  checkEq h "T1 second log batch is appended after the first"
    (← logExporter.batches) [[log1, log2], [log3]]
  checkEq h "T1 log records include appended batch"
    (← logExporter.records) [log1, log2, log3]
  logExporter.clear
  checkEq h "T1 clear resets log batches"
    (← logExporter.batches) ([] : List (List Otel.LogRecord))
  checkEq h "T1 clear resets log records"
    (← logExporter.records) ([] : List Otel.LogRecord)

  let point1 : Otel.NumberPoint :=
    { timeUnixNano := 300, value := .int 42 }
  let point2 : Otel.NumberPoint :=
    { timeUnixNano := 301, value := .double 1.5 }
  let metric1 : Otel.MetricData :=
    .sum { name := "requests", points := [point1], unit := "1" }
  let metric2 : Otel.MetricData :=
    .gauge { name := "temperature", points := [point2], unit := "C" }
  let metricExporter ← Otel.Testing.InMemoryExporter.new (α := Otel.MetricData)
  let metricResult ← metricExporter.exporter.export [metric1, metric2]
  check h "T1 metric export succeeds"
    (match metricResult with | Except.ok () => true | Except.error _ => false)
  checkEq h "T1 metric batches capture exact records"
    (← metricExporter.batches) [[metric1, metric2]]
  checkEq h "T1 metric records flatten batches"
    (← metricExporter.records) [metric1, metric2]
  let histPoint : Otel.HistogramPoint :=
    { timeUnixNano := 400, count := 3, explicitBounds := [1.0, 2.0],
      bucketCounts := [1, 1, 1], sum := some 4.5, min := some 0.5,
      max := some 2.5 }
  let metric3 : Otel.MetricData :=
    .histogram { name := "latency", points := [histPoint], temporality := .delta }
  let _ ← metricExporter.exporter.export [metric3]
  checkEq h "T1 second metric batch is appended after the first"
    (← metricExporter.batches) [[metric1, metric2], [metric3]]
  checkEq h "T1 metric records include appended batch"
    (← metricExporter.records) [metric1, metric2, metric3]
  metricExporter.clear
  checkEq h "T1 clear resets metric batches"
    (← metricExporter.batches) ([] : List (List Otel.MetricData))
  checkEq h "T1 clear resets metric records"
    (← metricExporter.records) ([] : List Otel.MetricData)

private def checkManualClock (h : Harness) : IO Unit := do
  let clock ← Otel.Testing.ManualClock.new 100 200
  checkEq h "T2 initial wall time" (← clock.nowUnixNanos) 100
  checkEq h "T2 initial monotonic time" (← clock.monoNanos) 200
  checkEq h "T2 clock exposes initial wall time" (← clock.clock.nowUnixNanos) 100
  checkEq h "T2 clock exposes initial monotonic time" (← clock.clock.monoNanos) 200
  clock.setUnixNanos 500
  checkEq h "T2 setUnixNanos sets exact wall time" (← clock.nowUnixNanos) 500
  checkEq h "T2 setUnixNanos leaves monotonic time unchanged" (← clock.monoNanos) 200
  clock.advanceUnixNanos 25
  checkEq h "T2 advanceUnixNanos adds to wall time" (← clock.nowUnixNanos) 525
  clock.setMonoNanos 900
  checkEq h "T2 setMonoNanos sets exact monotonic time" (← clock.monoNanos) 900
  checkEq h "T2 setMonoNanos leaves wall time unchanged" (← clock.nowUnixNanos) 525
  clock.advanceMonoNanos 50
  checkEq h "T2 advanceMonoNanos adds to monotonic time" (← clock.monoNanos) 950
  checkEq h "T2 advanceMonoNanos leaves wall time unchanged" (← clock.nowUnixNanos) 525
  checkEq h "T2 injected clock wall time reflects updates"
    (← clock.clock.nowUnixNanos) 525
  checkEq h "T2 injected clock monotonic time reflects updates"
    (← clock.clock.monoNanos) 950
  checkEq h "T2 repeated reads are stable" (← clock.nowUnixNanos) 525
  let fresh ← Otel.Testing.ManualClock.new
  checkEq h "T2 default wall time is zero" (← fresh.nowUnixNanos) 0
  checkEq h "T2 default monotonic time is zero" (← fresh.monoNanos) 0
  checkEq h "T2 separate clocks hold independent state" (← clock.nowUnixNanos) 525

def checkTesting (h : Harness) : IO Unit := do
  checkInMemory h
  checkManualClock h

end OtelTest
