module

public import Otel.Sink
public import Otel.Clock
import Otel.Journald.Encode
import Otel.Journald.Socket

/-!
The optional journald log sink: encodes each `LogRecord` with the native journal protocol and
sends one datagram per record to the configured `AF_UNIX`/`SOCK_DGRAM` socket path.

Sink policy, delivery, failure normalization, reporting, statistics and shutdown semantics come
from `Otel.LogSink.create`. A disabled sink performs no socket work. Missing socket or field
failures are reported through the supplied reporter and counted, never thrown to callers.
-/

public section

namespace Otel.Journald

/-- Write each record as one datagram, stopping at the first encode or send failure. -/
private def writeDatagrams (socketPath : String) :
    List LogRecord → IO (Except SinkError Unit)
  | [] => pure (.ok ())
  | record :: rest => do
      match encodeRecord record with
      | .error err => pure (.error err)
      | .ok datagram => do
          match ← Socket.sendDatagram socketPath datagram with
          | .error err => pure (.error err)
          | .ok () => writeDatagrams socketPath rest

/-- Create the journald log sink.

By default it writes asynchronously to `/run/systemd/journal/socket` with the package's encoder
and reporter. `enabled := false` returns an inert `LogSink.disabled` without touching a socket. -/
def sink (name : String := "journald") (minSeverityNumber : Nat := 0)
    (enabled : Bool := true) (delivery : SinkDelivery := .async)
    (socketPath : String := "/run/systemd/journal/socket")
    (reporter : SinkFailureReporter := defaultSinkFailureReporter)
    (clock : Clock := Clock.system) : IO LogSink :=
  LogSink.create name minSeverityNumber enabled delivery
    (writeDatagrams socketPath) reporter clock

end Otel.Journald

end
