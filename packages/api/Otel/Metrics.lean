module

public import Otel.Value
public import Otel.Data
public import Otel.Clock
public import Otel.Queue

/-!
Synchronous metric instrument and meter handles.

Instruments expose recording closures; the meter handle groups instrument factories under a
scope and provides an inert default whose instruments do nothing.

Creation-before-install contract: `Meter.dynamicWith` resolves the current meter when an
instrument is created, not when it records. An instrument created through `Otel.Global.meter`
while the slot is empty is inert permanently and does not bind to a provider installed later; an
instrument created after installation binds to the installed meter for its lifetime. Inert
instruments record without attribute canonicalization, clock reads, formatting, enqueue or
per-record allocation.
-/

public section

namespace Otel

/-- Description, unit and creation options for an instrument. -/
structure InstrumentOptions where
  description : String := ""
  unit : String := ""
  deriving Repr, BEq, Inhabited

/-- Description, unit and creation options for a histogram. -/
structure HistogramOptions where
  description : String := ""
  unit : String := ""
  explicitBounds : List Float :=
    [0, 5, 10, 25, 50, 100, 250, 500, 1000, 2500, 5000, 10000]
  deriving Repr, BEq, Inhabited

/-- Synchronous monotonic counter. Records non-negative increments. -/
structure Counter where
  record : MetricNumber → Attributes → IO Unit

namespace Counter

/-- The shared inert counter: recording does nothing. -/
def inert : Counter :=
  { record := fun _ _ => pure () }

/-- Add a floating-point increment. -/
def add (c : Counter) (value : Float) (attributes : Attributes := []) : IO Unit :=
  c.record (.double value) attributes

/-- Add an integer increment. -/
def addInt (c : Counter) (value : Int) (attributes : Attributes := []) : IO Unit :=
  c.record (.int value) attributes

end Counter

/-- Synchronous up-down counter. Records positive and negative increments; monotonic=false. -/
structure UpDownCounter where
  record : MetricNumber → Attributes → IO Unit

namespace UpDownCounter

/-- The shared inert up-down counter: recording does nothing. -/
def inert : UpDownCounter :=
  { record := fun _ _ => pure () }

/-- Add a floating-point increment. -/
def add (c : UpDownCounter) (value : Float) (attributes : Attributes := []) : IO Unit :=
  c.record (.double value) attributes

/-- Add an integer increment. -/
def addInt (c : UpDownCounter) (value : Int) (attributes : Attributes := []) : IO Unit :=
  c.record (.int value) attributes

end UpDownCounter

/-- Synchronous gauge. Records a last-value observation. -/
structure Gauge where
  record : MetricNumber → Attributes → IO Unit

namespace Gauge

/-- The shared inert gauge: recording does nothing. -/
def inert : Gauge :=
  { record := fun _ _ => pure () }

/-- Record a floating-point observation. -/
def recordFloat (g : Gauge) (value : Float) (attributes : Attributes := []) : IO Unit :=
  g.record (.double value) attributes

/-- Record an integer observation. -/
def recordInt (g : Gauge) (value : Int) (attributes : Attributes := []) : IO Unit :=
  g.record (.int value) attributes

end Gauge

/-- Synchronous histogram with explicit bucket bounds. -/
structure Histogram where
  record : Float → Attributes → IO Unit

namespace Histogram

/-- The shared inert histogram: recording does nothing. -/
def inert : Histogram :=
  { record := fun _ _ => pure () }

end Histogram

/-- Instrument factory bound to one provider and scope. -/
structure Meter where
  scope : Scope
  counter : String → InstrumentOptions → IO Counter
  upDownCounter : String → InstrumentOptions → IO UpDownCounter
  gauge : String → InstrumentOptions → IO Gauge
  histogram : String → HistogramOptions → IO Histogram

namespace Meter

/-- An inert meter whose instrument factories return the shared inert handles. -/
def inert (scope : Scope := {}) : Meter :=
  { scope := scope
    counter := fun _ _ => pure Counter.inert
    upDownCounter := fun _ _ => pure UpDownCounter.inert
    gauge := fun _ _ => pure Gauge.inert
    histogram := fun _ _ => pure Histogram.inert }

/-- Create a meter whose factories resolve the active meter when an instrument is created.

Each factory awaits `resolve`; when it yields `none` the factory returns the shared inert
instrument, which stays inert for its lifetime. See the creation-before-install contract in the
module documentation. -/
def dynamicWith (resolve : IO (Option Meter)) : Meter :=
  { scope := {}
    counter := fun name options => do
      match ← resolve with
      | some meter => meter.counter name options
      | none => pure Counter.inert
    upDownCounter := fun name options => do
      match ← resolve with
      | some meter => meter.upDownCounter name options
      | none => pure UpDownCounter.inert
    gauge := fun name options => do
      match ← resolve with
      | some meter => meter.gauge name options
      | none => pure Gauge.inert
    histogram := fun name options => do
      match ← resolve with
      | some meter => meter.histogram name options
      | none => pure Histogram.inert }

end Meter

end Otel
