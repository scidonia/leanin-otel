module

public import Otel.Export
import Std.Sync

public section

namespace Otel.Testing

/-- An exporter that retains every batch in memory for assertions. -/
structure InMemoryExporter (α : Type) where
  exporter : Exporter α
  batches : IO (List (List α))
  records : IO (List α)
  clear : IO Unit

namespace InMemoryExporter

/-- Create a thread-safe in-memory exporter. -/
def new {α : Type} (name : String := "in-memory") : IO (InMemoryExporter α) := do
  let state ← Std.Mutex.new ([] : List (List α))
  pure {
    exporter := {
      name := name
      «export» := fun batch => do
        state.atomically do
          modify fun batches => batches ++ [batch]
        pure (Except.ok ())
    }
    batches := state.atomically do pure (← get)
    records := state.atomically do pure (← get).flatten
    clear := state.atomically do set ([] : List (List α))
  }

end InMemoryExporter

private structure ManualClockState where
  unixNanos : Nat := 0
  monoNanos : Nat := 0

/-- A deterministic clock whose wall and monotonic values are set explicitly. -/
structure ManualClock where
  clock : Clock
  nowUnixNanos : IO Nat
  monoNanos : IO Nat
  setUnixNanos : Nat → IO Unit
  advanceUnixNanos : Nat → IO Unit
  setMonoNanos : Nat → IO Unit
  advanceMonoNanos : Nat → IO Unit

namespace ManualClock

/-- Create a manual clock starting at the given wall and monotonic instants. -/
def new (unixNanos : Nat := 0) (monoNanos : Nat := 0) : IO ManualClock := do
  let state ← Std.Mutex.new
    ({ unixNanos := unixNanos, monoNanos := monoNanos } : ManualClockState)
  let readUnix : IO Nat := state.atomically do pure (← get).unixNanos
  let readMono : IO Nat := state.atomically do pure (← get).monoNanos
  pure {
    clock := { nowUnixNanos := readUnix, monoNanos := readMono }
    nowUnixNanos := readUnix
    monoNanos := readMono
    setUnixNanos := fun n =>
      state.atomically do modify fun st => { st with unixNanos := n }
    advanceUnixNanos := fun n =>
      state.atomically do modify fun st => { st with unixNanos := st.unixNanos + n }
    setMonoNanos := fun n =>
      state.atomically do modify fun st => { st with monoNanos := n }
    advanceMonoNanos := fun n =>
      state.atomically do modify fun st => { st with monoNanos := st.monoNanos + n }
  }

end ManualClock

end Otel.Testing
