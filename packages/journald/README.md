# leanin-otel-journald

An optional Lean 4 package providing a native systemd journal log sink for the LeanIn
OpenTelemetry emission API. It encodes each `Otel.LogRecord` as one systemd native journal
protocol datagram and sends it to a Unix `AF_UNIX`/`SOCK_DGRAM` socket. The package is
standalone, requires only `leanin-otel-api` by path, and is not required by the root
`leanin-otel` package or `packages/api`.

## Release, pins and isolation

The package `leanin-otel-journald` (version `0.1.0`, `Apache-2.0`, fixed toolchain,
`warningAsError := true`) has its own `lakefile.lean`, `lake-manifest.json` and
`lean-toolchain`. Its manifest contains only:

| Dependency | Kind | Pin / path |
| --- | --- | --- |
| `leanin-otel-api` | path require | `../api` |
| `leanin` (`LeanIn`) | inherited git pin | `https://github.com/scidonia/leanin` at `919801f4aae2acb81992d727fce05d5dc84fe33e` (LeanIn v0.35.0) |
| `leanin-core` | inherited path (from `leanin`) | `.lake/packages/leanin/leanin-core` |

Lean itself is pinned to `leanprover/lean4:v4.35.0` in `lean-toolchain`, matching the root,
API and gRPC packages. There are no extra git dependencies, and the package links no
`libsystemd`, `libuv`, OpenSSL or other native library: the C shim in `c/journald_socket.c`
is compiled and archived by Lake's `extern_lib journaldNative` with the toolchain C compiler
and uses only libc and the Lean ABI headers. Root `lakefile.lean`, root `lake-manifest.json`
and `packages/api` never reference `packages/journald`, so root and API builds on every
platform do not build or link this package.

## Usage

Import the package root module `Otel.Journald` and construct a sink with
`Otel.Journald.sink`:

```lean
import Otel.Journald

def makeJournaldSink : IO Otel.LogSink :=
  Otel.Journald.sink
    (name := "journald")
    (minSeverityNumber := 0)
    (enabled := true)
    (delivery := .async)
    (socketPath := "/run/systemd/journal/socket")
    (reporter := Otel.defaultSinkFailureReporter)
    (clock := Otel.Clock.system)
```

The parameters and defaults of
`Otel.Journald.sink : (name : String := "journald") → (minSeverityNumber : Nat := 0) →
(enabled : Bool := true) → (delivery : SinkDelivery := .async) →
(socketPath : String := "/run/systemd/journal/socket") →
(reporter : SinkFailureReporter := defaultSinkFailureReporter) →
(clock : Clock := Clock.system) → IO LogSink`
match `Otel.LogSink.create`. The constructor wraps `Otel.LogSink.create` with the same
policy, delivery, reporter, clock, failure-normalization and statistics semantics, supplying
a batch writer that encodes each record and sends one datagram per record. Install the
resulting `LogSink` through the multi-sink APIs: pass it in `sinks` to
`Otel.LoggerProvider.withSinks resource sinks clock` (import `Otel.Log.Provider`), or in
`Options.extraLogSinks` when installing telemetry.
`Logger.log` filters sinks with `LogSink.accepts` (`enabled` and `minSeverityNumber`) before
delivering records; sink `flush`, `shutdown` and `SinkStats` come from `LogSink.create`.

Because this package requires only `leanin-otel-api`, consumer code that uses the root SDK's
`Otel.LoggerProvider.withSinks` or `Otel.Options.extraLogSinks` declares its own dependency
on root `leanin-otel`. A disabled sink (`enabled := false`) returns `LogSink.disabled` with
zero statistics and performs no socket work.

## Field mapping

For a `LogRecord`, fields are emitted in this deterministic order:

1. `PRIORITY` — decimal syslog priority derived from `record.severityNumber`:

   | OTel severity number | OTel class | `PRIORITY` |
   | --- | --- | --- |
   | `0` | unspecified | `6` (info) |
   | `1`–`8` | trace/debug | `7` (debug) |
   | `9`–`12` | info | `6` (info) |
   | `13`–`16` | warn | `4` (warning) |
   | `17`–`20` | error | `3` (err) |
   | `21` and above | fatal / out of range | `2` (crit) |

2. `SYSLOG_IDENTIFIER` — the first nonempty string `service.name` resource attribute in
   `record.resource.attributes`; otherwise the nonempty `record.scope.name`; otherwise
   `"leanin-otel"`. UTF-8 bytes of the chosen string are emitted.
3. `MESSAGE` — the body rendered as bytes: `Value.string` as exact UTF-8 bytes,
   `Value.bytes` as raw bytes, `Value.bool` as `true`/`false`, `Value.int` as decimal ASCII,
   `Value.double` as the Lean `toString` representation, and `Value.array`/`Value.kvlist`
   using the tagged binary encoding below. `MESSAGE` is always emitted, even for an empty
   body.
4. `TRACE_ID` — only when `record.spanContext = some ctx` and `ctx.isValid`: 32 lowercase
   hexadecimal characters from `ctx.traceId.toHex`.
5. `SPAN_ID` — only for that same valid span context: 16 lowercase hexadecimal characters
   from `ctx.spanId.toHex`. An absent or invalid (all-zero) span context omits both fields.
6. Structured attributes — one `OTEL_ATTR_*` field per `(key, value)` in
   `record.attributes`, in input order. Duplicate keys produce repeated fields in that order.

### Structured attribute field names

The field name is `OTEL_ATTR_` followed by an injective byte-wise encoding of the key's UTF-8
bytes: bytes `A`–`Z` (`0x41`–`0x5A`) and `0`–`9` (`0x30`–`0x39`) are emitted literally, and
every other byte (including lowercase letters, `.`, `-`, `_`, control bytes and non-ASCII
bytes) is emitted as `_` followed by two uppercase hexadecimal digits. Field names therefore
contain only `A`–`Z`, `0`–`9` and `_`, are collision-free and are case-sensitive. Examples:

| Attribute key | Journald field name |
| --- | --- |
| `http.method` | `OTEL_ATTR__68_74_74_70_2E_6D_65_74_68_6F_64` |
| `a_b` | `OTEL_ATTR__61_5F_62` |
| `A_B` | `OTEL_ATTR_A_5FB` |

An empty key, or a resulting field name longer than 64 bytes, is a field failure with
`operation = "encode"`; no partial field or datagram is emitted.

### Structured attribute value encoding

Attribute values use a self-delimiting binary tagged encoding. All lengths and counts are
unsigned 64-bit little-endian integers and all lengths are byte lengths:

| `Value` constructor | Encoding |
| --- | --- |
| `.string s` | `'s'` + u64le byte length + UTF-8 bytes of `s` |
| `.bool b` | `'b'` + `'1'` or `'0'` |
| `.int i` | `'i'` + decimal ASCII of `i` (with optional leading `-`) |
| `.double f` | `'f'` + ASCII of Lean `toString f` |
| `.bytes bs` | `'y'` + u64le byte length + raw bytes |
| `.array xs` | `'a'` + u64le element count + concatenation of each element's tagged encoding |
| `.kvlist kvs` | `'k'` + u64le entry count + for each entry: u64le key byte length + UTF-8 key bytes + tagged value encoding |

Nested arrays and key/value lists nest recursively. This preserves typed values, binary
bytes, newline and NUL bytes, and structure without escaping or truncation.

## Journald wire encoding and socket transport

Each record is serialized as a sequence of fields for the systemd Native Journal Protocol
and sent as one datagram:

- **Method 1** (value contains no newline byte `0x0A`): field-name bytes, `=` (`0x3D`),
  value bytes, and `0x0A`.
- **Method 2** (value contains at least one `0x0A` byte): field-name bytes, `0x0A`,
  unsigned 64-bit little-endian byte length of the value, value bytes, and `0x0A`.

Method 2 preserves multi-line `MESSAGE` values and any attribute value containing newlines;
NUL and other non-newline binary bytes are preserved verbatim in method-1 values. Field
names used by the encoder are uppercase `A`–`Z`, `0`–`9` and `_`, so generated and fixed
fields satisfy the journald field-name character set.

The sink sends each datagram to `socketPath`, default `/run/systemd/journal/socket`. The C
shim validates the path (an empty path or one containing an embedded NUL returns `EINVAL`;
a path too long for `sun_path` returns `ENAMETOOLONG`), creates a fresh
`AF_UNIX`/`SOCK_DGRAM` socket per send (with `SOCK_CLOEXEC` when available), calls `sendto`,
closes the socket, and retries `EINTR`. The Lean binding maps `0` to success and a positive
`errno` to an error; the sink handle owns no persistent socket descriptor.

On Linux the shim performs the socket send. On non-Linux platforms the same C source compiles
against libc and the Lean ABI headers using its `#else` branch and returns `ENOSYS`; the
package still builds, and a send reports an `export` failure. A missing journal socket is not
a sink construction error: construction succeeds, and delivery reports an export failure.

## Failure reporting

Encode failures (empty attribute key or field name over 64 bytes) and send failures (missing
or invalid socket path, `sendto` errno, non-Linux `ENOSYS`, or an IO exception) are returned
as `SinkError` values:

- `operation = "encode"` for field/encoding failures;
- `operation = "export"` for socket and send failures, with `details` carrying `errno <code>`
  for a native errno result (or the exception text through `SinkError.ofException`).

`Otel.LogSink.create` normalizes these results, reports each failed batch once as a
`SinkFailure` (carrying the sink name and `SinkError`) through the configured
`SinkFailureReporter`, and counts `failedRecords`/`failedBatches` in `SinkStats`; it never
throws to `Logger.log`/`Logger.logSync` or other callers. A failing journald sink does not
prevent other configured sinks in the same logger from receiving the record. No partial
datagram is sent for an encode failure, and a batch stops at its first encode or send
failure.

## Limitations

- **No `memfd` fallback:** records are always sent as a single Unix datagram. A datagram
  rejected by the kernel (for example `EMSGSIZE` for a record larger than the socket/datagram
  limit) is reported as an `export` failure and counted; there is no large-record fallback.
- **Unix socket path length:** paths that do not fit in `sun_path` (including the trailing
  NUL) fail with `ENAMETOOLONG` as an `export` failure.
- **Field-name length boundary:** this package accepts generated attribute field names up to
  and including 64 bytes and fails longer names with an `encode` error. systemd's own field
  name limit may be 63 bytes, so a 64-byte field name may be rejected by journald and
  reported as an `export` failure.
- **Platform:** native socket delivery is Linux-only; non-Linux builds compile but every send
  returns `ENOSYS` and reports an `export` failure.
- **No automatic retry:** failed batches are reported once and counted; failed records are
  not retried.

## Build and tests

The root dev shell supplies Lean 4.35.0, Lake, a C compiler and `python3`. Run the package
commands from `packages/journald`:

```bash
cd packages/journald && nix develop ../.. -c lake build
cd packages/journald && nix develop ../.. -c lake test
```

`lake test` runs the package `test_driver`: `encode-smoke`, then `sink-smoke`, then
`python3 tests/check_isolation.py`. Each executable and the isolation script can also be run
directly:

```bash
cd packages/journald && nix develop ../.. -c lake exe encode-smoke
cd packages/journald && nix develop ../.. -c lake exe sink-smoke
cd packages/journald && nix develop ../.. -c python3 tests/check_isolation.py
```

- `encode-smoke` exercises the pure encoder (`priority`, `attributeFieldName`, `fields`,
  `encodeField`, `encodeRecord`) in process and prints `PASS JRD1` only after every encoder
  relation holds.
- `sink-smoke` starts the local stdlib-only `tests/journald_peer.py` `AF_UNIX`/`SOCK_DGRAM`
  peer in a temporary directory, delivers records through `Otel.Journald.sink`, and prints
  `PASS JRD2`, `PASS JRD3` and `PASS JRD4` after the field-mapping, newline/binary-safe and
  failure-isolation checks hold.
- `check_isolation.py` statically checks root and API isolation, the package lakefile and
  manifest pins, allowed module imports, the Linux guard and portable `ENOSYS` branch of the
  C shim (including compiling it in both Linux and `-U__linux__` modes), and that the package
  toolchain matches the root toolchain; it prints `PASS ISOLATION1` on success.

Each smoke contract lives alongside its fixtures in `tests/encode.contract.md` and
`tests/sink.contract.md`. The root gate (`nix develop -c lake build` and
`nix develop -c lake test` from the repository root) does not require this package, and
`check_isolation.py` confirms root/API files contain no reference to it.

## Layout

- `lakefile.lean` — package metadata, the single `../api` path requirement, the `OtelJournald`
  library, the `journaldNative` `extern_lib` C build, `encode-smoke`/`sink-smoke` executables
  and the test driver.
- `lean-toolchain` — `leanprover/lean4:v4.35.0`.
- `lake-manifest.json` — tracked manifest with the API path package and inherited LeanIn pin.
- `Otel/Journald.lean` — root aggregator module publicly importing the encoder and sink.
- `Otel/Journald/Encode.lean` — pure journald protocol encoder: `priority`,
  `attributeFieldName`, `encodeAttributeValue`, `renderBody`, `identifier`, `encodeField`,
  `fields` and `encodeRecord`.
- `Otel/Journald/Socket.lean` — native binding (`Otel.Journald.Socket.sendDatagram`) mapping
  `lean_journald_send` results and IO exceptions to `SinkError`.
- `Otel/Journald/Sink.lean` — public `Otel.Journald.sink` constructor over
  `Otel.LogSink.create`.
- `c/journald_socket.c` — Linux `AF_UNIX`/`SOCK_DGRAM` `sendto` shim with a portable
  non-Linux `ENOSYS` branch.
- `tests/encode.contract.md` and `tests/EncodeSmoke.lean` — encoder behavior contract and
  smoke executable (`JRD1`).
- `tests/sink.contract.md`, `tests/SinkSmoke.lean` and `tests/journald_peer.py` — loopback
  field-mapping, newline/binary-safe and failure-isolation contracts and fixtures
  (`JRD2`–`JRD4`).
- `tests/check_isolation.py` — package/root/API isolation, manifest, import, C-shim portability
  and toolchain check (`ISOLATION1`).
- `README.md` — this page.
