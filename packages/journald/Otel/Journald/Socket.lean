module

public import Otel.Sink

/-!
Native binding for sending one datagram to an `AF_UNIX`/`SOCK_DGRAM` journald socket.

The C shim returns `0` on success or a positive `errno` value. `sendDatagram` maps that result
to `Except SinkError Unit`, and maps IO exceptions to an `export` `SinkError`.
-/

public section

namespace Otel.Journald.Socket

/-- Send one datagram to the Unix datagram socket at `path`; returns `0` or a positive `errno`. -/
@[extern "lean_journald_send"]
opaque sendRaw (path : @& String) (datagram : @& ByteArray) : IO UInt32

/-- Send one journald datagram, mapping a native failure to an `export` `SinkError`. -/
def sendDatagram (path : String) (datagram : ByteArray) : IO (Except SinkError Unit) := do
  try
    let code ← sendRaw path datagram
    if code == 0 then
      pure (.ok ())
    else
      pure (.error {
        operation := "export"
        message := "journald send failed"
        details := s!"errno {code}"
        status := none })
  catch err =>
    pure (.error (SinkError.ofException "export" err))

end Otel.Journald.Socket

end
