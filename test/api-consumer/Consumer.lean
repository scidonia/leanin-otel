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

def messagingDeliveryAttributes (destinationTemplate : String) : Otel.Attributes :=
  [ (Otel.Conventions.messagingSystemName, Otel.Value.string "rabbitmq")
  , (Otel.Conventions.messagingOperationType,
      Otel.Value.string Otel.Conventions.messagingOperationTypeReceive)
  , (Otel.Conventions.messagingOperationName,
      Otel.Value.string Otel.Conventions.messagingOperationNameFetch)
  , (Otel.Conventions.messagingDestinationTemplate,
      Otel.Value.string destinationTemplate)
  , (Otel.Conventions.messagingConsumerGroupName, Otel.Value.string "orders-workers")
  , (Otel.Conventions.messagingDestinationSubscriptionName, Otel.Value.string "orders-sub") ]

def deliveryLocal (headers : List (String × String)) : LeanIn.Task.Local :=
  Otel.LeanIn.localFromHeaders
    (fun name =>
      (headers.find? (fun entry => entry.1 == name)).map (fun entry => entry.2))
    { requestId := 1, deadline := some 30 }

def deliveryParent (headers : List (String × String)) : Option Otel.SpanContext :=
  let ctx := Otel.LeanIn.spanContextOfLocal (deliveryLocal headers)
  if ctx.isValid then some ctx else none

def deliveryHeaders (loc : LeanIn.Task.Local) : List (String × String) :=
  Otel.LeanIn.headersFromLocal loc

def startDeliverySpan (tracer : Otel.Tracer) (name : String)
    (headers : List (String × String)) : IO Otel.Span :=
  tracer.startSpan name (deliveryParent headers) .consumer
    (messagingDeliveryAttributes "orders.*")

def recordDeliveryError (span : Otel.Span) (errorType : String) : IO Unit := do
  span.recordAttribute Otel.Conventions.errorType (Otel.Value.string errorType)
  span.setStatus { code := .error, message := "delivery failed" }
  span.recordException "IO.Error" "delivery failed" "" []
  span.endSpan

def inertDeliverySpan (name : String) : IO Otel.Span :=
  Otel.Tracer.inert.startSpan name

def deliveryAttributesBound (destinationTemplate : String) : Bool :=
  let attrs := messagingDeliveryAttributes destinationTemplate
  let allowedKeys :=
    [ Otel.Conventions.messagingSystemName
    , Otel.Conventions.messagingOperationType
    , Otel.Conventions.messagingOperationName
    , Otel.Conventions.messagingDestinationTemplate
    , Otel.Conventions.messagingConsumerGroupName
    , Otel.Conventions.messagingDestinationSubscriptionName ]
  let allowedValues :=
    [ Otel.Value.string "rabbitmq"
    , Otel.Value.string Otel.Conventions.messagingOperationTypeReceive
    , Otel.Value.string Otel.Conventions.messagingOperationNameFetch
    , Otel.Value.string destinationTemplate
    , Otel.Value.string "orders-workers"
    , Otel.Value.string "orders-sub" ]
  attrs.all (fun entry => allowedKeys.contains entry.1) &&
  attrs.all (fun entry => allowedValues.contains entry.2) &&
  attrs.any (fun entry =>
    entry.1 == Otel.Conventions.messagingDestinationTemplate &&
      entry.2 == Otel.Value.string destinationTemplate) &&
  !attrs.any (fun entry =>
    entry.1 == "messaging.message.payload" ||
    entry.1 == "messaging.message.id" ||
    entry.1 == "password" || entry.1 == "credential")

end OtelApiConsumer
