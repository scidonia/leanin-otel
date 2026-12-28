module

public import Otel.Clock
public import Otel.Conventions
public import Otel.Data
public import Otel.Log
public import Otel.Metrics
public import Otel.Span
public import Otel.Telemetry
public import Otel.TraceContext
public import Otel.Tracer
public import Otel.LeanIn.Propagate
import Std.Sync

/-!
Protocol-adapter observer handle with an inert default.

`Observer` bundles an enabled flag and callbacks for starting server/client spans, recording
structured HTTP metric updates, and emitting logs. Its inert default and a disabled
`withTelemetry` handle perform no formatting, clock reads, tracer starts, queue offers or metric
operations. Protocol adapters check `Observer.gate` before formatting request data; raw request
paths are refused by `RouteTemplate.parse?` and never recorded.

Header-agnostic W3C extraction and injection delegate to the existing `Otel.LeanIn.Propagate`
helpers.
-/

public section

namespace Otel

namespace Observer

/-! ### Route templates -/

private def isAsciiLetter (c : Char) : Bool :=
  ('A' <= c && c <= 'Z') || ('a' <= c && c <= 'z')

private def isAsciiDigit (c : Char) : Bool :=
  '0' <= c && c <= '9'

private def isHexDigitChar (c : Char) : Bool :=
  isAsciiDigit c || ('a' <= c && c <= 'f') || ('A' <= c && c <= 'F')

private def isIdentChar (c : Char) : Bool :=
  isAsciiLetter c || isAsciiDigit c || c == '_'

private def isLiteralChar (c : Char) : Bool :=
  isAsciiLetter c || isAsciiDigit c || c == '.' || c == '_' || c == '~' || c == '-'

private def isForbiddenRouteChar (c : Char) : Bool :=
  c == '?' || c == '#' || c == '%' || c == '@' || c == ':' || c == '=' ||
    c == ' ' || c == '\t' || c == '\n' || c == '\r'

private def hasDoubleSlash : List Char → Bool
  | '/' :: '/' :: _ => true
  | _ :: rest => hasDoubleSlash rest
  | [] => false

private def splitOnSlashAux : List Char → List Char → List (List Char) → List (List Char)
  | [], cur, acc => List.reverse (List.reverse cur :: acc)
  | '/' :: rest, cur, acc => splitOnSlashAux rest [] (List.reverse cur :: acc)
  | c :: rest, cur, acc => splitOnSlashAux rest (c :: cur) acc

private def splitOnSlash (cs : List Char) : List (List Char) :=
  splitOnSlashAux cs [] []

private def splitOnDashAux : List Char → List Char → List (List Char) → List (List Char)
  | [], cur, acc => List.reverse (List.reverse cur :: acc)
  | '-' :: rest, cur, acc => splitOnDashAux rest [] (List.reverse cur :: acc)
  | c :: rest, cur, acc => splitOnDashAux rest (c :: cur) acc

private def splitOnDash (cs : List Char) : List (List Char) :=
  splitOnDashAux cs [] []

private def isUuidForm (cs : List Char) : Bool :=
  match splitOnDash cs with
  | [a, b, c, d, e] =>
      a.length == 8 && b.length == 4 && c.length == 4 && d.length == 4 && e.length == 12 &&
        a.all isHexDigitChar && b.all isHexDigitChar && c.all isHexDigitChar &&
        d.all isHexDigitChar && e.all isHexDigitChar
  | _ => false

private def validPlaceholder (cs : List Char) : Bool :=
  match cs with
  | '{' :: rest =>
      match rest.reverse with
      | '}' :: innerRev =>
          match innerRev.reverse with
          | c :: tail => (isAsciiLetter c || c == '_') && tail.all isIdentChar
          | [] => false
      | _ => false
  | _ => false

private def validLiteral (cs : List Char) : Bool :=
  !cs.isEmpty && cs.all isLiteralChar && cs.any isAsciiLetter &&
    !cs.all isAsciiDigit && !isUuidForm cs

private def validSegment (cs : List Char) : Bool :=
  match cs with
  | ['*'] => true
  | _ => validPlaceholder cs || validLiteral cs

/-- Whether a string is a valid low-cardinality HTTP route template. -/
def validRouteTemplate (value : String) : Bool :=
  let cs := value.toList
  cs.head? == some '/' &&
    value.utf8ByteSize <= 256 &&
    !cs.any isForbiddenRouteChar &&
    !hasDoubleSlash cs &&
    (splitOnSlash (cs.drop 1)).all validSegment

/-- A proof-bearing validated route template: a nonempty path beginning `/` whose segments are
validated placeholders, wildcards or non-identifying literal segments. -/
abbrev RouteTemplate := { value : String // validRouteTemplate value = true }

namespace RouteTemplate

/-- The validated route template string. -/
def value (template : RouteTemplate) : String := template.val

/-- Parse and validate a route template; `none` refuses raw paths, queries, identifiers and
other non-template inputs. -/
def parse? (value : String) : Option RouteTemplate :=
  match h : validRouteTemplate value with
  | true => some ⟨value, h⟩
  | false => none

end RouteTemplate

/-! ### Observer contract values -/

/-- Whether a request is handled on the server side or made as an outbound client call. -/
inductive Direction where
  | server
  | client
  deriving Repr, BEq, DecidableEq, Inhabited

/-- The result of checking whether a request path should record telemetry. -/
inductive Gate where
  | disabled
  | unsampled
  | recording
  deriving Repr, BEq, DecidableEq, Inhabited

/-- Options for constructing an active observer. -/
structure Options where
  /-- When false, construction creates no instruments and returns an inert observer. -/
  enabled : Bool := true
  /-- Requests at or above this monotonic duration emit a slow-request warning log. -/
  slowThresholdMs : Nat := 1000
  /-- Monotonic clock used for span start/end and slow-request duration. -/
  clock : Clock := Clock.system

/-- Inputs for starting a server span. -/
structure ServerStart where
  /-- The HTTP request method. -/
  method : String
  /-- The validated route template, when the adapter matched one. -/
  route? : Option RouteTemplate := none
  /-- The extracted incoming parent span context, if any. -/
  parent? : Option SpanContext := none
  /-- Additional span attributes. -/
  attributes : Attributes := []

/-- Inputs for starting a client span. -/
structure ClientStart where
  /-- The HTTP request method. -/
  method : String
  /-- The parent span context of the outbound call, if any. -/
  parent? : Option SpanContext := none
  /-- Additional span attributes. -/
  attributes : Attributes := []

/-- Inputs for ending an observer span. -/
structure SpanEnd where
  /-- HTTP response status code, when one exists. -/
  statusCode : Option Nat := none
  /-- Explicit failure message, when the request failed. -/
  error? : Option String := none
  /-- Additional span attributes recorded at end. -/
  attributes : Attributes := []

/-- A structured HTTP metric update. -/
inductive MetricUpdate where
  | requestCount (direction : Direction) (method : String)
      (route? : Option RouteTemplate := none) (statusCode? : Option Nat := none)
  | requestDuration (direction : Direction) (method : String)
      (route? : Option RouteTemplate := none) (statusCode? : Option Nat := none)
      (durationMs : Float)
  | activeRequests (direction : Direction) (delta : Int)

/-- An observer span handle: public context/recording observations and the idempotent end
closure. -/
structure ObserverSpan where
  /-- The span context; invalid for an inert handle. -/
  context : SpanContext := SpanContext.invalid
  /-- Whether the span was started recording on an active provider. -/
  isRecording : Bool := false
  /-- End the span once with the supplied outcome; repeat calls perform no work. -/
  endSpan : SpanEnd → IO Unit := fun _ => pure ()

/-- A cheap inert observer span handle with an invalid context and a no-op end closure. -/
def ObserverSpan.inert : ObserverSpan :=
  { context := SpanContext.invalid
    isRecording := false
    endSpan := fun _ => pure () }

end Observer

/-- A protocol-adapter observer handle: a public enabled flag and public operation callbacks.

The inert default (`Observer.inert`) is disabled with all operations no-op. An active handle is
constructed by `Observer.withTelemetry`; each callback performs its span, metric or log work
only on the active path. -/
structure Observer where
  /-- Whether this observer performs any telemetry work. -/
  enabled : Bool := false
  /-- Active server span start; ignored when disabled. -/
  startServerSpanImpl : Observer.ServerStart → IO Observer.ObserverSpan
  /-- Active client span start; ignored when disabled. -/
  startClientSpanImpl : Observer.ClientStart → IO Observer.ObserverSpan
  /-- Active structured metric recording; ignored when disabled. -/
  recordMetricImpl : Observer.MetricUpdate → IO Unit
  /-- Active log emission; ignored when disabled. -/
  logImpl : Severity → String → Attributes → Option SpanContext → IO Unit

namespace Observer

/-- The inert observer: disabled, with all operations no-op. -/
def inert : Observer :=
  { enabled := false
    startServerSpanImpl := fun _ => pure ObserverSpan.inert
    startClientSpanImpl := fun _ => pure ObserverSpan.inert
    recordMetricImpl := fun _ => pure ()
    logImpl := fun _ _ _ _ => pure () }

/-- Whether the observer is enabled. -/
def isEnabled (observer : Observer) : Bool := observer.enabled

/-- Classify whether a request path should record telemetry before doing any formatting or
provider work. -/
def gate (observer : Observer) (parent? : Option SpanContext := none) : Gate :=
  if !observer.enabled then
    .disabled
  else
    match parent? with
    | some parent =>
        if parent.isValid && !parent.isSampled then .unsampled else .recording
    | none => .recording

/-- Start a server span after the enabled/sampled gate, using the validated route template when
one is supplied. -/
def startServerSpan (observer : Observer) (start : ServerStart) : IO ObserverSpan := do
  match gate observer start.parent? with
  | .recording => observer.startServerSpanImpl start
  | _ => pure ObserverSpan.inert

/-- Start a client span after the enabled/sampled gate. -/
def startClientSpan (observer : Observer) (start : ClientStart) : IO ObserverSpan := do
  match gate observer start.parent? with
  | .recording => observer.startClientSpanImpl start
  | _ => pure ObserverSpan.inert

/-- End an observer span with the supplied outcome; delegates to the handle's end closure. -/
def endSpan (span : ObserverSpan) (finish : SpanEnd := {}) : IO Unit :=
  span.endSpan finish

/-- Record a structured metric update; a disabled observer returns before any work. -/
def recordMetric (observer : Observer) (update : MetricUpdate) : IO Unit := do
  if !observer.enabled then
    pure ()
  else
    observer.recordMetricImpl update

/-- Emit a log entry; a disabled observer and a valid unsampled span context return before any
work. -/
def log (observer : Observer) (severity : Severity) (body : String)
    (attributes : Attributes := [])
    (spanContext? : Option SpanContext := none) : IO Unit := do
  if !observer.enabled then
    pure ()
  else
    let unsampled :=
      match spanContext? with
      | some ctx => ctx.isValid && !ctx.isSampled
      | none => false
    if unsampled then
      pure ()
    else
      observer.logImpl severity body attributes spanContext?

private def requestAttributes (method : String) (route? : Option RouteTemplate)
    (statusCode? : Option Nat) : Attributes :=
  let methodAttr := [(Conventions.httpRequestMethod, Value.string method)]
  let routeAttrs :=
    match route? with
    | some route => [(Conventions.httpRoute, Value.string route.value)]
    | none => []
  let statusAttrs :=
    match statusCode? with
    | some status =>
        [(Conventions.httpResponseStatusCode, Value.int (Int.ofNat status))]
    | none => []
  methodAttr ++ routeAttrs ++ statusAttrs

/-- Construct an active observer around a telemetry bundle.

When `options.enabled` is false, no instruments are created and the returned observer is inert.
When enabled, instruments are created from the meter at construction time; disabled paths and
non-recording provider spans do no clock read, formatting, log or metric work. -/
def withTelemetry (telemetry : Telemetry) (options : Options := {}) : IO Observer := do
  if !options.enabled then
    pure Observer.inert
  else do
    let countOptions : InstrumentOptions :=
      { description := "Number of HTTP requests", unit := "1" }
    let durationOptions : HistogramOptions :=
      { description := "Duration of HTTP requests", unit := "ms" }
    let activeOptions : InstrumentOptions :=
      { description := "Number of active HTTP requests", unit := "1" }
    let serverCount ← telemetry.meter.counter "http.server.request.count" countOptions
    let clientCount ← telemetry.meter.counter "http.client.request.count" countOptions
    let serverDuration ←
      telemetry.meter.histogram "http.server.request.duration" durationOptions
    let clientDuration ←
      telemetry.meter.histogram "http.client.request.duration" durationOptions
    let serverActive ←
      telemetry.meter.upDownCounter "http.server.active_requests" activeOptions
    let clientActive ←
      telemetry.meter.upDownCounter "http.client.active_requests" activeOptions
    let recordMetricImpl : MetricUpdate → IO Unit := fun update =>
      match update with
      | .requestCount direction method route? statusCode? =>
          let attrs := requestAttributes method route? statusCode?
          match direction with
          | .server => Counter.addInt serverCount 1 attrs
          | .client => Counter.addInt clientCount 1 attrs
      | .requestDuration direction method route? statusCode? durationMs =>
          let attrs := requestAttributes method route? statusCode?
          match direction with
          | .server => serverDuration.record durationMs attrs
          | .client => clientDuration.record durationMs attrs
      | .activeRequests direction delta =>
          match direction with
          | .server => UpDownCounter.addInt serverActive delta
          | .client => UpDownCounter.addInt clientActive delta
    let logImpl : Severity → String → Attributes → Option SpanContext → IO Unit :=
      fun severity body attributes spanContext? =>
        telemetry.logger.log severity (Value.string body) attributes none none spanContext?
    let startObserverSpan (direction : Direction) (method : String)
        (route? : Option RouteTemplate) (parent? : Option SpanContext)
        (kind : SpanKind) (name : String) (startAttributes : Attributes) : IO ObserverSpan := do
      let attributes :=
        requestAttributes method route? none ++ startAttributes
      let span ← telemetry.tracer.startSpan name parent? kind attributes []
      if !span.isRecording then
        pure
          { context := span.context
            isRecording := false
            endSpan := fun _ => pure () }
      else do
        let startNs ← options.clock.monoNanos
        let ended ← Std.Mutex.new false
        let endSpan : SpanEnd → IO Unit := fun finish => do
          let isFirst ← ended.atomically do
            let previous ← get
            if previous then
              pure false
            else
              set true
              pure true
          if isFirst then do
            let endNs ← options.clock.monoNanos
            let errorStatus :=
              finish.error?.isSome ||
                (match finish.statusCode with
                 | some code => code >= 500
                 | none => false)
            let status : Status :=
              if errorStatus then
                { code := .error, message := finish.error?.getD "" }
              else
                match finish.statusCode with
                | some _ => { code := .ok }
                | none => {}
            if !finish.attributes.isEmpty then
              span.recordAttributes finish.attributes
            span.setStatus status
            span.endSpan
            let durationNs := endNs - startNs
            let durationMs := durationNs.toFloat / 1000000.0
            recordMetricImpl (.requestCount direction method route? finish.statusCode)
            recordMetricImpl (.requestDuration direction method route? finish.statusCode durationMs)
            let logAttributes :=
              requestAttributes method route? finish.statusCode ++
                [("duration_ms", Value.double durationMs)]
            if errorStatus then
              let errorAttributes :=
                match finish.error? with
                | some message =>
                    logAttributes ++ [("error.message", Value.string message)]
                | none => logAttributes
              logImpl .error "request failed" errorAttributes (some span.context)
            if durationNs >= options.slowThresholdMs * 1000000 then
              logImpl .warn "request slow" logAttributes (some span.context)
        pure
          { context := span.context
            isRecording := true
            endSpan := endSpan }
    let startServerSpanImpl : ServerStart → IO ObserverSpan := fun start => do
      let name :=
        match start.route? with
        | some route => s!"{start.method} {route.value}"
        | none => s!"HTTP {start.method}"
      startObserverSpan .server start.method start.route? start.parent? .server name start.attributes
    let startClientSpanImpl : ClientStart → IO ObserverSpan := fun start => do
      let name := s!"HTTP {start.method}"
      startObserverSpan .client start.method none start.parent? .client name start.attributes
    pure
      { enabled := true
        startServerSpanImpl := startServerSpanImpl
        startClientSpanImpl := startClientSpanImpl
        recordMetricImpl := recordMetricImpl
        logImpl := logImpl }

/-- Extract a valid W3C span context from header lookup, delegating to the API propagation
helper. -/
def extractSpanContext (lookup : String → Option String) : Option SpanContext :=
  Otel.LeanIn.extractSpanContext lookup

/-- Inject a span context as W3C header pairs, delegating to the API propagation helper. -/
def injectSpanContext (ctx : SpanContext) : List (String × String) :=
  Otel.LeanIn.injectSpanContext ctx

end Observer

end Otel

end
