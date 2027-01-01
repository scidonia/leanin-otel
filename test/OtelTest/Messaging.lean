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
private def docReadOrEmpty (path : System.FilePath) : IO String := do
  if ← System.FilePath.pathExists path then
    IO.FS.readFile path
  else
    pure ""

private def docJoinWords (words : List String) : String :=
  match words with
  | [] => ""
  | first :: rest => rest.foldl (fun acc word => acc ++ " " ++ word) first

private def docNormalize (s : String) : String :=
  let parts := (s.splitOn " ").flatMap (fun p => p.splitOn "\t")
  let parts := parts.flatMap (fun p => p.splitOn "\n")
  let parts := parts.flatMap (fun p => p.splitOn "\r")
  docJoinWords ((parts.map trimLine).filter (fun w => !w.isEmpty))

private def docHeadingLevel? (line : String) : Option Nat :=
  let chars := (trimLine line).toList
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

private partial def docTakeSection (level : Nat) : List String → List String
  | [] => []
  | line :: rest =>
      match docHeadingLevel? line with
      | some n => if n <= level then [] else line :: docTakeSection level rest
      | none => line :: docTakeSection level rest

private def docSection? (content heading : String) : Option String :=
  let lines := content.splitOn "\n"
  let rec find : List String → Option String
    | [] => none
    | line :: rest =>
        if trimLine line == heading then
          match docHeadingLevel? line with
          | some level =>
              some (joinLines (line :: docTakeSection level rest))
          | none => find rest
        else
          find rest
  find lines

private def docHeadings (sec : String) (level : Nat) : List String :=
  (sec.splitOn "\n").filterMap (fun line =>
    if docHeadingLevel? line == some level then
      some (trimLine line)
    else
      none)

private def docConsecutive (xs target : List String) : Bool :=
  match target with
  | [] => true
  | _ =>
      (List.range xs.length).any (fun i =>
        (xs.drop i).take target.length == target)

private def docH3Order (content topHeading : String) (target : List String) : Bool :=
  match docSection? content topHeading with
  | none => false
  | some sec => docConsecutive (docHeadings sec 3) target

private def docPos? (s needle : String) : Option Nat :=
  match s.splitOn needle with
  | first :: _ :: _ => some first.length
  | _ => none

private def docOrdered3 (s a b c : String) : Bool :=
  match docPos? s a, docPos? s b, docPos? s c with
  | some ia, some ib, some ic => ia < ib && ib < ic
  | _, _, _ => false

private def docNormPhrase (h : Harness) (label normSec phrase : String) : IO Unit :=
  check h label (normSec.contains (docNormalize phrase))
    s!"missing phrase: {phrase}"

private def docPhraseList (h : Harness) (labelPrefix normSec : String)
    (phrases : List String) : IO Unit := do
  for phrase in phrases do
    docNormPhrase h s!"{labelPrefix} phrase {phrase}" normSec phrase

private def docRequireSection (h : Harness) (fileLabel heading content : String) :
    IO String := do
  let sec? := docSection? content heading
  let norm := docNormalize (sec?.getD "")
  check h s!"DOC1 {fileLabel} section {heading} exists and is nonempty"
    (sec?.isSome && !norm.isEmpty)
  pure norm

private def checkMess4 (h : Harness) : IO Unit := do
  let root ← repoRoot
  let apiPath := root / "packages/api/README.md"
  let apiContent ← docReadOrEmpty apiPath
  let readmeContent ← docReadOrEmpty (root / "README.md")
  let docsContent ← docReadOrEmpty (root / "docs/packages.md")

  check h "DOC1 packages/api/README.md exists"
    (← System.FilePath.pathExists apiPath)
  check h "DOC1 positive control README.md read through helper is nonempty"
    (!readmeContent.isEmpty)

  check h "DOC1 detector control missing heading returns none"
    ((docSection? readmeContent "### DOC1 missing heading detector control").isNone)
  let readmeApiOnly? := docSection? readmeContent "### API-only consumers"
  check h "DOC1 detector control README.md existing base heading extracts nonempty"
    (readmeApiOnly?.isSome &&
      !(docNormalize (readmeApiOnly?.getD "")).isEmpty)
  let docsApiOnly? := docSection? docsContent "### API-only consumer"
  check h "DOC1 detector control docs existing base heading extracts nonempty"
    (docsApiOnly?.isSome && !(docNormalize (docsApiOnly?.getD "")).isEmpty)
  check h "DOC1 detector control docs API-only consumer stops at next level-3 heading"
    (match docsApiOnly? with
     | some sec => docHeadings sec 3 == ["### API-only consumer"]
     | none => false)

  let synthSection := "### Target\nbody\n#### Child\nchild body\n### Next\nnext body"
  let synthSec? := docSection? synthSection "### Target"
  check h "DOC1 detector control extractor includes deeper-level subheading and body"
    (match synthSec? with
     | some sec => sec.contains "#### Child" && sec.contains "child body"
     | none => false)
  check h "DOC1 detector control extractor stops at same-level heading"
    (match synthSec? with
     | some sec => !sec.contains "### Next" && !sec.contains "next body"
     | none => false)

  let synthNorm := docNormalize "alpha\n  beta"
  check h "DOC1 detector control normalization contains collapsed phrase"
    (synthNorm.contains (docNormalize "alpha beta"))
  check h "DOC1 detector control normalization rejects absent phrase"
    (!(synthNorm.contains (docNormalize "alpha gamma")))

  let orderTarget := ["### API-only consumers", "### Non-HTTP messaging adapters",
    "### Console/file-only final applications"]
  let orderTop := "## Installation and consumer wiring"
  let synthOrderOk := "## Installation and consumer wiring\n### API-only consumers\nx\n### Non-HTTP messaging adapters\ny\n### Console/file-only final applications\nz\n"
  let synthOrderWrong := "## Installation and consumer wiring\n### Non-HTTP messaging adapters\ny\n### API-only consumers\nx\n### Console/file-only final applications\nz\n"
  let synthOrderMissing := "## Installation and consumer wiring\n### API-only consumers\nx\n### Console/file-only final applications\nz\n"
  check h "DOC1 detector control heading order accepts correct order"
    (docH3Order synthOrderOk orderTop orderTarget)
  check h "DOC1 detector control heading order rejects wrong order"
    (!docH3Order synthOrderWrong orderTop orderTarget)
  check h "DOC1 detector control heading order rejects missing heading"
    (!docH3Order synthOrderMissing orderTop orderTarget)

  let expectedReadmeLink := "[packages/api/README.md](packages/api/README.md)"
  let expectedDocsLink := "[packages/api/README.md](../packages/api/README.md)"
  let synthLinkOk : String := "see [packages/api/README.md](packages/api/README.md)"
  let synthLinkOther : String := "see [packages/api/README.md](../packages/api/README.md)"
  check h "DOC1 detector control link exact target passes"
    (synthLinkOk.contains expectedReadmeLink)
  check h "DOC1 detector control link other relative target fails"
    (!(synthLinkOther.contains expectedReadmeLink))

  let _ ← docRequireSection h "packages/api/README.md" "## Package role and dependency" apiContent
  let apiEmission ← docRequireSection h "packages/api/README.md" "## Emission model" apiContent
  let apiLocal ← docRequireSection h "packages/api/README.md" "## Per-delivery `Task.Local` and parent handling" apiContent
  let apiW3c ← docRequireSection h "packages/api/README.md" "## W3C propagation" apiContent
  let apiSpan ← docRequireSection h "packages/api/README.md" "## Span lifecycle and kind" apiContent
  let apiConv ← docRequireSection h "packages/api/README.md" "## Conventions and bounded attribute policy" apiContent
  let apiStatus ← docRequireSection h "packages/api/README.md" "## Status and error mapping" apiContent
  let apiInert ← docRequireSection h "packages/api/README.md" "## Inert behavior" apiContent
  let apiDep ← docRequireSection h "packages/api/README.md" "## Deprecated messaging aliases" apiContent
  let _ ← docRequireSection h "packages/api/README.md" "## Lean example" apiContent

  docPhraseList h "DOC1 packages/api/README.md emission" apiEmission [
    "Non-HTTP adapters emit through the public emission API directly: `Otel.Tracer.startSpan`, the recording operations on `Otel.Span`, and the ambient-context and propagation helpers in `Otel.LeanIn`.",
    "does not require `Otel.Observer`",
    "`Otel.Observer` is the HTTP protocol-adapter handle",
    "Use `.producer` for outbound publish/send operations, `.consumer` for inbound delivery processing"
  ]

  docPhraseList h "DOC1 packages/api/README.md per-delivery" apiLocal [
    "Each delivery carries its own `LeanIn.Task.Local` (or `Pinned.local` on the pinned route).",
    "Parent resolution has one precedence order",
    "an explicit, valid `parent : Option SpanContext`",
    "otherwise a valid context from `Otel.LeanIn.spanContextOfLocal` in the delivered `Local`",
    "otherwise a root span (no parent)",
    "Run the delivery handler under `Otel.LeanIn.withSpan`, `inSpan`, `withSpanE`, `inSpanE`",
    "`withSpanPinned`/`inSpanPinned`",
    "`Otel.LeanIn.handlerWithSpan`",
    "must not leak one delivery's context into another"
  ]
  check h "DOC1 packages/api/README.md per-delivery parent precedence order"
    (docOrdered3 apiLocal
      (docNormalize "an explicit, valid `parent : Option SpanContext`")
      (docNormalize "otherwise a valid context from `Otel.LeanIn.spanContextOfLocal` in the delivered `Local`")
      (docNormalize "otherwise a root span (no parent)"))

  docPhraseList h "DOC1 packages/api/README.md w3c" apiW3c [
    "`Otel.LeanIn` provides header-agnostic W3C `traceparent`/`tracestate` helpers",
    "looks up the lowercase keys `\"traceparent\"` and optional `\"tracestate\"`",
    "An invalid context emits no headers; a valid tracestate is emitted only when canonical and non-empty.",
    "builds a `Local` from the headers on top of `base`, preserving `base`'s `requestId` and `deadline`",
    "renders the `Local`'s active span context as headers through `injectSpanContext`"
  ]

  docPhraseList h "DOC1 packages/api/README.md span-lifecycle" apiSpan [
    "One span represents one delivery or one batch operation",
    "End the span once with `Span.endSpan`",
    "Span names must be bounded low-cardinality literals or bounded operation/template names",
    "Never put raw message identifiers, variable subjects, payloads, credentials or error text in a span name."
  ]

  docPhraseList h "DOC1 packages/api/README.md conventions" apiConv [
    "| `messagingSystemName` | `messaging.system.name` |",
    "| `messagingOperationType` | `messaging.operation.type` |",
    "| `messagingOperationName` | `messaging.operation.name` |",
    "| `messagingDestinationName` | `messaging.destination.name` |",
    "| `messagingDestinationTemplate` | `messaging.destination.template` |",
    "| `messagingDestinationSubscriptionName` | `messaging.destination.subscription.name` |",
    "| `messagingConsumerGroupName` | `messaging.consumer.group.name` |",
    "| `messagingMessageId` | `messaging.message.id` |",
    "| `messagingMessageBodySize` | `messaging.message.body.size` |",
    "| `messagingMessageConversationId` | `messaging.message.conversation_id` |",
    "| `messagingBatchMessageCount` | `messaging.batch.message_count` |",
    "| `errorType` | `error.type` |",
    "`messaging.operation.type` is the semantic phase of the operation",
    "`create`, `send`, `receive`, `process`, `settle`",
    "use `Conventions.messagingOperationTypeCreate`, `messagingOperationTypeSend`, `messagingOperationTypeReceive`, `messagingOperationTypeProcess`, `messagingOperationTypeSettle`",
    "`messaging.operation.name` is the bounded system-specific operation name",
    "`publish`, `ack`, `nack`, `term`, `fetch`, `request`, `reply`",
    "use `Conventions.messagingOperationNamePublish`, `messagingOperationNameAck`, `messagingOperationNameNack`, `messagingOperationNameTerm`, `messagingOperationNameFetch`, `messagingOperationNameRequest`, `messagingOperationNameReply`",
    "Do not put arbitrary broker-specific strings in `messaging.operation.name`",
    "Prefer `messaging.destination.template` for patterned or variable subjects",
    "Use `messaging.destination.name` only for low-cardinality configured literals (never for variable subjects or per-message destinations).",
    "Use `messaging.destination.subscription.name` for named subscriptions.",
    "Use `messaging.consumer.group.name` for queue groups.",
    "Record `messaging.message.id` and `messaging.message.conversation_id` on per-message spans only, not on batch operations.",
    "Record `messaging.batch.message_count` on batch operations.",
    "`messaging.message.body.size` records the message body size in bytes; record the size, not the body.",
    "Never record raw message identifiers outside that policy, message payloads or bodies, credentials or secrets, or unbounded error text in any attribute."
  ]

  docPhraseList h "DOC1 packages/api/README.md status-error" apiStatus [
    "Success leaves the span status unset",
    "Failure records `Status.error`",
    "sets `error.type` via `Conventions.errorType` to a bounded value",
    "records an exception event with `Span.recordException` using a bounded exception type",
    "No payload, secret, raw identifier or unbounded error text may appear in status messages, exception events, attributes or span names.",
    "`exception.type`, `exception.message` and `exception.stacktrace`"
  ]

  docPhraseList h "DOC1 packages/api/README.md inert" apiInert [
    "Every handle has an inert default with no provider work",
    "`Otel.Tracer.inert`, `Otel.Span.inert`, `Otel.Logger.noop` and `Otel.Meter.inert`",
    "An inert start returns a non-recording span with an invalid context (`context.isValid = false`, `isRecording = false`)",
    "with an inert tracer they run the body unchanged",
    "Passing `Tracer.inert` when no provider is installed lets the same adapter code run the full delivery path with no telemetry overhead."
  ]

  docPhraseList h "DOC1 packages/api/README.md deprecation" apiDep [
    "`Otel.Conventions.messagingSystem` (`\"messaging.system\"`) and `Otel.Conventions.messagingOperation` (`\"messaging.operation\"`) are deprecated aliases kept for compatibility and existing tests.",
    "Do not use them for new emission: use `messagingSystemName` (`messaging.system.name`) instead of `messaging.system`, and use the split `messagingOperationType` (`messaging.operation.type`) and `messagingOperationName` (`messaging.operation.name`) instead of `messaging.operation`.",
    "The existing `errorType` (`\"error.type\"`) constant is current and remains the error-mapping key."
  ]

  let pointerCommonPhrases : List String := [
    "Derive a fresh `Task.Local` per delivery from transport headers (`localFromHeaders`) or an explicit parent",
    "parent precedence is explicit valid parent, then valid `spanContextOfLocal` in the delivered `Local`, then root",
    "never leak one delivery's `Local` into a long-lived consumer loop",
    "W3C propagation uses `extractSpanContext`/`injectSpanContext` and `localFromHeaders`/`headersFromLocal`",
    "`messaging.destination.template` for patterned or variable subjects",
    "`messaging.destination.name` only for low-cardinality configured literals",
    "Never record raw identifiers outside that policy, payloads, credentials or unbounded error text",
    "Leave status unset on success",
    "record `Status.error` with a bounded short message, a bounded exception type and `error.type` via `Conventions.errorType`",
    "`Tracer.inert`/`Span.inert`/`Logger.noop`/`Meter.inert`",
    "invalid non-recording span"
  ]
  let readmePhrases := [
    "depends only on `leanin-otel-api` and emits directly through `Otel.Tracer`, `Otel.Span` and `Otel.LeanIn`",
    "does not require `Otel.Observer`"
  ] ++ pointerCommonPhrases
  let docsPhrases := [
    "depends only on `leanin-otel-api` and emits directly through `Otel.Tracer`, `Otel.Span` and `Otel.LeanIn`",
    "`Otel.Observer` is the HTTP protocol-adapter handle and is not required"
  ] ++ pointerCommonPhrases

  let readmeSub? := docSection? readmeContent "### Non-HTTP messaging adapters"
  let readmeSub := docNormalize (readmeSub?.getD "")
  check h "DOC1 README.md Non-HTTP messaging adapters subsection exists and nonempty"
    (readmeSub?.isSome && !readmeSub.isEmpty)
  check h "DOC1 README.md wiring subsections ordered consecutively"
    (docH3Order readmeContent "## Installation and consumer wiring"
      ["### API-only consumers", "### Non-HTTP messaging adapters",
       "### Console/file-only final applications"])
  docNormPhrase h "DOC1 README.md subsection link packages/api/README.md"
    readmeSub expectedReadmeLink
  docPhraseList h "DOC1 README.md subsection" readmeSub readmePhrases

  let docsSub? := docSection? docsContent
    "### Non-HTTP messaging adapters (API-only libraries)"
  let docsSub := docNormalize (docsSub?.getD "")
  check h "DOC1 docs/packages.md messaging subsection exists and nonempty"
    (docsSub?.isSome && !docsSub.isEmpty)
  check h "DOC1 docs/packages.md messaging subsection stops at next level-3 heading"
    (match docsSub? with
     | some sec =>
         docHeadings sec 3 ==
           ["### Non-HTTP messaging adapters (API-only libraries)"]
     | none => false)
  check h "DOC1 docs/packages.md wiring subsections ordered consecutively"
    (docH3Order docsContent "## Application wiring"
      ["### API-only consumer",
       "### Non-HTTP messaging adapters (API-only libraries)",
       "### Console/file-only final applications"])
  docNormPhrase h "DOC1 docs/packages.md subsection link packages/api/README.md"
    docsSub expectedDocsLink
  docPhraseList h "DOC1 docs/packages.md subsection" docsSub docsPhrases

def checkMessaging (h : Harness) : IO Unit := do
  checkMess1 h
  checkMess2 h
  checkMess3 h
  checkMess4 h

end OtelTest
