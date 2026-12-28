module

public import Std.Sync
public import Otel.Tracer
public import Otel.Log
public import Otel.Metrics
public import Otel.Telemetry

/-!
Process-global telemetry slot and dynamic provider handles.

The slot holds at most one `Telemetry` bundle. `setTelemetry` installs a bundle and returns a
generation token; `clearIfGeneration` clears the slot only when that token is still current, so
an older installation's shutdown cannot remove a newer one. `clearTelemetry` clears the slot
unconditionally and is intended for tests and explicit resets.

`Global.tracer`, `Global.logger`, `Global.meter` and `Global.telemetry` are dynamic handles that
read the slot on each operation. Handles obtained before any installation are inert while the
slot is empty and emit through the installed bundle once `setTelemetry` populates the slot.
Explicit handles built directly from provider callbacks do not read the slot and override it.

The slot payload should hold concrete provider handles rather than the dynamic `Global.*`
handles, which would resolve back into the slot.
-/

public section

namespace Otel

namespace Global

private structure SlotState where
  generation : Nat := 0
  current : Option Telemetry := none
  deriving Nonempty

private initialize globalSlot : Std.Mutex SlotState ← Std.Mutex.new ({} : SlotState)

/-- Install a telemetry bundle in the process-global slot and return its generation token. -/
def setTelemetry (telemetry : Telemetry) : IO Nat :=
  globalSlot.atomically do
    let next := (← get).generation + 1
    set ({ generation := next, current := some telemetry } : SlotState)
    pure next

/-- Clear the global slot only if its current generation token equals `generation`. -/
def clearIfGeneration (generation : Nat) : IO Unit :=
  globalSlot.atomically do
    let state ← get
    if state.generation == generation then
      set { state with current := none }

/-- Clear the global slot unconditionally, advancing its generation token. -/
def clearTelemetry : IO Unit :=
  globalSlot.atomically do
    let state ← get
    set { state with generation := state.generation + 1, current := none }

/-- Read the telemetry bundle currently installed in the global slot, if any. -/
def currentTelemetry : IO (Option Telemetry) :=
  globalSlot.atomically do
    pure (← get).current

/-- Dynamic tracer handle resolving the installed tracer from the global slot on each span start. -/
def tracer : Tracer :=
  Tracer.dynamicWith (do pure ((← currentTelemetry).map (·.tracer)))

/-- Dynamic logger handle resolving the installed logger from the global slot on each log call. -/
def logger : Logger :=
  Logger.dynamicWith (do pure ((← currentTelemetry).map (·.logger)))

/-- Dynamic meter handle resolving the installed meter from the global slot when an instrument
is created. Instruments created while the slot is empty stay inert. -/
def meter : Meter :=
  Meter.dynamicWith (do pure ((← currentTelemetry).map (·.meter)))

/-- Dynamic handle bundle resolving each component from the global slot. -/
def telemetry : Telemetry :=
  { tracer := tracer, logger := logger, meter := meter }

end Global

end Otel
