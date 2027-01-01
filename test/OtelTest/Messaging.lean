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

private def msgTrim (s : String) : String :=
  (s.trimAscii).toString

private def msgReadOrEmpty (path : System.FilePath) : IO String := do
  if ← System.FilePath.pathExists path then
    IO.FS.readFile path
  else
    pure ""

private def msgWords (s : String) : List String :=
  ((s.splitOn " ").flatMap (fun w => w.splitOn "\t")).map msgTrim |>.filter
    (fun w => !w.isEmpty)

private def msgImportTarget? (line : String) : Option String :=
  match msgWords line with
  | "import" :: m :: _ => some m
  | "public" :: "import" :: m :: _ => some m
  | "private" :: "import" :: m :: _ => some m
  | "meta" :: "import" :: m :: _ => some m
  | "public" :: "meta" :: "import" :: m :: _ => some m
  | _ => none

private def msgLineImports (content : String) : List String :=
  (content.splitOn "\n").flatMap fun line =>
    match msgImportTarget? line with
    | none => []
    | some m => [m]

private def msgIsForbiddenConsumerImport (m : String) : Bool :=
  m == "Otel.Install" || m == "Otel.Export" || m.startsWith "Otel.Export." ||
    m == "Otel.Observer" || m == "Otel.Config" || m == "Otel.Resource" ||
    m == "Otel.Otlp" || m == "Otel.Json" || m == "Otel.Testing" ||
    m == "Lean" || m.startsWith "Lean." ||
    m == "LeanIn" || m.startsWith "LeanIn."

private inductive MsgScanState where
  | normal
  | line
  | block (depth : Nat)
  | str

private partial def msgStripGo (state : MsgScanState) : List Char → List Char
  | [] => []
  | c :: rest =>
      match state with
      | .normal =>
          match c, rest with
          | '"', _ => msgStripGo .str rest
          | '-', '-' :: rest' => msgStripGo .line rest'
          | '/', '-' :: rest' => msgStripGo (.block 1) rest'
          | _, _ => c :: msgStripGo .normal rest
      | .line =>
          if c == '\n' then
            '\n' :: msgStripGo .normal rest
          else
            msgStripGo .line rest
      | .block depth =>
          match c, rest with
          | '/', '-' :: rest' => msgStripGo (.block (depth + 1)) rest'
          | '-', '/' :: rest' =>
              if depth <= 1 then msgStripGo .normal rest'
              else msgStripGo (.block (depth - 1)) rest'
          | _, _ => msgStripGo (.block depth) rest
      | .str =>
          if c == '\\' then
            match rest with
            | [] => []
            | _ :: rest' => msgStripGo .str rest'
          else if c == '"' then
            msgStripGo .normal rest
          else
            msgStripGo .str rest

private def msgStripCommentsAndStrings (s : String) : String :=
  String.ofList (msgStripGo .normal s.toList)

private def msgIsIdentifierChar (c : Char) : Bool :=
  c.isAlphanum || c == '_'

private partial def msgTokenizeGo (current : List Char) : List Char → List String
  | [] =>
      if current.isEmpty then [] else [String.ofList current.reverse]
  | c :: rest =>
      if msgIsIdentifierChar c then
        msgTokenizeGo (c :: current) rest
      else
        if current.isEmpty then
          msgTokenizeGo [] rest
        else
          (String.ofList current.reverse) :: msgTokenizeGo [] rest

private def msgCodeTokens (content : String) : List String :=
  msgTokenizeGo [] ((msgStripCommentsAndStrings content).toList)

private def msgHasCodeToken (content token : String) : Bool :=
  (msgCodeTokens content).contains token

private def msgFlaggedTokens (tokens : List String) (content : String) :
    List String :=
  tokens.filter (fun t => content.contains t)

private def msgStripQuotes (s : String) : String :=
  let t := msgTrim s
  if t.length >= 2 && t.startsWith "\"" && t.endsWith "\"" then
    match t.splitOn "\"" with
    | _ :: v :: _ => msgTrim v
    | _ => t
  else t

private def msgHeaderName (t : String) : String :=
  match (t.splitOn "[").getLast? with
  | none => t
  | some s =>
      match s.splitOn "]" with
      | n :: _ => msgTrim n
      | [] => msgTrim s

private def msgParseTomlGo (lines : List String)
    (current : Option (String × List (String × String)))
    (done : List (String × List (String × String))) :
    List (String × List (String × String)) :=
  match lines with
  | [] =>
      match current with
      | none => done.reverse
      | some cur => (cur :: done).reverse
  | line :: rest =>
      let t := msgTrim line
      if t.isEmpty || t.startsWith "#" then
        msgParseTomlGo rest current done
      else if t.startsWith "[" && t.endsWith "]" then
        let name := msgHeaderName t
        let done' := match current with
          | none => done
          | some cur => cur :: done
        msgParseTomlGo rest (some (name, [])) done'
      else
        match t.splitOn "=" with
        | key :: restVal =>
            let key' := msgTrim key
            let val' := msgStripQuotes (String.intercalate "=" restVal)
            let current' := match current with
              | none => some ("", [(key', val')])
              | some (sec, kvs) => some (sec, kvs ++ [(key', val')])
            msgParseTomlGo rest current' done
        | [] => msgParseTomlGo rest current done

private def msgParseToml (content : String) :
    List (String × List (String × String)) :=
  msgParseTomlGo (content.splitOn "\n") none []

private def msgTomlLookup (sections : List (String × List (String × String)))
    (sec key : String) : Option String :=
  sections.findSome? fun p =>
    if p.1 == sec then
      (p.2.find? (fun kv => kv.1 == key)).map (fun kv => kv.2)
    else
      none

private def msgTomlBlocks (sections : List (String × List (String × String)))
    (sec : String) : List (List (String × String)) :=
  (sections.filter (fun p => p.1 == sec)).map (fun p => p.2)

private def msgBlockLookup (block : List (String × String)) (key : String) :
    Option String :=
  (block.find? (fun kv => kv.1 == key)).map (fun kv => kv.2)

private def msgGetObj? (j : Lean.Json) (k : String) : Option Lean.Json :=
  match j.getObjVal? k with
  | .ok v => some v
  | .error _ => none

private def msgGetStr? (j : Lean.Json) (k : String) : Option String :=
  match msgGetObj? j k with
  | none => none
  | some v =>
      match v.getStr? with
      | .ok s => some s
      | .error _ => none

private def msgGetBool? (j : Lean.Json) (k : String) : Option Bool :=
  match msgGetObj? j k with
  | none => none
  | some v =>
      match v with
      | Lean.Json.bool b => some b
      | _ => none

private def msgGetPackages? (j : Lean.Json) : Option (List Lean.Json) :=
  match msgGetObj? j "packages" with
  | none => none
  | some v =>
      match v.getArr? with
      | .ok arr => some arr.toList
      | .error _ => none

private def msgManifestPkgNames (content : String) : Option (List String) :=
  match Lean.Json.parse content with
  | .error _ => none
  | .ok j =>
      match msgGetPackages? j with
      | none => none
      | some pkgs => some (pkgs.filterMap (fun p => msgGetStr? p "name"))

private def msgManifestNamesAreThree (content : String) : Bool :=
  match msgManifestPkgNames content with
  | none => false
  | some ns =>
      ns.length == 3 && ns.contains "«leanin-otel-api»" &&
        ns.contains "leanin" && ns.contains "«leanin-core»"

private def msgManifestLeaninRevMatches (content rev : String) : Bool :=
  match Lean.Json.parse content with
  | .error _ => false
  | .ok j =>
      match msgGetPackages? j with
      | none => false
      | some pkgs =>
          match pkgs.find? (fun p => msgGetStr? p "name" == some "leanin") with
          | none => false
          | some p => msgGetStr? p "rev" == some rev

private def msgManifestInheritedMatches (content : String) : Bool :=
  match Lean.Json.parse content with
  | .error _ => false
  | .ok j =>
      match msgGetPackages? j with
      | none => false
      | some pkgs =>
          let api :=
            pkgs.find? (fun p => msgGetStr? p "name" == some "«leanin-otel-api»")
          let leanin :=
            pkgs.find? (fun p => msgGetStr? p "name" == some "leanin")
          let core :=
            pkgs.find? (fun p => msgGetStr? p "name" == some "«leanin-core»")
          match api, leanin, core with
          | some a, some l, some c =>
              msgGetBool? a "inherited" == some false &&
                msgGetBool? l "inherited" == some true &&
                msgGetBool? c "inherited" == some true
          | _, _, _ => false

private def checkMess5 (h : Harness) : IO Unit := do
  let root ← repoRoot
  let consumerPath := root / "test" / "api-consumer" / "Consumer.lean"
  let lakefilePath := root / "test" / "api-consumer" / "lakefile.toml"
  let manifestPath := root / "test" / "api-consumer" / "lake-manifest.json"
  let consumerContent ← msgReadOrEmpty consumerPath
  let lakefileContent ← msgReadOrEmpty lakefilePath
  let manifestContent ← msgReadOrEmpty manifestPath
  let absentProbePath := root / "test" / "api-consumer" / "MSG2-absent-probe.lean"
  let absentProbeContent ← msgReadOrEmpty absentProbePath

  check h "MSG2 Consumer.lean exists and is nonempty"
    ((← System.FilePath.pathExists consumerPath) && !consumerContent.isEmpty)
  check h "MSG2 lakefile.toml exists and is nonempty"
    ((← System.FilePath.pathExists lakefilePath) && !lakefileContent.isEmpty)
  check h "MSG2 lake-manifest.json exists and is nonempty"
    ((← System.FilePath.pathExists manifestPath) && !manifestContent.isEmpty)
  check h "MSG2 control guarded reader returns nonempty real Consumer.lean"
    (!consumerContent.isEmpty)
  check h "MSG2 control guarded reader returns empty for absent probe"
    absentProbeContent.isEmpty
  check h "MSG2 control existence check reports false for absent probe"
    (!(← System.FilePath.pathExists absentProbePath))

  let imports := msgLineImports consumerContent
  checkEq h "MSG2 Consumer.lean import lines are exactly [Otel]"
    imports ["Otel"]
  let forbiddenImports := imports.filter msgIsForbiddenConsumerImport
  check h "MSG2 Consumer.lean imports no forbidden API module"
    forbiddenImports.isEmpty (String.intercalate ", " forbiddenImports)
  let synthOtelImports := msgLineImports "import Otel"
  check h "MSG2 control import parser accepts synthetic import Otel"
    (synthOtelImports == ["Otel"] &&
      (synthOtelImports.filter msgIsForbiddenConsumerImport).isEmpty)
  for (label, line, target) in [
    ("Otel.Observer", "import Otel.Observer", "Otel.Observer"),
    ("Otel.Export", "import Otel.Export", "Otel.Export"),
    ("LeanIn", "import LeanIn", "LeanIn"),
    ("Lean.Data.Json", "import Lean.Data.Json", "Lean.Data.Json")
  ] do
    let synthImports := msgLineImports line
    check h s!"MSG2 control import boundary rejects synthetic import {label}"
      (synthImports == [target] &&
        !(synthImports.filter msgIsForbiddenConsumerImport).isEmpty)

  let requiredTokens : List String := [
    "Otel.Conventions.messagingSystemName",
    "messagingOperationType",
    "messagingOperationName",
    "messagingDestinationTemplate",
    "messagingConsumerGroupName",
    "messagingDestinationSubscriptionName",
    "errorType",
    "Otel.LeanIn.localFromHeaders",
    "Otel.LeanIn.spanContextOfLocal",
    "Otel.LeanIn.headersFromLocal",
    ".consumer",
    "Otel.Tracer.inert",
    "Otel.Span.inert",
    "setStatus",
    "recordException",
    "messagingDeliveryAttributes",
    "startDeliverySpan",
    "recordDeliveryError",
    "deliveryAttributesBound"
  ]
  let missing := requiredTokens.filter (fun tok => !(consumerContent.contains tok))
  check h "MSG2 Consumer.lean exercises the messaging contract"
    (missing == []) (String.intercalate ", " missing)

  check h "MSG2 control token detector finds base Consumer.lean token"
    (consumerContent.contains "Otel.LeanIn.extractSpanContext")
  check h "MSG2 control token detector accepts synthetic present token"
    ("alpha beta".contains "beta")
  check h "MSG2 control token detector rejects synthetic absent token"
    (!(consumerContent.contains "Otel.Conventions.messagingAbsentProbeToken"))
  check h "MSG2 control token detector rejects synthetic absent substring"
    (!("alpha beta".contains "gamma"))

  let forbiddenApiTokens : List String := [
    "Otel.Install", "Otel.Export", "Otel.Observer", "Otel.Config",
    "Otel.Resource", "Otel.Otlp", "Otel.Json", "Otel.Testing"
  ]
  let forbiddenUsage := msgFlaggedTokens forbiddenApiTokens consumerContent
  check h "MSG2 Consumer.lean avoids forbidden API usage"
    forbiddenUsage.isEmpty (String.intercalate ", " forbiddenUsage)
  check h "MSG2 control forbidden usage detector flags synthetic Otel.Observer"
    (!(msgFlaggedTokens forbiddenApiTokens "import Otel.Observer").isEmpty)
  check h "MSG2 control forbidden usage detector flags synthetic Otel.Install.start"
    (!(msgFlaggedTokens forbiddenApiTokens "Otel.Install.start").isEmpty)
  check h "MSG2 control forbidden usage detector accepts Otel.LeanIn.injectSpanContext"
    ((msgFlaggedTokens forbiddenApiTokens "Otel.LeanIn.injectSpanContext").isEmpty)
  check h "MSG2 control forbidden usage detector accepts Otel.Span.inert"
    ((msgFlaggedTokens forbiddenApiTokens "Otel.Span.inert").isEmpty)

  check h "MSG2 Consumer.lean avoids deprecated messagingSystem emission"
    (!(msgHasCodeToken consumerContent "messagingSystem"))
  check h "MSG2 Consumer.lean avoids deprecated messagingOperation emission"
    (!(msgHasCodeToken consumerContent "messagingOperation"))
  check h "MSG2 control deprecated emission detector flags synthetic bare messagingSystem"
    (msgHasCodeToken "Otel.Conventions.messagingSystem" "messagingSystem")
  let synthDocComment :=
    "/-- deprecated messagingSystem alias; use messagingSystemName -/\ndef x := Otel.Conventions.messagingSystemName"
  check h "MSG2 control deprecated emission detector strips comments and ignores prefixes"
    (!(msgHasCodeToken synthDocComment "messagingSystem") &&
      !(msgHasCodeToken synthDocComment "messagingOperation"))
  let synthPrefixTokens :=
    "Otel.Conventions.messagingSystemName Otel.Conventions.messagingOperationType Otel.Conventions.messagingOperationName"
  check h "MSG2 control deprecated emission detector ignores prefix identifiers"
    (!(msgHasCodeToken synthPrefixTokens "messagingSystem") &&
      !(msgHasCodeToken synthPrefixTokens "messagingOperation"))

  let lakefileSections := msgParseToml lakefileContent
  let requires := msgTomlBlocks lakefileSections "require"
  checkEq h "MSG2 lakefile.toml declares exactly one [[require]] block"
    requires.length 1
  let reqNames := requires.filterMap (fun b => msgBlockLookup b "name")
  checkEq h "MSG2 lakefile.toml requirement names are [leanin-otel-api]"
    reqNames ["leanin-otel-api"]
  match requires with
  | [req] =>
      checkEq h "MSG2 lakefile.toml requirement path is ../../packages/api"
        (msgBlockLookup req "path") (some "../../packages/api")
  | _ =>
      check h "MSG2 lakefile.toml requirement path is ../../packages/api" false
        s!"requires: {reprStr requires}"
  checkEq h "MSG2 lakefile.toml warningAsError is true"
    (msgTomlLookup lakefileSections "leanOptions" "warningAsError") (some "true")
  checkEq h "MSG2 lakefile.toml precompileImports is true"
    (msgTomlLookup lakefileSections "" "precompileImports") (some "true")
  checkEq h "MSG2 lakefile.toml packagesDir pin"
    (msgTomlLookup lakefileSections "" "packagesDir")
    (some "../../packages/api/.lake/packages")
  let libNames := (msgTomlBlocks lakefileSections "lean_lib").filterMap
    (fun b => msgBlockLookup b "name")
  check h "MSG2 lakefile.toml declares the Consumer lean_lib"
    (libNames.contains "Consumer") (reprStr libNames)
  check h "MSG2 control real lakefile.toml parser finds baseline pins"
    (requires.length == 1 && reqNames == ["leanin-otel-api"] &&
      msgTomlLookup lakefileSections "leanOptions" "warningAsError" == some "true" &&
      msgTomlLookup lakefileSections "" "precompileImports" == some "true" &&
      msgTomlLookup lakefileSections "" "packagesDir" ==
        some "../../packages/api/.lake/packages" &&
      libNames.contains "Consumer")

  let synthTwoRequires :=
    "[[require]]\nname = \"leanin-otel-api\"\n\n[[require]]\nname = \"other\"\n"
  let synthTwoReqBlocks := msgTomlBlocks (msgParseToml synthTwoRequires) "require"
  check h "MSG2 control TOML parser rejects two require blocks"
    (synthTwoReqBlocks.length != 1)
  let synthWarnFalse := "[leanOptions]\nwarningAsError = false\n"
  check h "MSG2 control TOML parser rejects warningAsError false"
    (msgTomlLookup (msgParseToml synthWarnFalse) "leanOptions" "warningAsError" !=
      some "true")
  let synthMissingWarn := "name = \"otelApiConsumer\"\n"
  check h "MSG2 control TOML lookup returns none for missing warningAsError"
    ((msgTomlLookup (msgParseToml synthMissingWarn) "leanOptions"
      "warningAsError").isNone)

  match Lean.Json.parse manifestContent with
  | .error err =>
      check h "MSG2 manifest parses as JSON" false err
  | .ok j =>
      check h "MSG2 manifest parses as JSON" true
      checkEq h "MSG2 manifest top-level name" (msgGetStr? j "name")
        (some "otelApiConsumer")
      match msgGetPackages? j with
      | none =>
          check h "MSG2 manifest has packages array" false "missing packages array"
      | some pkgs =>
          let names := pkgs.filterMap (fun p => msgGetStr? p "name")
          checkEq h "MSG2 manifest package entries all carry names"
            names.length pkgs.length
          check h "MSG2 manifest packages are exactly leanin-otel-api, leanin and leanin-core"
            (pkgs.length == 3 && names.contains "«leanin-otel-api»" &&
              names.contains "leanin" && names.contains "«leanin-core»")
            (reprStr names)
          check h "MSG2 manifest omits root, exporter, grpc and sc-http packages"
            (!(names.any (fun n =>
              n == "«leanin-otel»" || n == "leanin-otel" ||
                n == "sc-http-lean" || n == "leanin-grpc" ||
                n.contains "export"))) (reprStr names)
          match pkgs.find? (fun p => msgGetStr? p "name" == some "«leanin-otel-api»") with
          | none =>
              check h "MSG2 manifest lists leanin-otel-api package" false
                "missing «leanin-otel-api»"
          | some p =>
              checkEq h "MSG2 manifest leanin-otel-api type is path"
                (msgGetStr? p "type") (some "path")
              checkEq h "MSG2 manifest leanin-otel-api dir"
                (msgGetStr? p "dir") (some "../../packages/api")
              checkEq h "MSG2 manifest leanin-otel-api inherited"
                (msgGetBool? p "inherited") (some false)
          match pkgs.find? (fun p => msgGetStr? p "name" == some "leanin") with
          | none =>
              check h "MSG2 manifest lists leanin package" false "missing leanin"
          | some p =>
              checkEq h "MSG2 manifest leanin type is git"
                (msgGetStr? p "type") (some "git")
              checkEq h "MSG2 manifest leanin url"
                (msgGetStr? p "url") (some "https://github.com/scidonia/leanin")
              checkEq h "MSG2 manifest leanin rev"
                (msgGetStr? p "rev")
                (some "02b5feb520ee03e2a33eef7cb38591c84be6e70a")
              checkEq h "MSG2 manifest leanin inherited"
                (msgGetBool? p "inherited") (some true)
          match pkgs.find? (fun p => msgGetStr? p "name" == some "«leanin-core»") with
          | none =>
              check h "MSG2 manifest lists leanin-core package" false
                "missing «leanin-core»"
          | some p =>
              checkEq h "MSG2 manifest leanin-core type is path"
                (msgGetStr? p "type") (some "path")
              checkEq h "MSG2 manifest leanin-core inherited"
                (msgGetBool? p "inherited") (some true)

  let leaninRev := "02b5feb520ee03e2a33eef7cb38591c84be6e70a"
  check h "MSG2 control real manifest parser finds expected packages, leanin rev and inherited flags"
    (msgManifestNamesAreThree manifestContent &&
      msgManifestLeaninRevMatches manifestContent leaninRev &&
      msgManifestInheritedMatches manifestContent)
  let synthTwoPkgs :=
    "{\"name\":\"otelApiConsumer\",\"packages\":[" ++
      "{\"name\":\"«leanin-otel-api»\",\"type\":\"path\",\"dir\":\"../../packages/api\",\"inherited\":false}," ++
      "{\"name\":\"leanin\",\"type\":\"git\",\"url\":\"https://github.com/scidonia/leanin\",\"rev\":\"" ++
      leaninRev ++ "\",\"inherited\":true}]}"
  check h "MSG2 control manifest predicate rejects two packages"
    (!(msgManifestNamesAreThree synthTwoPkgs))
  let synthMissingApi :=
    "{\"name\":\"otelApiConsumer\",\"packages\":[" ++
      "{\"name\":\"leanin\",\"type\":\"git\",\"url\":\"https://github.com/scidonia/leanin\",\"rev\":\"" ++
      leaninRev ++ "\",\"inherited\":true}," ++
      "{\"name\":\"«leanin-core»\",\"type\":\"path\",\"inherited\":true}]}"
  check h "MSG2 control manifest predicate rejects missing leanin-otel-api package"
    (!(msgManifestNamesAreThree synthMissingApi))
  let synthWrongRev :=
    "{\"name\":\"otelApiConsumer\",\"packages\":[" ++
      "{\"name\":\"«leanin-otel-api»\",\"type\":\"path\",\"dir\":\"../../packages/api\",\"inherited\":false}," ++
      "{\"name\":\"leanin\",\"type\":\"git\",\"url\":\"https://github.com/scidonia/leanin\",\"rev\":\"deadbeef\",\"inherited\":true}," ++
      "{\"name\":\"«leanin-core»\",\"type\":\"path\",\"inherited\":true}]}"
  check h "MSG2 control manifest predicate rejects wrong leanin rev"
    (!(msgManifestLeaninRevMatches synthWrongRev leaninRev))
  let synthWrongInherited :=
    "{\"name\":\"otelApiConsumer\",\"packages\":[" ++
      "{\"name\":\"«leanin-otel-api»\",\"type\":\"path\",\"dir\":\"../../packages/api\",\"inherited\":true}," ++
      "{\"name\":\"leanin\",\"type\":\"git\",\"url\":\"https://github.com/scidonia/leanin\",\"rev\":\"" ++
      leaninRev ++ "\",\"inherited\":true}," ++
      "{\"name\":\"«leanin-core»\",\"type\":\"path\",\"inherited\":true}]}"
  check h "MSG2 control manifest predicate rejects wrong inherited flags"
    (!(msgManifestInheritedMatches synthWrongInherited))
  let synthNoPackages := "{\"name\":\"otelApiConsumer\"}"
  check h "MSG2 control manifest predicate rejects missing packages array"
    (match Lean.Json.parse synthNoPackages with
     | .error _ => true
     | .ok j => (msgGetPackages? j).isNone)
  check h "MSG2 control malformed synthetic JSON parses to error"
    (match Lean.Json.parse "{not json" with
     | .error _ => true
     | .ok _ => false)

def checkMessaging (h : Harness) : IO Unit := do
  checkMess1 h
  checkMess2 h
  checkMess3 h
  checkMess4 h
  checkMess5 h

end OtelTest
