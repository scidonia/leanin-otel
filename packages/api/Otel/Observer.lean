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
operations. One span represents one logical request or call and ends at terminal completion,
cancellation or failure, not when response headers arrive. Body-size observations record
payload bytes actually transferred excluding headers (when known, including observed bytes of
streamed or aborted bodies), never a buffered or declared size; no first-byte/TTFT semconv
field is recorded.

Server and client spans carry typed bounded HTTP context mapped through `Otel.Conventions`
(`url.scheme`, `server.address`, `server.port`, `network.protocol.name`,
`network.protocol.version`, `url.template`), finish spans can supply nonempty `error.type` and a
client resend count `http.request.resend_count` (recorded only for a positive count on the
single logical client span; no redirect or retry metric is invented), and
`parseRefusalStart`/`parseRefusalEnd` model requests whose target could not be parsed (method
`_OTHER`, status 400, `error.type=http.parse_error`, no route or raw path) on the normal error
status and log path. Metrics are bounded semconv instruments (`s`, `{request}`, `By`); there are
no `http.*.request.count` counters because request count is the duration histogram count.
Protocol adapters check `Observer.gate` before formatting request data; raw request paths are
refused by `RouteTemplate.parse?` and never recorded.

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

/-- Typed bounded HTTP semconv context shared by metric, span and log attributes. -/
structure HttpContext where
  /-- `url.scheme`, when known. -/
  urlScheme : Option String := none
  /-- `server.address`, when known. -/
  serverAddress : Option String := none
  /-- `server.port`, when known. -/
  serverPort : Option Nat := none
  /-- `network.protocol.name`, when known. -/
  networkProtocolName : Option String := none
  /-- `network.protocol.version`, when known. -/
  networkProtocolVersion : Option String := none
  /-- `url.template`, from a validated route template. -/
  urlTemplate : Option RouteTemplate := none
  deriving Repr, BEq

instance : Inhabited HttpContext := ⟨{}⟩

private def mergeOption {α : Type} (finish start : Option α) : Option α :=
  match finish with
  | some value => some value
  | none => start

/-- Combine start and finish HTTP context: each finish field overrides the start field when
present (`some`), otherwise the start value is kept. -/
def HttpContext.merge (start finish : HttpContext) : HttpContext :=
  { urlScheme := mergeOption finish.urlScheme start.urlScheme
    serverAddress := mergeOption finish.serverAddress start.serverAddress
    serverPort := mergeOption finish.serverPort start.serverPort
    networkProtocolName := mergeOption finish.networkProtocolName start.networkProtocolName
    networkProtocolVersion := mergeOption finish.networkProtocolVersion start.networkProtocolVersion
    urlTemplate := mergeOption finish.urlTemplate start.urlTemplate }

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
  /-- Typed bounded HTTP semconv context recorded at span start. -/
  http : HttpContext := {}

/-- Inputs for starting a client span. -/
structure ClientStart where
  /-- The HTTP request method. -/
  method : String
  /-- The parent span context of the outbound call, if any. -/
  parent? : Option SpanContext := none
  /-- Additional span attributes. -/
  attributes : Attributes := []
  /-- Typed bounded HTTP semconv context recorded at span start. -/
  http : HttpContext := {}

/-- Inputs for ending an observer span. -/
structure SpanEnd where
  /-- HTTP response status code, when one exists. -/
  statusCode : Option Nat := none
  /-- Explicit failure message, when the request failed. -/
  error? : Option String := none
  /-- Additional span attributes recorded at end. -/
  attributes : Attributes := []
  /-- Typed bounded HTTP semconv context supplied at span end. -/
  http : HttpContext := {}
  /-- Low-cardinality `error.type` value, when the request failed. -/
  errorType? : Option String := none
  /-- Request resend count for the single logical client span, when nonzero. -/
  resendCount? : Option Nat := none

/-- Whether a recorded payload size is for a request or a response body. -/
inductive BodyKind where
  | request
  | response
  deriving Repr, BEq, DecidableEq, Inhabited

/-- A structured HTTP metric update. -/
inductive MetricUpdate where
  | requestDuration (direction : Direction) (method : String)
      (route? : Option RouteTemplate := none) (statusCode? : Option Nat := none)
      (durationSeconds : Float) (http : HttpContext := {})
      (errorType? : Option String := none)
  | activeRequests (direction : Direction) (delta : Int)
      (method? : Option String := none) (route? : Option RouteTemplate := none)
      (http : HttpContext := {})
  | bodySize (direction : Direction) (bodyKind : BodyKind) (method : String)
      (route? : Option RouteTemplate := none) (statusCode? : Option Nat := none)
      (bytes : Nat) (http : HttpContext := {})
      (errorType? : Option String := none)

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

private def contextAttributes (http : HttpContext) : Attributes :=
  let schemeAttrs :=
    match http.urlScheme with
    | some scheme => [(Conventions.urlScheme, Value.string scheme)]
    | none => []
  let addressAttrs :=
    match http.serverAddress with
    | some address => [(Conventions.serverAddress, Value.string address)]
    | none => []
  let portAttrs :=
    match http.serverPort with
    | some port => [(Conventions.serverPort, Value.int (Int.ofNat port))]
    | none => []
  let protocolNameAttrs :=
    match http.networkProtocolName with
    | some name => [(Conventions.networkProtocolName, Value.string name)]
    | none => []
  let protocolVersionAttrs :=
    match http.networkProtocolVersion with
    | some version => [(Conventions.networkProtocolVersion, Value.string version)]
    | none => []
  let templateAttrs :=
    match http.urlTemplate with
    | some template => [(Conventions.urlTemplate, Value.string template.value)]
    | none => []
  schemeAttrs ++ addressAttrs ++ portAttrs ++ protocolNameAttrs ++
    protocolVersionAttrs ++ templateAttrs

private def errorTypeAttributes (errorType? : Option String) : Attributes :=
  match errorType? with
  | some errorType =>
      if errorType.isEmpty then [] else [(Conventions.errorType, Value.string errorType)]
  | none => []

private def contextEndAttributes (start finish : HttpContext) : Attributes :=
  let schemeAttrs :=
    match finish.urlScheme, start.urlScheme with
    | some scheme, none => [(Conventions.urlScheme, Value.string scheme)]
    | _, _ => []
  let addressAttrs :=
    match finish.serverAddress, start.serverAddress with
    | some address, none => [(Conventions.serverAddress, Value.string address)]
    | _, _ => []
  let portAttrs :=
    match finish.serverPort, start.serverPort with
    | some port, none => [(Conventions.serverPort, Value.int (Int.ofNat port))]
    | _, _ => []
  let protocolNameAttrs :=
    match finish.networkProtocolName, start.networkProtocolName with
    | some name, none => [(Conventions.networkProtocolName, Value.string name)]
    | _, _ => []
  let protocolVersionAttrs :=
    match finish.networkProtocolVersion, start.networkProtocolVersion with
    | some version, none => [(Conventions.networkProtocolVersion, Value.string version)]
    | _, _ => []
  let templateAttrs :=
    match finish.urlTemplate, start.urlTemplate with
    | some template, none => [(Conventions.urlTemplate, Value.string template.value)]
    | _, _ => []
  schemeAttrs ++ addressAttrs ++ portAttrs ++ protocolNameAttrs ++
    protocolVersionAttrs ++ templateAttrs

private def resendAttributes (direction : Direction) (resendCount? : Option Nat) : Attributes :=
  match direction, resendCount? with
  | .client, some count =>
      if count > 0 then
        [(Conventions.httpRequestResendCount, Value.int (Int.ofNat count))]
      else
        []
  | _, _ => []

private def metricAttributes (method : String) (route? : Option RouteTemplate)
    (statusCode? : Option Nat) (http : HttpContext)
    (errorType? : Option String) : Attributes :=
  requestAttributes method route? statusCode? ++ contextAttributes http ++
    errorTypeAttributes errorType?

private def activeRequestAttributes (method? : Option String)
    (route? : Option RouteTemplate) (http : HttpContext) : Attributes :=
  let methodAttrs :=
    match method? with
    | some method => [(Conventions.httpRequestMethod, Value.string method)]
    | none => []
  let routeAttrs :=
    match route? with
    | some route => [(Conventions.httpRoute, Value.string route.value)]
    | none => []
  methodAttrs ++ routeAttrs ++ contextAttributes http

/-- Construct an active observer around a telemetry bundle.

When `options.enabled` is false, no instruments are created and the returned observer is inert.
When enabled, instruments are created from the meter at construction time; disabled paths and
non-recording provider spans do no clock read, formatting, log or metric work. -/
def withTelemetry (telemetry : Telemetry) (options : Options := {}) : IO Observer := do
  if !options.enabled then
    pure Observer.inert
  else do
    let serverDurationOptions : HistogramOptions :=
      { description := "Duration of HTTP server requests", unit := "s" }
    let clientDurationOptions : HistogramOptions :=
      { description := "Duration of HTTP client requests", unit := "s" }
    let activeOptions : InstrumentOptions :=
      { description := "Number of active HTTP requests", unit := "{request}" }
    let serverBodySizeOptions : HistogramOptions :=
      { description := "Size of HTTP server request/response body", unit := "By" }
    let clientBodySizeOptions : HistogramOptions :=
      { description := "Size of HTTP client request/response body", unit := "By" }
    let serverDuration ←
      telemetry.meter.histogram "http.server.request.duration" serverDurationOptions
    let clientDuration ←
      telemetry.meter.histogram "http.client.request.duration" clientDurationOptions
    let serverActive ←
      telemetry.meter.upDownCounter "http.server.active_requests" activeOptions
    let clientActive ←
      telemetry.meter.upDownCounter "http.client.active_requests" activeOptions
    let serverRequestBody ←
      telemetry.meter.histogram "http.server.request.body.size" serverBodySizeOptions
    let serverResponseBody ←
      telemetry.meter.histogram "http.server.response.body.size" serverBodySizeOptions
    let clientRequestBody ←
      telemetry.meter.histogram "http.client.request.body.size" clientBodySizeOptions
    let clientResponseBody ←
      telemetry.meter.histogram "http.client.response.body.size" clientBodySizeOptions
    let recordMetricImpl : MetricUpdate → IO Unit := fun update =>
      match update with
      | .requestDuration direction method route? statusCode? durationSeconds http errorType? =>
          let attrs := metricAttributes method route? statusCode? http errorType?
          match direction with
          | .server => serverDuration.record durationSeconds attrs
          | .client => clientDuration.record durationSeconds attrs
      | .activeRequests direction delta method? route? http =>
          let attrs := activeRequestAttributes method? route? http
          match direction with
          | .server => UpDownCounter.addInt serverActive delta attrs
          | .client => UpDownCounter.addInt clientActive delta attrs
      | .bodySize direction bodyKind method route? statusCode? bytes http errorType? =>
          let attrs := metricAttributes method route? statusCode? http errorType?
          let value := bytes.toFloat
          match direction, bodyKind with
          | .server, .request => serverRequestBody.record value attrs
          | .server, .response => serverResponseBody.record value attrs
          | .client, .request => clientRequestBody.record value attrs
          | .client, .response => clientResponseBody.record value attrs
    let logImpl : Severity → String → Attributes → Option SpanContext → IO Unit :=
      fun severity body attributes spanContext? =>
        telemetry.logger.log severity (Value.string body) attributes none none spanContext?
    let startObserverSpan (direction : Direction) (method : String)
        (route? : Option RouteTemplate) (parent? : Option SpanContext)
        (kind : SpanKind) (name : String) (http : HttpContext)
        (startAttributes : Attributes) : IO ObserverSpan := do
      let attributes :=
        requestAttributes method route? none ++ contextAttributes http ++ startAttributes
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
            let effectiveHttp := HttpContext.merge http finish.http
            let typedEndAttributes :=
              contextEndAttributes http finish.http ++
                errorTypeAttributes finish.errorType? ++
                resendAttributes direction finish.resendCount?
            let endAttributes := typedEndAttributes ++ finish.attributes
            if !endAttributes.isEmpty then
              span.recordAttributes endAttributes
            span.setStatus status
            span.endSpan
            let durationNs := endNs - startNs
            let durationSeconds := durationNs.toFloat / 1000000000.0
            let durationMs := durationNs.toFloat / 1000000.0
            recordMetricImpl
              (.requestDuration direction method route? finish.statusCode durationSeconds
                effectiveHttp finish.errorType?)
            let logAttributes :=
              metricAttributes method route? finish.statusCode effectiveHttp
                finish.errorType? ++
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
      startObserverSpan .server start.method start.route? start.parent? .server name
        start.http start.attributes
    let startClientSpanImpl : ClientStart → IO ObserverSpan := fun start => do
      let name := s!"HTTP {start.method}"
      startObserverSpan .client start.method none start.parent? .client name
        start.http start.attributes
    pure
      { enabled := true
        startServerSpanImpl := startServerSpanImpl
        startClientSpanImpl := startClientSpanImpl
        recordMetricImpl := recordMetricImpl
        logImpl := logImpl }

/-- Start a server span for a request whose target could not be parsed: method `_OTHER`, no route
or raw path. The normal error status and log path follows when ended with `parseRefusalEnd`. -/
def parseRefusalStart (parent? : Option SpanContext := none) (http : HttpContext := {}) :
    ServerStart :=
  { method := "_OTHER", parent? := parent?, http := http }

/-- End a parse-refused server span: status 400 with `error.type=http.parse_error` and a default
`request parse refused` message, which drives the normal error status and error log. -/
def parseRefusalEnd (message : String := "request parse refused") : SpanEnd :=
  { statusCode := some 400, error? := some message,
    errorType? := some Conventions.httpParseError }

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
