### JRD1 — journald encoder smoke contract

- **Actor:** an external developer or CI process invoking the optional journald package's encoder
  smoke executable from the package directory.
- **Boundary:** process invocation from `packages/journald`:
  `nix develop ../.. -c lake exe encode-smoke`, observing standard output and exit status. The
  executable exercises the public `Otel.Journald` encoder functions (`priority`,
  `attributeFieldName`, `fields`, `encodeField`, `encodeRecord`) in process, with no root SDK,
  socket, network, filesystem, clock or external process.
- **Given:** a built optional package and a fixed set of in-process `LogRecord` values covering
  the priority table, identifier selection, attribute field naming, body mapping, structured
  values, wire encoding, span contexts and invalid attribute keys.
- **When:** the process is run with `nix develop ../.. -c lake exe encode-smoke`.
- **Then:** the process exits 0, standard output contains the exact line `PASS JRD1`, no line
  starts with `FAIL`, and `PASS JRD1` is printed only after every relation below holds:
  1. `priority` maps OTel severity number to decimal `PRIORITY` text: `0 → "6"`, `1..4 → "7"`,
     `5..8 → "7"`, `9..12 → "6"`, `13..16 → "4"`, `17..20 → "3"`, `21..25 → "2"`.
  2. `SYSLOG_IDENTIFIER` is the first nonempty string `service.name` resource attribute when
     present; otherwise the nonempty scope name; otherwise `"leanin-otel"`. An empty or
     non-string `service.name` does not win.
  3. `attributeFieldName` applies the injective byte-wise rule: `OTEL_ATTR_` followed by each
     UTF-8 key byte that is `A`–`Z` (`0x41..0x5A`) or `0`–`9` (`0x30..0x39`) literal and every
     other byte as `_` plus two uppercase hex digits:
     `http.method` → `OTEL_ATTR__68_74_74_70_2E_6D_65_74_68_6F_64`, `a_b` →
     `OTEL_ATTR__61_5F_62`, `A_B` → `OTEL_ATTR_A_5FB`. An empty key or a result longer than 64
     bytes is an `operation == "encode"` error, with no partial field name.
  4. `fields`/`encodeRecord` emit fields in the exact order `PRIORITY`,
     `SYSLOG_IDENTIFIER`, `MESSAGE`, optional `TRACE_ID`, optional `SPAN_ID` for a valid span
     context, then `OTEL_ATTR_*` fields in input attribute order, preserving duplicate attribute
     keys as repeated fields. A missing or `isValid == false` span context omits both
     `TRACE_ID` and `SPAN_ID`; a valid context emits lowercase 32-hex `TRACE_ID` and 16-hex
     `SPAN_ID` equal to `ctx.traceId.toHex` and `ctx.spanId.toHex`.
  5. Body mapping to `MESSAGE`: `.string` → exact UTF-8 bytes; `.bytes` → raw bytes;
     `.bool` → `true`/`false`; `.int` → decimal ASCII; `.double` → Lean `toString` ASCII;
     `.array`/`.kvlist` → the tagged binary encoding below. An empty body still emits `MESSAGE`.
  6. Structured attribute values use the little-endian unsigned 64-bit tagged encoding with byte
     lengths: `.string s` → `s` + u64 length + UTF-8 bytes; `.bool b` → `b` + `1`/`0`;
     `.int i` → `i` + decimal optional `-`; `.double f` → `f` + `toString f`; `.bytes bs` →
     `y` + u64 length + raw bytes; `.array xs` → `a` + u64 count + each element's tagged
     encoding; `.kvlist kvs` → `k` + u64 count + per entry u64 key byte length + UTF-8 key bytes
     + tagged value encoding. Parsed structure and exact bytes are asserted for every
     constructor, including nested array/kvlist and binary bytes.
  7. Wire encoding (`encodeField`): a value with no `0x0A` byte is `name` + `=` + value + `\n`
     (method 1), preserving NUL and arbitrary non-newline bytes verbatim; a value containing
     `0x0A` is `name` + `\n` + little-endian u64 value length + value + `\n` (method 2),
     preserving every byte exactly.
  8. `encodeRecord` returns `Except.ok` bytes equal to the concatenation of `encodeField` over
     `fields`; on an invalid attribute key it returns `Except.error` with `operation ==
     "encode"` and no partial datagram. A deterministic record combining service/scope,
     severity, body, valid span context and every `Value` kind is verified by its parsed fields
     and exact field bytes.
- **Why:** the native journald protocol encoding is the data contract of the optional sink,
  independent of the socket; its exact field naming, ordering, tagging and wire framing must
  hold before any datagram is sent.
- **Mock shape:** none external; fixed deterministic `LogRecord` values are constructed in
  `tests/EncodeSmoke.lean` and all checks are pure in-process computations.
