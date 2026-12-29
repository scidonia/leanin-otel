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
  histogramRecords : IO.Ref (List (String × Float × Otel.Attributes))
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
  let histogramRecords ← IO.mkRef ([] : List (String × Float × Otel.Attributes))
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
              histogramRecords.modify (fun xs => xs ++ [(name, value, attrs)]) } }
  pure
    { meter := meter
      factories := factories
      factoryLog := factoryLog
      records := records
      counterRecords := counterRecords
      histogramRecords := histogramRecords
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

private def durationSecondsOf (stepNs : Nat) : Float :=
  stepNs.toFloat / 1000000000.0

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
  checkEq h s!"{label} histogram records" (← p.meter.histogramRecords.get).length 0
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
  Otel.Observer.recordMetric inert
    (.requestDuration .client "GET" none (some 500) 12.5)
  Otel.Observer.recordMetric inert
    (.bodySize .server .response "GET" route? (some 500) 128)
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
  Otel.Observer.recordMetric disabled
    (.requestDuration .client "GET" none (some 500) 12.5)
  Otel.Observer.recordMetric disabled
    (.bodySize .server .response "GET" route? (some 500) 128)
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
    ("histogram", "http.server.request.duration"),
    ("histogram", "http.client.request.duration"),
    ("upDownCounter", "http.server.active_requests"),
    ("upDownCounter", "http.client.active_requests"),
    ("histogram", "http.server.request.body.size"),
    ("histogram", "http.server.response.body.size"),
    ("histogram", "http.client.request.body.size"),
    ("histogram", "http.client.response.body.size")
  ]
  let p ← mkProbes 0 1_000_000
  let observer ← observerFor p (slowThresholdMs := 10)
  checkEq h "OBS5 enabled construction meter factory count"
    (← p.meter.factories.get) 8
  let factoryCalls ← p.meter.factoryLog.get
  checkEq h "OBS5 enabled construction factory kinds and names"
    (factoryCalls.map (fun c => (c.kind, c.name))) expectedFactories
  checkEq h "OBS5 duration histogram factory units are s"
    ((factoryCalls.filter (fun c => c.name.endsWith "request.duration")).map
      (fun c => c.unit))
    ["s", "s"]
  checkEq h "OBS5 active upDownCounter factory units are {request}"
    ((factoryCalls.filter (fun c => c.name.endsWith "active_requests")).map
      (fun c => c.unit))
    ["{request}", "{request}"]
  checkEq h "OBS5 body-size histogram factory units are By"
    ((factoryCalls.filter (fun c => c.name.endsWith "body.size")).map
      (fun c => c.unit))
    ["By", "By", "By", "By"]
  checkEq h "OBS5 no counter factories are created"
    (factoryCalls.filter (fun c => c.kind == "counter")).length 0
  checkEq h "OBS5 no request.count instruments are created"
    (factoryCalls.filter (fun c => c.name.endsWith "request.count")).length 0
  let route? := Otel.Observer.RouteTemplate.parse? "/orders/{id}"
  match route? with
  | none => check h "OBS5 valid route parses" false "parse? returned none"
  | some route => do
      let serverSpan ← Otel.Observer.startServerSpan observer
        { method := "GET", route? := some route }
      Otel.Observer.endSpan serverSpan { statusCode := some 200 }
      checkEq h "OBS5 active server end records duration only"
        (← p.meter.records.get) 1
      let expectedAttrs : Otel.Attributes := [
        (Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
        (Otel.Conventions.httpRoute, Otel.Value.string "/orders/{id}"),
        (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 200)
      ]
      checkEq h "OBS5 server end records no counters"
        (← p.meter.counterRecords.get).length 0
      let histograms ← p.meter.histogramRecords.get
      checkEq h "OBS5 server duration record count" histograms.length 1
      match histograms with
      | [(name, value, attrs)] => do
          checkEq h "OBS5 server duration instrument name" name
            "http.server.request.duration"
          checkEq h "OBS5 server duration value is seconds" value
            (durationSecondsOf 1_000_000)
          checkEq h "OBS5 server duration attrs" attrs expectedAttrs
      | _ => check h "OBS5 server duration record present" false s!"got {histograms.length} records"

      let clientSpan ← Otel.Observer.startClientSpan observer { method := "POST" }
      Otel.Observer.endSpan clientSpan { statusCode := some 204 }
      checkEq h "OBS5 active client end adds duration atomic"
        (← p.meter.records.get) 2
      let expectedClientAttrs : Otel.Attributes := [
        (Otel.Conventions.httpRequestMethod, Otel.Value.string "POST"),
        (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 204)
      ]
      let histograms ← p.meter.histogramRecords.get
      checkEq h "OBS5 client duration record count" histograms.length 2
      match histograms.reverse with
      | (name, value, attrs) :: _ => do
          checkEq h "OBS5 client duration instrument name" name
            "http.client.request.duration"
          checkEq h "OBS5 client duration value is seconds" value
            (durationSecondsOf 1_000_000)
          checkEq h "OBS5 client duration attrs" attrs expectedClientAttrs
      | [] => check h "OBS5 client duration record present" false "no records"

      let http : Otel.Observer.HttpContext :=
        { urlScheme := some "https"
          serverAddress := some "api.example.com"
          serverPort := some 443
          networkProtocolName := some "http"
          networkProtocolVersion := some "1.1"
          urlTemplate := some route }
      let contextAttrs : Otel.Attributes := [
        (Otel.Conventions.urlScheme, Otel.Value.string "https"),
        (Otel.Conventions.serverAddress, Otel.Value.string "api.example.com"),
        (Otel.Conventions.serverPort, Otel.Value.int 443),
        (Otel.Conventions.networkProtocolName, Otel.Value.string "http"),
        (Otel.Conventions.networkProtocolVersion, Otel.Value.string "1.1"),
        (Otel.Conventions.urlTemplate, Otel.Value.string "/orders/{id}")
      ]
      Otel.Observer.recordMetric observer
        (.bodySize .server .request "POST" (some route) (some 201) 1024 http
          (some "timeout"))
      Otel.Observer.recordMetric observer
        (.bodySize .server .response "POST" (some route) (some 201) 2048 http)
      Otel.Observer.recordMetric observer
        (.bodySize .client .request "GET" none none 512 http)
      Otel.Observer.recordMetric observer
        (.bodySize .client .response "GET" none (some 200) 4096)
      checkEq h "OBS5 bodySize updates total metric atomics"
        (← p.meter.records.get) 6
      let histograms ← p.meter.histogramRecords.get
      checkEq h "OBS5 bodySize records four histograms" histograms.length 6
      match histograms.drop 2 with
      | [(serverReqName, serverReqBytes, serverReqAttrs),
         (serverRespName, serverRespBytes, serverRespAttrs),
         (clientReqName, clientReqBytes, clientReqAttrs),
         (clientRespName, clientRespBytes, clientRespAttrs)] => do
          checkEq h "OBS5 server request body instrument"
            serverReqName "http.server.request.body.size"
          checkEq h "OBS5 server request body bytes" serverReqBytes 1024.0
          checkEq h "OBS5 server request body bounded attrs" serverReqAttrs
            ([
              (Otel.Conventions.httpRequestMethod, Otel.Value.string "POST"),
              (Otel.Conventions.httpRoute, Otel.Value.string "/orders/{id}"),
              (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 201)
            ] ++ contextAttrs ++
            [(Otel.Conventions.errorType, Otel.Value.string "timeout")])
          checkEq h "OBS5 server response body instrument"
            serverRespName "http.server.response.body.size"
          checkEq h "OBS5 server response body bytes" serverRespBytes 2048.0
          checkEq h "OBS5 server response body bounded attrs" serverRespAttrs
            ([
              (Otel.Conventions.httpRequestMethod, Otel.Value.string "POST"),
              (Otel.Conventions.httpRoute, Otel.Value.string "/orders/{id}"),
              (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 201)
            ] ++ contextAttrs)
          checkEq h "OBS5 client request body instrument"
            clientReqName "http.client.request.body.size"
          checkEq h "OBS5 client request body bytes" clientReqBytes 512.0
          checkEq h "OBS5 client request body bounded attrs" clientReqAttrs
            ((Otel.Conventions.httpRequestMethod, Otel.Value.string "GET") :: contextAttrs)
          checkEq h "OBS5 client response body instrument"
            clientRespName "http.client.response.body.size"
          checkEq h "OBS5 client response body bytes" clientRespBytes 4096.0
          checkEq h "OBS5 client response body bounded attrs" clientRespAttrs
            [(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
             (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 200)]
      | _ => check h "OBS5 bodySize four histogram records present" false (s!"got {histograms.length} records")

      Otel.Observer.recordMetric observer (.activeRequests .server 2)
      Otel.Observer.recordMetric observer (.activeRequests .client (-1))
      Otel.Observer.recordMetric observer
        (.activeRequests .server 1 (method? := some "GET") (route? := some route)
          (http := http))
      Otel.Observer.recordMetric observer
        (.activeRequests .client (-1)
          (http := { networkProtocolName := some "h2" }))
      checkEq h "OBS5 activeRequests up-down probe records bounded attrs"
        (← p.meter.activeRecords.get)
        [(Otel.MetricNumber.int 2, ([] : Otel.Attributes)),
         (Otel.MetricNumber.int (-1), ([] : Otel.Attributes)),
         (Otel.MetricNumber.int 1, [
           (Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
           (Otel.Conventions.httpRoute, Otel.Value.string "/orders/{id}")
         ] ++ contextAttrs),
         (Otel.MetricNumber.int (-1), [
           (Otel.Conventions.networkProtocolName, Otel.Value.string "h2")
         ])]
      checkEq h "OBS5 activeRequests updates total metric atomics"
        (← p.meter.records.get) 10

  let pDisabled ← mkProbes
  let disabled ← Otel.Observer.withTelemetry pDisabled.telemetry
    { enabled := false, clock := pDisabled.clock }
  checkEq h "OBS5 disabled construction factory count"
    (← pDisabled.meter.factories.get) 0
  checkEq h "OBS5 disabled construction factory log empty"
    (← pDisabled.meter.factoryLog.get).length 0
  Otel.Observer.recordMetric disabled
    (.requestDuration .server "GET" route? (some 200) 1.0)
  Otel.Observer.recordMetric disabled
    (.bodySize .server .request "GET" route? (some 200) 10)
  Otel.Observer.recordMetric disabled
    (.bodySize .server .response "GET" route? (some 200) 10)
  Otel.Observer.recordMetric disabled
    (.bodySize .client .request "GET" route? (some 200) 10)
  Otel.Observer.recordMetric disabled
    (.bodySize .client .response "GET" route? (some 200) 10)
  Otel.Observer.recordMetric disabled (.activeRequests .server 1)
  checkEq h "OBS5 disabled recordMetric atomics are 0"
    (← pDisabled.meter.records.get) 0
  checkEq h "OBS5 disabled counter records are 0"
    (← pDisabled.meter.counterRecords.get).length 0
  checkEq h "OBS5 disabled histogram records are 0"
    (← pDisabled.meter.histogramRecords.get).length 0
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
  checkEq h "OBS5 unsampled request histogram records are 0"
    (← pUnsampled.meter.histogramRecords.get).length 0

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
  checkEq h "OBS5 non-recording span histogram records are 0"
    (← pNonRec.meter.histogramRecords.get).length 0

  let pRaw ← mkProbes 0 1_000_000
  let observerRaw ← observerFor pRaw (slowThresholdMs := 10)
  let rawRoute? ← adapterRoute? pRaw observerRaw none "/orders/42"
  let rawSpan ← Otel.Observer.startServerSpan observerRaw
    { method := "GET", route? := rawRoute? }
  Otel.Observer.endSpan rawSpan { statusCode := some 500 }
  Otel.Observer.recordMetric observerRaw
    (.bodySize .server .request "GET" none (some 500) 10)
  let rawHistograms ← pRaw.meter.histogramRecords.get
  checkEq h "OBS5 raw path records duration and body-size histograms"
    rawHistograms.length 2
  match rawHistograms with
  | [(durationName, durationValue, durationAttrs),
     (bodyName, bodyValue, bodyAttrs)] => do
      checkEq h "OBS5 raw path duration instrument name" durationName
        "http.server.request.duration"
      checkEq h "OBS5 raw path duration value" durationValue
        (durationSecondsOf 1_000_000)
      checkEq h "OBS5 raw path duration attrs omit route"
        (Otel.Attributes.find? durationAttrs Otel.Conventions.httpRoute)
        (none : Option Otel.Value)
      check h "OBS5 raw path never in duration attrs"
        (!attributesHaveSubstring durationAttrs "/orders/42")
      checkEq h "OBS5 raw path body-size instrument name" bodyName
        "http.server.request.body.size"
      checkEq h "OBS5 raw path body-size value" bodyValue 10.0
      checkEq h "OBS5 raw path body-size attrs omit route"
        (Otel.Attributes.find? bodyAttrs Otel.Conventions.httpRoute)
        (none : Option Otel.Value)
      check h "OBS5 raw path never in body-size attrs"
        (!attributesHaveSubstring bodyAttrs "/orders/42")
  | _ => check h "OBS5 raw path histogram records present" false (s!"got {rawHistograms.length} records")
  checkEq h "OBS5 raw path records no counter events"
    (← pRaw.meter.counterRecords.get).length 0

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
  checkEq h "OBS6 enabled construction creates eight instruments before unsampled work"
    factoriesBefore 8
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
  checkEq h "OBS6 non-recording branch construction creates eight instruments"
    nonRecFactories 8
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
  obs7Contains h "OBS7 main section binds logical span lifetime, transferred body bytes and no TTFT field" mainNorm
    "One span represents one logical request or call and ends at terminal completion, cancellation or failure, not when response headers arrive; body-size observations record payload bytes actually transferred excluding headers (when known, including observed bytes of streamed or aborted bodies), never a buffered or declared size. No first-byte/TTFT semconv field is recorded."
  obs7Contains h "OBS7 main section binds typed span HTTP context and finish fields" mainNorm
    "Typed span context: `ServerStart`, `ClientStart` and `SpanEnd` gain `http : HttpContext` with optional `urlScheme`, `serverAddress`, `serverPort`, `networkProtocolName`, `networkProtocolVersion` and `urlTemplate : Option RouteTemplate` fields; start records typed context through `Conventions`, end records finish-only context fields plus nonempty `error.type` and client-only positive `http.request.resend_count`, then explicit attributes."
  obs7Contains h "OBS7 main section binds client resend count with no redirect or retry metric" mainNorm
    "A single logical client span carries optional `http.request.resend_count` for resends, and no redirect or retry metric is invented."
  obs7Contains h "OBS7 main section binds new Conventions keys and parse error value" mainNorm
    "`Conventions.urlTemplate`, `Conventions.httpRequestResendCount` and `Conventions.httpParseError` expose these bounded keys and value."
  obs7Contains h "OBS7 main section binds eight semconv instruments and removed request count" mainNorm
    "Enabled construction creates eight instruments: `http.server.request.duration` and `http.client.request.duration` histograms with unit `s`; `http.server.active_requests` and `http.client.active_requests` up-down counters with unit `{request}`; and `http.server.request.body.size`, `http.server.response.body.size`, `http.client.request.body.size` and `http.client.response.body.size` histograms with unit `By`. There is no requestCount constructor and no `http.*.request.count` counters: request count is the duration histogram count."
  obs7Contains h "OBS7 main section binds bounded metric attributes and no raw paths" mainNorm
    "Attributes are bounded semconv only: `http.request.method`, optional `http.route`, optional `http.response.status_code`, typed context attributes (`url.scheme`, `server.address`, `server.port`, `network.protocol.name`, `network.protocol.version`, `url.template` from `RouteTemplate`), and optional `error.type`; raw paths, `url.path`, `url.full` and `url.query` are never recorded."
  obs7Contains h "OBS7 main section binds auto duration in seconds and log duration_ms" mainNorm
    "Ending a recording span issues only the duration update in seconds; slow and error logs keep `duration_ms`."
  obs7Contains h "OBS7 main section binds parse refusal contract" mainNorm
    "Parse refusal: `Observer.parseRefusalStart` and `Observer.parseRefusalEnd` model requests whose target could not be parsed with method `_OTHER`, no route or raw path, status 400, `error.type=http.parse_error` (`Conventions.httpParseError`), a default `request parse refused` message, and the normal error status and error log body `request failed`."
  obs7Contains h "OBS7 main section binds intentional unreleased v0.4.0 API breaks" mainNorm
    "Intentional API breaks (unreleased v0.4.0): `MetricUpdate.requestCount` and the `http.server.request.count`/`http.client.request.count` counters are removed; `requestDuration`'s `durationMs` parameter is renamed `durationSeconds` and its unit changes from `ms` to `s`; the active-requests unit changes from `1` to `{request}`; enabled `withTelemetry` construction creates eight instruments instead of six."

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

private def checkObs8a (h : Harness) : IO Unit := do
  let p ← mkProbes 0 1_000_000
  let observer ← observerFor p (slowThresholdMs := 10)
  let calls ← p.meter.factoryLog.get
  checkEq h "OBS8a duration histogram factory units are s"
    ((calls.filter (fun c => c.name.endsWith "request.duration")).map
      (fun c => c.unit))
    ["s", "s"]
  checkEq h "OBS8a active upDownCounter factory units are {request}"
    ((calls.filter (fun c => c.name.endsWith "active_requests")).map
      (fun c => c.unit))
    ["{request}", "{request}"]
  checkEq h "OBS8a no counter factories are created"
    (calls.filter (fun c => c.kind == "counter")).length 0
  checkEq h "OBS8a no request.count instruments are created"
    (calls.filter (fun c => c.name.endsWith "request.count")).length 0
  checkEq h "OBS8a no http request.count factory names"
    (calls.filter (fun c =>
      c.name == "http.server.request.count" || c.name == "http.client.request.count")).length 0
  check h "OBS8a control probe observed existing duration/active factories"
    ((calls.filter (fun c => c.name == "http.server.request.duration")).length == 1 &&
     (calls.filter (fun c => c.name == "http.server.active_requests")).length == 1)
  let route? := Otel.Observer.RouteTemplate.parse? "/orders/{id}"
  check h "OBS8a control route fixture parses" route?.isSome
  match route? with
  | none => check h "OBS8a route fixture present" false "parse? returned none"
  | some route => do
      let serverSpan ← Otel.Observer.startServerSpan observer
        { method := "GET", route? := some route }
      Otel.Observer.endSpan serverSpan { statusCode := some 200 }
      checkEq h "OBS8a server end records duration only"
        (← p.meter.records.get) 1
      checkEq h "OBS8a server end records no counters"
        (← p.meter.counterRecords.get).length 0
      checkEq h "OBS8a request count equals duration histogram observation count"
        (← p.meter.records.get) (← p.meter.histogramRecords.get).length
      checkEq h "OBS8a server duration observation count"
        (← p.meter.histogramRecords.get).length 1
      let expectedAttrs : Otel.Attributes := [
        (Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
        (Otel.Conventions.httpRoute, Otel.Value.string "/orders/{id}"),
        (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 200)
      ]
      let serverHistograms ← p.meter.histogramRecords.get
      match serverHistograms with
      | [(name, value, attrs)] => do
          checkEq h "OBS8a server duration instrument name" name
            "http.server.request.duration"
          checkEq h "OBS8a server duration value is seconds" value
            (durationSecondsOf 1_000_000)
          checkEq h "OBS8a server duration attrs" attrs expectedAttrs
      | _ => do
          check h "OBS8a server duration observation present" false
            (s!"got {serverHistograms.length} records")

      let secondSpan ← Otel.Observer.startServerSpan observer
        { method := "GET", route? := some route }
      Otel.Observer.endSpan secondSpan { statusCode := some 201 }
      checkEq h "OBS8a two ended requests yield two duration observations and two atomics"
        ((← p.meter.records.get), (← p.meter.histogramRecords.get).length,
         (← p.meter.counterRecords.get).length)
        (2, 2, 0)

      let clientSpan ← Otel.Observer.startClientSpan observer { method := "POST" }
      Otel.Observer.endSpan clientSpan { statusCode := some 204 }
      checkEq h "OBS8a client end adds one duration observation"
        (← p.meter.records.get) 3
      checkEq h "OBS8a client end records no counters"
        (← p.meter.counterRecords.get).length 0
      let expectedClientAttrs : Otel.Attributes := [
        (Otel.Conventions.httpRequestMethod, Otel.Value.string "POST"),
        (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 204)
      ]
      match (← p.meter.histogramRecords.get).reverse with
      | (name, value, attrs) :: _ => do
          checkEq h "OBS8a client duration instrument name" name
            "http.client.request.duration"
          checkEq h "OBS8a client duration value is seconds" value
            (durationSecondsOf 1_000_000)
          checkEq h "OBS8a client duration attrs" attrs expectedClientAttrs
      | [] => check h "OBS8a client duration observation present" false "no records"

      Otel.Observer.recordMetric observer (.activeRequests .server 2)
      Otel.Observer.recordMetric observer (.activeRequests .client (-1))
      checkEq h "OBS8a active requests legacy form records empty attributes"
        (← p.meter.activeRecords.get)
        [(Otel.MetricNumber.int 2, ([] : Otel.Attributes)),
         (Otel.MetricNumber.int (-1), ([] : Otel.Attributes))]

private def checkObs8b (h : Harness) : IO Unit := do
  let expectedFactories : List (String × String) := [
    ("histogram", "http.server.request.duration"),
    ("histogram", "http.client.request.duration"),
    ("upDownCounter", "http.server.active_requests"),
    ("upDownCounter", "http.client.active_requests"),
    ("histogram", "http.server.request.body.size"),
    ("histogram", "http.server.response.body.size"),
    ("histogram", "http.client.request.body.size"),
    ("histogram", "http.client.response.body.size")
  ]
  let p ← mkProbes 0 1_000_000
  let observer ← observerFor p (slowThresholdMs := 10)
  checkEq h "OBS8b enabled construction meter factory count"
    (← p.meter.factories.get) 8
  let calls ← p.meter.factoryLog.get
  checkEq h "OBS8b enabled construction factory kinds and names"
    (calls.map (fun c => (c.kind, c.name))) expectedFactories
  checkEq h "OBS8b body-size histogram factory units are By"
    ((calls.filter (fun c => c.name.endsWith "body.size")).map (fun c => c.unit))
    ["By", "By", "By", "By"]
  checkEq h "OBS8b no counter factories and no request.count names"
    ((calls.filter (fun c => c.kind == "counter")).length,
     (calls.filter (fun c => c.name.endsWith "request.count")).length)
    (0, 0)
  checkEq h "OBS8b url.template convention key"
    (Otel.Conventions.urlTemplate) "url.template"
  let route? := Otel.Observer.RouteTemplate.parse? "/orders/{id}"
  check h "OBS8b route fixture parses" route?.isSome
  match route? with
  | none => check h "OBS8b route fixture present" false "parse? returned none"
  | some route => do
      let http : Otel.Observer.HttpContext :=
        { urlScheme := some "https"
          serverAddress := some "api.example.com"
          serverPort := some 443
          networkProtocolName := some "http"
          networkProtocolVersion := some "1.1"
          urlTemplate := some route }
      let contextAttrs : Otel.Attributes := [
        (Otel.Conventions.urlScheme, Otel.Value.string "https"),
        (Otel.Conventions.serverAddress, Otel.Value.string "api.example.com"),
        (Otel.Conventions.serverPort, Otel.Value.int 443),
        (Otel.Conventions.networkProtocolName, Otel.Value.string "http"),
        (Otel.Conventions.networkProtocolVersion, Otel.Value.string "1.1"),
        (Otel.Conventions.urlTemplate, Otel.Value.string "/orders/{id}")
      ]
      Otel.Observer.recordMetric observer
        (.requestDuration .server "PUT" (some route) (some 202) 0.25 http)
      Otel.Observer.recordMetric observer
        (.requestDuration .server "GET" none (some 200) 1.5)
      let durationHistograms ← p.meter.histogramRecords.get
      match durationHistograms with
      | [(firstName, firstValue, firstAttrs),
         (secondName, secondValue, secondAttrs)] => do
          checkEq h "OBS8b first requestDuration instrument name"
            firstName "http.server.request.duration"
          checkEq h "OBS8b first requestDuration value is recorded seconds"
            firstValue 0.25
          checkEq h "OBS8b first requestDuration bounded attrs" firstAttrs
            ([
              (Otel.Conventions.httpRequestMethod, Otel.Value.string "PUT"),
              (Otel.Conventions.httpRoute, Otel.Value.string "/orders/{id}"),
              (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 202)
            ] ++ contextAttrs)
          checkEq h "OBS8b second requestDuration instrument name"
            secondName "http.server.request.duration"
          checkEq h "OBS8b second requestDuration value is recorded seconds"
            secondValue 1.5
          checkEq h "OBS8b second requestDuration default attrs" secondAttrs
            [(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
             (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 200)]
      | _ => do
          check h "OBS8b requestDuration two observations" false
            (s!"got {durationHistograms.length} records")

      Otel.Observer.recordMetric observer (.activeRequests .server 2)
      Otel.Observer.recordMetric observer (.activeRequests .client (-1))
      Otel.Observer.recordMetric observer
        (.activeRequests .server 1 (method? := some "GET") (route? := some route)
          (http := http))
      Otel.Observer.recordMetric observer
        (.activeRequests .client (-1)
          (http := { networkProtocolName := some "h2" }))
      checkEq h "OBS8b activeRequests legacy defaults and typed bounded attrs"
        (← p.meter.activeRecords.get)
        [(Otel.MetricNumber.int 2, ([] : Otel.Attributes)),
         (Otel.MetricNumber.int (-1), ([] : Otel.Attributes)),
         (Otel.MetricNumber.int 1, [
           (Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
           (Otel.Conventions.httpRoute, Otel.Value.string "/orders/{id}")
         ] ++ contextAttrs),
         (Otel.MetricNumber.int (-1), [
           (Otel.Conventions.networkProtocolName, Otel.Value.string "h2")
         ])]

      let recordsBeforeBody ← p.meter.records.get
      let histBeforeBody := (← p.meter.histogramRecords.get).length
      Otel.Observer.recordMetric observer
        (.bodySize .server .request "POST" (some route) (some 201) 1024 http)
      checkEq h "OBS8b server request body emits one observation"
        ((← p.meter.records.get), (← p.meter.histogramRecords.get).length)
        (recordsBeforeBody + 1, histBeforeBody + 1)
      match (← p.meter.histogramRecords.get).reverse with
      | (name, value, attrs) :: _ => do
          checkEq h "OBS8b server request body instrument" name
            "http.server.request.body.size"
          checkEq h "OBS8b server request body bytes" value 1024.0
          checkEq h "OBS8b server request body bounded attrs" attrs
            ([
              (Otel.Conventions.httpRequestMethod, Otel.Value.string "POST"),
              (Otel.Conventions.httpRoute, Otel.Value.string "/orders/{id}"),
              (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 201)
            ] ++ contextAttrs)
          checkEq h "OBS8b url.template attribute binds route value"
            (Otel.Attributes.find? attrs Otel.Conventions.urlTemplate ==
              some (Otel.Value.string "/orders/{id}") &&
             Otel.Attributes.find? attrs Otel.Conventions.urlTemplate ==
              some (Otel.Value.string route.value))
            true
      | [] => check h "OBS8b server request body observation present" false "no records"

      Otel.Observer.recordMetric observer
        (.bodySize .server .response "POST" (some route) (some 201) 2048 http)
      checkEq h "OBS8b server response body emits one observation"
        ((← p.meter.records.get), (← p.meter.histogramRecords.get).length)
        (recordsBeforeBody + 2, histBeforeBody + 2)
      match (← p.meter.histogramRecords.get).reverse with
      | (name, value, attrs) :: _ => do
          checkEq h "OBS8b server response body instrument" name
            "http.server.response.body.size"
          checkEq h "OBS8b server response body bytes" value 2048.0
          checkEq h "OBS8b server response body bounded attrs" attrs
            ([
              (Otel.Conventions.httpRequestMethod, Otel.Value.string "POST"),
              (Otel.Conventions.httpRoute, Otel.Value.string "/orders/{id}"),
              (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 201)
            ] ++ contextAttrs)
      | [] => check h "OBS8b server response body observation present" false "no records"

      Otel.Observer.recordMetric observer
        (.bodySize .client .request "GET" none none 512 http)
      checkEq h "OBS8b client request body emits one observation"
        ((← p.meter.records.get), (← p.meter.histogramRecords.get).length)
        (recordsBeforeBody + 3, histBeforeBody + 3)
      match (← p.meter.histogramRecords.get).reverse with
      | (name, value, attrs) :: _ => do
          checkEq h "OBS8b client request body instrument" name
            "http.client.request.body.size"
          checkEq h "OBS8b client request body bytes" value 512.0
          checkEq h "OBS8b client request body bounded attrs" attrs
            ((Otel.Conventions.httpRequestMethod, Otel.Value.string "GET") :: contextAttrs)
      | [] => check h "OBS8b client request body observation present" false "no records"

      Otel.Observer.recordMetric observer
        (.bodySize .client .response "GET" none (some 200) 4096)
      checkEq h "OBS8b client response body emits one observation"
        ((← p.meter.records.get), (← p.meter.histogramRecords.get).length)
        (recordsBeforeBody + 4, histBeforeBody + 4)
      match (← p.meter.histogramRecords.get).reverse with
      | (name, value, attrs) :: _ => do
          checkEq h "OBS8b client response body instrument" name
            "http.client.response.body.size"
          checkEq h "OBS8b client response body bytes" value 4096.0
          checkEq h "OBS8b client response body bounded attrs" attrs
            [(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
             (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 200)]
      | [] => check h "OBS8b client response body observation present" false "no records"
      checkEq h "OBS8b bodySize updates record no counters"
        (← p.meter.counterRecords.get).length 0
      checkEq h "OBS8b bodySize updates record no active changes"
        (← p.meter.activeRecords.get).length 4
      checkEq h "OBS8b bodySize updates record no gauges"
        (← p.meter.gaugeRecords.get).length 0

      let rawRoute? ← adapterRoute? p observer none "/orders/42"
      check h "OBS8b raw path route is none" rawRoute?.isNone
      Otel.Observer.recordMetric observer
        (.bodySize .server .request "GET" rawRoute? (some 500) 10)
      match (← p.meter.histogramRecords.get).reverse with
      | (name, value, rawAttrs) :: _ => do
          checkEq h "OBS8b raw path body instrument" name
            "http.server.request.body.size"
          checkEq h "OBS8b raw path body bytes" value 10.0
          checkEq h "OBS8b raw path bounded attrs" rawAttrs
            [(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
             (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 500)]
          check h "OBS8b raw path absent from all attrs"
            (!attributesHaveSubstring rawAttrs "/orders/42")
          checkEq h "OBS8b raw path omits url.path"
            (Otel.Attributes.find? rawAttrs Otel.Conventions.urlPath)
            (none : Option Otel.Value)
          checkEq h "OBS8b raw path omits url.full"
            (Otel.Attributes.find? rawAttrs Otel.Conventions.urlFull)
            (none : Option Otel.Value)
          checkEq h "OBS8b raw path omits url.query"
            (Otel.Attributes.find? rawAttrs Otel.Conventions.urlQuery)
            (none : Option Otel.Value)
      | [] => check h "OBS8b raw path body observation present" false "no records"

      let pDisabled ← mkProbes
      let disabled ← Otel.Observer.withTelemetry pDisabled.telemetry
        { enabled := false, clock := pDisabled.clock }
      Otel.Observer.recordMetric disabled
        (.requestDuration .server "GET" (some route) (some 200) 1.0 http)
      Otel.Observer.recordMetric disabled
        (.bodySize .server .request "POST" (some route) (some 201) 1024 http)
      Otel.Observer.recordMetric disabled
        (.bodySize .server .response "POST" (some route) (some 201) 2048 http)
      Otel.Observer.recordMetric disabled
        (.bodySize .client .request "GET" none none 512 http)
      Otel.Observer.recordMetric disabled
        (.bodySize .client .response "GET" none (some 200) 4096 http)
      checkEq h "OBS8b disabled construction creates zero factories"
        (← pDisabled.meter.factories.get) 0
      checkEq h "OBS8b disabled bodySize/histogram records are zero"
        ((← pDisabled.meter.records.get),
         (← pDisabled.meter.histogramRecords.get).length,
         (← pDisabled.meter.counterRecords.get).length)
        (0, 0, 0)

private def checkObs9 (h : Harness) : IO Unit := do
  checkEq h "OBS9 http.request.resend_count convention key"
    Otel.Conventions.httpRequestResendCount "http.request.resend_count"
  checkEq h "OBS9 http.parse_error convention key"
    Otel.Conventions.httpParseError "http.parse_error"
  let route? := Otel.Observer.RouteTemplate.parse? "/orders/{id}"
  check h "OBS9 route fixture parses" route?.isSome
  match route? with
  | none => check h "OBS9 route fixture present" false "parse? returned none"
  | some route => do
      let contextAttrs : Otel.Attributes := [
        (Otel.Conventions.urlScheme, Otel.Value.string "https"),
        (Otel.Conventions.serverAddress, Otel.Value.string "api.example.com"),
        (Otel.Conventions.serverPort, Otel.Value.int 443),
        (Otel.Conventions.networkProtocolName, Otel.Value.string "http"),
        (Otel.Conventions.networkProtocolVersion, Otel.Value.string "1.1"),
        (Otel.Conventions.urlTemplate, Otel.Value.string "/orders/{id}")
      ]
      let fullHttp : Otel.Observer.HttpContext :=
        { urlScheme := some "https"
          serverAddress := some "api.example.com"
          serverPort := some 443
          networkProtocolName := some "http"
          networkProtocolVersion := some "1.1"
          urlTemplate := some route }
      let mergedContextAttrs : Otel.Attributes := [
        (Otel.Conventions.urlScheme, Otel.Value.string "https"),
        (Otel.Conventions.serverAddress, Otel.Value.string "api.example.com"),
        (Otel.Conventions.serverPort, Otel.Value.int 8443),
        (Otel.Conventions.networkProtocolName, Otel.Value.string "http"),
        (Otel.Conventions.networkProtocolVersion, Otel.Value.string "2"),
        (Otel.Conventions.urlTemplate, Otel.Value.string "/orders/{id}")
      ]
      -- 1. Constants and start-time typed context
      let pStart ← mkProbes 0 1_000_000
      let observerStart ← observerFor pStart (slowThresholdMs := 10)
      let serverSpan ← Otel.Observer.startServerSpan observerStart
        { method := "GET", route? := some route, http := fullHttp,
          attributes := [("explicit.start", Otel.Value.string "s")] }
      let clientSpan ← Otel.Observer.startClientSpan observerStart
        { method := "POST", http := fullHttp,
          attributes := [("explicit.client", Otel.Value.int 7)] }
      check h "OBS9 server start span is recording" serverSpan.isRecording
      check h "OBS9 client start span is recording" clientSpan.isRecording
      let starts ← pStart.tracer.starts.get
      checkEq h "OBS9 start records count" starts.length 2
      match starts with
      | [serverRecord, clientRecord] => do
          checkEq h "OBS9 server start name" serverRecord.name "GET /orders/{id}"
          checkEq h "OBS9 server start kind" serverRecord.kind Otel.SpanKind.server
          checkEq h "OBS9 server start typed context attrs and explicit order"
            serverRecord.attributes
            ([(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
              (Otel.Conventions.httpRoute, Otel.Value.string "/orders/{id}")] ++
             contextAttrs ++ [("explicit.start", Otel.Value.string "s")])
          check h "OBS9 server start url.template binds route value"
            (Otel.Attributes.find? serverRecord.attributes Otel.Conventions.urlTemplate ==
              some (Otel.Value.string "/orders/{id}") &&
             Otel.Attributes.find? serverRecord.attributes Otel.Conventions.urlTemplate ==
              some (Otel.Value.string route.value))
          check h "OBS9 server start omits raw path keys"
            (Otel.Attributes.find? serverRecord.attributes Otel.Conventions.urlPath == none &&
             Otel.Attributes.find? serverRecord.attributes Otel.Conventions.urlFull == none &&
             Otel.Attributes.find? serverRecord.attributes Otel.Conventions.urlQuery == none)
          checkEq h "OBS9 client start name" clientRecord.name "HTTP POST"
          checkEq h "OBS9 client start kind" clientRecord.kind Otel.SpanKind.client
          checkEq h "OBS9 client start typed context attrs and explicit order"
            clientRecord.attributes
            ([(Otel.Conventions.httpRequestMethod, Otel.Value.string "POST")] ++
             contextAttrs ++ [("explicit.client", Otel.Value.int 7)])
          check h "OBS9 client start omits raw path keys"
            (Otel.Attributes.find? clientRecord.attributes Otel.Conventions.urlPath == none &&
             Otel.Attributes.find? clientRecord.attributes Otel.Conventions.urlFull == none &&
             Otel.Attributes.find? clientRecord.attributes Otel.Conventions.urlQuery == none)
          check h "OBS9 detector control finds route key"
            ((Otel.Attributes.find?
              [(Otel.Conventions.httpRoute, Otel.Value.string "/orders/{id}")]
              Otel.Conventions.httpRoute).isSome)
          check h "OBS9 detector control finds raw path marker"
            (attributesHaveSubstring [("probe", Otel.Value.string "/orders/42")] "/orders/42")
          check h "OBS9 detector control finds url.path key"
            ((Otel.Attributes.find?
              [(Otel.Conventions.urlPath, Otel.Value.string "/orders/42")]
              Otel.Conventions.urlPath).isSome)
          check h "OBS9 server start attrs omit raw path marker"
            (!attributesHaveSubstring serverRecord.attributes "/orders/42")
          check h "OBS9 client start attrs omit raw path marker"
            (!attributesHaveSubstring clientRecord.attributes "/orders/42")
      | _ => check h "OBS9 start records present" false (s!"expected two start records, got {starts.length}")

      -- 2. Finish-only late context, merge on auto metric/log, no duplicates
      let pMerge ← mkProbes 0 1_000_000
      let observerMerge ← observerFor pMerge (slowThresholdMs := 10)
      let mergeSpan ← Otel.Observer.startServerSpan observerMerge
        { method := "GET", route? := some route,
          http := { urlScheme := some "http", serverAddress := some "api.example.com" },
          attributes := [("start", Otel.Value.string "x")] }
      let mergeStarts ← pMerge.tracer.starts.get
      match mergeStarts with
      | [mergeStartRecord] => do
          checkEq h "OBS9 merge start partial context and explicit order"
            mergeStartRecord.attributes
            [(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
             (Otel.Conventions.httpRoute, Otel.Value.string "/orders/{id}"),
             (Otel.Conventions.urlScheme, Otel.Value.string "http"),
             (Otel.Conventions.serverAddress, Otel.Value.string "api.example.com"),
             ("start", Otel.Value.string "x")]
          Otel.Observer.endSpan mergeSpan
            { statusCode := some 500, error? := some "boom",
              http := { urlScheme := some "https", serverPort := some 8443,
                        networkProtocolName := some "http", networkProtocolVersion := some "2",
                        urlTemplate := some route },
              errorType? := some "server_error",
              attributes := [("finish", Otel.Value.string "y")] }
          let mergeEndAttrs ← pMerge.tracer.recordedAttributes.get
          checkEq h "OBS9 merge end recorded attrs are finish-only late context, error.type and explicit in order"
            mergeEndAttrs
            [(Otel.Conventions.serverPort, Otel.Value.int 8443),
             (Otel.Conventions.networkProtocolName, Otel.Value.string "http"),
             (Otel.Conventions.networkProtocolVersion, Otel.Value.string "2"),
             (Otel.Conventions.urlTemplate, Otel.Value.string "/orders/{id}"),
             (Otel.Conventions.errorType, Otel.Value.string "server_error"),
             ("finish", Otel.Value.string "y")]
          let combined := mergeStartRecord.attributes ++ mergeEndAttrs
          checkEq h "OBS9 merge span context keys appear once across start and end"
            ((combined.filter (fun p => p.1 == Otel.Conventions.urlScheme)).length,
             (combined.filter (fun p => p.1 == Otel.Conventions.serverAddress)).length,
             (combined.filter (fun p => p.1 == Otel.Conventions.serverPort)).length,
             (combined.filter (fun p => p.1 == Otel.Conventions.networkProtocolName)).length,
             (combined.filter (fun p => p.1 == Otel.Conventions.networkProtocolVersion)).length,
             (combined.filter (fun p => p.1 == Otel.Conventions.urlTemplate)).length)
            (1, 1, 1, 1, 1, 1)
          checkEq h "OBS9 merge end status is error with message"
            (← pMerge.tracer.statuses.get)
            ([{ code := .error, message := "boom" }] : List Otel.Status)
          let mergeHistograms ← pMerge.meter.histogramRecords.get
          checkEq h "OBS9 merge duration metric count"
            (mergeHistograms.length, ← pMerge.meter.records.get) (1, 1)
          match mergeHistograms with
          | [(mergeMetricName, mergeMetricValue, mergeMetricAttrs)] => do
              checkEq h "OBS9 merge duration instrument" mergeMetricName
                "http.server.request.duration"
              checkEq h "OBS9 merge duration value seconds" mergeMetricValue
                (durationSecondsOf 1_000_000)
              checkEq h "OBS9 merge effective context and error.type on metric attrs"
                mergeMetricAttrs
                ([(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
                  (Otel.Conventions.httpRoute, Otel.Value.string "/orders/{id}"),
                  (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 500)] ++
                 mergedContextAttrs ++
                 [(Otel.Conventions.errorType, Otel.Value.string "server_error")])
              let mergeLogs ← pMerge.logger.records.get
              checkEq h "OBS9 merge error log count" mergeLogs.length 1
              match mergeLogs with
              | [mergeLogRecord] => do
                  checkEq h "OBS9 merge error log body"
                    mergeLogRecord.body (Otel.Value.string "request failed")
                  checkEq h "OBS9 merge error log severity"
                    mergeLogRecord.severityNumber Otel.Severity.error.number
                  checkEq h "OBS9 merge effective context and error.type on error log attrs"
                    mergeLogRecord.attributes
                    ([(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
                      (Otel.Conventions.httpRoute, Otel.Value.string "/orders/{id}"),
                      (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 500)] ++
                     mergedContextAttrs ++
                     [(Otel.Conventions.errorType, Otel.Value.string "server_error"),
                      ("duration_ms", Otel.Value.double (durationMsOf 1_000_000)),
                      ("error.message", Otel.Value.string "boom")])
                  check h "OBS9 merge start omits raw path keys"
                    (Otel.Attributes.find? mergeStartRecord.attributes Otel.Conventions.urlPath == none &&
                     Otel.Attributes.find? mergeStartRecord.attributes Otel.Conventions.urlFull == none &&
                     Otel.Attributes.find? mergeStartRecord.attributes Otel.Conventions.urlQuery == none)
                  check h "OBS9 merge end omits raw path keys"
                    (Otel.Attributes.find? mergeEndAttrs Otel.Conventions.urlPath == none &&
                     Otel.Attributes.find? mergeEndAttrs Otel.Conventions.urlFull == none &&
                     Otel.Attributes.find? mergeEndAttrs Otel.Conventions.urlQuery == none)
                  check h "OBS9 merge metric omits raw path keys"
                    (Otel.Attributes.find? mergeMetricAttrs Otel.Conventions.urlPath == none &&
                     Otel.Attributes.find? mergeMetricAttrs Otel.Conventions.urlFull == none &&
                     Otel.Attributes.find? mergeMetricAttrs Otel.Conventions.urlQuery == none)
                  check h "OBS9 merge log omits raw path keys"
                    (Otel.Attributes.find? mergeLogRecord.attributes Otel.Conventions.urlPath == none &&
                     Otel.Attributes.find? mergeLogRecord.attributes Otel.Conventions.urlFull == none &&
                     Otel.Attributes.find? mergeLogRecord.attributes Otel.Conventions.urlQuery == none)
                  check h "OBS9 merge start attrs omit raw path marker"
                    (!attributesHaveSubstring mergeStartRecord.attributes "/orders/42")
                  check h "OBS9 merge end attrs omit raw path marker"
                    (!attributesHaveSubstring mergeEndAttrs "/orders/42")
                  check h "OBS9 merge metric attrs omit raw path marker"
                    (!attributesHaveSubstring mergeMetricAttrs "/orders/42")
                  check h "OBS9 merge log attrs omit raw path marker"
                    (!attributesHaveSubstring mergeLogRecord.attributes "/orders/42")
              | _ => check h "OBS9 merge error log present" false "expected one log record"
          | _ => check h "OBS9 merge duration metric present" false "expected one histogram record"
      | _ => check h "OBS9 merge start record present" false "expected one start record"

      -- 3a. Nonempty error.type on a non-error fast span
      let pErrNonEmpty ← mkProbes 0 1_000_000
      let observerErrNonEmpty ← observerFor pErrNonEmpty (slowThresholdMs := 10)
      let spanErrNonEmpty ← Otel.Observer.startServerSpan observerErrNonEmpty { method := "GET" }
      Otel.Observer.endSpan spanErrNonEmpty { statusCode := some 200, errorType? := some "timeout" }
      checkEq h "OBS9 error.type nonempty recorded on end"
        (← pErrNonEmpty.tracer.recordedAttributes.get)
        [(Otel.Conventions.errorType, Otel.Value.string "timeout")]
      checkEq h "OBS9 error.type is not error status alone"
        (← pErrNonEmpty.tracer.statuses.get) ([{ code := .ok }] : List Otel.Status)
      checkEq h "OBS9 error.type alone emits no error log"
        (← pErrNonEmpty.logger.records.get).length 0
      match ← pErrNonEmpty.meter.histogramRecords.get with
      | [(_, _, attrs)] =>
          checkEq h "OBS9 error.type included on auto duration metric" attrs
            [(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
             (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 200),
             (Otel.Conventions.errorType, Otel.Value.string "timeout")]
      | _ => check h "OBS9 error.type auto duration metric present" false "expected one record"

      -- 3b. Empty errorType? omitted
      let pErrEmpty ← mkProbes 0 1_000_000
      let observerErrEmpty ← observerFor pErrEmpty (slowThresholdMs := 10)
      let spanErrEmpty ← Otel.Observer.startServerSpan observerErrEmpty { method := "GET" }
      Otel.Observer.endSpan spanErrEmpty
        { statusCode := some 200, errorType? := some "",
          attributes := [("probe", Otel.Value.string "empty")] }
      checkEq h "OBS9 empty error.type omitted from span attrs"
        (← pErrEmpty.tracer.recordedAttributes.get)
        [("probe", Otel.Value.string "empty")]
      match ← pErrEmpty.meter.histogramRecords.get with
      | [(_, _, attrs)] =>
          checkEq h "OBS9 empty error.type omitted from metric attrs" attrs
            [(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
             (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 200)]
      | _ => check h "OBS9 empty error.type metric present" false "expected one record"
      checkEq h "OBS9 empty error.type status is ok"
        (← pErrEmpty.tracer.statuses.get) ([{ code := .ok }] : List Otel.Status)

      -- 3c. Absent errorType? and error status stays driven by error? / status >= 500
      let pErrUnset ← mkProbes 0 1_000_000
      let observerErrUnset ← observerFor pErrUnset (slowThresholdMs := 10)
      let spanErrUnset ← Otel.Observer.startServerSpan observerErrUnset { method := "GET" }
      Otel.Observer.endSpan spanErrUnset {}
      checkEq h "OBS9 no error fields gives unset status"
        (← pErrUnset.tracer.statuses.get) ([{}] : List Otel.Status)
      checkEq h "OBS9 no error fields records no end attrs"
        (← pErrUnset.tracer.recordedAttributes.get) ([] : Otel.Attributes)
      match ← pErrUnset.meter.histogramRecords.get with
      | [(_, _, attrs)] =>
          checkEq h "OBS9 no error fields metric attrs only method" attrs
            [(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET")]
      | _ => check h "OBS9 no error fields metric present" false "expected one record"

      let pErr400 ← mkProbes 0 1_000_000
      let observerErr400 ← observerFor pErr400 (slowThresholdMs := 10)
      let spanErr400 ← Otel.Observer.startServerSpan observerErr400 { method := "GET" }
      Otel.Observer.endSpan spanErr400
        { statusCode := some 400, errorType? := some "client_error" }
      checkEq h "OBS9 400 with error.type is ok status"
        (← pErr400.tracer.statuses.get) ([{ code := .ok }] : List Otel.Status)
      checkEq h "OBS9 400 with error.type emits no error log"
        (← pErr400.logger.records.get).length 0
      match ← pErr400.meter.histogramRecords.get with
      | [(_, _, attrs)] =>
          checkEq h "OBS9 400 with error.type metric attrs include status and error.type" attrs
            [(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
             (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 400),
             (Otel.Conventions.errorType, Otel.Value.string "client_error")]
      | _ => check h "OBS9 400 with error.type metric present" false "expected one record"

      let pErr500 ← mkProbes 0 1_000_000
      let observerErr500 ← observerFor pErr500 (slowThresholdMs := 10)
      let spanErr500 ← Otel.Observer.startServerSpan observerErr500 { method := "GET" }
      Otel.Observer.endSpan spanErr500
        { statusCode := some 500, errorType? := some "server_error" }
      checkEq h "OBS9 500 with error.type is error status empty message"
        (← pErr500.tracer.statuses.get) ([{ code := .error }] : List Otel.Status)
      let err500Logs ← pErr500.logger.records.get
      checkEq h "OBS9 500 error log count" err500Logs.length 1
      match err500Logs with
      | [logRecord] =>
          checkEq h "OBS9 500 error log includes error.type and no error.message"
            (logRecord.body, logRecord.severityNumber, logRecord.attributes)
            (Otel.Value.string "request failed", Otel.Severity.error.number,
             [(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
              (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 500),
              (Otel.Conventions.errorType, Otel.Value.string "server_error"),
              ("duration_ms", Otel.Value.double (durationMsOf 1_000_000))])
      | _ => check h "OBS9 500 error log present" false "expected one log record"

      let pErrExplicit ← mkProbes 0 1_000_000
      let observerErrExplicit ← observerFor pErrExplicit (slowThresholdMs := 10)
      let spanErrExplicit ← Otel.Observer.startServerSpan observerErrExplicit { method := "GET" }
      Otel.Observer.endSpan spanErrExplicit
        { statusCode := some 200, error? := some "boom", errorType? := some "client_error" }
      checkEq h "OBS9 explicit error message and error.type status is error with message"
        (← pErrExplicit.tracer.statuses.get)
        ([{ code := .error, message := "boom" }] : List Otel.Status)
      let errExplicitLogs ← pErrExplicit.logger.records.get
      checkEq h "OBS9 explicit error log count" errExplicitLogs.length 1
      match errExplicitLogs with
      | [logRecord] =>
          checkEq h "OBS9 explicit error log includes error.message and error.type"
            (logRecord.body, logRecord.attributes)
            (Otel.Value.string "request failed",
             [(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
              (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 200),
              (Otel.Conventions.errorType, Otel.Value.string "client_error"),
              ("duration_ms", Otel.Value.double (durationMsOf 1_000_000)),
              ("error.message", Otel.Value.string "boom")])
      | _ => check h "OBS9 explicit error log present" false "expected one log record"

      -- 3d. Slow non-error log includes supplied error.type
      let pErrSlow ← mkProbes 0 10_000_000
      let observerErrSlow ← observerFor pErrSlow (slowThresholdMs := 10)
      let slowSpan ← Otel.Observer.startServerSpan observerErrSlow { method := "GET" }
      Otel.Observer.endSpan slowSpan
        { statusCode := some 200, errorType? := some "slow_backend" }
      checkEq h "OBS9 slow non-error span with error.type is ok status"
        (← pErrSlow.tracer.statuses.get) ([{ code := .ok }] : List Otel.Status)
      checkEq h "OBS9 slow non-error span records error.type on end"
        (← pErrSlow.tracer.recordedAttributes.get)
        [(Otel.Conventions.errorType, Otel.Value.string "slow_backend")]
      let slowLogs ← pErrSlow.logger.records.get
      checkEq h "OBS9 slow non-error log count" slowLogs.length 1
      match slowLogs with
      | [logRecord] => do
          checkEq h "OBS9 slow non-error log severity and body"
            (logRecord.severityNumber, logRecord.body)
            (Otel.Severity.warn.number, Otel.Value.string "request slow")
          checkEq h "OBS9 slow non-error log attrs include error.type"
            logRecord.attributes
            [(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
             (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 200),
             (Otel.Conventions.errorType, Otel.Value.string "slow_backend"),
             ("duration_ms", Otel.Value.double (durationMsOf 10_000_000))]
      | _ => check h "OBS9 slow non-error log present" false "expected one log record"

      -- 4. Client-only resend count and no redirect/retry instrument/metric
      let pResend ← mkProbes 0 1_000_000
      let observerResend ← observerFor pResend (slowThresholdMs := 10)
      let calls ← pResend.meter.factoryLog.get
      checkEq h "OBS9 instrument inventory remains eight" calls.length 8
      checkEq h "OBS9 no redirect or retry instrument exists"
        (calls.filter (fun c => c.name.contains "redirect" || c.name.contains "retry")).length 0
      check h "OBS9 detector control finds redirect or retry marker"
        (["http.client.redirect.count"].any
          (fun n => n.contains "redirect" || n.contains "retry"))
      checkEq h "OBS9 no redirect or retry factory kinds/names"
        (calls.filter (fun c =>
          c.name == "http.client.request.redirect" || c.name == "http.client.request.retry" ||
            c.name.endsWith "redirect" || c.name.endsWith "retry")).length 0
      let spanSome ← Otel.Observer.startClientSpan observerResend { method := "GET" }
      Otel.Observer.endSpan spanSome { statusCode := some 200, resendCount? := some 2 }
      checkEq h "OBS9 client positive resend count recorded"
        (← pResend.tracer.recordedAttributes.get)
        [(Otel.Conventions.httpRequestResendCount, Otel.Value.int 2)]
      checkEq h "OBS9 client positive resend span status ok"
        (← pResend.tracer.statuses.get) ([{ code := .ok }] : List Otel.Status)
      checkEq h "OBS9 client positive resend records exactly one metric atomic"
        (← pResend.meter.records.get, (← pResend.meter.histogramRecords.get).length) (1, 1)
      match ← pResend.meter.histogramRecords.get with
      | [(name, value, attrs)] =>
          checkEq h "OBS9 client positive resend duration attrs omit resend count"
            (name, value, attrs)
            ("http.client.request.duration", durationSecondsOf 1_000_000,
             [(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET"),
              (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 200)])
      | _ => check h "OBS9 client positive resend duration record present" false "expected one histogram record"
      checkEq h "OBS9 client positive resend records no counter/active/gauge side effects"
        ((← pResend.meter.counterRecords.get).length,
         (← pResend.meter.activeRecords.get).length,
         (← pResend.meter.gaugeRecords.get).length)
        (0, 0, 0)

      let pResendCases ← mkProbes 0 1_000_000
      let observerResendCases ← observerFor pResendCases (slowThresholdMs := 10)
      let cZero ← Otel.Observer.startClientSpan observerResendCases { method := "GET" }
      Otel.Observer.endSpan cZero
        { statusCode := some 200, resendCount? := some 0,
          attributes := [("keep", Otel.Value.string "zero")] }
      let cNone ← Otel.Observer.startClientSpan observerResendCases { method := "GET" }
      Otel.Observer.endSpan cNone { resendCount? := none }
      let sResend ← Otel.Observer.startServerSpan observerResendCases { method := "GET" }
      Otel.Observer.endSpan sResend
        { resendCount? := some 3, attributes := [("server", Otel.Value.string "x")] }
      checkEq h "OBS9 zero/none resend and server resend omit resend count and preserve explicit attrs"
        (← pResendCases.tracer.recordedAttributes.get)
        [("keep", Otel.Value.string "zero"), ("server", Otel.Value.string "x")]
      checkEq h "OBS9 resend key absent across omitted cases"
        (Otel.Attributes.find? (← pResendCases.tracer.recordedAttributes.get)
          Otel.Conventions.httpRequestResendCount)
        (none : Option Otel.Value)
      checkEq h "OBS9 omitted resend cases record one duration metric each"
        (← pResendCases.meter.records.get,
         (← pResendCases.meter.histogramRecords.get).length) (3, 3)
      check h "OBS9 omitted resend cases metric attrs omit resend count"
        ((← pResendCases.meter.histogramRecords.get).all (fun (_, _, attrs) =>
          (Otel.Attributes.find? attrs Otel.Conventions.httpRequestResendCount) ==
            (none : Option Otel.Value)))

      -- 5. Parse refusal helpers: default and custom message
      checkEq h "OBS9 parseRefusalStart method is _OTHER"
        (Otel.Observer.parseRefusalStart).method "_OTHER"
      check h "OBS9 parseRefusalStart route is none"
        (Otel.Observer.parseRefusalStart).route?.isNone
      checkEq h "OBS9 parseRefusalStart http defaults empty"
        (Otel.Observer.parseRefusalStart).http ({ } : Otel.Observer.HttpContext)
      checkEq h "OBS9 parseRefusalEnd default statusCode is 400"
        (Otel.Observer.parseRefusalEnd).statusCode (some 400)
      checkEq h "OBS9 parseRefusalEnd default error.type is http.parse_error"
        (Otel.Observer.parseRefusalEnd).errorType? (some "http.parse_error")
      checkEq h "OBS9 parseRefusalEnd default error message"
        (Otel.Observer.parseRefusalEnd).error? (some "request parse refused")
      checkEq h "OBS9 parseRefusalEnd custom error message"
        (Otel.Observer.parseRefusalEnd "custom refused").error? (some "custom refused")
      checkEq h "OBS9 parseRefusalEnd custom keeps statusCode and error.type"
        ((Otel.Observer.parseRefusalEnd "custom refused").statusCode,
         (Otel.Observer.parseRefusalEnd "custom refused").errorType?)
        (some 400, some "http.parse_error")

      let pRefuse ← mkProbes 0 1_000_000
      let observerRefuse ← observerFor pRefuse (slowThresholdMs := 10)
      let refusalSpan ← Otel.Observer.startServerSpan observerRefuse
        (Otel.Observer.parseRefusalStart)
      Otel.Observer.endSpan refusalSpan (Otel.Observer.parseRefusalEnd)
      let refuseStarts ← pRefuse.tracer.starts.get
      checkEq h "OBS9 parse refusal start records one span" refuseStarts.length 1
      match refuseStarts with
      | [startRecord] => do
          checkEq h "OBS9 parse refusal span name"
            (startRecord.name, startRecord.kind) ("HTTP _OTHER", Otel.SpanKind.server)
          checkEq h "OBS9 parse refusal start attrs only method _OTHER"
            startRecord.attributes
            [(Otel.Conventions.httpRequestMethod, Otel.Value.string "_OTHER")]
          let refuseEndAttrs ← pRefuse.tracer.recordedAttributes.get
          checkEq h "OBS9 parse refusal end recorded attrs only error.type"
            refuseEndAttrs
            [(Otel.Conventions.errorType, Otel.Value.string "http.parse_error")]
          checkEq h "OBS9 parse refusal status is error with default message"
            (← pRefuse.tracer.statuses.get)
            ([{ code := .error, message := "request parse refused" }] : List Otel.Status)
          let refuseMetrics ← pRefuse.meter.histogramRecords.get
          match refuseMetrics with
          | [(metricName, _, metricAttrs)] => do
              checkEq h "OBS9 parse refusal duration metric attrs"
                (metricName, metricAttrs)
                ("http.server.request.duration",
                 [(Otel.Conventions.httpRequestMethod, Otel.Value.string "_OTHER"),
                  (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 400),
                  (Otel.Conventions.errorType, Otel.Value.string "http.parse_error")])
              let refuseLogs ← pRefuse.logger.records.get
              checkEq h "OBS9 parse refusal emits exactly one error log"
                refuseLogs.length 1
              match refuseLogs with
              | [logRecord] => do
                  checkEq h "OBS9 parse refusal error log body/severity"
                    (logRecord.body, logRecord.severityNumber)
                    (Otel.Value.string "request failed", Otel.Severity.error.number)
                  checkEq h "OBS9 parse refusal error log attrs"
                    logRecord.attributes
                    [(Otel.Conventions.httpRequestMethod, Otel.Value.string "_OTHER"),
                     (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 400),
                     (Otel.Conventions.errorType, Otel.Value.string "http.parse_error"),
                     ("duration_ms", Otel.Value.double (durationMsOf 1_000_000)),
                     ("error.message", Otel.Value.string "request parse refused")]
                  check h "OBS9 parse refusal omits route key"
                    (Otel.Attributes.find? startRecord.attributes
                        Otel.Conventions.httpRoute == none &&
                     Otel.Attributes.find? refuseEndAttrs
                        Otel.Conventions.httpRoute == none &&
                     Otel.Attributes.find? metricAttrs
                        Otel.Conventions.httpRoute == none &&
                     Otel.Attributes.find? logRecord.attributes
                        Otel.Conventions.httpRoute == none)
                  check h "OBS9 parse refusal omits raw path keys"
                    (Otel.Attributes.find? startRecord.attributes
                        Otel.Conventions.urlPath == none &&
                     Otel.Attributes.find? startRecord.attributes
                        Otel.Conventions.urlFull == none &&
                     Otel.Attributes.find? startRecord.attributes
                        Otel.Conventions.urlQuery == none &&
                     Otel.Attributes.find? refuseEndAttrs
                        Otel.Conventions.urlPath == none &&
                     Otel.Attributes.find? refuseEndAttrs
                        Otel.Conventions.urlFull == none &&
                     Otel.Attributes.find? refuseEndAttrs
                        Otel.Conventions.urlQuery == none &&
                     Otel.Attributes.find? metricAttrs
                        Otel.Conventions.urlPath == none &&
                     Otel.Attributes.find? metricAttrs
                        Otel.Conventions.urlFull == none &&
                     Otel.Attributes.find? metricAttrs
                        Otel.Conventions.urlQuery == none &&
                     Otel.Attributes.find? logRecord.attributes
                        Otel.Conventions.urlPath == none &&
                     Otel.Attributes.find? logRecord.attributes
                        Otel.Conventions.urlFull == none &&
                     Otel.Attributes.find? logRecord.attributes
                        Otel.Conventions.urlQuery == none)
                  check h "OBS9 parse refusal attrs omit raw path marker"
                    (!attributesHaveSubstring startRecord.attributes "/orders/42" &&
                     !attributesHaveSubstring refuseEndAttrs "/orders/42" &&
                     !attributesHaveSubstring metricAttrs "/orders/42" &&
                     !attributesHaveSubstring logRecord.attributes "/orders/42")
              | _ => check h "OBS9 parse refusal error log record present" false "expected one log record"
          | _ => check h "OBS9 parse refusal duration metric record present" false "expected one metric record"
      | _ => check h "OBS9 parse refusal start record present" false "expected one start record"

      let pCustom ← mkProbes 0 1_000_000
      let observerCustom ← observerFor pCustom (slowThresholdMs := 10)
      let customSpan ← Otel.Observer.startServerSpan observerCustom
        (Otel.Observer.parseRefusalStart)
      Otel.Observer.endSpan customSpan (Otel.Observer.parseRefusalEnd "custom refused")
      checkEq h "OBS9 custom parse refusal status is error with custom message"
        (← pCustom.tracer.statuses.get)
        ([{ code := .error, message := "custom refused" }] : List Otel.Status)
      checkEq h "OBS9 custom parse refusal end recorded attrs only error.type"
        (← pCustom.tracer.recordedAttributes.get)
        [(Otel.Conventions.errorType, Otel.Value.string "http.parse_error")]
      let customLogs ← pCustom.logger.records.get
      match customLogs with
      | [logRecord] =>
          checkEq h "OBS9 custom parse refusal error log message and status"
            (logRecord.body, logRecord.attributes)
            (Otel.Value.string "request failed",
             [(Otel.Conventions.httpRequestMethod, Otel.Value.string "_OTHER"),
              (Otel.Conventions.httpResponseStatusCode, Otel.Value.int 400),
              (Otel.Conventions.errorType, Otel.Value.string "http.parse_error"),
              ("duration_ms", Otel.Value.double (durationMsOf 1_000_000)),
              ("error.message", Otel.Value.string "custom refused")])
      | _ => check h "OBS9 custom parse refusal error log present" false "expected one log record"

      -- 6. Explicit legacy end keeps recordedAttributes exactly finish.attributes
      let pLegacy ← mkProbes 0 1_000_000
      let observerLegacy ← observerFor pLegacy (slowThresholdMs := 10)
      let legacySpan ← Otel.Observer.startServerSpan observerLegacy { method := "GET" }
      let legacyAttrs : Otel.Attributes :=
        [("legacy", Otel.Value.string "v"), ("second", Otel.Value.int 2)]
      Otel.Observer.endSpan legacySpan { attributes := legacyAttrs }
      checkEq h "OBS9 legacy end recorded attrs exactly finish.attributes"
        (← pLegacy.tracer.recordedAttributes.get) legacyAttrs
      checkEq h "OBS9 legacy end status unset"
        (← pLegacy.tracer.statuses.get) ([{}] : List Otel.Status)
      checkEq h "OBS9 legacy end emits no error log"
        (← pLegacy.logger.records.get).length 0
      match ← pLegacy.meter.histogramRecords.get with
      | [(_, _, attrs)] =>
          checkEq h "OBS9 legacy end duration metric attrs only method" attrs
            [(Otel.Conventions.httpRequestMethod, Otel.Value.string "GET")]
      | _ => check h "OBS9 legacy end duration metric present" false "expected one record"

      -- 7. Disabled and inert observers with parse-refusal helpers do zero work
      let pDisabled ← mkProbes
      let disabled ← Otel.Observer.withTelemetry pDisabled.telemetry
        { enabled := false, clock := pDisabled.clock }
      check h "OBS9 disabled isEnabled is false" (!Otel.Observer.isEnabled disabled)
      let disabledSpan ← Otel.Observer.startServerSpan disabled
        (Otel.Observer.parseRefusalStart)
      check h "OBS9 disabled parse refusal span is non-recording" (!disabledSpan.isRecording)
      checkEq h "OBS9 disabled parse refusal span context invalid"
        disabledSpan.context Otel.SpanContext.invalid
      Otel.Observer.endSpan disabledSpan (Otel.Observer.parseRefusalEnd)
      Otel.Observer.recordMetric disabled
        (.requestDuration .server "_OTHER" none (some 400) 1.0
          (errorType? := some Otel.Conventions.httpParseError))
      Otel.Observer.log disabled .error "request failed" [] none
      checkNoWork h "OBS9 disabled parse refusal" pDisabled 0

      let pInert ← mkProbes
      let inertSpan ← Otel.Observer.startServerSpan Otel.Observer.inert
        (Otel.Observer.parseRefusalStart)
      check h "OBS9 inert parse refusal span is non-recording" (!inertSpan.isRecording)
      checkEq h "OBS9 inert parse refusal span context invalid"
        inertSpan.context Otel.SpanContext.invalid
      Otel.Observer.endSpan inertSpan (Otel.Observer.parseRefusalEnd)
      Otel.Observer.recordMetric Otel.Observer.inert
        (.requestDuration .server "_OTHER" none (some 400) 1.0
          (errorType? := some Otel.Conventions.httpParseError))
      Otel.Observer.log Otel.Observer.inert .error "request failed" [] none
      checkNoWork h "OBS9 inert parse refusal" pInert 0

def checkObserver (h : Harness) : IO Unit := do
  checkObs1 h
  checkObs2 h
  checkObs3 h
  checkObs4 h
  checkObs5 h
  checkObs6 h
  checkObs7 h
  checkObs8a h
  checkObs8b h
  checkObs9 h

end OtelTest
