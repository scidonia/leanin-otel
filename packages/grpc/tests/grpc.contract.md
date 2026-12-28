# Optional gRPC package behavior contract

## Scenarios

### PINS1 — Package provenance and manifest pin resolution

**Actor:** An external repository verifier (developer or CI) reading the optional package's
tracked metadata files through a process invocation.

**Boundary:** From the repository checkout root, the invocation
`nix develop -c python3 packages/grpc/tests/check_pins.py` reads
`packages/grpc/lake-manifest.json` as JSON and `packages/grpc/README.md` as Markdown.

**Given:** The `packages/grpc` package exists with tracked `lake-manifest.json` and `README.md`.

**When:** The verifier runs `nix develop -c python3 packages/grpc/tests/check_pins.py` from the
checkout root.

**Then:**
- The manifest's top-level `name` is `«leanin-otel-grpc»`.
- The manifest `packages` entry named `«leanin-grpc»` has `type == "git"`,
  `inherited == false`, `inputRev == "v0.2.1"`, and
  `rev == "9e0ff3af072a168b3a8003281e93884e581eb06c"`.
- Every direct git requirement in the manifest (`type == "git"` and `inherited == false`) binds
  its `name` to the exact `inputRev`/`rev` pair in the table below, and its `inputRev` is a
  non-empty released tag matching `^v[0-9]+\.[0-9]+\.[0-9]+$`:

  | Manifest `name` | `inputRev` | `rev` |
  | --- | --- | --- |
  | `«leanin-grpc»` | `v0.2.1` | `9e0ff3af072a168b3a8003281e93884e581eb06c` |
  | `http` | `v0.34.3` | `e51a749c06958cfa45f1b640d670bad9dcec1b6e` |
  | `«transport-leanin»` | `v0.34.3` | `e51a749c06958cfa45f1b640d670bad9dcec1b6e` |
  | `leanin` | `v0.36.0` | `02b5feb520ee03e2a33eef7cb38591c84be6e70a` |
  | `sc_tls` | `v0.9.0` | `d6496a88f9a08288b9fb418a40144095175deb86` |
  | `protobuf` | `v0.4.0` | `406da521c0ebb47207be28e3d9ef738de95a4dd3` |

- The inherited `binary` entry remains inherited (`inherited == true`, `inputRev == null`,
  `rev == "c1adb7380ea3a538cd800bc5974a1fa05d8b488e"`).
- The inherited `«transport-std»` entry has `type == "git"`,
  `url == "https://github.com/scidonia/sc-http-lean.git"`, `subDir == "packages/transport-std"`,
  `inherited == true`, `inputRev == "v0.34.3"`, and
  `rev == "e51a749c06958cfa45f1b640d670bad9dcec1b6e"`.
- In the README pin table, each Markdown table row binds its dependency label in the first cell
  to the tag/version cell and commit cell in that same row, matching the manifest entry for that
  dependency:

  | First cell (dependency) | Tag/version cell | Commit cell |
  | --- | --- | --- |
  | `leanin-grpc` | `v0.2.1` | `9e0ff3af072a168b3a8003281e93884e581eb06c` |
  | `sc-http-lean` (`http`) | `v0.34.3` | `e51a749c06958cfa45f1b640d670bad9dcec1b6e` |
  | `transport-leanin` (subpackage of `sc-http-lean`) | `v0.34.3` | `e51a749c06958cfa45f1b640d670bad9dcec1b6e` |
  | `transport-std` (subpackage of `sc-http-lean`, via root `leanin-otel`) | `v0.34.3` | `e51a749c06958cfa45f1b640d670bad9dcec1b6e` |
  | `LeanIn` (`leanin`) | `v0.36.0` | `02b5feb520ee03e2a33eef7cb38591c84be6e70a` |
  | `sc_tls` | `v0.9.0` | `d6496a88f9a08288b9fb418a40144095175deb86` |
  | `protobuf` (`Lean-zh/protobuf`) | `v0.4.0` | `406da521c0ebb47207be28e3d9ef738de95a4dd3` |
  | `binary` (`Lean-zh/binary`, transitive) | `pinned revision` | `c1adb7380ea3a538cd800bc5974a1fa05d8b488e` |

- The process exits 0 when every relation holds and nonzero when any manifest or README pin
  relation is broken.

**Why:** The optional package must be pinned to the published `leanin-grpc` release and its
released dependency tags, recorded consistently in its manifest and README.

### SMOKE1 — Loopback cleartext h2c unary smoke including zero-byte response

**Actor:** A developer or CI process invoking the optional package's test command.

**Boundary:** From `packages/grpc`, the invocation `nix develop ../.. -c lake test`, which runs
the `grpc-h2c-smoke` executable driving `GrpcLeanin.unary` over an explicit `.cleartext` channel
against the loopback h2c peer spawned from `packages/grpc/tests/peer` on `127.0.0.1:0`.

**Given:** A loopback h2c peer served by the package's stdlib-only Go fixture, using no TLS,
external network or certificates.

**When:** The developer runs `nix develop ../.. -c lake test` from `packages/grpc`.

**Then:**
- The process exits 0.
- Standard output contains the exact lines `PASS SMOKE-ECHO` then `PASS SMOKE-EMPTY`, one per
  line in that order, and no line starting with `FAIL `.
- `PASS SMOKE-ECHO` is emitted only after the echo unary call returns status `.ok`,
  `trailersOnly == false`, and a response payload byte-equal to the request payload `0a 02 68 69`.
- `PASS SMOKE-EMPTY` is emitted only after the empty-response unary call returns status `.ok`,
  `trailersOnly == false`, a response payload of size 0, and payload bytes equal to empty.
- On any failing row the executable prints `FAIL SMOKE-ECHO: <detail>` or
  `FAIL SMOKE-EMPTY: <detail>` and exits nonzero.

**Why:** The optional package's smoke path must demonstrate a working loopback cleartext h2c
unary call through `GrpcLeanin.unary` for both a non-empty response and a zero-byte response.

### CONFIG1 — OTLP/gRPC configuration parsing and configure refusal

**Actor:** An external developer or CI verifier invoking the optional package's OTLP/gRPC smoke
executable.

**Boundary:** From `packages/grpc`, the process invocation
`nix develop ../.. -c lake exe grpc-otlp-smoke`, observing its standard output lines and exit
status. The `CONFIG1` row exercises configuration parsing and configure refusal in-process
without opening a network connection.

**Given:** The optional `leanin-otel-grpc` package provides the `grpc-otlp-smoke` executable and
its `CONFIG1` row, with no external collector, network, clock or filesystem dependency.

**When:** The verifier runs `nix develop ../.. -c lake exe grpc-otlp-smoke` from
`packages/grpc`.

**Then:**
- The process exits 0, standard output contains the exact line `PASS CONFIG1`, and no line
  starts with `FAIL `.
- `PASS CONFIG1` is emitted only after every configuration relation below holds.
- Parsing the empty environment yields traces, logs and metrics with `enabled == false`,
  `protocol == "grpc"` and `timeoutMs == 10000`, trace `endpoint == none`, and a warnings list
  of length 0.
- `OTEL_EXPORTER_OTLP_ENDPOINT=http://Collector.Test` enables all three signals; each enabled
  signal's endpoint has `host == "collector.test"` (lowercased), `port == 4317`,
  `security == .cleartext`, `endpoint.scheme == "http"` and
  `endpoint.authority == "collector.test:4317"`, with warnings length 0.
- `OTEL_EXPORTER_OTLP_ENDPOINT=https://collector.test:8443` yields an endpoint with
  `host == "collector.test"`, `port == 8443`, `security == .tls` and `scheme == "https"`.
- With `OTEL_EXPORTER_OTLP_ENDPOINT=http://h:4317`,
  `OTEL_EXPORTER_OTLP_HEADERS="a=one%20two,b=2,a=three,broken"` and
  `OTEL_EXPORTER_OTLP_TRACES_HEADERS="a=5,c=4,=bad"`, trace headers bind `a -> "5"`, `b -> "2"`
  and `c -> "4"`, log headers bind `a -> "three"`, and warnings contain `invalidHeader` for
  both `OTEL_EXPORTER_OTLP_HEADERS` and `OTEL_EXPORTER_OTLP_TRACES_HEADERS`.
- With `OTEL_EXPORTER_OTLP_TIMEOUT=2500`, `OTEL_EXPORTER_OTLP_TRACES_TIMEOUT=0` and
  `OTEL_EXPORTER_OTLP_LOGS_TIMEOUT=nope`, traces bind `timeoutMs == 0`, logs bind
  `timeoutMs == 2500`, and warnings contain `invalidDuration` for
  `OTEL_EXPORTER_OTLP_LOGS_TIMEOUT`.
- `OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf` disables traces, logs and metrics, stores
  `protocol == "http/protobuf"`, and emits an `unsupportedProtocol` warning for
  `OTEL_EXPORTER_OTLP_PROTOCOL`; with generic `OTEL_EXPORTER_OTLP_PROTOCOL=grpc` and per-signal
  `OTEL_EXPORTER_OTLP_TRACES_PROTOCOL=http/json`, traces are disabled while logs and metrics
  remain enabled, with an `unsupportedProtocol` warning for
  `OTEL_EXPORTER_OTLP_TRACES_PROTOCOL`.
- Endpoints carrying path `/v1/traces`, a query, userinfo, or scheme `ftp` each emit an
  `invalidEndpoint` warning for `OTEL_EXPORTER_OTLP_ENDPOINT` (and the path case disables all
  three signals); per-signal `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT=http://b:4318` overrides
  generic `OTEL_EXPORTER_OTLP_ENDPOINT=http://a:4317` for traces while logs inherit `a:4317`
  cleartext.
- `OTEL_TRACES_EXPORTER=otlp` with `OTEL_LOGS_EXPORTER=none` and
  `OTEL_METRICS_EXPORTER=none`, without an endpoint variable, enables traces with endpoint
  `localhost:4317` `.cleartext` and disables logs; `OTEL_TRACES_EXPORTER=none,otlp` emits
  `conflictingExporterNone` for `OTEL_TRACES_EXPORTER` and disables traces; unknown
  `OTEL_TRACES_EXPORTER=zipkin` emits `unsupportedExporter` for `OTEL_TRACES_EXPORTER` and
  disables traces; `OTEL_SDK_DISABLED=true` disables all signals, while invalid
  `OTEL_SDK_DISABLED=yes` falls back to `sdkDisabled == false` with an `invalidBool` warning for
  `OTEL_SDK_DISABLED`.
- Generic TLS variables `OTEL_EXPORTER_OTLP_CERTIFICATE=/ca.pem`,
  `OTEL_EXPORTER_OTLP_CLIENT_CERTIFICATE=/client.pem`,
  `OTEL_EXPORTER_OTLP_CLIENT_KEY=/key.pem` and
  `OTEL_EXPORTER_OTLP_TLS_SERVER_NAME=collector.example` inherit into logs, while per-signal
  `OTEL_EXPORTER_OTLP_TRACES_TLS_SERVER_NAME=traces.example` overrides traces to
  `traces.example` and traces still inherit client key `/key.pem`.
- Configuration refusals have `operation == "configure"`, `status == none` and `details == ""`,
  and their message contains the named reason: `Client.new` refuses no enabled signals with
  `no enabled OTLP/gRPC signal`, mismatched enabled endpoints with
  `endpoint mismatch across enabled signals`, an invalid TLS server name `bad name` with
  `invalid TLS configuration`, and a client certificate without client key with
  `invalid TLS configuration`; exporter constructors refuse a disabled signal with
  `signal is disabled`, protocol `http/json` with
  `unsupported protocol 'http/json' (supported: grpc)`, a missing endpoint with
  `missing endpoint`, an endpoint differing from the shared channel with
  `endpoint differs from shared channel`, header `X-Bad` with `invalid header 'X-Bad':`, and
  invalid TLS server name `bad name` with `invalid TLS configuration`.
- On a failing relation the process prints `FAIL CONFIG1: <detail>` and exits nonzero.

**Why:** The optional OTLP/gRPC package must parse standard OTLP environment configuration and
refuse incompatible or invalid exporter configurations deterministically.

### EXPORT1 — Loopback peer receives exact protobuf OTLP exports on one reused channel

**Actor:** An external developer or CI verifier invoking the optional package's OTLP/gRPC smoke
executable, with a loopback Go OTLP peer as the external network boundary.

**Boundary:** From `packages/grpc`, the process invocation
`nix develop ../.. -c lake exe grpc-otlp-smoke` together with the loopback cleartext h2c peer
started on `127.0.0.1:0` from `packages/grpc/tests/otlp-peer` and the peer control RPC read
after exports.

**Given:** The stdlib-only Go peer serves the three fixed OTLP export paths and the control path
`/leanin.otel.grpc.smoke.OtlpControl/State` on `127.0.0.1:0`, with one temporary directory per
peer and no external network, LLM or real collector; `GOPROXY=off`, `GOSUMDB=off`, `GOWORK=off`
and `GOTOOLCHAIN=local` are set for the fixture.

**When:** The verifier runs `nix develop ../.. -c lake exe grpc-otlp-smoke` from
`packages/grpc`.

**Then:**
- The process exits 0, standard output contains the exact line `PASS EXPORT1`, and no line
  starts with `FAIL `.
- `PASS EXPORT1` is emitted only after every export and channel relation below holds.
- Constructing the shared client and the three exporters from the peer configuration succeeds;
  the exporters are named exactly `otlp-grpc-traces`, `otlp-grpc-logs` and `otlp-grpc-metrics`.
- Two trace batches with `span-1` and `span-2`, two log batches with `log-1` and `log-2`, and
  two metric batches with `metric-1` and `metric-2` each return `ok ()`.
- The peer control state binds `connections == 1` distinct TCP connections carrying OTLP
  requests across all six exports and `streams == 6`.
- The peer records exactly six requests in export order, each binding its `path`, `payloadHex`
  and `wireValid`: the traces path
  `/opentelemetry.proto.collector.trace.v1.TraceService/Export` with `payloadHex` equal to the
  lowercase hex of `Otel.Otlp.Protobuf.encodeTraces` for `[sampleSpan "span-1"]` then
  `[sampleSpan "span-2"]`; the logs path
  `/opentelemetry.proto.collector.logs.v1.LogsService/Export` with hex equal to
  `Otel.Otlp.Protobuf.encodeLogs` for `[sampleLog "log-1"]` then `[sampleLog "log-2"]`; the
  metrics path `/opentelemetry.proto.collector.metrics.v1.MetricsService/Export` with hex equal
  to `Otel.Otlp.Protobuf.encodeMetrics` for `[sampleMetric "metric-1"]` then
  `[sampleMetric "metric-2"]`; every `wireValid == true`.
- On every request the peer metadata binds generic header `x-generic == "base"`, per-signal
  override `x-override` equal to `traces`/`logs`/`metrics` for that signal, and signal header
  `x-traces == "1"`, `x-logs == "1"`, or `x-metrics == "1"` on the corresponding signal.
- `Client.close` returns `none` on both the first and second consecutive calls, and a subsequent
  trace export returns an error with `operation == "export"`, `status == none`,
  `details == "client closed"` and message exactly
  `"otlp/grpc traces export failed: client closed"`.
- On a failing relation the process prints `FAIL EXPORT1: <detail>` and exits nonzero.

**Why:** The optional package must deliver byte-exact OTLP protobuf payloads for all three
signals over a single reused loopback gRPC channel and expose idempotent shutdown.

### ERROR1 — Non-OK gRPC statuses map to the export error contract

**Actor:** An external developer or CI verifier invoking the optional package's OTLP/gRPC smoke
executable, with the loopback peer supplying non-OK gRPC statuses.

**Boundary:** From `packages/grpc`, the process invocation
`nix develop ../.. -c lake exe grpc-otlp-smoke` with the loopback h2c peer on `127.0.0.1:0`
selecting responses through `x-smoke-mode` request metadata.

**Given:** The loopback Go peer serves `unavailable` (grpc-status 14, detail `peer unavailable`)
and `invalid-argument` (grpc-status 3, detail `peer invalid argument`) modes, with no external
network.

**When:** The verifier runs `nix develop ../.. -c lake exe grpc-otlp-smoke` from
`packages/grpc`.

**Then:**
- The process exits 0, standard output contains the exact line `PASS ERROR1`, and no line
  starts with `FAIL `.
- `PASS ERROR1` is emitted only after both status mappings below hold.
- Exporting a trace batch in peer mode `unavailable` returns an error with
  `operation == "export"`, `status == some 14`, `details == "peer unavailable"` and message
  exactly
  `"otlp/grpc traces export failed: gRPC status unavailable (14): peer unavailable"`.
- Exporting a trace batch in peer mode `invalid-argument` returns an error with
  `operation == "export"`, `status == some 3`, `details == "peer invalid argument"` and message
  exactly
  `"otlp/grpc traces export failed: gRPC status invalidArgument (3): peer invalid argument"`.
- On a failing relation the process prints `FAIL ERROR1: <detail>` and exits nonzero.

**Why:** The optional package must map non-OK gRPC statuses to structured export errors with
the original status code, detail and message.

### DEADLINE1 — Deadline exceeded maps to gRPC status 4 without hanging

**Actor:** An external developer or CI verifier invoking the optional package's OTLP/gRPC smoke
executable, with the loopback peer delaying its response.

**Boundary:** From `packages/grpc`, the process invocation
`nix develop ../.. -c lake exe grpc-otlp-smoke` with the loopback h2c peer on `127.0.0.1:0` in
`x-smoke-mode=slow-deadline` mode and trace timeout `100` ms via
`OTEL_EXPORTER_OTLP_TRACES_TIMEOUT`.

**Given:** The loopback Go peer delays past the 100 ms test deadline before responding, live
clock timers arm the gRPC deadline, a 5 s watchdog bounds the call as a failure bound only, and
no external network is used.

**When:** The verifier runs `nix develop ../.. -c lake exe grpc-otlp-smoke` from
`packages/grpc`.

**Then:**
- The process exits 0, standard output contains the exact line `PASS DEADLINE1`, and no line
  starts with `FAIL `.
- `PASS DEADLINE1` is emitted only after the export returns the mapped deadline error.
- Exporting a trace batch returns an error (not success) with `operation == "export"`,
  `status == some 4`, `details == "deadline exceeded"` and message exactly
  `"otlp/grpc traces export failed: gRPC status deadlineExceeded (4): deadline exceeded"`.
- The call completes within the 5 s failure bound; the watchdog is never the asserted outcome.
- On a failing relation the process prints `FAIL DEADLINE1: <detail>` and exits nonzero.

**Why:** The optional package must terminate a deadline-exceeded export with the mapped gRPC
status 4 error rather than hanging.

### CANCEL1 — Cancelled gRPC status maps to status 1

**Actor:** An external developer or CI verifier invoking the optional package's OTLP/gRPC smoke
executable, with the loopback peer returning CANCELLED.

**Boundary:** From `packages/grpc`, the process invocation
`nix develop ../.. -c lake exe grpc-otlp-smoke` with the loopback h2c peer on `127.0.0.1:0` in
`x-smoke-mode=cancelled` mode returning grpc-status 1 with detail `call cancelled`.

**Given:** The loopback Go peer serves the `cancelled` mode over h2c, with no external network.

**When:** The verifier runs `nix develop ../.. -c lake exe grpc-otlp-smoke` from
`packages/grpc`.

**Then:**
- The process exits 0, standard output contains the exact line `PASS CANCEL1`, and no line
  starts with `FAIL `.
- `PASS CANCEL1` is emitted only after the cancelled export error below holds.
- Exporting a trace batch returns an error with `operation == "export"`,
  `status == some 1`, `details == "call cancelled"` and message exactly
  `"otlp/grpc traces export failed: gRPC status cancelled (1): call cancelled"`.
- On a failing relation the process prints `FAIL CANCEL1: <detail>` and exits nonzero.

**Why:** The optional package must map a cancelled gRPC call to a structured export error with
status 1 and the peer detail preserved.

### EMPTY1 — Empty response, missing response message, and empty batch behavior

**Actor:** An external developer or CI verifier invoking the optional package's OTLP/gRPC smoke
executable, with the loopback peer selecting empty and missing-response modes.

**Boundary:** From `packages/grpc`, the process invocation
`nix develop ../.. -c lake exe grpc-otlp-smoke` with the loopback h2c peer on `127.0.0.1:0`
serving `empty-response` and `no-message` metadata modes and an empty trace batch export.

**Given:** The loopback Go peer serves `empty-response` (one zero-byte OK response message) and
`no-message` (OK terminal with no data message) modes, recording every request path, payload
and wire validity, with no external network.

**When:** The verifier runs `nix develop ../.. -c lake exe grpc-otlp-smoke` from
`packages/grpc`.

**Then:**
- The process exits 0, standard output contains the exact line `PASS EMPTY1`, and no line
  starts with `FAIL `.
- `PASS EMPTY1` is emitted only after every empty-response, missing-message and empty-batch
  relation below holds.
- Exporting a trace batch in peer mode `empty-response` returns success (`ok ()`), not an error.
- Exporting a trace batch in peer mode `no-message` returns an error with
  `operation == "export"`, `status == some 13`,
  `details == "unary response carried no message"` and message exactly
  `"otlp/grpc traces export failed: protocol error: unary response carried no message"`.
- Exporting the empty batch `[]` returns success (`ok ()`); the last request recorded by the
  peer binds `path == "/opentelemetry.proto.collector.trace.v1.TraceService/Export"`,
  `payloadHex == ""` (zero-byte encoded request) and `wireValid == true`.
- On a failing relation the process prints `FAIL EMPTY1: <detail>` and exits nonzero.

**Why:** The optional package must accept a zero-byte OK response, reject an OK response with
no message as a protocol error, and send a valid zero-byte request for an empty batch.

### TLS1 — TLS OTLP/gRPC export with CA verification and configure refusal

**Actor:** An external developer or CI verifier invoking the optional package's OTLP/gRPC smoke
executable, with a loopback TLS gRPC peer as the network boundary.

**Boundary:** From `packages/grpc`, the process invocation
`nix develop ../.. -c lake exe grpc-otlp-smoke`, observing its standard output lines and exit
status, with the loopback TLS peer on `127.0.0.1:0` started from
`packages/grpc/tests/otlp-peer` using `-tls`.

**Given:** The stdlib-only Go peer generates a fresh self-signed CA and a leaf certificate with
IP SAN `127.0.0.1` and DNS SAN `localhost` into a per-row temporary directory, writes
`ca.pem`/`leaf.pem`/`leaf-key.pem`, serves TLS HTTP/2 with ALPN `h2` and minimum TLS 1.2 on
`127.0.0.1:0`, and reports `addr`, `scheme` and the CA path in its ready line; the TLS row
configures `OTEL_EXPORTER_OTLP_ENDPOINT=https://<peer addr>`,
`OTEL_EXPORTER_OTLP_CERTIFICATE=<reported CA path>`, `OTEL_TRACES_EXPORTER=otlp`,
`OTEL_LOGS_EXPORTER=none` and `OTEL_METRICS_EXPORTER=none`; no external network or external
certificates are used, and the per-row temporary directory is removed after the row.

**When:** The verifier runs `nix develop ../.. -c lake exe grpc-otlp-smoke` from
`packages/grpc`.

**Then:**
- The process exits 0, standard output contains the exact line `PASS TLS1`, and no line
  starts with `FAIL `.
- `PASS TLS1` is emitted only after every TLS relation below holds.
- The peer reports a non-empty CA path; parsing the TLS environment enables the traces signal
  with `traces.endpoint.security == .tls`.
- `Client.new` with an invalid TLS server name `bad name` refuses with
  `operation == "configure"`, `status == none`, `details == ""` and a message containing
  `invalid TLS configuration`.
- `Client.new` with the valid TLS configuration succeeds; read-only `Client.security` equals
  `.tls` and `Client.authority` equals the peer address.
- Constructing the traces exporter succeeds; exporting `[sampleSpan "tls-verified-span"]` over
  TLS returns `ok ()` with the server certificate verified against the generated CA within the
  10 s failure bound (the watchdog bounds failure only, never the passed outcome).
- Constructing a traces exporter with TLS server name `bad name` refuses with
  `operation == "configure"`, `status == none`, `details == ""` and a message containing
  `invalid TLS configuration`.
- On a failing relation the process prints `FAIL TLS1: <detail>` and exits nonzero.

**Why:** The optional package must export OTLP/gRPC over verified TLS using a configured CA
and refuse invalid TLS configuration deterministically.

### COLLECTOR1 — Real collector loopback smoke accepts OTLP/gRPC exports

**Actor:** An external developer or CI verifier invoking the optional package's real-collector
smoke script with an explicit collector executable, with the collector process and loopback
gRPC receiver as the external boundary.

**Boundary:** From `packages/grpc` inside `nix develop ../..`, the process invocation
`OTELCOL_BIN=<absolute otelcol> bash tests/otelcol-smoke.sh`, observing script standard output
and exit status; the script runs the real `$OTELCOL_BIN --config <temp yaml>` process on
`127.0.0.1:<free port>` and invokes `lake exe grpc-collector-smoke` with the loopback
endpoint.

**Given:** `OTELCOL_BIN` names an absolute executable collector path (for example,
`/nix/store/2kwgw3pzjyvl58k5iqici4zj9k7jnm9x-otelcol-0.151.0/bin/otelcol`); the script creates
a temporary directory and collector YAML with an OTLP gRPC receiver on
`127.0.0.1:<free loopback port>` selected by a local bind probe, debug exporters on the traces,
logs and metrics pipelines, and collector self-telemetry metrics level `none`; no external
network is used. An unset `OTELCOL_BIN` fails with `FAIL COLLECTOR1: OTELCOL_BIN is not set`,
a non-absolute path fails with `OTELCOL_BIN must be an absolute path: <value>`, and a
non-executable path fails with `OTELCOL_BIN is not executable: <value>`.

**When:** The verifier runs
`cd packages/grpc && OTELCOL_BIN=/nix/store/2kwgw3pzjyvl58k5iqici4zj9k7jnm9x-otelcol-0.151.0/bin/otelcol nix develop ../.. -c bash tests/otelcol-smoke.sh`.

**Then:**
- The script exits 0 and prints the exact line `PASS COLLECTOR1`.
- The collector reaches its `Everything is ready` readiness line on the selected loopback port
  within the bounded 20 s readiness loop; the environment passed to `lake exe
  grpc-collector-smoke` sets `OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:<same port>` and
  `OTEL_EXPORTER_OTLP_PROTOCOL=grpc`.
- `grpc-collector-smoke` builds package-local configuration with traces, logs and metrics
  enabled, constructs one `Client` and the three signal exporters, exports one span named
  `leanin-otel-g1-collector-trace-7f3a`, one log with body and attributes carrying
  `leanin-otel-g1-collector-log-8b4c`, and one sum metric named
  `leanin-otel-g1-collector-metric-9d5e`; all three exports return `ok ()`; the executable
  prints `PASS COLLECTOR1` and exits 0.
- The script observes the exact line `PASS COLLECTOR1` from the smoke executable and observes
  all three marker strings (`leanin-otel-g1-collector-trace-7f3a`,
  `leanin-otel-g1-collector-log-8b4c`, `leanin-otel-g1-collector-metric-9d5e`) in the
  collector debug output within the bounded 20 s loop.
- The script stops the collector with SIGTERM and observes it terminate within the bounded
  10 s loop, removes the temporary directory, prints the exact line `PASS COLLECTOR1`, and
  exits 0.
- On any failure the script prints `FAIL COLLECTOR1: <detail>` and exits nonzero.

**Why:** The optional package must export traces, logs and metrics over OTLP/gRPC to a real
OpenTelemetry collector process on loopback and verify the collector received every signal.
