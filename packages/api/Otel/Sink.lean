module

public import Otel.Data
public import Otel.Clock
import Std.Sync
import Std.Time

/-!
The log sink contract: per-sink severity policy, delivery mode, lifecycle, failure reporting and
statistics. A sink erases its own writer behind a `LogRecord → IO Unit` submit closure so the
logger dispatches records without knowing how a sink formats or exports them.
-/

public section

namespace Otel

/-- A sink-level export error carrying the operation and diagnostic detail. -/
structure SinkError where
  operation : String := "export"
  message : String := ""
  details : String := ""
  status : Option Nat := none
  deriving Repr, BEq, Inhabited

/-- Convert an IO exception into a `SinkError` carrying its text as details. -/
def SinkError.ofException (operation : String) (err : IO.Error) : SinkError :=
  { operation := operation
    message := err.toString
    details := toString err }

/-- A sink export failure paired with the sink name that produced it. -/
structure SinkFailure where
  sink : String := ""
  error : SinkError
  deriving Repr, BEq, Inhabited

/-- Receives export failures from sink workers and direct writers. -/
abbrev SinkFailureReporter := SinkFailure → IO Unit

/-- Write one diagnostic line about a sink export failure to standard error. -/
def defaultSinkFailureReporter : SinkFailureReporter := fun failure => do
  try
    let status :=
      match failure.error.status with
      | some code => s!" status={code}"
      | none => ""
    IO.eprintln
      s!"otel log sink failure sink={failure.sink} \
        operation={failure.error.operation} message={failure.error.message} \
        details={failure.error.details}{status}"
  catch _ =>
    pure ()

/-- How a sink accepts records: a bounded background queue or a direct synchronous write. -/
inductive SinkDelivery where
  /-- Queue records on a bounded background worker exporting batches. -/
  | async (capacity : Nat := 2048) (batchSize : Nat := 512) (batchDelayMillis : Nat := 5000)
  /-- Write each record synchronously on the caller's thread. -/
  | direct
  deriving Repr, BEq, Inhabited

/-- A snapshot of a sink's counters and lifecycle flags. -/
structure SinkStats where
  accepted : Nat := 0
  exportedRecords : Nat := 0
  failedRecords : Nat := 0
  failedBatches : Nat := 0
  overflowDrops : Nat := 0
  shutdownDrops : Nat := 0
  pendingRecords : Nat := 0
  inFlightRecords : Nat := 0
  flushPending : Bool := false
  shutdownRequested : Bool := false
  stopped : Bool := false
  deriving Repr, BEq, Inhabited

/-- A log sink handle carrying its policy, delivery, closures and stats accessor. -/
structure LogSink where
  name : String
  enabled : Bool := true
  minSeverityNumber : Nat := 0
  delivery : SinkDelivery := .async
  submit : LogRecord → IO Unit := fun _ => pure ()
  submitSync : LogRecord → IO Unit := fun _ => pure ()
  flush : IO Unit := pure ()
  shutdown : IO Unit := pure ()
  stats : IO SinkStats := pure {}

/-- Whether the sink accepts a record of the given OTel severity number. -/
def LogSink.accepts (sink : LogSink) (severityNumber : Nat) : Bool :=
  sink.enabled && severityNumber >= sink.minSeverityNumber

/-- An inert disabled sink: constructing and calling it perform no work and stats stay zero. -/
def LogSink.disabled (name : String) (minSeverityNumber : Nat := 0) : LogSink :=
  { name := name
    enabled := false
    minSeverityNumber := minSeverityNumber
    delivery := .direct
    submit := fun _ => pure ()
    submitSync := fun _ => pure ()
    flush := pure ()
    shutdown := pure ()
    stats := pure {} }

private structure SinkDirectState where
  accepting : Bool := true
  accepted : Nat := 0
  exportedRecords : Nat := 0
  failedRecords : Nat := 0
  failedBatches : Nat := 0
  shutdownDrops : Nat := 0
  shutdownRequested : Bool := false
  stopped : Bool := false

private structure SinkQueueState where
  queue : Std.Queue LogRecord := Std.Queue.empty
  pending : Nat := 0
  accepted : Nat := 0
  settled : Nat := 0
  exportedRecords : Nat := 0
  failedRecords : Nat := 0
  failedBatches : Nat := 0
  overflowDrops : Nat := 0
  shutdownDrops : Nat := 0
  inFlightRecords : Nat := 0
  flushPending : Bool := false
  flushTarget : Nat := 0
  accepting : Bool := true
  shutdownRequested : Bool := false
  stopped : Bool := false
  timerActive : Bool := false
  timerDeadline : Nat := 0
  timerGen : Nat := 0

private inductive SinkWorkerStep where
  | wait
  | sleep (gen : Nat)
  | export (batch : List LogRecord)
  | finish

private def reportSinkFailure (name : String) (reporter : SinkFailureReporter)
    (error : SinkError) : IO Unit := do
  try
    reporter { sink := name, error := error }
  catch _ =>
    pure ()

private def settleBatch (state : Std.Mutex SinkQueueState) (cond : Std.Condvar)
    (batchLen : Nat) (ok : Bool) : IO Unit := do
  state.atomically do
    let st ← get
    let settled := st.settled + batchLen
    let st :=
      if ok then
        { st with
          exportedRecords := st.exportedRecords + batchLen
          settled := settled
          inFlightRecords := 0 }
      else
        { st with
          failedBatches := st.failedBatches + 1
          failedRecords := st.failedRecords + batchLen
          settled := settled
          inFlightRecords := 0 }
    let st :=
      if st.flushPending && settled >= st.flushTarget then
        { st with flushPending := false }
      else st
    set st
  cond.notifyAll

private def takeBatch (st : SinkQueueState) (limit : Nat) :
    List LogRecord × SinkQueueState :=
  let (batch, rest) := Id.run do
    let mut q := st.queue
    let mut acc : List LogRecord := []
    let mut k := 0
    let mut going := true
    while going && k < limit do
      match Std.Queue.dequeue? q with
      | some (x, q') =>
          acc := x :: acc
          q := q'
          k := k + 1
      | none => going := false
    pure (acc.reverse, q)
  (batch, { st with
    queue := rest
    pending := st.pending - batch.length
    inFlightRecords := batch.length })

private partial def workerLoop (name : String)
    (write : List LogRecord → IO (Except SinkError Unit)) (batchSize : Nat)
    (batchDelayMillis : Nat) (reporter : SinkFailureReporter) (clock : Clock)
    (state : Std.Mutex SinkQueueState) (cond : Std.Condvar) : IO Unit := do
  let delayNanos := batchDelayMillis * 1_000_000
  let mut finished := false
  while !finished do
    let step ← state.atomically do
      let mut st ← get
      if st.flushPending && st.settled >= st.flushTarget && st.inFlightRecords == 0 then
        st := { st with flushPending := false }
        set st
      if Std.Queue.isEmpty st.queue then
        if st.shutdownRequested then
          set { st with
            stopped := true
            timerActive := false
            timerGen := st.timerGen + 1 }
          pure (SinkWorkerStep.finish : SinkWorkerStep)
        else
          cond.wait state.mutex
          pure (SinkWorkerStep.wait : SinkWorkerStep)
      else
        let full := st.pending >= batchSize
        let immediate := batchDelayMillis == 0 || st.flushPending || st.shutdownRequested
        if full || immediate then
          let (batch, st') := takeBatch st batchSize
          set { st' with timerActive := false, timerGen := st'.timerGen + 1 }
          pure (SinkWorkerStep.export batch : SinkWorkerStep)
        else
          let now ← clock.monoNanos
          if st.timerActive && now >= st.timerDeadline then
            let (batch, st') := takeBatch st batchSize
            set { st' with timerActive := false, timerGen := st'.timerGen + 1 }
            pure (SinkWorkerStep.export batch : SinkWorkerStep)
          else if !st.timerActive then
            let deadline := now + delayNanos
            let gen := st.timerGen + 1
            set { st with timerActive := true, timerDeadline := deadline, timerGen := gen }
            pure (SinkWorkerStep.sleep gen : SinkWorkerStep)
          else
            cond.wait state.mutex
            pure (SinkWorkerStep.wait : SinkWorkerStep)
    match step with
    | .wait => pure ()
    | .sleep gen =>
        let task := do
          let mut active := true
          while active do
            let current ← state.atomically do
              let st ← get
              if st.timerActive && st.timerGen == gen then
                pure (some st.timerDeadline)
              else
                pure none
            match current with
            | none => active := false
            | some deadline =>
                let now ← clock.monoNanos
                if now >= deadline then
                  let fired ← state.atomically do
                    let st ← get
                    pure (st.timerActive && st.timerGen == gen && now >= st.timerDeadline)
                  if fired then cond.notifyAll
                  active := false
                else
                  let remainingNs := deadline - now
                  let remainingMs := (remainingNs + 999_999) / 1_000_000
                  let chunk := min remainingMs 10
                  IO.sleep (if chunk == 0 then 1 else chunk).toUInt32
        let _ ← IO.asTask task Task.Priority.dedicated
    | .finish =>
        finished := true
        cond.notifyAll
    | .export batch =>
        let result : Except SinkError Unit ← try
            write batch
          catch e =>
            pure (Except.error (SinkError.ofException "export" e))
        match result with
        | .ok () =>
            settleBatch state cond batch.length true
        | .error err =>
            reportSinkFailure name reporter err
            settleBatch state cond batch.length false

private def enqueueAsync (capacity : Nat) (state : Std.Mutex SinkQueueState)
    (cond : Std.Condvar) (record : LogRecord) : IO Unit := do
  let accepted ← state.atomically do
    let st ← get
    if !st.accepting then
      set { st with shutdownDrops := st.shutdownDrops + 1 }
      pure false
    else if st.pending >= capacity then
      set { st with overflowDrops := st.overflowDrops + 1 }
      pure false
    else
      set { st with
        queue := Std.Queue.enqueue record st.queue
        pending := st.pending + 1
        accepted := st.accepted + 1 }
      pure true
  if accepted then cond.notifyAll

private def flushQueue (state : Std.Mutex SinkQueueState) (cond : Std.Condvar) : IO Unit := do
  let target ← state.atomically do
    pure (← get).accepted
  let mut done := false
  while !done do
    done ← state.atomically do
      let st ← get
      if st.settled >= target && st.inFlightRecords == 0 then
        pure true
      else
        set { st with
          flushPending := true
          flushTarget := max st.flushTarget target }
        pure false
    if !done then
      cond.notifyAll
      state.atomically do
        let st ← get
        if !(st.settled >= target && st.inFlightRecords == 0) then
          cond.wait state.mutex

private def directShutdown (state : Std.Mutex SinkDirectState) : IO Unit := do
  state.atomically do
    let st ← get
    if st.accepting || !st.shutdownRequested then
      set { st with accepting := false, shutdownRequested := true, stopped := true }

private def directSubmit (state : Std.Mutex SinkDirectState) (name : String)
    (write : List LogRecord → IO (Except SinkError Unit))
    (reporter : SinkFailureReporter) (record : LogRecord) : IO Unit := do
  let accepted ← state.atomically do
    let st ← get
    if !st.accepting then
      set { st with shutdownDrops := st.shutdownDrops + 1 }
      pure false
    else
      set { st with accepted := st.accepted + 1 }
      pure true
  if accepted then
    let result : Except SinkError Unit ← try
        write [record]
      catch e =>
        pure (Except.error (SinkError.ofException "export" e))
    match result with
    | .ok () =>
        state.atomically do
          let st ← get
          set { st with exportedRecords := st.exportedRecords + 1 }
    | .error err =>
        reportSinkFailure name reporter err
        state.atomically do
          let st ← get
          set { st with
            failedRecords := st.failedRecords + 1
            failedBatches := st.failedBatches + 1 }
  pure ()

private def shutdownQueue (state : Std.Mutex SinkQueueState) (cond : Std.Condvar)
    (direct : Std.Mutex SinkDirectState) : IO Unit := do
  directShutdown direct
  state.atomically do
    let st ← get
    if st.accepting || !st.shutdownRequested then
      set { st with accepting := false, shutdownRequested := true }
  cond.notifyAll
  let mut done := false
  while !done do
    done ← state.atomically do
      let st ← get
      if st.stopped then
        pure true
      else
        cond.wait state.mutex
        pure false

private def directStats (state : Std.Mutex SinkDirectState) : IO SinkStats := do
  state.atomically do
    let st ← get
    pure {
      accepted := st.accepted
      exportedRecords := st.exportedRecords
      failedRecords := st.failedRecords
      failedBatches := st.failedBatches
      shutdownDrops := st.shutdownDrops
      shutdownRequested := st.shutdownRequested
      stopped := st.stopped }

private def combinedStats (queue : Std.Mutex SinkQueueState)
    (direct : Std.Mutex SinkDirectState) : IO SinkStats := do
  let qs ← queue.atomically do pure (← get)
  let ds ← direct.atomically do pure (← get)
  pure {
    accepted := qs.accepted + ds.accepted
    exportedRecords := qs.exportedRecords + ds.exportedRecords
    failedRecords := qs.failedRecords + ds.failedRecords
    failedBatches := qs.failedBatches + ds.failedBatches
    overflowDrops := qs.overflowDrops
    shutdownDrops := qs.shutdownDrops + ds.shutdownDrops
    pendingRecords := qs.pending
    inFlightRecords := qs.inFlightRecords
    flushPending := qs.flushPending
    shutdownRequested := qs.shutdownRequested || ds.shutdownRequested
    stopped := qs.stopped && ds.stopped }

namespace LogSink

/-- Create a log sink wrapping a batch writer with the given policy, reporter and clock.

An async sink runs one bounded background worker and its `submitSync` flushes queued records
before writing the record directly, so synchronous/fatal delivery is durable and ordered. A
direct sink writes each record on the caller's thread. Writer exceptions and error results are
normalized into `SinkError`, reported through `reporter`, and counted; an explicitly disabled
sink returns `LogSink.disabled` without creating a queue or worker. -/
def create (name : String) (minSeverityNumber : Nat := 0) (enabled : Bool := true)
    (delivery : SinkDelivery := .async)
    (write : List LogRecord → IO (Except SinkError Unit))
    (reporter : SinkFailureReporter := defaultSinkFailureReporter)
    (clock : Clock := Clock.system) : IO LogSink := do
  if !enabled then
    pure (LogSink.disabled name minSeverityNumber)
  else
    match delivery with
    | .async capacity batchSize batchDelayMillis =>
        let batchSize' := max batchSize 1
        let state ← Std.Mutex.new ({} : SinkQueueState)
        let cond ← Std.Condvar.new
        let direct ← Std.Mutex.new ({} : SinkDirectState)
        let _ ← IO.asTask
          (workerLoop name write batchSize' batchDelayMillis reporter clock state cond)
          Task.Priority.dedicated
        pure {
          name := name
          enabled := true
          minSeverityNumber := minSeverityNumber
          delivery := delivery
          submit := fun record => enqueueAsync capacity state cond record
          submitSync := fun record => do
            flushQueue state cond
            directSubmit direct name write reporter record
          flush := flushQueue state cond
          shutdown := shutdownQueue state cond direct
          stats := combinedStats state direct }
    | .direct =>
        let state ← Std.Mutex.new ({} : SinkDirectState)
        let submit := fun record => directSubmit state name write reporter record
        pure {
          name := name
          enabled := true
          minSeverityNumber := minSeverityNumber
          delivery := .direct
          submit := submit
          submitSync := submit
          flush := pure ()
          shutdown := directShutdown state
          stats := directStats state }

end LogSink

end Otel

end
