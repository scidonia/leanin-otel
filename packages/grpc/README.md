# leanin-otel-grpc

An optional LeanIn OpenTelemetry gRPC package: a standalone Lake package pinned to the published
`leanin-grpc` release, providing OTLP/gRPC exporters for traces, logs and metrics over one reused
gRPC channel.

## Release and pins

The package requires the published `leanin-grpc` release tag `v0.2.1`
(commit `9e0ff3af072a168b3a8003281e93884e581eb06c`). Its direct and transitive pins are:

| Dependency | Tag / version | Commit |
| --- | --- | --- |
| `leanin-grpc` | `v0.2.1` | `9e0ff3af072a168b3a8003281e93884e581eb06c` |
| `sc-http-lean` (`http`) | `v0.34.3` | `e51a749c06958cfa45f1b640d670bad9dcec1b6e` |
| `transport-leanin` (subpackage of `sc-http-lean`) | `v0.34.3` | `e51a749c06958cfa45f1b640d670bad9dcec1b6e` |
| `transport-std` (subpackage of `sc-http-lean`, via root `leanin-otel`) | `v0.34.3` | `e51a749c06958cfa45f1b640d670bad9dcec1b6e` |
| `LeanIn` (`leanin`) | `v0.36.0` | `02b5feb520ee03e2a33eef7cb38591c84be6e70a` |
| `sc_tls` | `v0.9.0` | `d6496a88f9a08288b9fb418a40144095175deb86` |
| `protobuf` (`Lean-zh/protobuf`) | `v0.4.0` | `406da521c0ebb47207be28e3d9ef738de95a4dd3` |
| `binary` (`Lean-zh/binary`, transitive) | pinned revision | `c1adb7380ea3a538cd800bc5974a1fa05d8b488e` |

Lean itself is pinned to `leanprover/lean4:v4.35.0` in `lean-toolchain`.

## Optional-package isolation

This package has its own `lakefile.lean`, `lake-manifest.json` and `lean-toolchain`. It requires
the root `leanin-otel` package by path to reuse the `Otel.Otlp.Protobuf` encoders and the
`Otel.Export` types. The root `leanin-otel` package, its `lakefile.lean`/`lake-manifest.json`,
`packages/api` and the test suite do not require `packages/grpc`, `leanin-grpc`, OpenSSL, libuv
or Go, and no core package links gRPC or native TLS libraries.

## Configuration

The package carries its own OTLP/gRPC environment parser in `Otel.Grpc.Config`; the root
`Otel.Config` parses only the HTTP OTLP protocols. `Otel.Grpc.Config.parse : List (String ×
String) → ParseResult` is pure and deterministic over an explicit environment list, with
duplicate keys resolving to the last occurrence. `Otel.Grpc.Config.fromEnvironment : IO
ParseResult` reads only the recognized variable names below through the process environment.
`ParseResult` holds the resolved `Config` and a list of `Warning` values, each with a
`WarningCode` (`invalidBool`, `unsupportedExporter`, `conflictingExporterNone`,
`unsupportedProtocol`, `invalidEndpoint`, `invalidDuration`, `invalidHeader`), the variable name,
the offending raw value when applicable, and a message.

The recognized settings are generic and per-signal (traces, logs, metrics) variants:

- `OTEL_SDK_DISABLED` — `true` disables every signal; `false` (default) leaves signals to the
  endpoint/exporter selection; an invalid value warns `invalidBool` and falls back to `false`.
- `OTEL_EXPORTER_OTLP_PROTOCOL` and `OTEL_EXPORTER_OTLP_{TRACES,LOGS,METRICS}_PROTOCOL` —
  `grpc` is accepted case-insensitively after trimming and is the default when unset. Any other
  nonempty value stores the value, warns `unsupportedProtocol` naming the variable and value, and
  disables that signal; a per-signal protocol overrides the generic protocol.
- `OTEL_EXPORTER_OTLP_ENDPOINT` and per-signal endpoints — an `http://` endpoint selects
  cleartext h2c and an `https://` endpoint selects TLS. An omitted port defaults to `4317`, and
  the host is lowercased. Endpoints with a path other than empty or `/`, a query, a fragment,
  userinfo, or a scheme other than `http`/`https` warn `invalidEndpoint` and disable the signal.
  A per-signal endpoint overrides the generic endpoint for that signal. A present endpoint
  enables `otlp` for its signal by default when no exporter list is set; when the exporter list
  selects `otlp` and neither the generic nor the signal endpoint variable is set, the signal
  uses the default endpoint `http://localhost:4317` (cleartext).
- `OTEL_{TRACES,LOGS,METRICS}_EXPORTER` — comma-separated, case-insensitive exporter list;
  `otlp` selects the OTLP/gRPC exporter and `none` disables the signal. An unset or empty list
  selects `otlp` when the signal has a resolved endpoint. `none` combined with other tokens
  warns `conflictingExporterNone` and disables the signal; unknown tokens warn
  `unsupportedExporter` and are ignored.
- `OTEL_EXPORTER_OTLP_HEADERS` and per-signal headers — comma-separated `key=value` entries
  whose keys and values are trimmed and percent-decoded; empty entries are skipped, malformed
  entries or empty keys warn `invalidHeader` and are ignored, and duplicate keys resolve to the
  last entry. Per-signal headers are merged over the generic headers. Exporters validate every
  header as ASCII gRPC metadata at construction time.
- `OTEL_EXPORTER_OTLP_TIMEOUT` and per-signal timeouts — nonnegative decimal milliseconds,
  default `10000`; an invalid value warns `invalidDuration` and uses the resolved fallback
  (`10000` for the generic variable, the generic timeout for a signal variable). A value of `0`
  omits the gRPC deadline; a positive value sets the per-export deadline.
- TLS trust and identity — `OTEL_EXPORTER_OTLP_CERTIFICATE` (CA file),
  `OTEL_EXPORTER_OTLP_CLIENT_CERTIFICATE`, `OTEL_EXPORTER_OTLP_CLIENT_KEY` and
  `OTEL_EXPORTER_OTLP_TLS_SERVER_NAME`, plus per-signal forms such as
  `OTEL_EXPORTER_OTLP_TRACES_TLS_SERVER_NAME`. Generic values are inherited and per-signal
  values override them. `https://` endpoints use these settings with verified TLS; `http://`
  endpoints use cleartext and ignore them. A client certificate and client key are required
  together, and the server name must be a valid TLS server name.

`Otel.Grpc.Client.new` refuses configurations with no enabled signal, missing endpoints, enabled
signals whose endpoints or TLS settings differ, or invalid TLS settings with a configure error.
Exporter construction validates the signal's enabled flag, protocol, endpoint agreement with the
shared channel, headers and TLS settings, and refuses invalid configurations instead of
returning a no-op exporter. Configure errors carry `operation = "configure"`, `status = none`,
`details = ""`, and a message of the form `otlp/grpc <subject> refused: <reason>`.

## Client and exporters

`Otel.Grpc.Client` is an opaque handle owning at most one `GrpcLeanin.Channel` and one LeanIn
executor/carrier service loop. `Otel.Grpc.Client.new : Config → IO (Except ExportError Client)`
validates the shared transport, creates the channel and waits until it is ready or refused.
Unary calls are serialized on the channel's worker lane, so every batch and all three signal
exporters built against one client reuse the same channel and connection. Read-only accessors
`Otel.Grpc.Client.authority` (`host[:port]`) and `Otel.Grpc.Client.security` (`cleartext` or
`tls`) expose the shared transport. `Otel.Grpc.Client.close : Client → IO (Option ExportError)`
is idempotent, closes the channel and stops the carrier task; an export submitted after close
returns `operation = "export"`, `status = none`, `details = "client closed"` without touching the
channel.

`Otel.Grpc.Client.unary` is an export-internal helper used by `Otel.Grpc.Exporter` to submit one
encoded unary call on the shared channel. It is not an advertised consumer entry point; use the
signal exporters below.

The package exports three constructors, each taking the shared client and the resolved
configuration and returning `Except ExportError (Exporter α)`:

- `Otel.Grpc.tracesExporter` — exporter name `otlp-grpc-traces`, encoding batches with
  `Otel.Otlp.Protobuf.encodeTraces` and calling
  `/opentelemetry.proto.collector.trace.v1.TraceService/Export`.
- `Otel.Grpc.logsExporter` — exporter name `otlp-grpc-logs`, encoding with
  `Otel.Otlp.Protobuf.encodeLogs` and calling
  `/opentelemetry.proto.collector.logs.v1.LogsService/Export`.
- `Otel.Grpc.metricsExporter` — exporter name `otlp-grpc-metrics`, encoding with
  `Otel.Otlp.Protobuf.encodeMetrics` and calling
  `/opentelemetry.proto.collector.metrics.v1.MetricsService/Export`.

Each `export` sends one unary call per batch with the signal's configured headers as call
metadata and the signal's timeout as the call deadline. An empty batch still sends one unary
call with the encoder's zero-byte payload and expects one OK response message.

## Error mapping

Export failures are returned as `Otel.Export.ExportError` with `operation`, `message`, `details`
and optional numeric `status`:

- A non-OK gRPC status (including `deadlineExceeded` code 4 and `cancelled` code 1) maps to
  `operation = "export"`, `status = some <code number>`, `details` equal to the raw gRPC status
  message, and message
  `otlp/grpc <signal> export failed: gRPC status <code name> (<number>): <message>`. Code names
  are the `Grpc.StatusCode` constructor names (`cancelled`, `deadlineExceeded`, `unavailable`,
  `invalidArgument`, and so on; unrecognized as `unrecognized`).
- Protocol errors map to `operation = "export"` and `status = some (GrpcLeanin.Error.code
  error).number` (13 for protocol errors), with the error's message in `details`. An OK response
  carrying no response message is a protocol error with details
  `unary response carried no message`.
- Owner-lane refusals map to `operation = "export"` and `status = some (GrpcLeanin.Error.code
  error).number` (9 for owner-lane refusals), with the error's message in `details`.
- Dispatch failures and exceptions map to `operation = "export"`, `status = none`, and the
  exception detail in `details`; a closed client returns `details = "client closed"` and message
  `otlp/grpc <signal> export failed: client closed`.
- An OK status with one response message succeeds even when that response message is zero bytes.
  Missing response messages fail as a protocol error; empty batches use the same success
  contract.
- `Otel.Grpc.Client.close` returns `none` on success and on repeated close; a close failure maps
  to `operation = "close"` with the gRPC code number as `status` or `status = none` for an
  exception.

## Build, test and smoke

The root dev shell supplies the tools the optional package needs (`go` for the loopback peers,
`bash`, a C compiler, OpenSSL headers and libraries, `pkg-config`, and `python3` for the pin
check). Build and run the package from `packages/grpc`:

```bash
cd packages/grpc && nix develop ../.. -c lake build
cd packages/grpc && nix develop ../.. -c lake test
```

`lake test` runs the package's `test_driver`, which runs `grpc-h2c-smoke` and then
`grpc-otlp-smoke`. On success `grpc-h2c-smoke` prints the lines `PASS SMOKE-ECHO` then
`PASS SMOKE-EMPTY`; `grpc-otlp-smoke` runs the rows `CONFIG1`, `EXPORT1`, `ERROR1`,
`DEADLINE1`, `CANCEL1`, `EMPTY1` and `TLS1`, printing `PASS <id>` or `FAIL <id>: <detail>` per
row and exiting nonzero when a row fails. Each executable can also be invoked directly:

```bash
cd packages/grpc && nix develop ../.. -c lake exe grpc-h2c-smoke
cd packages/grpc && nix develop ../.. -c lake exe grpc-otlp-smoke
```

The real-collector loopback smoke script requires an explicit absolute collector executable in
`OTELCOL_BIN`, for example:

```bash
cd packages/grpc && OTELCOL_BIN=/nix/store/2kwgw3pzjyvl58k5iqici4zj9k7jnm9x-otelcol-0.151.0/bin/otelcol nix develop ../.. -c bash tests/otelcol-smoke.sh
```

It starts the collector with a temporary configuration on a free loopback port, runs
`grpc-collector-smoke` to export one span, one log and one metric over loopback OTLP/gRPC,
checks the collector debug output for the three markers, and prints `PASS COLLECTOR1` (or
`FAIL COLLECTOR1: <detail>` and exits nonzero). An unset, relative or non-executable
`OTELCOL_BIN` fails. The collector smoke is not part of `lake test`: it depends on a host-provided
`otelcol` binary outside the repository and the Nix flake, so it is not hermetic and must be
invoked explicitly.

Run the pin check from the repository root; it reads `packages/grpc/lake-manifest.json` and
`packages/grpc/README.md`:

```bash
nix develop -c python3 packages/grpc/tests/check_pins.py
```

It prints `PASS PINS1` and exits 0 when every manifest pin and README pin row matches; any
mismatch prints `FAIL PINS1: <detail>` and exits nonzero.

## Layout

- `lakefile.lean` — package metadata, pinned requirements including the path requirement on the
  root `leanin-otel` package, the `OtelGrpc` library, the `grpc-h2c-smoke`, `grpc-otlp-smoke`
  and `grpc-collector-smoke` executables, and the test driver.
- `Otel/Grpc/Config.lean` — package-local OTLP/gRPC environment configuration parser
  (`Otel.Grpc.Config.parse` and `fromEnvironment`), endpoint/security/TLS resolution and
  deterministic warnings.
- `Otel/Grpc/Client.lean` — opaque `Otel.Grpc.Client` owning one reused channel and service
  loop (`Client.new`, `Client.close`, `Client.authority`, `Client.security`, and the
  export-internal `Client.unary` helper).
- `Otel/Grpc/Exporter.lean` — `Otel.Grpc.tracesExporter`, `logsExporter` and `metricsExporter`
  over the root `Otel.Otlp.Protobuf` encoders and the fixed OTLP gRPC paths.
- `tests/Smoke.lean` — loopback cleartext h2c unary smoke check over an explicit `.cleartext`
  `GrpcLeanin` channel: an echo call whose response payload must equal the request payload and an
  empty-response call whose response payload must be zero bytes.
- `tests/peer/` — stdlib-only Go loopback h2c peer serving the `Echo` and `Empty` unary paths on
  `127.0.0.1:0`.
- `tests/otlp/OtlpGrpcSmoke.lean` — loopback OTLP/gRPC smoke executable covering configuration
  parsing and refusals (`CONFIG1`), shared-channel export of all three signals (`EXPORT1`), non-OK
  status mapping (`ERROR1`), deadline (`DEADLINE1`), cancellation (`CANCEL1`), empty and
  missing-response behavior (`EMPTY1`), and verified TLS (`TLS1`).
- `tests/otlp-peer/` — stdlib-only Go loopback gRPC peer serving the three OTLP export paths and
  a control path over cleartext h2c or TLS, with metadata-selected response modes.
- `tests/collector/CollectorSmoke.lean` — loopback real-collector smoke executable exporting one
  span, log and metric over OTLP/gRPC using configuration from `OTEL_EXPORTER_OTLP_ENDPOINT` and
  `OTEL_EXPORTER_OTLP_PROTOCOL`.
- `tests/otelcol-smoke.sh` — real-collector smoke script requiring an absolute `OTELCOL_BIN`,
  starting a temporary-config loopback collector, invoking `grpc-collector-smoke`, and checking
  the collector debug output.
- `tests/grpc.contract.md` — the package's behavior contract: provenance (`PINS1`), loopback h2c
  smoke (`SMOKE1`), OTLP/gRPC configuration, export, error, deadline, cancellation, empty-response
  and TLS scenarios (`CONFIG1`, `EXPORT1`, `ERROR1`, `DEADLINE1`, `CANCEL1`, `EMPTY1`, `TLS1`),
  and real-collector smoke (`COLLECTOR1`).
- `tests/check_pins.py` — Python stdlib check binding the manifest pins to the pin table above.
