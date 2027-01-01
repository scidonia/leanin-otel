# leanin-otel-api

Dependency-light emission API for `leanin-otel` and the authoritative contract for
non-HTTP/messaging adapters. A messaging library such as `nats-lean` depends only on
`leanin-otel-api` and emits through `Otel.Tracer`, `Otel.Span` and `Otel.LeanIn` directly.

## Package role and dependency

`leanin-otel-api` lives under `packages/api`. Its manifest declares only the pinned LeanIn
requirement and the inherited `leanin-core` path package; it has no exporter, installation,
HTTP/TLS, gRPC, protobuf or platform log-sink dependency. Lean code consumes the whole public surface
with one import:

```lean
import Otel
```

`Otel` publicly imports `Otel.Value`, `Otel.TraceContext`, `Otel.Clock`, `Otel.Data`,
`Otel.Conventions`, `Otel.Global`, `Otel.Telemetry`, `Otel.Span`, `Otel.Tracer`, `Otel.Log`,
`Otel.Sink`, `Otel.Metrics`, `Otel.Observer` and `Otel.LeanIn`. See the repository root
[README](../../README.md) and [docs/packages.md](../../docs/packages.md) for application wiring.

## Emission model

Non-HTTP adapters emit through the public emission API directly: `Otel.Tracer.startSpan`,
the recording operations on `Otel.Span`, and the ambient-context and propagation helpers in
`Otel.LeanIn`. Nothing else is needed.

`Otel.Observer` is the HTTP protocol-adapter handle: it owns HTTP route-template validation,
server/client span lifecycle, structured HTTP metrics and error/slow request logging. A
messaging or other non-HTTP adapter does not require `Otel.Observer` and does not need to
construct or pass one.

A tracer handle is either explicit (its own inert flag and span-start callback, ignoring the
global telemetry slot) or dynamic (`Otel.Global.tracer` or `Otel.Tracer.dynamicWith`, which
resolves the active tracer on each start). Start one span per delivery or batch operation:

```lean
Tracer.startSpan (t : Tracer) (name : String)
    (parent : Option SpanContext := none)
    (kind : SpanKind := .internal)
    (attributes : Attributes := [])
    (links : List Link := []) : IO Span
```

`SpanKind` has `internal`, `server`, `client`, `producer` and `consumer`. Use `.producer`
for outbound publish/send operations, `.consumer` for inbound delivery processing, and
`.client`/`.server` for request/reply where those roles apply.

## Per-delivery `Task.Local` and parent handling

Each delivery carries its own `LeanIn.Task.Local` (or `Pinned.local` on the pinned route).
For each delivery, derive the `Local` from the transport headers with
`Otel.LeanIn.localFromHeaders` (preserving the base `requestId` and `deadline`), or use an
explicit parent `Otel.SpanContext` supplied by the transport.

Parent resolution has one precedence order:

1. an explicit, valid `parent : Option SpanContext`;
2. otherwise a valid context from `Otel.LeanIn.spanContextOfLocal` in the delivered `Local`;
3. otherwise a root span (no parent).

Run the delivery handler under `Otel.LeanIn.withSpan`, `inSpan`, `withSpanE`, `inSpanE` (for
`Task.Async`/`Task.EAsync`), or `withSpanPinned`/`inSpanPinned` (on the pinned route), or wrap
LeanIn service entries with `Otel.LeanIn.handlerWithSpan`. These install the child `Local` for
the duration of the delivery, so awaited operations see the delivery's span context, and
restore the enclosing `Local` afterwards. The combinator's own parent resolution follows the
same precedence above (`handlerWithSpan` prefers a valid extracted request parent, then a
valid `spanContextOfLocal entryLocal`, then root).

Long-lived consumer loops must construct a fresh or header-derived `Local` for each delivery
and must not leak one delivery's context into another: do not reuse a `Local` captured outside
the delivery, and never install a delivery's child `Local` into a loop that outlives that
delivery.

## W3C propagation

`Otel.LeanIn` provides header-agnostic W3C `traceparent`/`tracestate` helpers, with no
transport or HTTP type:

- `extractSpanContext (lookup : String → Option String) : Option Otel.SpanContext` — looks up
  the lowercase keys `"traceparent"` and optional `"tracestate"`; malformed, uppercase or
  zero-id traceparent values and invalid tracestate values are rejected.
- `injectSpanContext (ctx : Otel.SpanContext) : List (String × String)` — returns the W3C
  header pairs. An invalid context emits no headers; a valid tracestate is emitted only when
  canonical and non-empty.
- `localFromHeaders (lookup : String → Option String) (base : LeanIn.Task.Local := {}) :
  LeanIn.Task.Local` — builds a `Local` from the headers on top of `base`, preserving
  `base`'s `requestId` and `deadline`; absent or invalid traceparent returns `base`
  unchanged.
- `headersFromLocal (loc : LeanIn.Task.Local) : List (String × String)` — renders the
  `Local`'s active span context as headers through `injectSpanContext`.

`Otel.LeanIn.spanContextOfLocal` reads the typed `traceContext` field first and falls back to
parsing the legacy `trace` string only when `traceContext` is absent: `traceContext`
precedence over legacy `trace`. `localWithSpanContext` writes both fields with the same W3C
`traceparent` and preserves `requestId` and `deadline`; an invalid context clears both trace
fields.

## Span lifecycle and kind

- One span represents one delivery or one batch operation; do not create a span per message
  inside a batch, and do not reuse a span across deliveries.
- End the span once with `Span.endSpan`. `endSpan` is idempotent: a second call is a no-op,
  and recording operations after the span ended are no-ops. End on completion, cancellation
  or failure, including on the error path.
- Combinators (`withSpan`, `inSpan`, `withSpanE`, `inSpanE`, `withSpanPinned`,
  `inSpanPinned`) end the span on success and on failure and restore the enclosing `Local`.
- Span names must be bounded low-cardinality literals or bounded operation/template names
  (for example `"orders.ack"` or a validated destination template with the operation already
  in `messaging.operation.type`/`messaging.operation.name`). Never put raw message
  identifiers, variable subjects, payloads, credentials or error text in a span name.

## Conventions and bounded attribute policy

`Otel.Conventions` holds the typed message attribute key constants and bounded value
constants. Current messaging attribute keys:

| Constant | Value |
| --- | --- |
| `messagingSystemName` | `messaging.system.name` |
| `messagingOperationType` | `messaging.operation.type` |
| `messagingOperationName` | `messaging.operation.name` |
| `messagingDestinationName` | `messaging.destination.name` |
| `messagingDestinationTemplate` | `messaging.destination.template` |
| `messagingDestinationSubscriptionName` | `messaging.destination.subscription.name` |
| `messagingConsumerGroupName` | `messaging.consumer.group.name` |
| `messagingMessageId` | `messaging.message.id` |
| `messagingMessageBodySize` | `messaging.message.body.size` |
| `messagingMessageConversationId` | `messaging.message.conversation_id` |
| `messagingBatchMessageCount` | `messaging.batch.message_count` |
| `errorType` | `error.type` |

Operation fields are distinct:

- `messaging.operation.type` is the semantic phase of the operation, one of the bounded
  operation type values `create`, `send`, `receive`, `process`, `settle` — use
  `Conventions.messagingOperationTypeCreate`, `messagingOperationTypeSend`,
  `messagingOperationTypeReceive`, `messagingOperationTypeProcess`,
  `messagingOperationTypeSettle`.
- `messaging.operation.name` is the bounded system-specific operation name, one of
  `publish`, `ack`, `nack`, `term`, `fetch`, `request`, `reply` — use
  `Conventions.messagingOperationNamePublish`, `messagingOperationNameAck`,
  `messagingOperationNameNack`, `messagingOperationNameTerm`, `messagingOperationNameFetch`,
  `messagingOperationNameRequest`, `messagingOperationNameReply`. Do not put arbitrary
  broker-specific strings in `messaging.operation.name`; choose the bounded name that
  describes the operation.

Destination and message policy:

- Prefer `messaging.destination.template` for patterned or variable subjects (for example
  `orders.*`).
- Use `messaging.destination.name` only for low-cardinality configured literals (never for
  variable subjects or per-message destinations).
- Use `messaging.destination.subscription.name` for named subscriptions.
- Use `messaging.consumer.group.name` for queue groups.
- Record `messaging.message.id` and `messaging.message.conversation_id` on per-message spans
  only, not on batch operations.
- Record `messaging.batch.message_count` on batch operations.
- `messaging.message.body.size` records the message body size in bytes; record the size, not
  the body.
- `messaging.system.name` records the messaging system product name (for example `rabbitmq`).

Never record raw message identifiers outside that policy, message payloads or bodies,
credentials or secrets, or unbounded error text in any attribute. Values must be bounded
low-cardinality values.

## Status and error mapping

- Success leaves the span status unset: the default status is `{ code := .unset, message :=
  "" }`; do not set `.ok` unless explicitly required.
- Failure records `Status.error` (an `Otel.Status` with `code := .error` and a bounded
  short message such as `"delivery failed"`), records an exception event with
  `Span.recordException` using a bounded exception type, sets `error.type` via
  `Conventions.errorType` to a bounded value, and ends the span once.
- `Span.recordException` records an event named `"exception"` with attributes
  `exception.type`, `exception.message` and `exception.stacktrace` from its arguments plus
  any extra attributes.
- No payload, secret, raw identifier or unbounded error text may appear in status messages,
  exception events, attributes or span names.
- The `Otel.LeanIn` combinators record the failure path automatically: a synchronous
  `IO.Error` raise records `Status.error` and an exception event and ends the span before
  rethrowing; `withSpanE`/`inSpanE` also record an `.error e` result (and `handlerWithSpan`
  records service failures). They pass the error's rendered text to the status and exception
  event; keep error renderings bounded and free of payloads and secrets when using the
  combinators.

## Inert behavior

Every handle has an inert default with no provider work:

- `Otel.Tracer.inert`, `Otel.Span.inert`, `Otel.Logger.noop` and `Otel.Meter.inert`.
  `Otel.Tracer.dynamicWith` (and `Otel.Global.tracer`, which uses it) resolves to inert when
  the global telemetry slot is unset: such a dynamic start returns `Span.inert` with no
  provider work.
- An inert start returns a non-recording span with an invalid context (`context.isValid =
  false`, `isRecording = false`); its recording operations (`recordAttribute`,
  `recordAttributes`, `recordEvent`, `recordLink`, `updateName`, `setStatus`,
  `recordException`, `endSpan`) are no-ops and do nothing.
- The `Otel.LeanIn` combinators check the tracer's inert flag: with an inert tracer they run
  the body unchanged (or with `Span.inert` for the `inSpan*` forms), perform no provider
  work, and do not mutate the ambient `Local`.
- Passing `Tracer.inert` when no provider is installed lets the same adapter code run the
  full delivery path with no telemetry overhead.

## Deprecated messaging aliases

`Otel.Conventions.messagingSystem` (`"messaging.system"`) and
`Otel.Conventions.messagingOperation` (`"messaging.operation"`) are deprecated aliases kept
for compatibility and existing tests. Do not use them for new emission: use
`messagingSystemName` (`messaging.system.name`) instead of `messaging.system`, and use the
split `messagingOperationType` (`messaging.operation.type`) and `messagingOperationName`
(`messaging.operation.name`) instead of `messaging.operation`. The existing `errorType`
(`"error.type"`) constant is current and remains the error-mapping key.

## Lean example

This example derives a per-delivery `Local` from W3C headers, resolves the parent, starts a
consumer span with bounded conventions attributes, and maps failure to an error status,
exception event and `error.type` before ending the span once. Calling it with `Tracer.inert`
(the inert fallback when no provider is installed) runs the same code with an invalid
non-recording span whose recording operations are no-ops.

```lean
import Otel

open Otel

def deliveryAttributes : Attributes :=
  [ (Conventions.messagingSystemName, Value.string "rabbitmq")
  , (Conventions.messagingOperationType, Value.string Conventions.messagingOperationTypeProcess)
  , (Conventions.messagingOperationName, Value.string Conventions.messagingOperationNameAck)
  , (Conventions.messagingDestinationTemplate, Value.string "orders.*")
  , (Conventions.messagingConsumerGroupName, Value.string "orders-workers")
  , (Conventions.messagingDestinationSubscriptionName, Value.string "orders-sub")
  ]

def handleDelivery (tracer : Tracer) (headers : List (String × String))
    (ack : IO Unit) : IO Unit := do
  let lookup : String → Option String := fun key =>
    match headers.find? (fun (name, _) => name == key) with
    | some (_, value) => some value
    | none => none
  let local := LeanIn.localFromHeaders lookup
  let active := LeanIn.spanContextOfLocal local
  let parent : Option SpanContext := if active.isValid then some active else none
  let span ← tracer.startSpan "orders.ack" parent .consumer deliveryAttributes
  try
    ack
    span.endSpan
  catch e =>
    span.recordAttribute Conventions.errorType (Value.string "Broker.Error")
    span.setStatus { code := .error, message := "delivery failed" }
    span.recordException "Broker.Error" "delivery failed" "" []
    span.endSpan
    throw e

-- Inert fallback: handleDelivery Tracer.inert headers ack
```
