import OtelTest.Foundation
import Otel

namespace OtelTest

private structure MsgSpanStartRecord where
  name : String
  parent? : Option Otel.SpanContext
  kind : Otel.SpanKind
  attributes : Otel.Attributes
  links : List Otel.Link
  deriving Repr, BEq, Inhabited

private structure MessagingProbe where
  tracer : Otel.Tracer
  starts : IO.Ref (List MsgSpanStartRecord)
  recordedAttributes : IO.Ref Otel.Attributes
  events : IO.Ref (List (String × Otel.Attributes))
  exceptions : IO.Ref (List (String × String × String × Otel.Attributes))
  statuses : IO.Ref (List Otel.Status)
  ends : IO.Ref Nat

private def mkMessagingProbe : IO MessagingProbe := do
  let starts ← IO.mkRef ([] : List MsgSpanStartRecord)
  let recordedAttributes ← IO.mkRef ([] : Otel.Attributes)
  let events ← IO.mkRef ([] : List (String × Otel.Attributes))
  let exceptions ← IO.mkRef ([] : List (String × String × String × Otel.Attributes))
  let statuses ← IO.mkRef ([] : List Otel.Status)
  let ends ← IO.mkRef (0 : Nat)
  let spanContext : Otel.SpanContext :=
    { traceId := ⟨0x1111111111111111, 0x2222222222222222⟩
      spanId := ⟨0x3333333333333333⟩
      flags := 0x01
      traceState := "probe=state" }
  let tracer : Otel.Tracer :=
    { isInert := false
      resolve := none
      startSpanImpl := fun name parent? kind attributes links => do
        starts.modify (fun xs => xs ++
          [{ name := name, parent? := parent?, kind := kind,
             attributes := attributes, links := links }])
        recordedAttributes.modify (fun xs => xs ++ attributes)
        pure
          { context := spanContext
            isRecording := true
            recordAttribute := fun key value =>
              recordedAttributes.modify (fun xs => xs ++ [(key, value)])
            recordAttributes := fun attrs =>
              recordedAttributes.modify (fun xs => xs ++ attrs)
            recordEvent := fun eventName attrs =>
              events.modify (fun xs => xs ++ [(eventName, attrs)])
            recordLink := fun _ _ => pure ()
            updateName := fun _ => pure ()
            setStatus := fun status =>
              statuses.modify (fun xs => xs ++ [status])
            recordException := fun excType message stacktrace attrs =>
              exceptions.modify (fun xs =>
                xs ++ [(excType, message, stacktrace, attrs)])
            endSpan := ends.modify (fun n => n + 1) } }
  pure
    { tracer := tracer
      starts := starts
      recordedAttributes := recordedAttributes
      events := events
      exceptions := exceptions
      statuses := statuses
      ends := ends }

private def messagingAttributePairs : List (String × String) := [
  (Otel.Conventions.messagingSystemName, "messaging.system.name"),
  (Otel.Conventions.messagingOperationType, "messaging.operation.type"),
  (Otel.Conventions.messagingOperationName, "messaging.operation.name"),
  (Otel.Conventions.messagingDestinationName, "messaging.destination.name"),
  (Otel.Conventions.messagingDestinationTemplate, "messaging.destination.template"),
  (Otel.Conventions.messagingDestinationSubscriptionName,
    "messaging.destination.subscription.name"),
  (Otel.Conventions.messagingConsumerGroupName, "messaging.consumer.group.name"),
  (Otel.Conventions.messagingMessageId, "messaging.message.id"),
  (Otel.Conventions.messagingMessageBodySize, "messaging.message.body.size"),
  (Otel.Conventions.messagingMessageConversationId, "messaging.message.conversation_id"),
  (Otel.Conventions.messagingBatchMessageCount, "messaging.batch.message_count")
]

private def messagingOperationTypePairs : List (String × String) := [
  (Otel.Conventions.messagingOperationTypeCreate, "create"),
  (Otel.Conventions.messagingOperationTypeSend, "send"),
  (Otel.Conventions.messagingOperationTypeReceive, "receive"),
  (Otel.Conventions.messagingOperationTypeProcess, "process"),
  (Otel.Conventions.messagingOperationTypeSettle, "settle")
]

private def messagingOperationNamePairs : List (String × String) := [
  (Otel.Conventions.messagingOperationNamePublish, "publish"),
  (Otel.Conventions.messagingOperationNameAck, "ack"),
  (Otel.Conventions.messagingOperationNameNack, "nack"),
  (Otel.Conventions.messagingOperationNameTerm, "term"),
  (Otel.Conventions.messagingOperationNameFetch, "fetch"),
  (Otel.Conventions.messagingOperationNameRequest, "request"),
  (Otel.Conventions.messagingOperationNameReply, "reply")
]

private def lookupHeaders (headers : List (String × String)) :
    String → Option String :=
  fun name => (headers.find? (fun entry => entry.1 == name)).map (fun entry => entry.2)

private def joinLines : List String → String
  | [] => ""
  | first :: rest => rest.foldl (fun acc line => acc ++ "\n" ++ line) first

private def trimLine (s : String) : String :=
  (s.trimAscii).toString

private def docCommentBefore? (content : String) (defName : String) : Option String :=
  let lines := content.splitOn "\n"
  let target := s!"def {defName} :"
  let rec collect (acc : List String) : List String → Option String
    | [] => none
    | line :: rest =>
        let trimmed := trimLine line
        if trimmed.startsWith "/-" then
          some (joinLines (line :: acc))
        else
          collect (line :: acc) rest
  let rec find (prev : List String) : List String → Option String
    | [] => none
    | line :: rest =>
        if (trimLine line).startsWith target then
          match prev.reverse with
          | [] => none
          | last :: restRev =>
              if !(trimLine last).endsWith "-/" then
                none
              else
                collect [] (last :: restRev)
        else
          find (prev ++ [line]) rest
  find [] lines

private def hasDeprecatedWord (comment : String) : Bool :=
  (comment.toLower).contains "deprecated"

private def repoRoot : IO System.FilePath := do
  let parent := System.FilePath.mk ".."
  if ← System.FilePath.pathExists (parent / "lakefile.lean") then
    pure parent
  else
    pure (System.FilePath.mk ".")

private def forbiddenPayloadKeys : List String := [
  "payload", "raw_payload", "messaging.message.payload", "messaging.message.body",
  "credential", "credentials", "password", "secret", "token", "authorization"
]

private def checkMess1 (h : Harness) : IO Unit := do
  for (actual, expected) in messagingAttributePairs do
    checkEq h s!"MSG1 messaging attribute key spelling {expected}" actual expected
  for (actual, expected) in messagingOperationTypePairs do
    checkEq h s!"MSG1 messaging operation type value spelling {expected}" actual expected
  for (actual, expected) in messagingOperationNamePairs do
    checkEq h s!"MSG1 messaging operation name value spelling {expected}" actual expected
  checkEq h "MSG1 errorType value" Otel.Conventions.errorType "error.type"
  checkEq h "MSG1 deprecated messagingSystem value"
    Otel.Conventions.messagingSystem "messaging.system"
  checkEq h "MSG1 deprecated messagingOperation value"
    Otel.Conventions.messagingOperation "messaging.operation"

  let newPairs : List (String × String) :=
    messagingAttributePairs ++ messagingOperationTypePairs ++
      messagingOperationNamePairs
  checkEq h "MSG1 new constant count is 23" newPairs.length 23
  let names : List String :=
    newPairs.map (fun p => p.1) ++ ["messagingSystem", "messagingOperation"]
  checkEq h "MSG1 messaging-related names are unique"
    names.eraseDups.length names.length
  let values : List String :=
    newPairs.map (fun p => p.2) ++
      [Otel.Conventions.messagingSystem, Otel.Conventions.messagingOperation]
  checkEq h "MSG1 messaging-related values are unique"
    values.eraseDups.length values.length
  let attrKeys := messagingAttributePairs.map (fun p => p.2)
  check h "MSG1 current attribute key membership detector control"
    (attrKeys.contains "messaging.system.name")
  check h "MSG1 deprecated messagingSystem distinct from current attribute keys"
    (!attrKeys.contains Otel.Conventions.messagingSystem)
  check h "MSG1 deprecated messagingOperation distinct from current attribute keys"
    (!attrKeys.contains Otel.Conventions.messagingOperation)
  check h "MSG1 deprecated aliases distinct from each other"
    (Otel.Conventions.messagingSystem != Otel.Conventions.messagingOperation)

private def checkMess2 (h : Harness) : IO Unit := do
  let root ← repoRoot
  let content ← IO.FS.readFile (root / "packages/api/Otel/Conventions.lean")
  let systemComment? := docCommentBefore? content "messagingSystem"
  let operationComment? := docCommentBefore? content "messagingOperation"
  let currentComment? := docCommentBefore? content "messagingSystemName"
  check h "MSG1 detector control absent definition extracts none"
    ((docCommentBefore? content "messagingAbsentConstant").isNone)
  check h "MSG1 detector control synthetic comment without deprecated word"
    (!hasDeprecatedWord "current messaging constant documentation")
  check h "MSG1 deprecated messagingSystem doc comment exists"
    systemComment?.isSome
  match systemComment? with
  | some comment =>
      check h "MSG1 messagingSystem doc comment says deprecated"
        (hasDeprecatedWord comment)
      check h "MSG1 messagingSystem doc comment names messagingSystemName"
        (comment.contains "messagingSystemName")
      check h "MSG1 messagingSystem doc comment names messaging.system.name"
        (comment.contains "messaging.system.name")
  | none => pure ()
  check h "MSG1 deprecated messagingOperation doc comment exists"
    operationComment?.isSome
  match operationComment? with
  | some comment =>
      check h "MSG1 messagingOperation doc comment says deprecated"
        (hasDeprecatedWord comment)
      check h "MSG1 messagingOperation doc comment names messagingOperationType"
        (comment.contains "messagingOperationType")
      check h "MSG1 messagingOperation doc comment names messagingOperationName"
        (comment.contains "messagingOperationName")
      check h "MSG1 messagingOperation doc comment names messaging.operation.type"
        (comment.contains "messaging.operation.type")
      check h "MSG1 messagingOperation doc comment names messaging.operation.name"
        (comment.contains "messaging.operation.name")
  | none => pure ()
  check h "MSG1 current messagingSystemName doc comment positive control exists"
    currentComment?.isSome
  match currentComment? with
  | some comment =>
      check h "MSG1 current messagingSystemName doc comment is nonempty"
        (!(trimLine comment).isEmpty)
      check h "MSG1 current messagingSystemName doc comment names messaging.system.name"
        (comment.contains "messaging.system.name")
      check h "MSG1 deprecation detector control current constant comment is false"
        (!hasDeprecatedWord comment)
  | none => pure ()

private def checkMess3 (h : Harness) : IO Unit := do
  let headers : List (String × String) :=
    [("traceparent", "00-0102030405060708090a0b0c0d0e0f10-0001020304050607-01"),
     ("tracestate", "vendor=value")]
  let lookup := lookupHeaders headers
  let base : LeanIn.Task.Local := { requestId := 7, deadline := some 42 }
  let deliveryLocal := Otel.LeanIn.localFromHeaders lookup base
  let ctx := Otel.LeanIn.spanContextOfLocal deliveryLocal
  check h "MSG1 extracted context is valid" ctx.isValid
  checkEq h "MSG1 extracted trace id hex" ctx.traceId.toHex
    "0102030405060708090a0b0c0d0e0f10"
  checkEq h "MSG1 extracted span id hex" ctx.spanId.toHex "0001020304050607"
  check h "MSG1 extracted context is sampled" ctx.isSampled
  checkEq h "MSG1 per-delivery Local preserves requestId" deliveryLocal.requestId 7
  checkEq h "MSG1 per-delivery Local preserves deadline" deliveryLocal.deadline (some 42)

  let absentLocal := Otel.LeanIn.localFromHeaders (fun _ => none) base
  checkEq h "MSG1 absent headers preserve requestId" absentLocal.requestId 7
  checkEq h "MSG1 absent headers preserve deadline" absentLocal.deadline (some 42)
  check h "MSG1 absent headers yield invalid span context"
    (!(Otel.LeanIn.spanContextOfLocal absentLocal).isValid)

  let headersBack := Otel.LeanIn.headersFromLocal deliveryLocal
  check h "MSG1 headersFromLocal contains traceparent round-trip"
    (headersBack.contains
      ("traceparent", "00-0102030405060708090a0b0c0d0e0f10-0001020304050607-01"))
  check h "MSG1 headersFromLocal contains tracestate round-trip"
    (headersBack.contains ("tracestate", "vendor=value"))
  checkEq h "MSG1 extractSpanContext matches spanContextOfLocal"
    (Otel.LeanIn.extractSpanContext lookup) (some ctx)

  let deliveryAttrs : Otel.Attributes := [
    (Otel.Conventions.messagingSystemName, Otel.Value.string "rabbitmq"),
    (Otel.Conventions.messagingOperationType,
      Otel.Value.string Otel.Conventions.messagingOperationTypeReceive),
    (Otel.Conventions.messagingOperationName,
      Otel.Value.string Otel.Conventions.messagingOperationNameFetch),
    (Otel.Conventions.messagingDestinationTemplate, Otel.Value.string "orders.*"),
    (Otel.Conventions.messagingConsumerGroupName, Otel.Value.string "orders-workers"),
    (Otel.Conventions.messagingDestinationSubscriptionName, Otel.Value.string "orders-sub")
  ]

  let probe ← mkMessagingProbe
  let span ← Otel.Tracer.startSpan probe.tracer "orders.fetch" (some ctx) .consumer
    deliveryAttrs
  let starts ← probe.starts.get
  checkEq h "MSG1 fake tracer records one span start" starts.length 1
  match starts with
  | [record] =>
      checkEq h "MSG1 recorded span name" record.name "orders.fetch"
      checkEq h "MSG1 recorded parent context" record.parent? (some ctx)
      checkEq h "MSG1 recorded span kind" record.kind .consumer
      checkEq h "MSG1 recorded start attributes" record.attributes deliveryAttrs
      for (key, value) in deliveryAttrs do
        checkEq h s!"MSG1 delivery attribute on recorded start {key}"
          (Otel.Attributes.find? record.attributes key) (some value)
        checkEq h s!"MSG1 delivery attribute on fake span {key}"
          (Otel.Attributes.find? (← probe.recordedAttributes.get) key) (some value)
      let startKeys := record.attributes.map (fun e => e.1)
      let spanKeys := (← probe.recordedAttributes.get).map (fun e => e.1)
      check h "MSG1 start key membership detector control"
        (startKeys.contains "messaging.system.name")
      check h "MSG1 span key membership detector control"
        (spanKeys.contains "messaging.system.name")
      check h "MSG1 recorded start omits deprecated messaging.system"
        (!startKeys.contains "messaging.system")
      check h "MSG1 recorded start omits deprecated messaging.operation"
        (!startKeys.contains "messaging.operation")
      check h "MSG1 fake span attributes omit deprecated messaging.system"
        (!spanKeys.contains "messaging.system")
      check h "MSG1 fake span attributes omit deprecated messaging.operation"
        (!spanKeys.contains "messaging.operation")
      check h "MSG1 recorded attributes contain no raw payload or credential keys"
        (!(startKeys ++ spanKeys).any (fun k => forbiddenPayloadKeys.contains k))
      check h "MSG1 payload key detector control flags a forbidden key"
        ((["messaging.message.payload", "credential"] : List String).any
          (fun k => forbiddenPayloadKeys.contains k))
  | _ =>
      check h "MSG1 single recorded start is present" false (s!"got {starts.length}")

  check h "MSG1 recording fake span reports isRecording" span.isRecording
  span.recordAttribute Otel.Conventions.errorType (Otel.Value.string "IO.Error")
  span.setStatus { code := .error, message := "delivery failed" }
  span.recordException "IO.Error" "delivery failed" "" []
  span.endSpan
  checkEq h "MSG1 error attribute recorded"
    (Otel.Attributes.find? (← probe.recordedAttributes.get) "error.type")
    (some (Otel.Value.string "IO.Error"))
  checkEq h "MSG1 error status recorded"
    (← probe.statuses.get) [{ code := .error, message := "delivery failed" }]
  let exceptions ← probe.exceptions.get
  checkEq h "MSG1 exactly one exception record" exceptions.length 1
  match exceptions with
  | [(excType, message, stacktrace, extra)] =>
      checkEq h "MSG1 exception type" excType "IO.Error"
      checkEq h "MSG1 exception message" message "delivery failed"
      checkEq h "MSG1 exception stacktrace" stacktrace ""
      checkEq h "MSG1 exception extra attributes" extra ([] : Otel.Attributes)
  | _ => pure ()
  checkEq h "MSG1 endSpan called exactly once" (← probe.ends.get) 1

  let inertSpan ← Otel.Tracer.inert.startSpan "inert-delivery" (some ctx) .consumer
    deliveryAttrs
  check h "MSG1 inert span context is invalid" (!inertSpan.context.isValid)
  check h "MSG1 inert span is not recording" (!inertSpan.isRecording)
  inertSpan.recordAttribute "k" (Otel.Value.string "v")
  inertSpan.recordAttributes [("k", Otel.Value.string "v")]
  inertSpan.recordEvent "event" []
  inertSpan.setStatus { code := .ok, message := "" }
  inertSpan.recordException "IO.Error" "delivery failed" "" []
  inertSpan.endSpan
  checkEq h "MSG1 absent headers emit no headers"
    (Otel.LeanIn.headersFromLocal (Otel.LeanIn.localFromHeaders (fun _ => none)))
    ([] : List (String × String))

def checkMessaging (h : Harness) : IO Unit := do
  checkMess1 h
  checkMess2 h
  checkMess3 h

end OtelTest
