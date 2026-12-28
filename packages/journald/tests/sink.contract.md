### JRD2 — Loopback journald field mapping

- **Actor:** an external developer or CI process invoking the optional journald package's sink
  smoke executable from the package directory.
- **Boundary:** process invocation from `packages/journald`:
  `nix develop ../.. -c lake exe sink-smoke`, observing standard output and exit status. The
  executable spawns the stdlib-only local `AF_UNIX`/`SOCK_DGRAM` peer `tests/journald_peer.py`
  bound to a short temporary socket path and constructs `Otel.Journald.sink` with that explicit
  `socketPath`, deterministic `delivery`, recording reporter and fixed clock.
- **Given:** a built optional package, a local loopback datagram peer bound in a fresh short
  temporary directory, and a logger with resource attribute `service.name` `"svc"`, scope name
  `"scope"` and fixed clock, plus fixed records carrying severity, body, a valid span context and
  structured attributes covering `.string`, `.int`, `.bool`, `.bytes`, `.array` and `.kvlist`.
- **When:** the process is run with `nix develop ../.. -c lake exe sink-smoke`.
- **Then:** the process exits 0, standard output contains the exact line `PASS JRD2`, no line
  starts with `FAIL`, and `PASS JRD2` is printed only after every relation below holds:
  1. The peer receives exactly the expected datagram(s) within its finite timeout and writes the
     exact datagram bytes to its temporary output file.
  2. For the fixed record with severity number `17`, body `"hello"`, resource `service.name`
     `"svc"` and scope name `"scope"`, the parsed journald fields bind `PRIORITY` to `"3"`,
     `SYSLOG_IDENTIFIER` to `"svc"`, `MESSAGE` to `"hello"`, `TRACE_ID` to the record's
     `traceId.toHex` (32 lowercase hexadecimal characters) and `SPAN_ID` to `spanId.toHex`
     (16 lowercase hexadecimal characters).
  3. Every structured attribute binds to its exact `OTEL_ATTR_<injective key>` field name and
     documented tagged value bytes, including escaped lowercase/separator key bytes and nested
     array/key-value-list structure, asserted on parsed field names and bytes rather than token
     presence in text.
  4. Field order is `PRIORITY`, `SYSLOG_IDENTIFIER`, `MESSAGE`, `TRACE_ID`, `SPAN_ID`, then the
     structured attributes in input order; a record with an absent or invalid span context emits
     neither `TRACE_ID` nor `SPAN_ID`, and its parsed field order is `PRIORITY`,
     `SYSLOG_IDENTIFIER`, `MESSAGE` followed only by its attributes.
  5. The datagram bytes equal the exact native journald field serialization, with method 1
     (`name=value\n`) for every value containing no `0x0A` byte.
  6. A successful loopback delivery reports no failure to the reporter and yields sink statistics
     with accepted and exported records equal to the delivered record count and zero failed
     records and failed batches.
- **Why:** the public journald sink must map OTel log records and structured attributes onto the
  native journald field contract over a real local datagram socket.

### JRD3 — Newline and binary-safe datagram through loopback

- **Actor:** the same external developer or CI process invoking the package's sink smoke
  executable from the package directory.
- **Boundary:** process invocation from `packages/journald`:
  `nix develop ../.. -c lake exe sink-smoke`, observing standard output and exit status, with the
  same local loopback datagram peer, temporary socket path, recording reporter and fixed clock as
  JRD2.
- **Given:** a built optional package, a loopback peer bound in a fresh short temporary directory,
  and a fixed record whose body is a multi-line string containing `0x0A`, whose string attribute
  contains `0x0A`, whose `.bytes` attribute contains `0x00`, `0x0A` and high bytes, and which has
  a NUL-containing non-newline string attribute.
- **When:** the process is run with `nix develop ../.. -c lake exe sink-smoke`.
- **Then:** the process exits 0, standard output contains the exact line `PASS JRD3`, no line
  starts with `FAIL`, and `PASS JRD3` is printed only after every relation below holds:
  1. The peer receives exactly one datagram within its finite timeout and writes its exact bytes
     to the temporary output file.
  2. For every field whose value contains byte `0x0A`, the wire layout is method 2: the ASCII
     field-name bytes, `0x0A`, the little-endian unsigned 64-bit value byte length, the exact raw
     value bytes, and `0x0A`.
  3. For every field whose value contains no `0x0A`, the wire layout is method 1: the field-name
     bytes, `0x3D` (`=`), the exact value bytes and `0x0A`; embedded `0x00` bytes are preserved.
  4. Decoding the datagram recovers the exact `MESSAGE` bytes including its embedded newline and
     the exact attribute tagged values including NUL, newline and high bytes, with no byte
     escaped, truncated or altered; the exact bytes of the multi-line `MESSAGE` method-2 field
     and at least one newline-containing attribute method-2 field are asserted, with the same
     peer and parser having delivered and parsed the JRD2 datagram in the same run.
- **Why:** the native journald protocol requires binary-safe method selection so multi-line and
  binary payloads survive the datagram unchanged.

### JRD4 — Missing socket and field failures reported without failing caller or other sinks

- **Actor:** the same external developer or CI process invoking the package's sink smoke
  executable from the package directory.
- **Boundary:** process invocation from `packages/journald`:
  `nix develop ../.. -c lake exe sink-smoke`, observing standard output and exit status, using a
  guaranteed nonexistent socket path in a temporary directory for the missing-socket case, the
  local loopback datagram peer for the field-failure affirmative control, an in-memory direct
  `Otel.LogSink`, recording reporters and a fixed clock.
- **Given:** a built optional package, a temporary directory with no journald socket, a live
  loopback peer expecting one datagram, a public `Otel.Logger` carrying the journald sink
  alongside a good in-memory sink, and fixed log records including an invalid attribute field
  and a subsequent valid record.
- **When:** the process is run with `nix develop ../.. -c lake exe sink-smoke`.
- **Then:** the process exits 0, standard output contains the exact line `PASS JRD4`, no line
  starts with `FAIL`, and `PASS JRD4` is printed only after every relation below holds:
  1. Missing socket: constructing `Otel.Journald.sink` with `socketPath` at a nonexistent path
     inside the temporary directory succeeds, and logging a record through the public logger
     returns normally without throwing. The reporter receives a `SinkFailure` whose `sink` names
     the journald sink and whose `error.operation` is `"export"` with nonempty message and
     details; the journald sink statistics show accepted at least 1, failed records and failed
     batches at least 1, and zero successful exports. The good second sink in the same logger
     still receives the record with its body, attributes and severity intact.
  2. Field failure with affirmative control: a journald sink pointed at a live loopback peer
     expecting exactly one datagram logs a record with an invalid attribute field (empty key) and
     then a valid record. The invalid record produces a `SinkFailure` with
     `error.operation == "encode"`, the logger call returns normally without throwing, and the
     sink statistics record the encode failure as one failed record while the valid record is
     exported. The peer receives and parses only the valid record's datagram intact, with no
     partial or extra datagram for the invalid record.
  3. Disabled sink guard: `Otel.Journald.sink (enabled := false)` returns an inert handle with
     `enabled == false`, zero statistics after submit, submitSync, flush and shutdown, and makes
     no datagram arrive at the peer socket path and no reporter failure.
- **Why:** a missing journal socket or malformed attribute field must be reported and counted
  without throwing to callers or disrupting other configured sinks, and a disabled sink must be
  inert.

- **Mock shape:** `tests/journald_peer.py` is a stdlib-only local `AF_UNIX`/`SOCK_DGRAM` peer
  bound to a short unique temporary socket path; it never uses an external network, external
  filesystem state or `/run/systemd/journal/socket`. It binds the socket (creating the readiness
  path), receives a configured number of datagrams with a finite timeout, drains briefly to
  reject extra datagrams, writes exact length-prefixed datagram bytes to a temporary output
  file, unlinks its socket and exits 0 only on the configured outcome (nonzero on timeout,
  extra datagram or failure). `tests/SinkSmoke.lean` uses recording `SinkFailureReporter`
  instances backed by `IO.Ref`, fixed clocks and deterministic record constants, and cleans up
  child processes, sockets and temporary directories on every path.
