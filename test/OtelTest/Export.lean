import OtelTest.Foundation
import Otel
import Otel.Export

namespace OtelTest

private def awaitTask {α : Type} (t : Task α) (timeoutMs : Nat := 3000) : IO (Option α) := do
  let mut waited := 0
  while !(← IO.hasFinished t) && waited < timeoutMs do
    IO.sleep 5
    waited := waited + 5
  if ← IO.hasFinished t then
    pure (some t.get)
  else
    pure none

private def runBounded {α : Type} (act : IO α) (timeoutMs : Nat := 3000) :
    IO (Option α) := do
  let t ← IO.asTask act
  match ← awaitTask t timeoutMs with
  | some (Except.ok a) => pure (some a)
  | some (Except.error _) => pure none
  | none => pure none

private def pollBounded (read : IO Bool) (timeoutMs : Nat := 3000) : IO Bool := do
  let maxIters := timeoutMs / 5 + 10
  let mut waited := 0
  let mut iters := 0
  let mut ok ← read
  while !ok && waited < timeoutMs && iters < maxIters do
    IO.sleep 5
    waited := waited + 5
    iters := iters + 1
    ok ← read
  pure ok

private def promiseResolved (p : IO.Promise Unit) (timeoutMs : Nat := 3000) : IO Bool := do
  match ← awaitTask p.result? timeoutMs with
  | some (some ()) => pure true
  | _ => pure false

private def taskSucceeded {α : Type} (r : Option (Except IO.Error α)) : Bool :=
  match r with
  | some (Except.ok _) => true
  | _ => false

private def shutdownBounded (queue : Otel.ExportQueue Nat) : IO Unit := do
  let _ ← runBounded queue.shutdown 3000
  pure ()

private def finishExportQueue (release : IO.Promise Unit)
    (queue : Otel.ExportQueue Nat) : IO Unit := do
  release.resolve ()
  shutdownBounded queue

private def checkBlockedEnqueue (h : Harness) : IO Unit := do
  let started ← IO.Promise.new
  let release ← IO.Promise.new
  let batches ← IO.mkRef ([] : List (List Nat))
  let exporter : Otel.Exporter Nat := {
    name := "blocked"
    «export» := fun batch => do
      batches.modify (· ++ [batch])
      started.resolve ()
      let _ ← IO.wait release.result?
      pure (Except.ok ())
  }
  let queue ← Otel.ExportQueue.create .traces exporter
    { capacity := 8, batchSize := 1, batchDelayMillis := 0 }
  try
    let ok1 ← queue.enqueue 1
    checkEq h "E1 first enqueue accepted" ok1 true
    let startedOk ← promiseResolved started 3000
    check h "E1 worker entered the blocked exporter" startedOk
    if startedOk then
      let e2 ← runBounded (queue.enqueue 2) 3000
      checkEq h "E1 enqueue 2 while exporter is blocked is accepted" e2 (some true)
      let e3 ← runBounded (queue.enqueue 3) 3000
      checkEq h "E1 enqueue 3 while exporter is blocked is accepted" e3 (some true)
      let e4 ← runBounded (queue.enqueue 4) 3000
      checkEq h "E1 enqueue 4 while exporter is blocked is accepted" e4 (some true)
      let e5 ← runBounded (queue.enqueue 5) 3000
      checkEq h "E1 enqueue 5 while exporter is blocked is accepted" e5 (some true)
      let st ← queue.stats
      checkEq h "E1 blocked batch is tracked in flight" st.inFlightRecords 1
      checkEq h "E1 queued records remain pending" st.pendingRecords 4
      checkEq h "E1 accepted count includes every enqueue" st.accepted 5
      checkEq h "E1 no overflow occurred" st.overflowDrops 0
      release.resolve ()
      let flushed ← runBounded queue.flush 3000
      check h "E1 flush completes after release" flushed.isSome
      let stopped ← runBounded queue.shutdown 3000
      check h "E1 shutdown completes after release" stopped.isSome
      checkEq h "E1 exporter received every accepted record in order"
        (← batches.get) [[1], [2], [3], [4], [5]]
  finally
    finishExportQueue release queue

private def checkOverflow (h : Harness) : IO Unit := do
  let started ← IO.Promise.new
  let release ← IO.Promise.new
  let batches ← IO.mkRef ([] : List (List Nat))
  let exporter : Otel.Exporter Nat := {
    name := "overflow-blocked"
    «export» := fun batch => do
      batches.modify (· ++ [batch])
      started.resolve ()
      let _ ← IO.wait release.result?
      pure (Except.ok ())
  }
  let queue ← Otel.ExportQueue.create .traces exporter
    { capacity := 2, batchSize := 1, batchDelayMillis := 0 }
  try
    let ok1 ← queue.enqueue 1
    checkEq h "E2 first record accepted" ok1 true
    let startedOk ← promiseResolved started 3000
    check h "E2 worker entered the blocked exporter" startedOk
    if startedOk then
      let ok2 ← queue.enqueue 2
      let ok3 ← queue.enqueue 3
      let ok4 ← queue.enqueue 4
      let ok5 ← queue.enqueue 5
      checkEq h "E2 record within pending capacity is accepted" ok2 true
      checkEq h "E2 record filling pending capacity is accepted" ok3 true
      checkEq h "E2 record beyond capacity is dropped" ok4 false
      checkEq h "E2 second record beyond capacity is dropped" ok5 false
      let st ← queue.stats
      checkEq h "E2 overflow drops are counted" st.overflowDrops 2
      checkEq h "E2 pending records reflect the queue length" st.pendingRecords 2
      checkEq h "E2 accepted count excludes drops" st.accepted 3
      release.resolve ()
      let flushed ← runBounded queue.flush 3000
      check h "E2 flush completes after release" flushed.isSome
      let stopped ← runBounded queue.shutdown 3000
      check h "E2 shutdown completes after release" stopped.isSome
      let flat := (← batches.get).flatten
      checkEq h "E2 accepted records exported and dropped records absent" flat [1, 2, 3]
      checkEq h "E2 exported record count matches accepted records"
        (← queue.stats).exportedRecords 3
  finally
    finishExportQueue release queue

private def checkConcurrentProducers (h : Harness) : IO Unit := do
  let batches ← IO.mkRef ([] : List (List Nat))
  let exporter : Otel.Exporter Nat := {
    name := "concurrent"
    «export» := fun batch => do
      batches.modify (· ++ [batch])
      pure (Except.ok ())
  }
  let queue ← Otel.ExportQueue.create .traces exporter
    { capacity := 1024, batchSize := 4, batchDelayMillis := 0 }
  try
    let producers ← (List.range 4).mapM fun p =>
      IO.asTask (do
        let mut allOk := true
        for j in List.range 25 do
          if !(← queue.enqueue (p * 25 + j)) then allOk := false
        pure allOk)
    let results ← producers.mapM (fun t => awaitTask t 5000)
    let allProduced := results.all (fun r =>
      match r with
      | some (Except.ok true) => true
      | _ => false)
    check h "E3 every concurrent producer enqueue returns true" allProduced
    let flushed ← runBounded queue.flush 5000
    check h "E3 flush completes after producers join" flushed.isSome
    let stopped ← runBounded queue.shutdown 5000
    check h "E3 shutdown completes after producers join" stopped.isSome
    let st ← queue.stats
    checkEq h "E3 accepted count matches produced records" st.accepted 100
    checkEq h "E3 exported count matches accepted records" st.exportedRecords 100
    checkEq h "E3 no overflow drops" st.overflowDrops 0
    checkEq h "E3 no shutdown drops" st.shutdownDrops 0
    checkEq h "E3 no failed records" st.failedRecords 0
    let bs ← batches.get
    let flat := bs.flatten
    checkEq h "E3 exported record count is 100" flat.length 100
    check h "E3 every exported record is below 100" (flat.all (fun x => x < 100))
    checkEq h "E3 exported records are distinct" flat.eraseDups.length 100
    checkEq h "E3 sorted exported records equal 0..99 once each"
      (flat.mergeSort (fun a b => a ≤ b)) (List.range 100)
    check h "E3 every captured batch respects batchSize"
      (bs.all (fun b => b.length ≤ 4))
  finally
    shutdownBounded queue

private def checkBatchBounds (h : Harness) : IO Unit := do
  let started ← IO.Promise.new
  let release ← IO.Promise.new
  let batches ← IO.mkRef ([] : List (List Nat))
  let exporter : Otel.Exporter Nat := {
    name := "batched"
    «export» := fun batch => do
      batches.modify (· ++ [batch])
      if batch == [1] then
        started.resolve ()
        let _ ← IO.wait release.result?
        pure (Except.ok ())
      else
        pure (Except.ok ())
  }
  let queue ← Otel.ExportQueue.create .metrics exporter
    { capacity := 32, batchSize := 3, batchDelayMillis := 0 }
  try
    let ok1 ← queue.enqueue 1
    checkEq h "E4 first record accepted" ok1 true
    let startedOk ← promiseResolved started 3000
    check h "E4 exporter entered on first batch" startedOk
    if startedOk then
      let mut allAccepted := true
      for i in [2, 3, 4, 5, 6, 7, 8] do
        let res ← runBounded (queue.enqueue i) 3000
        if res != some true then allAccepted := false
      check h "E4 every enqueue while exporter is blocked is accepted" allAccepted
      release.resolve ()
      let flushed ← runBounded queue.flush 3000
      check h "E4 flush completes" flushed.isSome
      let stopped ← runBounded queue.shutdown 3000
      check h "E4 shutdown completes" stopped.isSome
      let bs ← batches.get
      checkEq h "E4 batches respect batchSize and FIFO ordering"
        bs [[1], [2, 3, 4], [5, 6, 7], [8]]
      check h "E4 every batch stays within batchSize"
        (bs.all (fun b => b.length ≤ 3))
      checkEq h "E4 flattened export is 1..8 in FIFO order"
        bs.flatten [1, 2, 3, 4, 5, 6, 7, 8]
      checkEq h "E4 exported record count matches accepted records"
        (← queue.stats).exportedRecords 8
  finally
    finishExportQueue release queue

private def checkPartialDelay (h : Harness) : IO Unit := do
  let batches ← IO.mkRef ([] : List (List Nat))
  let exporter : Otel.Exporter Nat := {
    name := "delayed"
    «export» := fun batch => do
      batches.modify (· ++ [batch])
      pure (Except.ok ())
  }
  let queue ← Otel.ExportQueue.create .traces exporter
    { capacity := 8, batchSize := 4, batchDelayMillis := 20 }
  try
    let ok1 ← queue.enqueue 1
    let ok2 ← queue.enqueue 2
    check h "E5 partial records accepted" (ok1 && ok2)
    let settled ← pollBounded (do
      let st ← queue.stats
      pure (st.exportedRecords == 2 && st.pendingRecords == 0 &&
        st.inFlightRecords == 0)) 3000
    check h "E5 partial batch settles after the configured delay" settled
    checkEq h "E5 partial batch exported intact after delay"
      (← batches.get) [[1, 2]]
    let stopped ← runBounded queue.shutdown 3000
    check h "E5 shutdown completes after partial export" stopped.isSome
    let st ← queue.stats
    checkEq h "E5 worker stopped once" st.workerStops 1
    checkEq h "E5 captured batches unchanged by shutdown"
      (← batches.get) [[1, 2]]
  finally
    shutdownBounded queue

private def checkFlushWaits (h : Harness) : IO Unit := do
  let started ← IO.Promise.new
  let release ← IO.Promise.new
  let batches ← IO.mkRef ([] : List (List Nat))
  let exporter : Otel.Exporter Nat := {
    name := "flush-blocked"
    «export» := fun batch => do
      batches.modify (· ++ [batch])
      if batch == [1] then
        started.resolve ()
        let _ ← IO.wait release.result?
        pure (Except.ok ())
      else
        pure (Except.ok ())
  }
  let queue ← Otel.ExportQueue.create .traces exporter
    { capacity := 8, batchSize := 1, batchDelayMillis := 0 }
  try
    let ok1 ← queue.enqueue 1
    checkEq h "E6 first record accepted" ok1 true
    let startedOk ← promiseResolved started 3000
    check h "E6 exporter entered" startedOk
    if startedOk then
      let ok2 ← queue.enqueue 2
      checkEq h "E6 second record queued" ok2 true
      let flushTask ← IO.asTask queue.flush
      let pendingSet ← pollBounded (do pure (← queue.stats).flushPending) 3000
      check h "E6 flush marks queued work pending" pendingSet
      let finishedBefore ← IO.hasFinished flushTask
      check h "E6 flush waits while a batch is in flight" (!finishedBefore)
      let stBlocked ← queue.stats
      checkEq h "E6 pending record remains while blocked" stBlocked.pendingRecords 1
      checkEq h "E6 in-flight batch remains while blocked" stBlocked.inFlightRecords 1
      release.resolve ()
      let flushRes ← awaitTask flushTask 3000
      check h "E6 flush completes after release" (taskSucceeded flushRes)
      let st ← queue.stats
      checkEq h "E6 flush waited for queued and in-flight records"
        st.exportedRecords 2
      checkEq h "E6 pending queue drained" st.pendingRecords 0
      checkEq h "E6 in-flight batch cleared" st.inFlightRecords 0
      checkEq h "E6 exported batches preserve order" (← batches.get) [[1], [2]]
      let stopped ← runBounded queue.shutdown 3000
      check h "E6 shutdown completes" stopped.isSome
  finally
    finishExportQueue release queue

private def checkShutdown (h : Harness) : IO Unit := do
  let started ← IO.Promise.new
  let release ← IO.Promise.new
  let batches ← IO.mkRef ([] : List (List Nat))
  let calls ← IO.mkRef (0 : Nat)
  let exporter : Otel.Exporter Nat := {
    name := "shutdown-blocked"
    «export» := fun batch => do
      let n ← calls.get
      calls.set (n + 1)
      batches.modify (· ++ [batch])
      if n == 0 then
        started.resolve ()
        let _ ← IO.wait release.result?
        pure (Except.ok ())
      else
        pure (Except.ok ())
  }
  let queue ← Otel.ExportQueue.create .traces exporter
    { capacity := 8, batchSize := 1, batchDelayMillis := 0 }
  try
    let ok1 ← queue.enqueue 1
    checkEq h "E7 first record accepted" ok1 true
    let startedOk ← promiseResolved started 3000
    check h "E7 exporter entered" startedOk
    if startedOk then
      let ok2 ← queue.enqueue 2
      let ok3 ← queue.enqueue 3
      check h "E7 queued records accepted before shutdown" (ok2 && ok3)
      let sd1 ← IO.asTask queue.shutdown
      let sd2 ← IO.asTask queue.shutdown
      let req ← pollBounded (do pure (← queue.stats).shutdownRequested) 3000
      check h "E7 shutdown marks the queue stopping" req
      let bothWaiting ← do
        let f1 ← IO.hasFinished sd1
        let f2 ← IO.hasFinished sd2
        pure (!f1 && !f2)
      check h "E7 concurrent shutdown waits for in-flight export" bothWaiting
      release.resolve ()
      let r1 ← awaitTask sd1 3000
      let r2 ← awaitTask sd2 3000
      check h "E7 first concurrent shutdown completes" (taskSucceeded r1)
      check h "E7 second concurrent shutdown completes" (taskSucceeded r2)
      let st ← queue.stats
      checkEq h "E7 shutdown drains accepted records" st.exportedRecords 3
      checkEq h "E7 no pending records remain" st.pendingRecords 0
      checkEq h "E7 no in-flight records remain" st.inFlightRecords 0
      checkEq h "E7 worker stops once" st.workerStops 1
      checkEq h "E7 stopped flag is set" st.stopped true
      checkEq h "E7 exporter called once per batch" (← calls.get) 3
      checkEq h "E7 drained batches preserve FIFO order"
        (← batches.get) [[1], [2], [3]]
      let again ← runBounded queue.shutdown 3000
      check h "E7 repeated shutdown completes" again.isSome
      let st2 ← queue.stats
      checkEq h "E7 repeated shutdown does not restart the worker" st2.workerStops 1
      checkEq h "E7 repeated shutdown does not add exporter calls" (← calls.get) 3
      let late ← queue.enqueue 4
      checkEq h "E7 post-shutdown enqueue is rejected" late false
      let st3 ← queue.stats
      checkEq h "E7 post-shutdown rejection is counted" st3.shutdownDrops 1
      checkEq h "E7 rejected record is not accepted" st3.accepted 3
      checkEq h "E7 rejected record is not exported" st3.exportedRecords 3
      checkEq h "E7 rejected record does not call exporter" (← calls.get) 3
  finally
    finishExportQueue release queue

private def checkFailureReporting (h : Harness) : IO Unit := do
  let failures ← IO.mkRef ([] : List Otel.ExportFailure)
  let reporter : Otel.ErrorReporter := fun failure => do
    failures.modify (· ++ [failure])
    if failure.error.operation == "custom-op" then
      throw (IO.userError "reporter exploded")
  let successes ← IO.mkRef ([] : List (List Nat))
  let exporter : Otel.Exporter Nat := {
    name := "failing"
    «export» := fun batch => do
      match batch with
      | [1] =>
          pure (Except.error
            { operation := "custom-op", message := "rejected",
              details := "d1", status := some 503 })
      | [2] => throw (IO.userError "boom")
      | _ =>
          successes.modify (· ++ [batch])
          pure (Except.ok ())
  }
  let queue ← Otel.ExportQueue.create .logs exporter
    { capacity := 8, batchSize := 1, batchDelayMillis := 0 } reporter
  try
    let ok1 ← queue.enqueue 1
    let ok2 ← queue.enqueue 2
    let ok3 ← queue.enqueue 3
    check h "E8 all records accepted" (ok1 && ok2 && ok3)
    let flushed ← runBounded queue.flush 3000
    check h "E8 flush completes despite failures" flushed.isSome
    let stopped ← runBounded queue.shutdown 3000
    check h "E8 shutdown completes despite failures" stopped.isSome
    let st ← queue.stats
    checkEq h "E8 failed batches counted" st.failedBatches 2
    checkEq h "E8 failed records counted" st.failedRecords 2
    checkEq h "E8 worker exported later records" st.exportedRecords 1
    checkEq h "E8 accepted count is unchanged" st.accepted 3
    checkEq h "E8 worker stopped once" st.workerStops 1
    checkEq h "E8 later successful batch exported" (← successes.get) [[3]]
    let fs ← failures.get
    checkEq h "E8 both failures reached the reporter" fs.length 2
    check h "E8 every reported failure carries the logs signal"
      (fs.all (fun f => f.signal == Otel.Signal.logs))
    match fs.find? (fun f => f.error.operation == "custom-op") with
    | some f =>
        checkEq h "E8 rejection preserves message" f.error.message "rejected"
        checkEq h "E8 rejection preserves details" f.error.details "d1"
        checkEq h "E8 rejection preserves status" f.error.status (some 503)
    | none =>
        check h "E8 rejection failure was reported" false
    match fs.find? (fun f => f.error.operation == "export") with
    | some f =>
        check h "E8 exception text reaches details" (f.error.details.contains "boom")
        check h "E8 exception text reaches message" (f.error.message.contains "boom")
    | none =>
        check h "E8 exception failure was reported" false
  finally
    shutdownBounded queue

def checkExport (h : Harness) : IO Unit := do
  checkBlockedEnqueue h
  checkOverflow h
  checkConcurrentProducers h
  checkBatchBounds h
  checkPartialDelay h
  checkFlushWaits h
  checkShutdown h
  checkFailureReporting h

end OtelTest
