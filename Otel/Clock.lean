module

public import Std.Time

public section

namespace Otel

/-- An injectable time source for timestamps and monotonic durations. -/
structure Clock where
  /-- Current wall-clock time as nanoseconds since the Unix epoch. -/
  nowUnixNanos : IO Nat
  /-- Current monotonic time in nanoseconds from an arbitrary origin. -/
  monoNanos : IO Nat

namespace Clock

/-- The system clock: wall nanoseconds from `Std.Time.Timestamp.now` and monotonic nanoseconds. -/
def system : Clock :=
  { nowUnixNanos := do
      let now ← Std.Time.Timestamp.now
      pure now.toNanosecondsSinceUnixEpoch.val.toNat
    monoNanos := IO.monoNanosNow }

/-- A deterministic clock returning fixed values. -/
def fixed (unixNanos : Nat) (monoNanos : Nat := 0) : Clock :=
  { nowUnixNanos := pure unixNanos
    monoNanos := pure monoNanos }

end Clock

end Otel
