module

public import Otel.Data
public import Otel.Clock
public import Otel.Queue
import Std.Sync
import Std.Time

/-!
A bounded export queue and the exporter seam shared by telemetry signals.

Each queue holds at most `capacity` pending records. Enqueueing never waits on an in-flight
export or on the exporter: when the pending queue is full, the newest record is dropped and
`overflowDrops` is incremented; once shutdown begins, new records are rejected and
`shutdownDrops` is incremented.

A nonzero `ExportQueueConfig.exportTimeoutMillis` bounds each exporter attempt; a timed-out
attempt is abandoned, reported as a structured `ExportError` with `details = "timeout"`, and
settled as a failed batch so the queue stays usable and flush/shutdown do not hang. A zero
timeout disables the deadline.
-/

public section

namespace Otel

/-- The telemetry signal carried by a queue or export failure. -/
inductive Signal where
  | traces
  | logs
  | metrics
  deriving Repr, BEq, DecidableEq, Inhabited

/-- A structured export error carrying the operation and diagnostic detail. -/
structure ExportError where
  operation : String := "export"
  message : String := ""
  details : String := ""
  status : Option Nat := none
  deriving Repr, BEq, Inhabited

/-- An export failure paired with the signal whose queue produced it. -/
structure ExportFailure where
  signal : Signal
  error : ExportError
  deriving Repr, BEq, Inhabited

/-- Receives export failures from background workers. -/
abbrev ErrorReporter := ExportFailure → IO Unit

private def signalLabel : Signal → String
  | .traces => "traces"
  | .logs => "logs"
  | .metrics => "metrics"

/-- Write one diagnostic line about an export failure to standard error. -/
def defaultErrorReporter : ErrorReporter := fun failure => do
  try
    let status :=
      match failure.error.status with
      | some code => s!" status={code}"
      | none => ""
    IO.eprintln
      s!"otel export failure signal={signalLabel failure.signal} \
        operation={failure.error.operation} message={failure.error.message} \
        details={failure.error.details}{status}"
  catch _ =>
    pure ()

/-- Convert an IO exception into an `ExportError` carrying its text as details. -/
def ExportError.ofException (operation : String) (err : IO.Error) : ExportError :=
  { operation := operation
    message := err.toString
    details := toString err }

/-- A signal-specific exporter that writes a batch of records. -/
structure Exporter (α : Type) where
  name : String := "exporter"
  «export» : List α → IO (Except ExportError Unit)

abbrev SpanExporter := Exporter SpanData
abbrev LogExporter := Exporter LogRecord
abbrev MetricExporter := Exporter MetricData

/-- An exporter that accepts every batch and discards it. -/
def Exporter.noop {α : Type} (name : String := "noop") : Exporter α :=
  { name := name
    «export» := fun _ => pure (Except.ok ()) }

/-- Configuration for a bounded per-signal export queue. -/
structure ExportQueueConfig where
  capacity : Nat := 2048
  batchSize : Nat := 512
  batchDelayMillis : Nat := 5000
  /-- Maximum duration in milliseconds for one exporter attempt; `0` disables the deadline. -/
  exportTimeoutMillis : Nat := 0
  deriving Repr, BEq, Inhabited

private structure QueueState (α : Type) where
  queue : Std.Queue α := Std.Queue.empty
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
  workerStops : Nat := 0
  timerActive : Bool := false
  timerDeadline : Nat := 0
  timerGen : Nat := 0

private inductive WorkerStep (α : Type) where
  | wait
  | sleep (gen : Nat)
  | export (batch : List α)
  | finish

private def takeBatch {α : Type} (st : QueueState α) (limit : Nat) :
    List α × QueueState α :=
  let (batch, rest) := Id.run do
    let mut q := st.queue
    let mut acc : List α := []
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

private def settleBatch {α : Type} (state : Std.Mutex (QueueState α))
    (cond : Std.Condvar) (batchLen : Nat) (ok : Bool) : IO Unit := do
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

private def reportFailure (reporter : ErrorReporter) (failure : ExportFailure) : IO Unit := do
  try
    reporter failure
  catch _ =>
    pure ()

namespace Export

/-- Run an attempt bounded by a monotonic-clock deadline.

`timeoutMillis = 0` runs `act` directly on the calling thread and disables the deadline. A
positive timeout runs `act` on a dedicated task, polls `IO.hasFinished` and `clock.monoNanos`
at 1 ms cadence, and abandons the task with a structured timeout `ExportError` once the
deadline passes. Exceptions raised by `act` become `ExportError.ofException operation`; when
the task finishes with its own `ExportError`, that error is returned unchanged. -/
def withDeadline {α : Type} (timeoutMillis : Nat) (clock : Clock)
    (operation : String) (timeoutMessage : String) (act : IO α) :
    IO (Except ExportError α) := do
  if timeoutMillis == 0 then
    try
      pure (Except.ok (← act))
    catch e =>
      pure (Except.error (ExportError.ofException operation e))
  else
    let start ← clock.monoNanos
    let deadline := start + timeoutMillis * 1_000_000
    let task : Task (Except IO.Error α) ← IO.asTask act Task.Priority.dedicated
    let mut outcome : Option (Except IO.Error α) := none
    let mut timedOut := false
    while !timedOut && outcome.isNone do
      if ← IO.hasFinished task then
        outcome := some task.get
      else
        let now ← clock.monoNanos
        if now >= deadline then
          timedOut := true
        else
          IO.sleep 1
    match outcome with
    | some (Except.ok value) => pure (Except.ok value)
    | some (Except.error err) => pure (Except.error (ExportError.ofException operation err))
    | none =>
        pure (Except.error
          { operation := operation
            message := timeoutMessage
            details := "timeout"
            status := none })

end Export

private partial def workerLoop {α : Type} (signal : Signal) (exporter : Exporter α)
    (batchSize : Nat) (batchDelayMillis : Nat) (exportTimeoutMillis : Nat)
    (reporter : ErrorReporter) (clock : Clock)
    (state : Std.Mutex (QueueState α)) (cond : Std.Condvar) : IO Unit := do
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
            workerStops := st.workerStops + 1
            timerActive := false
            timerGen := st.timerGen + 1 }
          pure (WorkerStep.finish : WorkerStep α)
        else
          cond.wait state.mutex
          pure (WorkerStep.wait : WorkerStep α)
      else
        let full := st.pending >= batchSize
        let immediate := batchDelayMillis == 0 || st.flushPending || st.shutdownRequested
        if full || immediate then
          let (batch, st') := takeBatch st batchSize
          set { st' with timerActive := false, timerGen := st'.timerGen + 1 }
          pure (WorkerStep.export batch : WorkerStep α)
        else
          let now ← clock.monoNanos
          if st.timerActive && now >= st.timerDeadline then
            let (batch, st') := takeBatch st batchSize
            set { st' with timerActive := false, timerGen := st'.timerGen + 1 }
            pure (WorkerStep.export batch : WorkerStep α)
          else if !st.timerActive then
            let deadline := now + delayNanos
            let gen := st.timerGen + 1
            set { st with timerActive := true, timerDeadline := deadline, timerGen := gen }
            pure (WorkerStep.sleep gen : WorkerStep α)
          else
            cond.wait state.mutex
            pure (WorkerStep.wait : WorkerStep α)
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
        let timeoutMessage := s!"export timed out after {exportTimeoutMillis} ms"
        let attempt : IO (Except ExportError Unit) := exporter.export batch
        let result ← Export.withDeadline exportTimeoutMillis clock "export" timeoutMessage attempt
        match result with
        | .ok (.ok ()) =>
            settleBatch state cond batch.length true
        | .ok (.error err) =>
            reportFailure reporter { signal := signal, error := err }
            settleBatch state cond batch.length false
        | .error err =>
            reportFailure reporter { signal := signal, error := err }
            settleBatch state cond batch.length false

/-- Create a bounded queue with one dedicated background export worker. -/
def ExportQueue.create {α : Type} (signal : Signal) (exporter : Exporter α)
    (config : ExportQueueConfig := {}) (reporter : ErrorReporter := defaultErrorReporter)
    (clock : Clock := Clock.system) : IO (ExportQueue α) := do
  let batchSize := max config.batchSize 1
  let capacity := config.capacity
  let state ← Std.Mutex.new ({} : QueueState α)
  let cond ← Std.Condvar.new
  let _ ← IO.asTask
    (workerLoop signal exporter batchSize config.batchDelayMillis config.exportTimeoutMillis
      reporter clock state cond)
    Task.Priority.dedicated
  pure {
    enqueue := fun record => do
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
      pure accepted
    flush := do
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
    shutdown := do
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
    stats := do
      state.atomically do
        let st ← get
        pure {
          accepted := st.accepted
          exportedRecords := st.exportedRecords
          failedRecords := st.failedRecords
          failedBatches := st.failedBatches
          overflowDrops := st.overflowDrops
          shutdownDrops := st.shutdownDrops
          pendingRecords := st.pending
          inFlightRecords := st.inFlightRecords
          flushPending := st.flushPending
          shutdownRequested := st.shutdownRequested
          stopped := st.stopped
          workerStops := st.workerStops }
  }

end Otel
