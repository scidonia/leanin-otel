import OtelTest.Foundation
import Otel
import Otel.LeanIn
import Otel.Testing
import Otel.Tracer.Provider
import LeanIn.Task.Basic
import LeanIn.Task.Error
import LeanIn.Async.Service
import LeanIn.Runtime.Net
import LeanIn.Sched.Executor

namespace OtelTest
namespace LeanInHarness

open Otel

structure Sink where
  items : Std.Mutex (List LeanIn.Task.Item)

def Sink.new : IO Sink := do
  pure { items := ← Std.Mutex.new ([] : List LeanIn.Task.Item) }

def Sink.push (s : Sink) (it : LeanIn.Task.Item) : BaseIO Unit :=
  s.items.atomically do set (it :: (← get))

def Sink.take (s : Sink) : IO (List LeanIn.Task.Item) :=
  s.items.atomically do
    let xs ← get
    set ([] : List LeanIn.Task.Item)
    return xs

private partial def pump {α : Type} (sink : Sink) (cell : IO.Ref (Option α))
    (fuel : Nat) : IO Unit := do
  match ← cell.get with
  | some _ => pure ()
  | none =>
      match fuel with
      | 0 => pure ()
      | n + 1 =>
          let xs ← Sink.take sink
          if xs.isEmpty then pure ()
          else
            for it in xs.reverse do
              LeanIn.Task.Item.fireWith it 0
            pump sink cell n

def runAsync {α : Type} (entry : LeanIn.Task.Local) (a : LeanIn.Task.Async α) :
    IO (Option α) := do
  let cancel ← LeanIn.Task.Cancel.new
  let sink ← Sink.new
  let push := Sink.push sink
  let ctx := LeanIn.Task.Ctx.unbound cancel push
  let cell ← IO.mkRef (none : Option α)
  let _ ← (LeanIn.Task.Async.withLocal entry a).step
    (fun r _ => cell.set (some r)) ctx
  pump sink cell 256
  cell.get

def runMachine {α : Type} (entry : LeanIn.Task.Local)
    (build : (LeanIn.Task.Item → BaseIO Unit) → LeanIn.Task.EAsync IO.Error α) :
    IO (Option (Except IO.Error α)) := do
  let cancel ← LeanIn.Task.Cancel.new
  let sink ← Sink.new
  let push := Sink.push sink
  let ctx := LeanIn.Task.Ctx.unbound cancel push
  let cell ← IO.mkRef (none : Option (Except IO.Error α))
  let wrapped := LeanIn.Task.Async.withLocal entry (build push)
  let _ ← wrapped.step (fun r _ => cell.set (some r)) ctx
  pump sink cell 256
  cell.get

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
  | some (.ok a) => pure (some a)
  | some (.error _) => pure none
  | none => pure none

structure Fixture where
  clock : Otel.Testing.ManualClock
  exporter : Otel.Testing.InMemoryExporter Otel.SpanData
  queue : Otel.ExportQueue Otel.SpanData
  provider : Otel.TracerProvider
  tracer : Otel.Tracer

def Fixture.new (traceId : Otel.TraceId) (spanIds : List Otel.SpanId)
    (startUnixNanos : Nat := 1000) : IO Fixture := do
  let clock ← Otel.Testing.ManualClock.new startUnixNanos 0
  let exporter ← Otel.Testing.InMemoryExporter.new (α := Otel.SpanData) "leanin-spans"
  let queue ← Otel.ExportQueue.create .traces exporter.exporter
    { capacity := 64, batchSize := 4, batchDelayMillis := 0 }
  let ids ← IO.mkRef spanIds
  let newSpanId : IO Otel.SpanId := do
    let xs ← ids.get
    match xs with
    | x :: rest =>
        ids.set rest
        pure x
    | [] => throw (IO.userError "deterministic span id sequence exhausted")
  let provider : Otel.TracerProvider :=
    { clock := clock.clock
      sampler := .alwaysOn
      exportQueue := some queue
      newTraceId := pure traceId
      newSpanId := newSpanId }
  pure
    { clock := clock
      exporter := exporter
      queue := queue
      provider := provider
      tracer := provider.tracer }

def flushAndRecords (exporter : Otel.Testing.InMemoryExporter Otel.SpanData)
    (queue : Otel.ExportQueue Otel.SpanData) : IO (List Otel.SpanData) := do
  let _ ← runBounded queue.flush 3000
  let _ ← runBounded queue.shutdown 3000
  exporter.records

def localFields (l : LeanIn.Task.Local) :
    Nat × Option Nat × String × LeanIn.TraceContext :=
  (l.requestId, l.deadline, l.trace, l.traceContext)

def errorText (e : IO.Error) : String :=
  match e with
  | .userError m => m
  | other => toString other

def setOpt {α : Type} (m : Std.Mutex (Option α)) (v : Option α) : IO Unit :=
  m.atomically do set v

def readOpt {α : Type} (m : Std.Mutex (Option α)) : IO (Option α) :=
  m.atomically do pure (← get)

def spanNamed (records : List Otel.SpanData) (name : String) : Option Otel.SpanData :=
  records.find? (fun r => r.name == name)

end LeanInHarness
end OtelTest
