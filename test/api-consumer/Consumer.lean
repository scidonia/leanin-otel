import Otel

namespace OtelApiConsumer

def sampleAttributes : Otel.Attributes :=
  [ ("service.name", Otel.Value.string "api-consumer")
  , ("request.count", 3) ]

def sampleTraceContext : Otel.SpanContext :=
  { traceId := { hi := 0x0102030405060708, lo := 0x090a0b0c0d0e0f10 }
    spanId := { value := 0x1112131415161718 }
    flags := 1
    traceState := "vendor=value" }

def formattedTraceparent (ctx : Otel.SpanContext) : Option String :=
  ctx.formatTraceparent?

def parsedTraceparent (header : String) : Option Otel.SpanContext :=
  Otel.SpanContext.parseTraceparent? header

def extractedFromHeaders (lookup : String → Option String) : Option Otel.SpanContext :=
  Otel.LeanIn.extractSpanContext lookup

def injectedHeaders (ctx : Otel.SpanContext) : List (String × String) :=
  Otel.LeanIn.injectSpanContext ctx

def localRoundTrip (ctx : Otel.SpanContext) : Otel.SpanContext :=
  Otel.LeanIn.spanContextOfLocal (Otel.LeanIn.localWithSpanContext ctx)

def inertSpan : Otel.Span := Otel.Span.inert

def inertTracer : Otel.Tracer := Otel.Tracer.inert

def inertLogger : Otel.Logger := Otel.Logger.noop

def inertMeter : Otel.Meter := Otel.Meter.inert

def startInertSpan (name : String) : IO Otel.Span :=
  Otel.Tracer.inert.startSpan name

def logWithNoop (body : Otel.Value) : IO Unit :=
  Otel.Logger.info Otel.Logger.noop body

def recordInertMetric : IO Unit := do
  let counter ← Otel.Meter.inert.counter "consumer.counter" {}
  counter.addInt 1

end OtelApiConsumer
