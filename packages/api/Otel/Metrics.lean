module

public import Otel.Value
public import Otel.Data
public import Otel.Clock
public import Otel.Queue

/-!
Synchronous metric instrument and meter handles.

Instruments expose recording closures; the meter handle groups instrument factories under a
scope and provides an inert default whose instruments do nothing.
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

/-- Instrument factory bound to one provider and scope. -/
structure Meter where
  scope : Scope
  counter : String → InstrumentOptions → IO Counter
  upDownCounter : String → InstrumentOptions → IO UpDownCounter
  gauge : String → InstrumentOptions → IO Gauge
  histogram : String → HistogramOptions → IO Histogram

namespace Meter

/-- An inert meter whose instrument factories return no-op handles. -/
def inert (scope : Scope := {}) : Meter :=
  { scope := scope
    counter := fun _ _ => pure { record := fun _ _ => pure () }
    upDownCounter := fun _ _ => pure { record := fun _ _ => pure () }
    gauge := fun _ _ => pure { record := fun _ _ => pure () }
    histogram := fun _ _ => pure { record := fun _ _ => pure () } }

end Meter

end Otel
