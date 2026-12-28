module

public section

namespace Otel

/-- A snapshot of a queue's counters and lifecycle flags. -/
structure ExportQueueStats where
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
  workerStops : Nat := 0
  deriving Repr, BEq, Inhabited

/-- A bounded, asynchronous batch export queue. -/
structure ExportQueue (α : Type) where
  enqueue : α → IO Bool
  flush : IO Unit
  shutdown : IO Unit
  stats : IO ExportQueueStats

end Otel
