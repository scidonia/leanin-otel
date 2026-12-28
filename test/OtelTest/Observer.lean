import OtelTest.Foundation
import Otel

namespace OtelTest

private structure FactoryCall where
  kind : String
  name : String
  description : String
  unit : String
  deriving Repr, BEq, Inhabited

private structure SpanStartRecord where
  name : String
  parent? : Option Otel.SpanContext
  kind : Otel.SpanKind
  attributes : Otel.Attributes
  links : List Otel.Link
  deriving Repr, BEq, Inhabited

private structure TracerProbe where
  tracer : Otel.Tracer
  starts : IO.Ref (List SpanStartRecord)
  recordedAttributes : IO.Ref Otel.Attributes
  events : IO.Ref (List (String × Otel.Attributes))
  statuses : IO.Ref (List Otel.Status)
  ends : IO.Ref Nat
  nonRecording : IO.Ref Bool

private structure LoggerProbe where
  logger : Otel.Logger
  offers : IO.Ref Nat
  records : IO.Ref (List Otel.LogRecord)
  reads : IO.Ref Nat

private structure MeterProbe where
  meter : Otel.Meter
  factories : IO.Ref Nat
  factoryLog : IO.Ref (List FactoryCall)
  records : IO.Ref Nat
  counterRecords : IO.Ref (List (Otel.MetricNumber × Otel.Attributes))
  durationRecords : IO.Ref (List (Float × Otel.Attributes))
  activeRecords : IO.Ref (List (Otel.MetricNumber × Otel.Attributes))
  gaugeRecords : IO.Ref (List (Otel.MetricNumber × Otel.Attributes))

private structure Probes where
  tracer : TracerProbe
  logger : LoggerProbe
  meter : MeterProbe
  clock : Otel.Clock
  clockReads : IO.Ref Nat
  formatterCalls : IO.Ref Nat

private def mkMonoClock (start step : Nat) : IO (Otel.Clock × IO.Ref Nat) := do
  let reads ← IO.mkRef (0 : Nat)
  let clock : Otel.Clock :=
    { nowUnixNanos := do
        reads.modify (fun n => n + 1)
        pure start
      monoNanos := do
        let n ← reads.get
        reads.set (n + 1)
        pure (start + n * step) }
  pure (clock, reads)

private def mkTracerProbe : IO TracerProbe := do
  let starts ← IO.mkRef ([] : List SpanStartRecord)
  let recordedAttributes ← IO.mkRef ([] : Otel.Attributes)
  let events ← IO.mkRef ([] : List (String × Otel.Attributes))
  let statuses ← IO.mkRef ([] : List Otel.Status)
  let ends ← IO.mkRef (0 : Nat)
  let nonRecording ← IO.mkRef false
  let tracer : Otel.Tracer :=
    { isInert := false
      startSpanImpl := fun name parent? kind attributes links => do
        starts.modify (fun xs => xs ++
          [{ name := name, parent? := parent?, kind := kind,
             attributes := attributes, links := links }])
        let count := (← starts.get).length
        let recording ← nonRecording.get
        let ctx : Otel.SpanContext :=
          { traceId := { hi := UInt64.ofNat 1, lo := UInt64.ofNat (count + 1) }
            spanId := { value := UInt64.ofNat (count + 1) }
            flags := if recording then (0 : UInt8) else 1
            traceState := "congo=t61rcWkgMzE" }
        if recording then
          pure
            { context := ctx
              isRecording := false
              recordAttribute := fun _ _ => pure ()
              recordAttributes := fun _ => pure ()
              recordEvent := fun _ _ => pure ()
              recordLink := fun _ _ => pure ()
              updateName := fun _ => pure ()
              setStatus := fun _ => pure ()
              recordException := fun _ _ _ _ => pure ()
              endSpan := pure () }
        else
          pure
            { context := ctx
              isRecording := true
              recordAttribute := fun key value =>
                recordedAttributes.modify (fun xs => xs ++ [(key, value)])
              recordAttributes := fun attrs => do
                if !attrs.isEmpty then
                  recordedAttributes.modify (fun xs => xs ++ attrs)
                else
                  pure ()
              recordEvent := fun eventName attrs =>
                events.modify (fun xs => xs ++ [(eventName, attrs)])
              recordLink := fun _ _ => pure ()
              updateName := fun _ => pure ()
              setStatus := fun status =>
                statuses.modify (fun xs => xs ++ [status])
              recordException := fun _ _ _ _ => pure ()
              endSpan := ends.modify (fun n => n + 1) } }
  pure
    { tracer := tracer
      starts := starts
      recordedAttributes := recordedAttributes
      events := events
      statuses := statuses
      ends := ends
      nonRecording := nonRecording }

private def mkLoggerProbe (now : Nat := 1000) : IO LoggerProbe := do
  let offers ← IO.mkRef (0 : Nat)
  let records ← IO.mkRef ([] : List Otel.LogRecord)
  let reads ← IO.mkRef (0 : Nat)
  let clock : Otel.Clock :=
    { nowUnixNanos := do
        reads.modify (fun n => n + 1)
        pure now
      monoNanos := do
        reads.modify (fun n => n + 1)
        pure now }
  let queue : Otel.ExportQueue Otel.LogRecord :=
    { enqueue := fun record => do
        offers.modify (fun n => n + 1)
        records.modify (fun xs => xs ++ [record])
        pure true
      flush := pure ()
      shutdown := pure ()
      stats := pure ({} : Otel.ExportQueueStats) }
  let logger : Otel.Logger :=
    { scope := { name := "probe-logger" }
      resource := {}
      clock := clock
      queue := some queue }
  pure { logger := logger, offers := offers, records := records, reads := reads }

private def noteFactory (factories : IO.Ref Nat) (calls : IO.Ref (List FactoryCall))
    (kind name description unit : String) : IO Unit := do
  factories.modify (fun n => n + 1)
  calls.modify (fun xs => xs ++
    [{ kind := kind, name := name, description := description, unit := unit }])

private def mkMeterProbe : IO MeterProbe := do
  let factories ← IO.mkRef (0 : Nat)
  let factoryLog ← IO.mkRef ([] : List FactoryCall)
  let records ← IO.mkRef (0 : Nat)
  let counterRecords ← IO.mkRef ([] : List (Otel.MetricNumber × Otel.Attributes))
  let durationRecords ← IO.mkRef ([] : List (Float × Otel.Attributes))
  let activeRecords ← IO.mkRef ([] : List (Otel.MetricNumber × Otel.Attributes))
  let gaugeRecords ← IO.mkRef ([] : List (Otel.MetricNumber × Otel.Attributes))
  let meter : Otel.Meter :=
    { scope := { name := "probe-meter" }
      counter := fun name opts => do
        noteFactory factories factoryLog "counter" name opts.description opts.unit
        pure
          { record := fun number attrs => do
              records.modify (fun n => n + 1)
              counterRecords.modify (fun xs => xs ++ [(number, attrs)]) }
      upDownCounter := fun name opts => do
        noteFactory factories factoryLog "upDownCounter" name opts.description opts.unit
        pure
          { record := fun number attrs => do
              records.modify (fun n => n + 1)
              activeRecords.modify (fun xs => xs ++ [(number, attrs)]) }
      gauge := fun name opts => do
        noteFactory factories factoryLog "gauge" name opts.description opts.unit
        pure
          { record := fun number attrs => do
              records.modify (fun n => n + 1)
              gaugeRecords.modify (fun xs => xs ++ [(number, attrs)]) }
      histogram := fun name opts => do
        noteFactory factories factoryLog "histogram" name opts.description opts.unit
        pure
          { record := fun value attrs => do
              records.modify (fun n => n + 1)
              durationRecords.modify (fun xs => xs ++ [(value, attrs)]) } }
  pure
    { meter := meter
      factories := factories
      factoryLog := factoryLog
      records := records
      counterRecords := counterRecords
      durationRecords := durationRecords
      activeRecords := activeRecords
      gaugeRecords := gaugeRecords }

private def mkProbes (clockStart : Nat := 0) (clockStep : Nat := 1_000_000) : IO Probes := do
  let tracer ← mkTracerProbe
  let logger ← mkLoggerProbe
  let meter ← mkMeterProbe
  let (clock, clockReads) ← mkMonoClock clockStart clockStep
  let formatterCalls ← IO.mkRef (0 : Nat)
  pure
    { tracer := tracer
      logger := logger
      meter := meter
      clock := clock
      clockReads := clockReads
      formatterCalls := formatterCalls }

private def Probes.telemetry (p : Probes) : Otel.Telemetry :=
  { tracer := p.tracer.tracer
    logger := p.logger.logger
    meter := p.meter.meter }

private def observerFor (p : Probes) (slowThresholdMs : Nat := 1000) : IO Otel.Observer :=
  Otel.Observer.withTelemetry p.telemetry
    { slowThresholdMs := slowThresholdMs, clock := p.clock }

private def adapterFormatRoute (calls : IO.Ref Nat) (rawPath : String) :
    IO (Option Otel.Observer.RouteTemplate) := do
  calls.modify (fun n => n + 1)
  pure (Otel.Observer.RouteTemplate.parse? rawPath)

private def adapterRoute? (p : Probes) (observer : Otel.Observer)
    (parent? : Option Otel.SpanContext) (rawPath : String) :
    IO (Option Otel.Observer.RouteTemplate) := do
  if Otel.Observer.gate observer parent? == .recording then
    adapterFormatRoute p.formatterCalls rawPath
  else
    pure none

private def adapterRecordMetric (observer : Otel.Observer)
    (parent? : Option Otel.SpanContext) (update : Otel.Observer.MetricUpdate) : IO Unit := do
  if Otel.Observer.gate observer parent? == .recording then
    Otel.Observer.recordMetric observer update
  else
    pure ()

private def lookupHeaders (headers : List (String × String)) :
    String → Option String :=
  fun name => (headers.find? (fun entry => entry.1 == name)).map (fun entry => entry.2)

private def adapterExtract (headers : List (String × String)) :
    Option Otel.SpanContext :=
  Otel.Observer.extractSpanContext (lookupHeaders headers)

private def adapterInject (ctx : Otel.SpanContext) : List (String × String) :=
  Otel.Observer.injectSpanContext ctx

private def durationMsOf (stepNs : Nat) : Float :=
  stepNs.toFloat / 1000000.0

private def attributesHaveSubstring (attrs : Otel.Attributes) (needle : String) : Bool :=
  attrs.any (fun entry =>
    match entry.2 with
    | .string s => s.contains needle
    | _ => false)

private def checkNoWork (h : Harness) (label : String) (p : Probes)
    (expectedFactories : Nat := 0) : IO Unit := do
  checkEq h s!"{label} adapter formatter count" (← p.formatterCalls.get) 0
  checkEq h s!"{label} tracer starts" (← p.tracer.starts.get).length 0
  checkEq h s!"{label} tracer span ends" (← p.tracer.ends.get) 0
  checkEq h s!"{label} tracer span statuses" (← p.tracer.statuses.get).length 0
  checkEq h s!"{label} tracer recorded attributes"
    (← p.tracer.recordedAttributes.get).length 0
  checkEq h s!"{label} observer clock reads" (← p.clockReads.get) 0
  checkEq h s!"{label} log queue offers" (← p.logger.offers.get) 0
  checkEq h s!"{label} log records" (← p.logger.records.get).length 0
  checkEq h s!"{label} logger clock reads" (← p.logger.reads.get) 0
  checkEq h s!"{label} meter factories" (← p.meter.factories.get) expectedFactories
  checkEq h s!"{label} meter factory log"
    (← p.meter.factoryLog.get).length expectedFactories
  checkEq h s!"{label} metric record atomics" (← p.meter.records.get) 0
  checkEq h s!"{label} counter records" (← p.meter.counterRecords.get).length 0
  checkEq h s!"{label} duration records" (← p.meter.durationRecords.get).length 0
  checkEq h s!"{label} active records" (← p.meter.activeRecords.get).length 0
  checkEq h s!"{label} gauge records" (← p.meter.gaugeRecords.get).length 0

private def checkObs1 (h : Harness) : IO Unit := do
  let pInert ← mkProbes
  let inert := Otel.Observer.inert
  checkEq h "OBS1 inert isEnabled is false" (Otel.Observer.isEnabled inert) false
  checkEq h "OBS1 inert gate with no parent is disabled"
    (Otel.Observer.gate inert none) .disabled
  let parent? := Otel.SpanContext.parseTraceparent?
    "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
  check h "OBS1 sampled parent fixture parses" parent?.isSome
  let parent := parent?.getD Otel.SpanContext.invalid
  checkEq h "OBS1 inert gate with sampled parent is disabled"
    (Otel.Observer.gate inert (some parent)) .disabled
  let route? := Otel.Observer.RouteTemplate.parse? "/orders/{id}"
  check h "OBS1 valid route template fixture parses" route?.isSome
  let serverSpan ← Otel.Observer.startServerSpan inert
    { method := "GET", route? := route?, parent? := some parent }
  check h "OBS1 inert server span is non-recording" (!serverSpan.isRecording)
  checkEq h "OBS1 inert server span context is invalid"
    serverSpan.context Otel.SpanContext.invalid
  let clientSpan ← Otel.Observer.startClientSpan inert
    { method := "GET", parent? := some parent }
  check h "OBS1 inert client span is non-recording" (!clientSpan.isRecording)
  checkEq h "OBS1 inert client span context is invalid"
    clientSpan.context Otel.SpanContext.invalid
  let finish : Otel.Observer.SpanEnd :=
    { statusCode := some 500, error? := some "boom",
      attributes := [("finish", Otel.Value.string "done")] }
  Otel.Observer.endSpan serverSpan finish
  Otel.Observer.endSpan clientSpan finish
  Otel.Observer.recordMetric inert (.requestCount .server "GET" route? (some 500))
  Otel.Observer.recordMetric inert
    (.requestDuration .client "GET" none (some 500) 12.5)
  Otel.Observer.recordMetric inert (.activeRequests .server 1)
  Otel.Observer.log inert .error "inert-log" [] (some parent)
  checkNoWork h "OBS1 inert" pInert

  let pDisabled ← mkProbes
  let disabled ← Otel.Observer.withTelemetry pDisabled.telemetry
    { enabled := false, clock := pDisabled.clock }
  checkEq h "OBS1 disabled isEnabled is false"
    (Otel.Observer.isEnabled disabled) false
  checkEq h "OBS1 disabled construction meter factories are 0"
    (← pDisabled.meter.factories.get) 0
  checkEq h "OBS1 disabled construction meter factory log is empty"
    (← pDisabled.meter.factoryLog.get).length 0
  checkEq h "OBS1 disabled gate with no parent is disabled"
    (Otel.Observer.gate disabled none) .disabled
  checkEq h "OBS1 disabled gate with sampled parent is disabled"
    (Otel.Observer.gate disabled (some parent)) .disabled
  let disabledRoute? ← adapterRoute? pDisabled disabled none "/orders/{id}"
  check h "OBS1 disabled adapter route check returns none" disabledRoute?.isNone
  let disabledServer ← Otel.Observer.startServerSpan disabled
    { method := "GET", route? := disabledRoute?, parent? := some parent }
  check h "OBS1 disabled server span is non-recording" (!disabledServer.isRecording)
  checkEq h "OBS1 disabled server span context is invalid"
    disabledServer.context Otel.SpanContext.invalid
  let disabledClient ← Otel.Observer.startClientSpan disabled
    { method := "GET", parent? := some parent }
  check h "OBS1 disabled client span is non-recording" (!disabledClient.isRecording)
  checkEq h "OBS1 disabled client span context is invalid"
    disabledClient.context Otel.SpanContext.invalid
  Otel.Observer.endSpan disabledServer finish
  Otel.Observer.endSpan disabledClient finish
  Otel.Observer.recordMetric disabled (.requestCount .server "GET" route? (some 500))
  Otel.Observer.recordMetric disabled
    (.requestDuration .client "GET" none (some 500) 12.5)
  Otel.Observer.recordMetric disabled (.activeRequests .server 1)
  Otel.Observer.log disabled .error "disabled-log" [] (some parent)
  checkNoWork h "OBS1 disabled" pDisabled

  let pActive ← mkProbes
  let active ← observerFor pActive
  checkEq h "OBS1 control active observer isEnabled is true"
    (Otel.Observer.isEnabled active) true
  let activeRoute? ← adapterRoute? pActive active none "/orders/{id}"
  check h "OBS1 control active adapter formats a valid route" activeRoute?.isSome
  let activeSpan ← Otel.Observer.startServerSpan active
    { method := "GET", route? := activeRoute? }
  check h "OBS1 control active server span is recording" activeSpan.isRecording
  Otel.Observer.endSpan activeSpan { statusCode := some 200 }
  Otel.Observer.recordMetric active (.activeRequests .server 1)
  Otel.Observer.log active .info "active-control" [] none
  check h "OBS1 control active formatter ran"
    ((← pActive.formatterCalls.get) > 0)
  check h "OBS1 control active tracer started"
    ((← pActive.tracer.starts.get).length > 0)
  check h "OBS1 control active observer clock read" ((← pActive.clockReads.get) > 0)
  check h "OBS1 control active log queue offered" ((← pActive.logger.offers.get) > 0)
  check h "OBS1 control active meter factories ran"
    ((← pActive.meter.factories.get) > 0)
  check h "OBS1 control active metric atomics incremented"
    ((← pActive.meter.records.get) > 0)

private def checkObs2 (h : Harness) : IO Unit := do
  let p ← mkProbes
  let observer ← observerFor p
  let headers : List (String × String) := [
    ("traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"),
    ("tracestate", "congo=t61rcWkgMzE")
  ]
  let extracted? := adapterExtract headers
  check h "OBS2 incoming W3C traceparent extracts a parent" extracted?.isSome
  let parent := extracted?.getD Otel.SpanContext.invalid
  checkEq h "OBS2 extracted traceId" parent.traceId.toHex
    "4bf92f3577b34da6a3ce929d0e0e4736"
  checkEq h "OBS2 extracted spanId" parent.spanId.toHex "00f067aa0ba902b7"
  checkEq h "OBS2 extracted flags" parent.flags (1 : UInt8)
  checkEq h "OBS2 extracted tracestate" parent.traceState "congo=t61rcWkgMzE"
  let route? := Otel.Observer.RouteTemplate.parse? "/orders/{id}"
  check h "OBS2 valid route template parses" route?.isSome
  match route? with
  | none => check h "OBS2 server span has route template" false "parse? returned none"
  | some route => do
      let span ← Otel.Observer.startServerSpan observer
        { method := "GET", route? := some route, parent? := some parent }
      check h "OBS2 server span is recording" span.isRecording
      let starts ← p.tracer.starts.get
      checkEq h "OBS2 server span start count" starts.length 1
      match starts with
      | [record] => do
          checkEq h "OBS2 server span kind is server" record.kind Otel.SpanKind.server
          checkEq h "OBS2 server span name is GET /orders/{id}" record.name
            "GET /orders/{id}"
          checkEq h "OBS2 server span parent is extracted context" record.parent?
            (some parent)
          match record.parent? with
          | some bound => do
              checkEq h "OBS2 bound parent traceId" bound.traceId.toHex
                parent.traceId.toHex
              checkEq h "OBS2 bound parent spanId" bound.spanId.toHex
                parent.spanId.toHex
              checkEq h "OBS2 bound parent flags" bound.flags parent.flags
              checkEq h "OBS2 bound parent tracestate" bound.traceState
                parent.traceState
          | none => check h "OBS2 bound parent is present" false "parent was none"
          checkEq h "OBS2 server span method attribute"
            (Otel.Attributes.find? record.attributes Otel.Conventions.httpRequestMethod)
            (some (Otel.Value.string "GET"))
          checkEq h "OBS2 server span route attribute"
            (Otel.Attributes.find? record.attributes Otel.Conventions.httpRoute)
            (some (Otel.Value.string "/orders/{id}"))
      | _ => check h "OBS2 server span start record present" false s!"got {starts.length} starts"
      checkEq h "OBS2 server recording start reads observer clock once"
        (← p.clockReads.get) 1
      let finishAttributes : Otel.Attributes :=
        [("finish", Otel.Value.string "done")]
      Otel.Observer.endSpan span
        { statusCode := some 200, attributes := finishAttributes }
      checkEq h "OBS2 server span ends once" (← p.tracer.ends.get) 1
      checkEq h "OBS2 server span status records ok"
        (← p.tracer.statuses.get) ([{ code := .ok }] : List Otel.Status)
      checkEq h "OBS2 server span finish attributes record once"
        (← p.tracer.recordedAttributes.get) finishAttributes
      checkEq h "OBS2 recording end reads observer clock once more"
        (← p.clockReads.get) 2
      let endsAfter := ← p.tracer.ends.get
      let clockAfter := ← p.clockReads.get
      let logAfter := ← p.logger.offers.get
      let metricsAfter := ← p.meter.records.get
      let statusesAfter := (← p.tracer.statuses.get).length
      let attrsAfter := (← p.tracer.recordedAttributes.get).length
      Otel.Observer.endSpan span
        { statusCode := some 500, error? := some "second",
          attributes := [("second", Otel.Value.string "x")] }
      checkEq h "OBS2 second end leaves span ends"
        (← p.tracer.ends.get) endsAfter
      checkEq h "OBS2 second end leaves observer clock reads"
        (← p.clockReads.get) clockAfter
      checkEq h "OBS2 second end leaves log queue offers"
        (← p.logger.offers.get) logAfter
      checkEq h "OBS2 second end leaves metric atomics"
        (← p.meter.records.get) metricsAfter
      checkEq h "OBS2 second end leaves statuses"
        (← p.tracer.statuses.get).length statusesAfter
      checkEq h "OBS2 second end leaves recorded attributes"
        (← p.tracer.recordedAttributes.get).length attrsAfter

  let clientSpan ← Otel.Observer.startClientSpan observer { method := "GET" }
  check h "OBS2 client span is recording" clientSpan.isRecording
  check h "OBS2 client span context is valid" clientSpan.context.isValid
  let starts ← p.tracer.starts.get
  match starts.reverse with
  | record :: _ => do
      checkEq h "OBS2 client span kind is client" record.kind Otel.SpanKind.client
      checkEq h "OBS2 client span name is HTTP GET" record.name "HTTP GET"
  | [] => check h "OBS2 client span start record present" false "no starts"
  let injected := adapterInject clientSpan.context
  check h "OBS2 client context injects headers" (!injected.isEmpty)
  let roundTrip? := adapterExtract injected
  check h "OBS2 injected headers round-trip to a context" roundTrip?.isSome
  let roundTrip := roundTrip?.getD Otel.SpanContext.invalid
  checkEq h "OBS2 round-trip traceId" roundTrip.traceId.toHex
    clientSpan.context.traceId.toHex
  checkEq h "OBS2 round-trip spanId" roundTrip.spanId.toHex
    clientSpan.context.spanId.toHex
  checkEq h "OBS2 round-trip flags" roundTrip.flags clientSpan.context.flags
  checkEq h "OBS2 round-trip tracestate" roundTrip.traceState
    clientSpan.context.traceState
  checkEq h "OBS2 invalid context injects no headers"
    (adapterInject Otel.SpanContext.invalid) ([] : List (String × String))
  check h "OBS2 missing traceparent extracts none" (adapterExtract []).isNone
  check h "OBS2 invalid traceparent extracts none"
    (adapterExtract [("traceparent",
      "00-00000000000000000000000000000000-00f067aa0ba902b7-01")]).isNone

private def checkRouteAccepted (h : Harness) (raw : String) : IO Unit := do
  match Otel.Observer.RouteTemplate.parse? raw with
  | some route =>
      check h s!"OBS3 accepts route template {raw}" true
      checkEq h s!"OBS3 route template value {raw}" route.value raw
  | none =>
      check h s!"OBS3 accepts route template {raw}" false "parse? returned none"

private def checkRouteRejected (h : Harness) (raw : String) : IO Unit := do
  check h s!"OBS3 refuses raw path {raw}"
    (Otel.Observer.RouteTemplate.parse? raw).isNone

private def checkObs3 (h : Harness) : IO Unit := do
  checkRouteAccepted h "/orders/{id}"
  checkRouteAccepted h "/health"
  checkRouteAccepted h "/api/v1/orders/{orderId}"
  checkRouteAccepted h "/files/*"
  checkRouteRejected h "/orders/42"
  checkRouteRejected h "/orders/123e4567-e89b-12d3-a456-426614174000"
  checkRouteRejected h "/orders?id=1"
  checkRouteRejected h "/users/alice@example.com"
  let p ← mkProbes
  let observer ← observerFor p
  let validRoute? := Otel.Observer.RouteTemplate.parse? "/orders/{id}"
  match validRoute? with
  | none => check h "OBS3 valid route parsed for span" false "parse? returned none"
  | some route => do
      let validSpan ← Otel.Observer.startServerSpan observer
        { method := "GET", route? := some route }
      check h "OBS3 valid template span is recording" validSpan.isRecording
  let rawRoute? ← adapterRoute? p observer none "/orders/42"
  check h "OBS3 adapter passes refused raw path as none" rawRoute?.isNone
  let fallbackSpan ← Otel.Observer.startServerSpan observer
    { method := "GET", route? := rawRoute? }
  check h "OBS3 fallback span is recording" fallbackSpan.isRecording
  let starts ← p.tracer.starts.get
  checkEq h "OBS3 valid and fallback spans start" starts.length 2
  match starts with
  | [validRecord, fallbackRecord] => do
      checkEq h "OBS3 valid template binds span name"
        validRecord.name "GET /orders/{id}"
      checkEq h "OBS3 valid template binds http.route"
        (Otel.Attributes.find? validRecord.attributes Otel.Conventions.httpRoute)
        (some (Otel.Value.string "/orders/{id}"))
      checkEq h "OBS3 refused raw path binds fallback span name"
        fallbackRecord.name "HTTP GET"
      checkEq h "OBS3 refused raw path omits http.route"
        (Otel.Attributes.find? fallbackRecord.attributes Otel.Conventions.httpRoute)
        (none : Option Otel.Value)
      checkEq h "OBS3 refused raw path attributes contain only method"
        fallbackRecord.attributes
        [(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET")]
      check h "OBS3 refused raw path absent from span name"
        (!fallbackRecord.name.contains "/orders/42")
      check h "OBS3 refused raw path absent from span attributes"
        (!attributesHaveSubstring fallbackRecord.attributes "/orders/42")
  | _ => check h "OBS3 valid and fallback records present" false s!"got {starts.length} starts"

private def checkObs4 (h : Harness) : IO Unit := do
  let route? := Otel.Observer.RouteTemplate.parse? "/orders/{id}"

  -- Fast normal requests: no request log; ok status and unset status.
  let pNormal ← mkProbes 0 1_000_000
  let observerNormal ← observerFor pNormal (slowThresholdMs := 10)
  match route? with
  | none => check h "OBS4 normal valid route parses" false "parse? returned none"
  | some route => do
      let spanOk ← Otel.Observer.startServerSpan observerNormal
        { method := "GET", route? := some route }
      Otel.Observer.endSpan spanOk { statusCode := some 200 }
      let spanUnset ← Otel.Observer.startServerSpan observerNormal
        { method := "GET", route? := some route }
      Otel.Observer.endSpan spanUnset {}
      checkEq h "OBS4 fast normal request emits no log"
        (← pNormal.logger.records.get).length 0
      let normalStatuses ← pNormal.tracer.statuses.get
      checkEq h "OBS4 normal status row count" normalStatuses.length 2
      match normalStatuses with
      | [okStatus, unsetStatus] => do
          checkEq h "OBS4 non-error status is ok" okStatus
            ({ code := .ok } : Otel.Status)
          checkEq h "OBS4 absent status and error is unset" unsetStatus
            ({} : Otel.Status)
      | _ => check h "OBS4 normal statuses recorded" false s!"got {normalStatuses.length} statuses"

  -- 500 error at fast duration: exactly one error log.
  let pError ← mkProbes 0 1_000_000
  let observerError ← observerFor pError (slowThresholdMs := 10)
  match route? with
  | none => check h "OBS4 error valid route parses" false "parse? returned none"
  | some route => do
      let span ← Otel.Observer.startServerSpan observerError
        { method := "GET", route? := some route }
      Otel.Observer.endSpan span { statusCode := some 500 }
      let logs ← pError.logger.records.get
      checkEq h "OBS4 500 emits exactly one log" logs.length 1
      match logs with
      | [record] => do
          checkEq h "OBS4 error log severity number"
            record.severityNumber Otel.Severity.error.number
          checkEq h "OBS4 error log severity text"
            record.severityText Otel.Severity.error.text
          checkEq h "OBS4 error log body"
            record.body (Otel.Value.string "request failed")
          checkEq h "OBS4 error log span context"
            record.spanContext (some span.context)
          checkEq h "OBS4 error log method attribute"
            (Otel.Attributes.find? record.attributes Otel.Conventions.httpRequestMethod)
            (some (Otel.Value.string "GET"))
          checkEq h "OBS4 error log route attribute"
            (Otel.Attributes.find? record.attributes Otel.Conventions.httpRoute)
            (some (Otel.Value.string "/orders/{id}"))
          checkEq h "OBS4 error log status attribute"
            (Otel.Attributes.find? record.attributes
              Otel.Conventions.httpResponseStatusCode)
            (some (Otel.Value.int 500))
          checkEq h "OBS4 error log duration attribute"
            (Otel.Attributes.find? record.attributes "duration_ms")
            (some (Otel.Value.double (durationMsOf 1_000_000)))
          checkEq h "OBS4 error log omits error.message when absent"
            (Otel.Attributes.find? record.attributes "error.message")
            (none : Option Otel.Value)
      | _ => check h "OBS4 error log present" false s!"got {logs.length} logs"
      checkEq h "OBS4 error status is error"
        (← pError.tracer.statuses.get) ([{ code := .error }] : List Otel.Status)

  -- Explicit error message with a non-500 status still emits one error log.
  let pExplicit ← mkProbes 0 1_000_000
  let observerExplicit ← observerFor pExplicit (slowThresholdMs := 10)
  match route? with
  | none => check h "OBS4 explicit error valid route parses" false "parse? returned none"
  | some route => do
      let span ← Otel.Observer.startServerSpan observerExplicit
        { method := "POST", route? := some route }
      Otel.Observer.endSpan span { statusCode := some 200, error? := some "boom" }
      let logs ← pExplicit.logger.records.get
      checkEq h "OBS4 explicit error emits exactly one log" logs.length 1
      match logs with
      | [record] => do
          checkEq h "OBS4 explicit error severity"
            record.severityNumber Otel.Severity.error.number
          checkEq h "OBS4 explicit error body"
            record.body (Otel.Value.string "request failed")
          checkEq h "OBS4 explicit error span context"
            record.spanContext (some span.context)
          checkEq h "OBS4 explicit error method attribute"
            (Otel.Attributes.find? record.attributes Otel.Conventions.httpRequestMethod)
            (some (Otel.Value.string "POST"))
          checkEq h "OBS4 explicit error status 200 attribute"
            (Otel.Attributes.find? record.attributes
              Otel.Conventions.httpResponseStatusCode)
            (some (Otel.Value.int 200))
          checkEq h "OBS4 explicit error message attribute"
            (Otel.Attributes.find? record.attributes "error.message")
            (some (Otel.Value.string "boom"))
          checkEq h "OBS4 explicit error duration attribute"
            (Otel.Attributes.find? record.attributes "duration_ms")
            (some (Otel.Value.double (durationMsOf 1_000_000)))
      | _ => check h "OBS4 explicit error log present" false s!"got {logs.length} logs"
      checkEq h "OBS4 explicit error status carries message"
        (← pExplicit.tracer.statuses.get)
        ([{ code := .error, message := "boom" }] : List Otel.Status)

  -- Slow request at the threshold: warn log.
  let pSlow ← mkProbes 0 10_000_000
  let observerSlow ← observerFor pSlow (slowThresholdMs := 10)
  match route? with
  | none => check h "OBS4 slow valid route parses" false "parse? returned none"
  | some route => do
      let span ← Otel.Observer.startServerSpan observerSlow
        { method := "GET", route? := some route }
      Otel.Observer.endSpan span { statusCode := some 200 }
      let logs ← pSlow.logger.records.get
      checkEq h "OBS4 slow request emits exactly one log" logs.length 1
      match logs with
      | [record] => do
          checkEq h "OBS4 slow log severity number"
            record.severityNumber Otel.Severity.warn.number
          checkEq h "OBS4 slow log severity text"
            record.severityText Otel.Severity.warn.text
          checkEq h "OBS4 slow log body"
            record.body (Otel.Value.string "request slow")
          checkEq h "OBS4 slow log span context"
            record.spanContext (some span.context)
          checkEq h "OBS4 slow log method attribute"
            (Otel.Attributes.find? record.attributes Otel.Conventions.httpRequestMethod)
            (some (Otel.Value.string "GET"))
          checkEq h "OBS4 slow log route attribute"
            (Otel.Attributes.find? record.attributes Otel.Conventions.httpRoute)
            (some (Otel.Value.string "/orders/{id}"))
          checkEq h "OBS4 slow log status attribute"
            (Otel.Attributes.find? record.attributes
              Otel.Conventions.httpResponseStatusCode)
            (some (Otel.Value.int 200))
          checkEq h "OBS4 slow log duration attribute"
            (Otel.Attributes.find? record.attributes "duration_ms")
            (some (Otel.Value.double (durationMsOf 10_000_000)))
          checkEq h "OBS4 slow log omits error.message"
            (Otel.Attributes.find? record.attributes "error.message")
            (none : Option Otel.Value)
      | _ => check h "OBS4 slow log present" false s!"got {logs.length} logs"
      checkEq h "OBS4 slow request status is ok"
        (← pSlow.tracer.statuses.get) ([{ code := .ok }] : List Otel.Status)

  -- Error plus slow: error log first, then slow log.
  let pBoth ← mkProbes 0 20_000_000
  let observerBoth ← observerFor pBoth (slowThresholdMs := 10)
  match route? with
  | none => check h "OBS4 error+slow valid route parses" false "parse? returned none"
  | some route => do
      let span ← Otel.Observer.startServerSpan observerBoth
        { method := "GET", route? := some route }
      Otel.Observer.endSpan span { statusCode := some 500, error? := some "boom" }
      let logs ← pBoth.logger.records.get
      checkEq h "OBS4 error+slow emits two ordered logs" logs.length 2
      match logs with
      | [errorRecord, slowRecord] => do
          checkEq h "OBS4 error+slow first severity is error"
            errorRecord.severityNumber Otel.Severity.error.number
          checkEq h "OBS4 error+slow first body"
            errorRecord.body (Otel.Value.string "request failed")
          checkEq h "OBS4 error+slow first span context"
            errorRecord.spanContext (some span.context)
          checkEq h "OBS4 error+slow first method attribute"
            (Otel.Attributes.find? errorRecord.attributes
              Otel.Conventions.httpRequestMethod)
            (some (Otel.Value.string "GET"))
          checkEq h "OBS4 error+slow first route attribute"
            (Otel.Attributes.find? errorRecord.attributes Otel.Conventions.httpRoute)
            (some (Otel.Value.string "/orders/{id}"))
          checkEq h "OBS4 error+slow first status attribute"
            (Otel.Attributes.find? errorRecord.attributes
              Otel.Conventions.httpResponseStatusCode)
            (some (Otel.Value.int 500))
          checkEq h "OBS4 error+slow first duration attribute"
            (Otel.Attributes.find? errorRecord.attributes "duration_ms")
            (some (Otel.Value.double (durationMsOf 20_000_000)))
          checkEq h "OBS4 error+slow first error.message attribute"
            (Otel.Attributes.find? errorRecord.attributes "error.message")
            (some (Otel.Value.string "boom"))
          checkEq h "OBS4 error+slow second severity is warn"
            slowRecord.severityNumber Otel.Severity.warn.number
          checkEq h "OBS4 error+slow second body"
            slowRecord.body (Otel.Value.string "request slow")
          checkEq h "OBS4 error+slow second span context"
            slowRecord.spanContext (some span.context)
          checkEq h "OBS4 error+slow second method attribute"
            (Otel.Attributes.find? slowRecord.attributes
              Otel.Conventions.httpRequestMethod)
            (some (Otel.Value.string "GET"))
          checkEq h "OBS4 error+slow second route attribute"
            (Otel.Attributes.find? slowRecord.attributes Otel.Conventions.httpRoute)
            (some (Otel.Value.string "/orders/{id}"))
          checkEq h "OBS4 error+slow second status attribute"
            (Otel.Attributes.find? slowRecord.attributes
              Otel.Conventions.httpResponseStatusCode)
            (some (Otel.Value.int 500))
          checkEq h "OBS4 error+slow second duration attribute"
            (Otel.Attributes.find? slowRecord.attributes "duration_ms")
            (some (Otel.Value.double (durationMsOf 20_000_000)))
          checkEq h "OBS4 error+slow second omits error.message"
            (Otel.Attributes.find? slowRecord.attributes "error.message")
            (none : Option Otel.Value)
      | _ => check h "OBS4 error+slow log pair present" false s!"got {logs.length} logs"
      checkEq h "OBS4 error+slow status is error with message"
        (← pBoth.tracer.statuses.get)
        ([{ code := .error, message := "boom" }] : List Otel.Status)

  -- Refused raw path never reaches request-log attributes.
  let pRaw ← mkProbes 0 1_000_000
  let observerRaw ← observerFor pRaw (slowThresholdMs := 10)
  let rawRoute? ← adapterRoute? pRaw observerRaw none "/orders/42"
  check h "OBS4 raw path refused before span" rawRoute?.isNone
  let rawSpan ← Otel.Observer.startServerSpan observerRaw
    { method := "GET", route? := rawRoute? }
  Otel.Observer.endSpan rawSpan { statusCode := some 500 }
  let rawLogs ← pRaw.logger.records.get
  checkEq h "OBS4 raw path error emits one log" rawLogs.length 1
  match rawLogs with
  | [record] => do
      checkEq h "OBS4 raw path log omits http.route"
        (Otel.Attributes.find? record.attributes Otel.Conventions.httpRoute)
        (none : Option Otel.Value)
      checkEq h "OBS4 raw path log keeps method attribute"
        (Otel.Attributes.find? record.attributes Otel.Conventions.httpRequestMethod)
        (some (Otel.Value.string "GET"))
      checkEq h "OBS4 raw path log keeps status attribute"
        (Otel.Attributes.find? record.attributes
          Otel.Conventions.httpResponseStatusCode)
        (some (Otel.Value.int 500))
      check h "OBS4 raw path never appears in log attributes"
        (!attributesHaveSubstring record.attributes "/orders/42")
  | _ => check h "OBS4 raw path log present" false s!"got {rawLogs.length} logs"

  -- Non-recording provider span: no log and no observer clock read.
  let pNonRec ← mkProbes 0 1_000_000
  pNonRec.tracer.nonRecording.set true
  let observerNonRec ← observerFor pNonRec (slowThresholdMs := 10)
  match route? with
  | none => check h "OBS4 non-recording valid route parses" false "parse? returned none"
  | some route => do
      let span ← Otel.Observer.startServerSpan observerNonRec
        { method := "GET", route? := some route }
      check h "OBS4 non-recording span handle is non-recording"
        (!span.isRecording)
      Otel.Observer.endSpan span
        { statusCode := some 500, error? := some "boom" }
      checkEq h "OBS4 non-recording span emits no log offers"
        (← pNonRec.logger.offers.get) 0
      checkEq h "OBS4 non-recording span logs no records"
        (← pNonRec.logger.records.get).length 0
      checkEq h "OBS4 non-recording span reads no observer clock"
        (← pNonRec.clockReads.get) 0
      checkEq h "OBS4 non-recording span has no tracer end"
        (← pNonRec.tracer.ends.get) 0

private def checkObs5 (h : Harness) : IO Unit := do
  let expectedFactories : List (String × String) := [
    ("counter", "http.server.request.count"),
    ("counter", "http.client.request.count"),
    ("histogram", "http.server.request.duration"),
    ("histogram", "http.client.request.duration"),
    ("upDownCounter", "http.server.active_requests"),
    ("upDownCounter", "http.client.active_requests")
  ]
  let p ← mkProbes 0 1_000_000
  let observer ← observerFor p (slowThresholdMs := 10)
  checkEq h "OBS5 enabled construction meter factory count"
    (← p.meter.factories.get) 6
  let factoryCalls ← p.meter.factoryLog.get
  checkEq h "OBS5 enabled construction factory kinds and names"
    (factoryCalls.map (fun c => (c.kind, c.name))) expectedFactories
  checkEq h "OBS5 histogram factory units are ms"
    ((factoryCalls.filter (fun c => c.kind == "histogram")).map (fun c => c.unit))
    ["ms", "ms"]
  let route? := Otel.Observer.RouteTemplate.parse? "/orders/{id}"
  match route? with
  | none => check h "OBS5 valid route parses" false "parse? returned none"
  | some route => do
      let serverSpan ← Otel.Observer.startServerSpan observer
        { method := "GET", route? := some route }
      Otel.Observer.endSpan serverSpan { statusCode := some 200 }
      checkEq h "OBS5 active server end records count and duration"
        (← p.meter.records.get) 2
      let expectedAttrs : Otel.Attributes := [
        (Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
        (Otel.Conventions.httpRoute, Otel.Value.string "/orders/{id}"),
        (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 200)
      ]
      let counters ← p.meter.counterRecords.get
      checkEq h "OBS5 server count record count" counters.length 1
      match counters with
      | [(number, attrs)] => do
          checkEq h "OBS5 server count value" number (Otel.MetricNumber.int 1)
          checkEq h "OBS5 server count attrs" attrs expectedAttrs
      | _ => check h "OBS5 server count record present" false s!"got {counters.length} records"
      let durations ← p.meter.durationRecords.get
      checkEq h "OBS5 server duration record count" durations.length 1
      match durations with
      | [(value, attrs)] => do
          checkEq h "OBS5 server duration value" value (durationMsOf 1_000_000)
          checkEq h "OBS5 server duration attrs" attrs expectedAttrs
      | _ => check h "OBS5 server duration record present" false s!"got {durations.length} records"

  let clientSpan ← Otel.Observer.startClientSpan observer { method := "POST" }
  Otel.Observer.endSpan clientSpan { statusCode := some 204 }
  checkEq h "OBS5 active client end adds count and duration atomics"
    (← p.meter.records.get) 4
  let expectedClientAttrs : Otel.Attributes := [
    (Otel.Conventions.httpRequestMethod, Otel.Value.string "POST"),
    (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 204)
  ]
  let counters ← p.meter.counterRecords.get
  checkEq h "OBS5 client count record count" counters.length 2
  match counters.reverse with
  | (number, attrs) :: _ => do
      checkEq h "OBS5 client count value" number (Otel.MetricNumber.int 1)
      checkEq h "OBS5 client count attrs" attrs expectedClientAttrs
  | [] => check h "OBS5 client count record present" false "no records"
  let durations ← p.meter.durationRecords.get
  checkEq h "OBS5 client duration record count" durations.length 2
  match durations.reverse with
  | (value, attrs) :: _ => do
      checkEq h "OBS5 client duration value" value (durationMsOf 1_000_000)
      checkEq h "OBS5 client duration attrs" attrs expectedClientAttrs
  | [] => check h "OBS5 client duration record present" false "no records"

  Otel.Observer.recordMetric observer (.activeRequests .server 2)
  Otel.Observer.recordMetric observer (.activeRequests .client (-1))
  checkEq h "OBS5 activeRequests up-down probe records"
    (← p.meter.activeRecords.get)
    [(Otel.MetricNumber.int 2, ([] : Otel.Attributes)),
     (Otel.MetricNumber.int (-1), ([] : Otel.Attributes))]
  checkEq h "OBS5 activeRequests updates total metric atomics"
    (← p.meter.records.get) 6

  let pDisabled ← mkProbes
  let disabled ← Otel.Observer.withTelemetry pDisabled.telemetry
    { enabled := false, clock := pDisabled.clock }
  checkEq h "OBS5 disabled construction factory count"
    (← pDisabled.meter.factories.get) 0
  checkEq h "OBS5 disabled construction factory log empty"
    (← pDisabled.meter.factoryLog.get).length 0
  Otel.Observer.recordMetric disabled (.requestCount .server "GET" route? (some 200))
  Otel.Observer.recordMetric disabled
    (.requestDuration .server "GET" route? (some 200) 1.0)
  Otel.Observer.recordMetric disabled (.activeRequests .server 1)
  checkEq h "OBS5 disabled recordMetric atomics are 0"
    (← pDisabled.meter.records.get) 0
  checkEq h "OBS5 disabled counter records are 0"
    (← pDisabled.meter.counterRecords.get).length 0
  checkEq h "OBS5 disabled duration records are 0"
    (← pDisabled.meter.durationRecords.get).length 0
  checkEq h "OBS5 disabled active records are 0"
    (← pDisabled.meter.activeRecords.get).length 0

  let pUnsampled ← mkProbes 0 1_000_000
  let observerUnsampled ← observerFor pUnsampled (slowThresholdMs := 10)
  let unsampledParent? := adapterExtract
    [("traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-00")]
  check h "OBS5 unsampled parent fixture parses" unsampledParent?.isSome
  let unsampledParent := unsampledParent?.getD Otel.SpanContext.invalid
  let unsampledServer ← Otel.Observer.startServerSpan observerUnsampled
    { method := "GET", route? := route?, parent? := some unsampledParent }
  Otel.Observer.endSpan unsampledServer
    { statusCode := some 500, error? := some "boom" }
  let unsampledClient ← Otel.Observer.startClientSpan observerUnsampled
    { method := "GET", parent? := some unsampledParent }
  Otel.Observer.endSpan unsampledClient { statusCode := some 500 }
  checkEq h "OBS5 unsampled request metric atomics are 0"
    (← pUnsampled.meter.records.get) 0
  checkEq h "OBS5 unsampled request counter records are 0"
    (← pUnsampled.meter.counterRecords.get).length 0
  checkEq h "OBS5 unsampled request duration records are 0"
    (← pUnsampled.meter.durationRecords.get).length 0

  let pNonRec ← mkProbes 0 1_000_000
  pNonRec.tracer.nonRecording.set true
  let observerNonRec ← observerFor pNonRec (slowThresholdMs := 10)
  let nonRecSpan ← Otel.Observer.startServerSpan observerNonRec
    { method := "GET", route? := route? }
  Otel.Observer.endSpan nonRecSpan { statusCode := some 500 }
  checkEq h "OBS5 non-recording span metric atomics are 0"
    (← pNonRec.meter.records.get) 0
  checkEq h "OBS5 non-recording span counter records are 0"
    (← pNonRec.meter.counterRecords.get).length 0
  checkEq h "OBS5 non-recording span duration records are 0"
    (← pNonRec.meter.durationRecords.get).length 0

  let pRaw ← mkProbes 0 1_000_000
  let observerRaw ← observerFor pRaw (slowThresholdMs := 10)
  let rawRoute? ← adapterRoute? pRaw observerRaw none "/orders/42"
  let rawSpan ← Otel.Observer.startServerSpan observerRaw
    { method := "GET", route? := rawRoute? }
  Otel.Observer.endSpan rawSpan { statusCode := some 500 }
  let rawCounts ← pRaw.meter.counterRecords.get
  match rawCounts with
  | [(_, attrs)] => do
      checkEq h "OBS5 raw path count attrs omit route"
        (Otel.Attributes.find? attrs Otel.Conventions.httpRoute)
        (none : Option Otel.Value)
      check h "OBS5 raw path never in count attrs"
        (!attributesHaveSubstring attrs "/orders/42")
  | _ => check h "OBS5 raw path count record present" false s!"got {rawCounts.length} records"
  let rawDurations ← pRaw.meter.durationRecords.get
  match rawDurations with
  | [(_, attrs)] => do
      checkEq h "OBS5 raw path duration attrs omit route"
        (Otel.Attributes.find? attrs Otel.Conventions.httpRoute)
        (none : Option Otel.Value)
      check h "OBS5 raw path never in duration attrs"
        (!attributesHaveSubstring attrs "/orders/42")
  | _ => check h "OBS5 raw path duration record present" false s!"got {rawDurations.length} records"

private def checkObs6 (h : Harness) : IO Unit := do
  let pGate ← mkProbes 0 1_000_000
  let observerGate ← observerFor pGate (slowThresholdMs := 10)
  let sampledParent? := adapterExtract
    [("traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"),
     ("tracestate", "congo=t61rcWkgMzE")]
  let unsampledParent? := adapterExtract
    [("traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-00"),
     ("tracestate", "congo=t61rcWkgMzE")]
  check h "OBS6 sampled parent fixture parses" sampledParent?.isSome
  check h "OBS6 unsampled parent fixture parses" unsampledParent?.isSome
  let sampledParent := sampledParent?.getD Otel.SpanContext.invalid
  let unsampledParent := unsampledParent?.getD Otel.SpanContext.invalid
  check h "OBS6 unsampled parent is valid and unsampled"
    (unsampledParent.isValid && !unsampledParent.isSampled)
  checkEq h "OBS6 gate with absent parent is recording"
    (Otel.Observer.gate observerGate none) .recording
  checkEq h "OBS6 gate with sampled parent is recording"
    (Otel.Observer.gate observerGate (some sampledParent)) .recording
  checkEq h "OBS6 gate with valid unsampled parent is unsampled"
    (Otel.Observer.gate observerGate (some unsampledParent)) .unsampled

  let pUnsampled ← mkProbes 0 1_000_000
  let observerUnsampled ← observerFor pUnsampled (slowThresholdMs := 10)
  let factoriesBefore ← pUnsampled.meter.factories.get
  checkEq h "OBS6 enabled construction creates six instruments before unsampled work"
    factoriesBefore 6
  let route? ← adapterRoute? pUnsampled observerUnsampled
    (some unsampledParent) "/orders/{id}"
  check h "OBS6 unsampled adapter gate returns no route" route?.isNone
  let serverSpan ← Otel.Observer.startServerSpan observerUnsampled
    { method := "GET", route? := route?, parent? := some unsampledParent }
  check h "OBS6 unsampled server span is non-recording" (!serverSpan.isRecording)
  checkEq h "OBS6 unsampled server span context is invalid"
    serverSpan.context Otel.SpanContext.invalid
  let clientSpan ← Otel.Observer.startClientSpan observerUnsampled
    { method := "GET", parent? := some unsampledParent }
  check h "OBS6 unsampled client span is non-recording" (!clientSpan.isRecording)
  checkEq h "OBS6 unsampled client span context is invalid"
    clientSpan.context Otel.SpanContext.invalid
  let finish : Otel.Observer.SpanEnd :=
    { statusCode := some 500, error? := some "boom",
      attributes := [("x", Otel.Value.string "y")] }
  Otel.Observer.endSpan serverSpan finish
  Otel.Observer.endSpan clientSpan finish
  adapterRecordMetric observerUnsampled (some unsampledParent)
    (.activeRequests .server 1)
  Otel.Observer.log observerUnsampled .error "unsampled-log" []
    (some unsampledParent)
  checkNoWork h "OBS6 unsampled" pUnsampled factoriesBefore

  let pNonRec ← mkProbes 0 1_000_000
  pNonRec.tracer.nonRecording.set true
  let observerNonRec ← observerFor pNonRec (slowThresholdMs := 10)
  let nonRecFactories ← pNonRec.meter.factories.get
  checkEq h "OBS6 non-recording branch construction creates six instruments"
    nonRecFactories 6
  let nonRecRoute? ← adapterRoute? pNonRec observerNonRec none "/orders/{id}"
  check h "OBS6 sampled-eligible root formats route" nonRecRoute?.isSome
  let nonRecSpan ← Otel.Observer.startServerSpan observerNonRec
    { method := "GET", route? := nonRecRoute? }
  check h "OBS6 provider non-recording span handle is non-recording"
    (!nonRecSpan.isRecording)
  let starts ← pNonRec.tracer.starts.get
  checkEq h "OBS6 provider start received one server span" starts.length 1
  match starts with
  | [record] => do
      checkEq h "OBS6 provider start name" record.name "GET /orders/{id}"
      checkEq h "OBS6 provider start method attribute"
        (Otel.Attributes.find? record.attributes Otel.Conventions.httpRequestMethod)
        (some (Otel.Value.string "GET"))
      checkEq h "OBS6 provider start route attribute"
        (Otel.Attributes.find? record.attributes Otel.Conventions.httpRoute)
        (some (Otel.Value.string "/orders/{id}"))
  | _ => check h "OBS6 provider start record present" false s!"got {starts.length} starts"
  Otel.Observer.endSpan nonRecSpan
    { statusCode := some 500, error? := some "boom" }
  Otel.Observer.log observerNonRec .error "nonrecording-log" []
    (some nonRecSpan.context)
  let nonRecClientSpan ← Otel.Observer.startClientSpan observerNonRec
    { method := "GET" }
  check h "OBS6 provider non-recording client handle is non-recording"
    (!nonRecClientSpan.isRecording)
  let startsAfterClient ← pNonRec.tracer.starts.get
  checkEq h "OBS6 provider start received client span" startsAfterClient.length 2
  match startsAfterClient.reverse with
  | record :: _ => do
      checkEq h "OBS6 provider client start name" record.name "HTTP GET"
      checkEq h "OBS6 provider client start method attribute"
        (Otel.Attributes.find? record.attributes Otel.Conventions.httpRequestMethod)
        (some (Otel.Value.string "GET"))
  | [] => check h "OBS6 provider client start record present" false "no starts"
  Otel.Observer.endSpan nonRecClientSpan { statusCode := some 500 }
  checkEq h "OBS6 non-recording branch observer clock reads are 0"
    (← pNonRec.clockReads.get) 0
  checkEq h "OBS6 non-recording branch log queue offers are 0"
    (← pNonRec.logger.offers.get) 0
  checkEq h "OBS6 non-recording branch meter factories unchanged"
    (← pNonRec.meter.factories.get) nonRecFactories
  checkEq h "OBS6 non-recording branch metric record atomics are 0"
    (← pNonRec.meter.records.get) 0
  checkEq h "OBS6 non-recording branch tracer span ends are 0"
    (← pNonRec.tracer.ends.get) 0
  checkEq h "OBS6 non-recording branch span statuses are 0"
    (← pNonRec.tracer.statuses.get).length 0
  checkEq h "OBS6 non-recording branch recorded attributes are 0"
    (← pNonRec.tracer.recordedAttributes.get).length 0
  checkEq h "OBS6 non-recording branch logger clock reads are 0"
    (← pNonRec.logger.reads.get) 0

  let pControl ← mkProbes 0 1_000_000
  let observerControl ← observerFor pControl (slowThresholdMs := 10)
  let controlRoute? ← adapterRoute? pControl observerControl none "/orders/{id}"
  check h "OBS6 control recording adapter formats route" controlRoute?.isSome
  let controlSpan ← Otel.Observer.startServerSpan observerControl
    { method := "GET", route? := controlRoute? }
  check h "OBS6 control recording span is recording" controlSpan.isRecording
  Otel.Observer.endSpan controlSpan { statusCode := some 500 }
  adapterRecordMetric observerControl none (.activeRequests .server 1)
  check h "OBS6 control recording formatter increments probe"
    ((← pControl.formatterCalls.get) > 0)
  check h "OBS6 control recording tracer increments probe"
    ((← pControl.tracer.starts.get).length > 0)
  check h "OBS6 control recording clock increments probe"
    ((← pControl.clockReads.get) > 0)
  check h "OBS6 control recording log queue increments probe"
    ((← pControl.logger.offers.get) > 0)
  check h "OBS6 control recording metric atomics increment probe"
    ((← pControl.meter.records.get) > 0)

private def obs7JoinLines (lines : List String) : String :=
  match lines with
  | [] => ""
  | first :: rest => rest.foldl (fun acc line => acc ++ "\n" ++ line) first

private def obs7TrimLine (line : String) : String :=
  (line.trimAscii).toString

private def obs7HeadingLevel? (line : String) : Option Nat :=
  let chars := (obs7TrimLine line).toList
  let rec countHash (cs : List Char) (n : Nat) : Nat :=
    match cs with
    | '#' :: rest => countHash rest (n + 1)
    | _ => n
  let n := countHash chars 0
  if n == 0 || n > 6 then
    none
  else
    match chars.drop n with
    | ' ' :: _ => some n
    | _ => none

private partial def obs7TakeSection (level : Nat) : List String → List String
  | [] => []
  | line :: rest =>
      match obs7HeadingLevel? line with
      | some n => if n <= level then [] else line :: obs7TakeSection level rest
      | none => line :: obs7TakeSection level rest

private partial def obs7TakePreamble : List String → List String
  | [] => []
  | line :: rest =>
      match obs7HeadingLevel? line with
      | some n => if n == 2 then [] else line :: obs7TakePreamble rest
      | none => line :: obs7TakePreamble rest

private def obs7Section? (content heading : String) : Option String :=
  let lines := content.splitOn "\n"
  let rec find : List String → Option String
    | [] => none
    | line :: rest =>
        if obs7TrimLine line == heading then
          match obs7HeadingLevel? line with
          | some level =>
              some (obs7JoinLines (line :: obs7TakeSection level rest))
          | none => find rest
        else
          find rest
  find lines

private def obs7Preamble (content : String) : String :=
  obs7JoinLines (obs7TakePreamble (content.splitOn "\n"))

private def obs7JoinWords (words : List String) : String :=
  match words with
  | [] => ""
  | first :: rest => rest.foldl (fun acc word => acc ++ " " ++ word) first

private def obs7Normalize (s : String) : String :=
  let parts := (s.splitOn " ").flatMap (fun p => p.splitOn "\t")
  let parts := parts.flatMap (fun p => p.splitOn "\n")
  let parts := parts.flatMap (fun p => p.splitOn "\r")
  obs7JoinWords ((parts.map obs7TrimLine).filter (fun w => !w.isEmpty))

private def obs7RepoRoot : IO System.FilePath := do
  let parent := System.FilePath.mk ".."
  if ← System.FilePath.pathExists (parent / "lakefile.lean") then
    pure parent
  else
    pure (System.FilePath.mk ".")

private def obs7Contains (h : Harness) (label sec phrase : String) : IO Unit :=
  check h label (sec.contains phrase) s!"missing phrase: {phrase}"

private def checkObs7 (h : Harness) : IO Unit := do
  let root ← obs7RepoRoot
  let content ← IO.FS.readFile (root / "README.md")
  let mainHeading := "## Protocol-adapter observer (`Otel.Observer`)"
  let wiringHeading := "### sc-http-lean adapter wiring"
  let noTelHeading := "### No-telemetry build contract"
  let mainSection? := obs7Section? content mainHeading
  let wiringSection? := obs7Section? content wiringHeading
  let noTelSection? := obs7Section? content noTelHeading
  let missingSection? := obs7Section? content "## OBS7 missing heading detector control"
  check h "OBS7 detector control missing heading returns none"
    missingSection?.isNone
  let mainNorm := obs7Normalize (mainSection?.getD "")
  let wiringNorm := obs7Normalize (wiringSection?.getD "")
  let noTelNorm := obs7Normalize (noTelSection?.getD "")
  check h "OBS7 detector control existing observer heading extracts nonempty"
    (mainSection?.isSome && !mainNorm.isEmpty)
  check h "OBS7 detector control existing wiring subsection extracts nonempty"
    (wiringSection?.isSome && !wiringNorm.isEmpty)
  check h "OBS7 detector control existing no-telemetry subsection extracts nonempty"
    (noTelSection?.isSome && !noTelNorm.isEmpty)

  check h "OBS7 protocol-adapter observer section exists and nonempty"
    (mainSection?.isSome && !mainNorm.isEmpty)
  check h "OBS7 main section stops at next level-2 heading"
    (!mainNorm.contains "## Metrics, logging, resource and scope details")
  check h "OBS7 main section contains sc-http-lean wiring subsection heading"
    (mainNorm.contains wiringHeading)
  check h "OBS7 main section contains no-telemetry subsection heading"
    (mainNorm.contains noTelHeading)
  obs7Contains h "OBS7 main section names API-package protocol adapter handle" mainNorm
    "`Otel.Observer` is the API-package handle for protocol adapters such as HTTP servers and clients."
  obs7Contains h "OBS7 main section names Observer.inert as inert default" mainNorm
    "`Observer.inert` is the inert default:"
  obs7Contains h "OBS7 main section names Observer.withTelemetry construction" mainNorm
    "`Observer.withTelemetry (telemetry) (options := {})` constructs an active observer;"
  obs7Contains h "OBS7 main section names server and client span lifecycle" mainNorm
    "Span lifecycle: `Observer.startServerSpan` and `Observer.startClientSpan` accept typed `ServerStart`/`ClientStart` records"
  obs7Contains h "OBS7 main section binds server and client span kinds and names" mainNorm
    "Server spans use kind `.server`, name `\"<METHOD> <template>\"` when given a validated route template and `\"HTTP <METHOD>\"` otherwise, and attach `http.route` only for a validated template. Client spans use kind `.client` and name `\"HTTP <METHOD>\"`."
  obs7Contains h "OBS7 main section names RouteTemplate validation" mainNorm
    "Route templates: `Observer.RouteTemplate` is a proof-bearing validated value with readable `RouteTemplate.value` and smart constructor `RouteTemplate.parse?`."
  obs7Contains h "OBS7 main section binds Observer.gate states" mainNorm
    "Gating and zero work: `Observer.gate (observer) (parent? := none)` returns `.disabled` when disabled, `.unsampled` when a valid parent context is not sampled and `.recording` otherwise."
  obs7Contains h "OBS7 main section names structured MetricUpdate" mainNorm
    "Metrics: `Observer.MetricUpdate` carries structured updates"
  obs7Contains h "OBS7 main section binds request logging contract" mainNorm
    "Logging: ending a recording span emits a `.error` log with body `\"request failed\"` when the end record carries `error?` or a status code of at least 500"
  obs7Contains h "OBS7 main section binds W3C helper delegation" mainNorm
    "W3C helpers: `Observer.extractSpanContext` and `Observer.injectSpanContext` delegate to the existing `Otel.LeanIn` propagation helpers"

  check h "OBS7 sc-http-lean wiring subsection exists and nonempty"
    (wiringSection?.isSome && !wiringNorm.isEmpty)
  check h "OBS7 wiring subsection stops before no-telemetry subsection"
    (!wiringNorm.contains noTelHeading)
  check h "OBS7 wiring subsection stops before level-2 metrics heading"
    (!wiringNorm.contains "## Metrics, logging, resource and scope details")
  obs7Contains h "OBS7 wiring subsection binds adapters to sc-http-lean repository" wiringNorm
    "Actual wiring for the sc-http-lean `transport-leanin` and `http-server-leanin` adapters lives in the sc-http-lean repository, not here."
  obs7Contains h "OBS7 wiring subsection binds pinned LeanIn v0.36.0 Pinned.local/withLocal and combinator use" wiringNorm
    "Pinned LeanIn v0.36.0 provides `Pinned.local`/ `withLocal` (previously waited on `scidonia/leanin#334`), and this repository's pinned span combinators use them."
  obs7Contains h "OBS7 wiring subsection binds no sc-http-lean requirement or per-route accessor in API package" wiringNorm
    "The `leanin-otel-api` package does not require sc-http-lean, and no per-route accessor is implemented here."

  check h "OBS7 no-telemetry subsection exists and nonempty"
    (noTelSection?.isSome && !noTelNorm.isEmpty)
  check h "OBS7 no-telemetry subsection stops before level-2 metrics heading"
    (!noTelNorm.contains "## Metrics, logging, resource and scope details")
  obs7Contains h "OBS7 no-telemetry subsection binds separate no-telemetry target to adapter repository" noTelNorm
    "The strict zero-impact no-telemetry guarantee is defined for the adapter repository, which provides a separate Lake target named `no-telemetry` that compiles the adapter with observer wiring excluded at build time."
  obs7Contains h "OBS7 no-telemetry subsection binds no target added here" noTelNorm
    "No `no-telemetry` target is added to this repository."
  obs7Contains h "OBS7 no-telemetry subsection binds lake build no-telemetry verification" noTelNorm
    "- `lake build no-telemetry` succeeds;"
  obs7Contains h "OBS7 no-telemetry subsection binds zero Otel import/source audit" noTelNorm
    "- an import/source audit of the `no-telemetry` target's source closure shows zero `Otel` or `Otel.Observer` imports and zero references to the observer;"
  obs7Contains h "OBS7 no-telemetry subsection binds runtime inert contract to observer conformance suite" noTelNorm
    "- the runtime disabled/inert contract (`Observer.inert` and `Observer.withTelemetry` with `enabled := false` perform no formatting, clock read, queue offer or metric atomic operation) remains pinned by the observer conformance suite in `test/OtelTest/Observer.lean`."

  let preambleNorm := obs7Normalize (obs7Preamble content)
  check h "OBS7 README overview API package bullet binds Otel.Observer"
    (preambleNorm.contains "- `leanin-otel-api` under `packages/api`" &&
     preambleNorm.contains "- a protocol-adapter observer handle (`Otel.Observer`) with an inert default, client/server span lifecycle, validated low-cardinality route templates, structured HTTP metric updates, error/slow request logging, enabled/sampled gating and W3C propagation helpers;")
  obs7Contains h "OBS7 README API root public import list binds Otel.Observer" preambleNorm
    "The API package's root module `Otel` publicly imports only API modules (`Otel.Value`, `Otel.TraceContext`, `Otel.Clock`, `Otel.Data`, `Otel.Conventions`, `Otel.Global`, `Otel.Telemetry`, `Otel.Span`, `Otel.Tracer`, `Otel.Log`, `Otel.Metrics`, `Otel.Observer` and `Otel.LeanIn`);"

def checkObserver (h : Harness) : IO Unit := do
  checkObs1 h
  checkObs2 h
  checkObs3 h
  checkObs4 h
  checkObs5 h
  checkObs6 h
  checkObs7 h

end OtelTest
