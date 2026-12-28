module

public import Otel.Value
public import Otel.TraceContext
public import Otel.Clock
public import Otel.Data
public import Otel.Conventions
public import Otel.Export
import Std.Sync

/-!
Span handles with mutex-protected recording state and idempotent completion.

A `Span` exposes only its read-only `context` and `isRecording` observations plus the recording
operations. Mutable recording state lives behind a `Std.Mutex` captured by the operation
closures and created only by `Span.start` for a recording span; non-recording and inert
handles capture no state and perform no I/O.
-/

public section

namespace Otel

private structure SpanState where
  name : String
  attributes : Attributes := []
  events : List Event := []
  links : List Link := []
  status : Status := {}
  ended : Bool := false

/-- A span handle: read-only context/recording observations and recording operations. -/
structure Span where
  /-- The span's context; invalid for an inert handle and valid for an active handle. -/
  context : SpanContext
  /-- Whether the span was created recording on an active provider. -/
  isRecording : Bool
  /-- Append one attribute while recording and not ended; duplicates are preserved. -/
  recordAttribute : String → Value → IO Unit
  /-- Append attributes in order while recording and not ended; duplicates are preserved. -/
  recordAttributes : Attributes → IO Unit
  /-- Record a timestamped event while recording and not ended. -/
  recordEvent : String → Attributes → IO Unit
  /-- Link to another context while recording and not ended; invalid contexts are ignored. -/
  recordLink : SpanContext → Attributes → IO Unit
  /-- Replace the span name while recording and not ended. -/
  updateName : String → IO Unit
  /-- Replace the span status while recording and not ended. -/
  setStatus : Status → IO Unit
  /-- Record an exception event from type, message, stacktrace and extra attributes. -/
  recordException : String → String → String → Attributes → IO Unit
  /-- End the span once, offering one `SpanData` to the export queue when recording. -/
  endSpan : IO Unit

/-- Inputs for starting a span handle. -/
structure SpanStart where
  context : SpanContext
  name : String
  startUnixNano : Nat
  parentSpanId : Option SpanId := none
  kind : SpanKind := .internal
  attributes : Attributes := []
  links : List Link := []
  recording : Bool := true
  resource : Resource := {}
  scope : Scope := {}
  clock : Clock := Clock.system
  exportQueue : Option (ExportQueue SpanData) := none

private def nonRecordingSpan (ctx : SpanContext) : Span :=
  { context := ctx.withSampled false
    isRecording := false
    recordAttribute := fun _ _ => pure ()
    recordAttributes := fun _ => pure ()
    recordEvent := fun _ _ => pure ()
    recordLink := fun _ _ => pure ()
    updateName := fun _ => pure ()
    setStatus := fun _ => pure ()
    recordException := fun _ _ _ _ => pure ()
    endSpan := pure () }

/-- A cheap no-op span handle with an invalid context. -/
def Span.inert : Span := nonRecordingSpan SpanContext.invalid

/-- Start a span handle; recording spans capture mutex-protected state. -/
def Span.start (s : SpanStart) : IO Span := do
  if !s.recording then
    pure (nonRecordingSpan s.context)
  else
    let state ← Std.Mutex.new
      ({ name := s.name
         attributes := s.attributes
         events := []
         links := s.links
         status := {}
         ended := false } : SpanState)
    let recordAttribute : String → Value → IO Unit := fun key value => do
      state.atomically do
        let st ← get
        if !st.ended then
          set { st with attributes := st.attributes ++ [(key, value)] }
    let recordAttributes : Attributes → IO Unit := fun attrs => do
      if !attrs.isEmpty then
        state.atomically do
          let st ← get
          if !st.ended then
            set { st with attributes := st.attributes ++ attrs }
    let recordEvent : String → Attributes → IO Unit := fun name attrs => do
      let isOpen ← state.atomically do pure !(← get).ended
      if isOpen then
        let timeUnixNano ← s.clock.nowUnixNanos
        state.atomically do
          let st ← get
          if !st.ended then
            set { st with
              events := st.events ++
                [({ name := name
                    timeUnixNano := timeUnixNano
                    attributes := attrs } : Event)] }
    let recordLink : SpanContext → Attributes → IO Unit := fun ctx attrs => do
      if ctx.isValid then
        state.atomically do
          let st ← get
          if !st.ended then
            set { st with
              links := st.links ++
                [({ traceId := ctx.traceId
                    spanId := ctx.spanId
                    flags := ctx.flags
                    traceState := ctx.traceState
                    attributes := attrs } : Link)] }
    let updateName : String → IO Unit := fun name => do
      state.atomically do
        let st ← get
        if !st.ended then
          set { st with name := name }
    let setStatus : Status → IO Unit := fun status => do
      state.atomically do
        let st ← get
        if !st.ended then
          set { st with status := status }
    let recordException : String → String → String → Attributes → IO Unit :=
      fun excType message stacktrace attrs => do
        let isOpen ← state.atomically do pure !(← get).ended
        if isOpen then
          let timeUnixNano ← s.clock.nowUnixNanos
          let eventAttrs : Attributes :=
            [ (Conventions.exceptionType, Value.string excType)
            , (Conventions.exceptionMessage, Value.string message)
            , (Conventions.exceptionStacktrace, Value.string stacktrace) ] ++ attrs
          state.atomically do
            let st ← get
            if !st.ended then
              set { st with
                events := st.events ++
                  [({ name := "exception"
                      timeUnixNano := timeUnixNano
                      attributes := eventAttrs } : Event)] }
    let endSpan : IO Unit := do
      let endUnixNano ← s.clock.nowUnixNanos
      let snapshot? ← state.atomically do
        let st ← get
        if st.ended then
          pure (none : Option (String × Attributes × List Event × List Link × Status))
        else
          set { st with ended := true }
          pure (some (st.name, st.attributes, st.events, st.links, st.status))
      match snapshot? with
      | none => pure ()
      | some (name, attributes, events, links, status) =>
          let data : SpanData :=
            { ctx := s.context
              name := name
              startUnixNano := s.startUnixNano
              endUnixNano := endUnixNano
              parentSpanId := s.parentSpanId
              kind := s.kind
              attributes := attributes
              events := events
              links := links
              status := status
              resource := s.resource
              scope := s.scope }
          match s.exportQueue with
          | none => pure ()
          | some queue =>
              let _ ← queue.enqueue data
              pure ()
    pure
      { context := s.context
        isRecording := true
        recordAttribute := recordAttribute
        recordAttributes := recordAttributes
        recordEvent := recordEvent
        recordLink := recordLink
        updateName := updateName
        setStatus := setStatus
        recordException := recordException
        endSpan := endSpan }

end Otel
