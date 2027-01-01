# Package layout, dependency rules and application wiring

This page records the final package split of this checkout: which package a library or final
application depends on, how an application links OTLP backends, what the shared
`OTEL_EXPORTER_OTLP_*` environment and TLS settings mean for each protocol, and the build and
test gates for each package and fixture.

## Final package layout

The repository provides four Lean 4 Lake packages:

| Package | Path | Lean package name | Role | Dependencies |
| --- | --- | --- | --- | --- |
| API | `packages/api` | `leanin-otel-api` | Dependency-light emission API: immutable model, handles, `Otel.Observer`, the `Otel.Sink` contract and `Otel.LeanIn` integration. | Pinned LeanIn only (inherits `leanin-core`). |
| Core SDK | repository root | `leanin-otel` | Network-free SDK: `Otel.Config`, `Otel.Resource`, `Otel.Export` queue and backend seam, `Otel.Export.Console`/`Flat`/`File`, `Otel.Otlp` JSON encoders, providers, `Otel.Install` and `Otel.Testing`. | `leanin-otel-api` by path and pinned LeanIn. No HTTP, TLS, gRPC, protobuf or transport package. |
| OTLP package | `packages/otlp` | `leanin-otel-otlp` | Optional combined OTLP package: `http/json` and `http/protobuf` HTTP exporters, the `grpc` exporters over one reused channel, the package-local `Otel.Otlp.Protobuf` encoders and the `Otel.Otlp.backends` list. | Core SDK by path plus the released `sc-http-lean` (`http`, `transport-std`, `transport-leanin`), `leanin-grpc`, `sc_tls`, `protobuf` and pinned LeanIn dependencies. See [packages/otlp/README.md](../packages/otlp/README.md). |
| Journald package | `packages/journald` | `leanin-otel-journald` | Optional native systemd journal log sink `Otel.Journald.sink`. | `leanin-otel-api` by path only. See [packages/journald/README.md](../packages/journald/README.md). |

The standalone `packages/grpc` package and its duplicate package-local `Otel.Grpc.Config`
environment parser are removed. All OTLP configuration comes from the root SDK's
`Otel.Config` parser; gRPC endpoint and TLS validation live in
`packages/otlp/Otel/Grpc/Endpoint.lean`, and the HTTP default transport and proto3 encoders
live under `packages/otlp`. The root and API packages never depend on `packages/otlp` or
`packages/journald`.

The API package's root module `Otel` publicly imports only API modules (`Otel.Value`,
`Otel.TraceContext`, `Otel.Clock`, `Otel.Data`, `Otel.Conventions`, `Otel.Global`,
`Otel.Telemetry`, `Otel.Span`, `Otel.Tracer`, `Otel.Log`, `Otel.Metrics`, `Otel.Observer` and
`Otel.LeanIn`), with `Otel.Log` publicly importing `Otel.Sink`. The root package declares no
module named `Otel`; SDK consumers import the root modules they use explicitly.

## Library-versus-application dependency rules

- **Libraries, adapters and protocol integrations depend only on `leanin-otel-api`.** They
  import `Otel` (and API submodules) to emit telemetry through handles, the global telemetry
  slot or the observer. They must not depend on the root SDK, `leanin-otel-otlp` or
  `leanin-otel-journald`, and they never select OTLP backends.
- **Console/file-only final applications depend only on the core SDK.** A final application
  that installs telemetry and exports to the console, flat JSON or rotating JSONL file adds
  only the root `leanin-otel` path requirement. Its build and materialized manifest closure
  contain no HTTP, TLS, gRPC, protobuf or transport package because the core SDK has none.
  `Otel.Install.Options.otlpBackends` defaults to `[]`, so no OTLP backend is linked and no
  transport stack is pulled in.
- **All-OTLP final applications add `leanin-otel-otlp` and pass `Otel.Otlp.backends`.** A
  final application that wants OTLP export depends on the root package and the optional
  `leanin-otel-otlp` package and installs with
  `Options.otlpBackends := Otel.Otlp.backends` (or `{ otlpBackends := Otel.Otlp.backends }`).
  That one list contains the HTTP backend (advertising `http/json` and `http/protobuf`) and
  the gRPC backend (advertising `grpc`), so one binary can select any of the three protocols
  through `OTEL_EXPORTER_OTLP_PROTOCOL`.
- **No linked backend for a known protocol produces `unlinkedProtocol`.** When a signal
  requests `otlp` with a known protocol (`http/json`, `http/protobuf` or `grpc`) but no
  backend in `Options.otlpBackends` advertises it, installation emits an
  `InstallWarning.unlinkedProtocol` warning naming the signal and protocol, adds no OTLP
  exporter for that signal, and still builds any configured console, flat or file exporters.
  An unknown protocol value is a parse-time `unsupportedProtocol` warning whose message names
  `grpc`, `http/json` and `http/protobuf`; it removes the `otlp` exporter while preserving
  non-OTLP exporters.
- **Backend lifecycle.** `Otel.Install` selects the first backend in `Options.otlpBackends`
  whose `protocols` contains the signal's resolved protocol, starts one session per selected
  backend per installation (shared across signals and OTLP log-sink paths), and shuts started
  sessions down from `Telemetry.shutdown` exactly once. The gRPC backend owns one reused
  `GrpcLeanin` channel per session; the HTTP backend is stateless apart from its injectable
  `Transport`.

## Application wiring

All examples consume this checkout as Lake path dependencies. Adjust the paths when a consumer
lives somewhere else.

### API-only consumer

A library or protocol adapter that emits telemetry without installing exporters depends only
on `leanin-otel-api`. The tracked fixture is
[test/api-consumer](../test/api-consumer/lakefile.toml):

```toml
[[require]]
name = "leanin-otel-api"
path = "packages/api"
```

```lean
import Otel
```

This route provides the API types, handles, `Otel.Observer`, the `Otel.Sink` contract and
`Otel.LeanIn`; it does not provide `Otel.Install`, `Otel.Config`, `Otel.Resource`, `Otel.Json`,
`Otel.Otlp`, `Otel.Export`, exporter implementations or `Otel.Testing`. Its manifest contains
only `leanin-otel-api`, inherited `leanin` and inherited `leanin-core`.

### Non-HTTP messaging adapters (API-only libraries)

A messaging library or other non-HTTP adapter depends only on `leanin-otel-api` and emits
directly through `Otel.Tracer`, `Otel.Span` and `Otel.LeanIn`; `Otel.Observer` is the HTTP
protocol-adapter handle and is not required. The contract is documented in
[packages/api/README.md](../packages/api/README.md).

- Derive a fresh `Task.Local` per delivery from transport headers (`localFromHeaders`) or an
  explicit parent; parent precedence is explicit valid parent, then valid
  `spanContextOfLocal` in the delivered `Local`, then root. Run the handler under
  `withSpan`/`inSpan`/`withSpanE`/`inSpanE`, `withSpanPinned`/`inSpanPinned` or
  `handlerWithSpan`, and never leak one delivery's `Local` into a long-lived consumer loop.
- W3C propagation uses `extractSpanContext`/`injectSpanContext` and
  `localFromHeaders`/`headersFromLocal`; an invalid context emits no headers.
- Record bounded messaging attributes only: `messaging.destination.template` for patterned or
  variable subjects, `messaging.destination.name` only for low-cardinality configured
  literals, `messaging.destination.subscription.name`, `messaging.consumer.group.name`, and
  `messaging.operation.type`/`messaging.operation.name` from the bounded `Otel.Conventions`
  value constants, with per-message ids on per-message spans and batch counts on batch
  operations. Never record raw identifiers outside that policy, payloads, credentials or
  unbounded error text.
- Leave status unset on success; on failure record `Status.error` with a bounded short
  message, a bounded exception type and `error.type` via `Conventions.errorType`.
- `Tracer.inert`/`Span.inert`/`Logger.noop`/`Meter.inert` make the same code a no-op with an
  invalid non-recording span; `Tracer.dynamicWith` resolves inert while no global telemetry is
  installed.

### Console/file-only final applications

A console/flat/file-only final application depends only on the core SDK. The tracked fixture
is [tests/apps/console-file](../tests/apps/console-file/lakefile.toml):

```toml
[[require]]
name = "leanin-otel"
path = "../../.."
```

```lean
import Otel
import Otel.Install

open Otel

def main : IO Unit := do
  let telemetry ← Otel.Install.installFromEnvironment
  let span ← telemetry.tracer.startSpan "console-file-app.span"
  span.endSpan
  telemetry.flush
  telemetry.shutdown
```

With `OTEL_TRACES_EXPORTER=console`, `OTEL_LOGS_EXPORTER=file`, `OTEL_CONSOLE_FORMAT=flat`
and `OTEL_FILE_PATH=<file>`, the same core-only binary writes console trace output and JSONL
file output without any OTLP backend or transport dependency. Its materialized manifest
contains only `leanin-otel`, `leanin-otel-api`, `leanin` and `leanin-core`. The fixture layout,
source boundary, manifest closure and observable console/file output are pinned by the `APP1`
contract in [tests/apps/apps.contract.md](../tests/apps/apps.contract.md).

### All-OTLP final applications

An all-OTLP final application adds the optional combined package and passes
`Otel.Otlp.backends`. The tracked fixture is
[tests/apps/all-otlp](../tests/apps/all-otlp/lakefile.toml):

```toml
[[require]]
name = "leanin-otel"
path = "../../.."

[[require]]
name = "leanin-otel-otlp"
path = "../../../packages/otlp"
```

```lean
import Otel
import Otel.Install
import Otel.Otlp.Backends

open Otel

def main : IO Unit := do
  let telemetry ← Otel.Install.installFromEnvironment
    { otlpBackends := Otel.Otlp.backends }
  let span ← telemetry.tracer.startSpan "all-otlp-app.span"
  span.endSpan
  telemetry.flush
  telemetry.shutdown
```

The same built binary selects `http/json`, `http/protobuf` or `grpc` through
`OTEL_EXPORTER_OTLP_PROTOCOL` and the standard endpoint, headers, certificate and TLS server
name variables. The fixture imports only public modules (`Otel`, `Otel.Install`,
`Otel.Otlp.Backends`), has exactly those two path requirements, and materializes the root and
OTLP dependency closure. Its single-binary protocol/TLS behavior is pinned by the `APP2`
contract in [tests/apps/apps.contract.md](../tests/apps/apps.contract.md).

## Environment and protocol/TLS behavior

`Otel.Config.fromEnvironment` reads exactly **50** recognized environment variables, listed
below; `Otel.Config.parse` applies the same semantics to an explicit `(String × String)` list
with duplicate keys resolving to the last occurrence. Values are ASCII-whitespace-trimmed and
an empty/whitespace-only value counts as unset (except `OTEL_FILE_PATH`, where empty means no
file path). Invalid values produce a parse warning and fall back as documented in the root
[README](../README.md#environment-variables).

The 50 recognized variables, grouped:

- defaults and resource (3): `OTEL_SDK_DISABLED`, `OTEL_RESOURCE_ATTRIBUTES`,
  `OTEL_SERVICE_NAME`;
- OTLP protocol (4): `OTEL_EXPORTER_OTLP_PROTOCOL`, `OTEL_EXPORTER_OTLP_TRACES_PROTOCOL`,
  `OTEL_EXPORTER_OTLP_LOGS_PROTOCOL`, `OTEL_EXPORTER_OTLP_METRICS_PROTOCOL`;
- OTLP headers (4): `OTEL_EXPORTER_OTLP_HEADERS`, `OTEL_EXPORTER_OTLP_TRACES_HEADERS`,
  `OTEL_EXPORTER_OTLP_LOGS_HEADERS`, `OTEL_EXPORTER_OTLP_METRICS_HEADERS`;
- OTLP timeouts (4): `OTEL_EXPORTER_OTLP_TIMEOUT`, `OTEL_EXPORTER_OTLP_TRACES_TIMEOUT`,
  `OTEL_EXPORTER_OTLP_LOGS_TIMEOUT`, `OTEL_EXPORTER_OTLP_METRICS_TIMEOUT`;
- OTLP endpoints (4): `OTEL_EXPORTER_OTLP_ENDPOINT`,
  `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT`, `OTEL_EXPORTER_OTLP_LOGS_ENDPOINT`,
  `OTEL_EXPORTER_OTLP_METRICS_ENDPOINT`;
- OTLP CA certificate (4): `OTEL_EXPORTER_OTLP_CERTIFICATE`,
  `OTEL_EXPORTER_OTLP_TRACES_CERTIFICATE`, `OTEL_EXPORTER_OTLP_LOGS_CERTIFICATE`,
  `OTEL_EXPORTER_OTLP_METRICS_CERTIFICATE`;
- OTLP client certificate (4): `OTEL_EXPORTER_OTLP_CLIENT_CERTIFICATE`,
  `OTEL_EXPORTER_OTLP_TRACES_CLIENT_CERTIFICATE`,
  `OTEL_EXPORTER_OTLP_LOGS_CLIENT_CERTIFICATE`,
  `OTEL_EXPORTER_OTLP_METRICS_CLIENT_CERTIFICATE`;
- OTLP client key (4): `OTEL_EXPORTER_OTLP_CLIENT_KEY`,
  `OTEL_EXPORTER_OTLP_TRACES_CLIENT_KEY`, `OTEL_EXPORTER_OTLP_LOGS_CLIENT_KEY`,
  `OTEL_EXPORTER_OTLP_METRICS_CLIENT_KEY`;
- OTLP TLS server name (4): `OTEL_EXPORTER_OTLP_TLS_SERVER_NAME`,
  `OTEL_EXPORTER_OTLP_TRACES_TLS_SERVER_NAME`,
  `OTEL_EXPORTER_OTLP_LOGS_TLS_SERVER_NAME`,
  `OTEL_EXPORTER_OTLP_METRICS_TLS_SERVER_NAME`;
- signal exporter lists (3): `OTEL_TRACES_EXPORTER`, `OTEL_LOGS_EXPORTER`,
  `OTEL_METRICS_EXPORTER`;
- batching and metrics (6): `OTEL_BSP_MAX_QUEUE_SIZE`, `OTEL_BSP_MAX_EXPORT_BATCH_SIZE`,
  `OTEL_BSP_SCHEDULE_DELAY`, `OTEL_BSP_EXPORT_TIMEOUT`, `OTEL_METRIC_EXPORT_INTERVAL`,
  `OTEL_METRIC_EXPORT_TIMEOUT`;
- sampling (2): `OTEL_TRACES_SAMPLER`, `OTEL_TRACES_SAMPLER_ARG`;
- console and file (4): `OTEL_CONSOLE_FORMAT`, `OTEL_FILE_PATH`,
  `OTEL_FILE_MAX_SIZE_BYTES`, `OTEL_FILE_MAX_SEGMENTS`.

The group counts sum to 50: 3 + 4 + 4 + 4 + 4 + 4 + 4 + 4 + 4 + 3 + 6 + 2 + 4.

The batch and metric export timeouts are enforced: `OTEL_BSP_EXPORT_TIMEOUT`
(`Config.batch.exportTimeoutMs`) bounds each trace/log batch export attempt on signal queues,
env-selected async log sinks and async sinks built by the built-in `Otel.Log` constructors,
and `OTEL_METRIC_EXPORT_TIMEOUT` (`Config.metricExportTimeoutMs`) bounds each metric
collection attempt and metric queue export attempt; `0` disables the deadline. A timeout is
reported as a structured `ExportFailure`/`SinkFailure` (`details = "timeout"`, operation
`"export"` or `"collect"`), leaves queue/sink/provider state usable and does not wedge
`flush` or `shutdown`. Direct sink delivery, caller-supplied `Options.extraLogSinks` and
direct `LogSink.create` sinks are not bounded by this configuration. These deadlines are
separate from the per-request OTLP timeouts described below.

### Protocol selection

| Protocol value | Default | Transport | Notes |
| --- | --- | --- | --- |
| `http/json` | Yes | HTTP/1.1 POST over `http://` or `https://` via the OTLP package's `Otel.Export.OtlpHttp` default transport. | JSON OTLP body; default `Content-Type: application/json`. |
| `http/protobuf` | No | HTTP/1.1 POST over `http://` or `https://` via the same transport. | Pure proto3 wire body (`Otel.Otlp.Protobuf`); default `Content-Type: application/x-protobuf`. |
| `grpc` | No | gRPC over a reused `GrpcLeanin` channel: cleartext h2c for `http://`, TLS for `https://`. | Proto3 wire body (`Otel.Otlp.Protobuf`); paths `/opentelemetry.proto.collector.{trace,logs,metrics}.v1.*Service/Export`. |

All three values are matched case-insensitively after trimming. Any other nonempty value
produces an `unsupportedProtocol` parse warning naming all three supported protocols
(`supported: grpc, http/json, http/protobuf`) and removes the `otlp` exporter from every
signal that inherits it while non-OTLP exporters are preserved. Signal-specific protocol
variables override the generic value and inherit it when empty/unset.

### Endpoint resolution and request shape

| Setting | HTTP (`http/json`, `http/protobuf`) | gRPC (`grpc`) |
| --- | --- | --- |
| Generic `OTEL_EXPORTER_OTLP_ENDPOINT` | Trailing slashes are stripped and `/v1/traces`, `/v1/logs` or `/v1/metrics` is appended. | Trailing slashes are stripped and the endpoint is used as written; no signal path is appended. |
| Signal-specific endpoint | Used exactly as written (no path appended); overrides the generic endpoint for that signal. | Used exactly as written; overrides the generic endpoint for that signal. |
| No endpoint set | No resolved endpoint; `otlp` requires an endpoint, so a requested `otlp` exporter is removed with a `missingOtlpEndpoint` parse warning. | Defaults to `http://localhost:4317` (cleartext h2c); the endpoint is resolved for signals whose protocol is `grpc`, enabling the endpoint-gated default `otlp` exporter. |
| Authority and validation | Standard URL accepted by the default transport; `http://` is cleartext, `https://` verifies TLS. | Scheme must be `http` or `https`; default port is `4317`; query, fragment and userinfo are refused; path must be empty or `/`; host must be nonempty. `http` selects cleartext h2c, `https` selects TLS. Invalid endpoints are configure refusals (`operation = "configure"`). |

The HTTP exporter sends one `POST` per batch to the resolved signal endpoint. For
`http/json` the body is the JSON OTLP payload and the default `Content-Type` is
`application/json`; for `http/protobuf` the body is proto3 wire bytes for
`ExportTraceServiceRequest`/`ExportLogsServiceRequest`/`ExportMetricsServiceRequest` and the
default `Content-Type` is `application/x-protobuf`. A configured `Content-Type` header
(matched case-insensitively) is kept once and no default is added. Generic headers are merged
with signal-specific headers, where signal-specific keys override generic keys. The
per-request timeout is the signal's resolved `OTEL_EXPORTER_OTLP*_TIMEOUT` in milliseconds; a
positive value bounds the default HTTP transport exchange (setup, connect/TLS, send and
receive) and a gRPC unary call's deadline, while `0` disables the deadline.

### TLS fields and what each transport honors

TLS variables resolve generic plus signal-specific overrides with the usual fallback: a
nonempty trimmed signal-specific value overrides the generic value; empty/whitespace inherits
the generic value. No parse warning is emitted for a missing or unreadable file path; a
load/trust or validation failure is reported when TLS is configured or used.

| Field | Shared config | HTTP default transport (`packages/otlp`) | gRPC transport (`packages/otlp`) |
| --- | --- | --- | --- |
| `CERTIFICATE` (`OTEL_EXPORTER_OTLP_CERTIFICATE` + per-signal) | Optional PEM CA bundle path, inherited per signal. | Honored for `https://`: passed as `HttpRequest.tlsCaFile` and added to the platform trust store; server hostname and peer certificate are verified. | Honored for `https://` TLS: passed as the CA file in `Http.Client.TlsConfig.verification`. |
| `CLIENT_CERTIFICATE` + `CLIENT_KEY` (`OTEL_EXPORTER_OTLP_CLIENT_CERTIFICATE`/`_CLIENT_KEY` + per-signal) | Optional PEM client certificate and private key paths for mutual TLS. | **Not honored** by the default HTTP transport: `HttpRequest` carries only a CA file and the transport configures no client identity. | Honored for `https://` TLS as `Http.Client.TlsConfig.clientIdentity`. Both fields must be set together; a lone client certificate or lone client key is a configure refusal. |
| `TLS_SERVER_NAME` (`OTEL_EXPORTER_OTLP_TLS_SERVER_NAME` + per-signal) | Optional TLS server name override. | **Not honored** by the default HTTP transport: the adapter verifies against the URL hostname (`tlsServerName := none`). | Honored for `https://` TLS as `Http.Client.TlsConfig.serverName`; the value must pass `Http.Client.TlsConfig.validServerName`, otherwise construction refuses. |

For gRPC, endpoint and TLS fields are validated by `Otel.Grpc.Endpoint` over the shared
`Otel.Config` strings; TLS validation (pairing, server name) runs only for `https://`
endpoints. Refusals surface as install `exporterRefused` warnings (or configure errors when
constructing exporters directly). The HTTP default transport itself sends one HTTP/1.1
exchange per request over a one-shot connection with no ALPN offer, no connection pooling,
no redirects and no proxy configuration; callers needing other transport behavior inject a
custom `Otel.Export.Transport.Transport` into the `Otel.Export.OtlpHttp` constructors.

## Build, test and pin gates

Run each command from the repository root; `nix develop` supplies the pinned toolchain.

| Gate | Command |
| --- | --- |
| Root SDK build and test (includes `Dependency` API-consumer preservation and `OBS7` README checks) | `nix develop -c lake build`<br>`nix develop -c lake test` |
| API package standalone build | `cd packages/api && nix develop ../.. -c lake build` |
| API-only consumer fixture build | `cd test/api-consumer && nix develop ../.. -c lake build` |
| OTLP package build and test | `cd packages/otlp && nix develop ../.. -c lake build`<br>`cd packages/otlp && nix develop ../.. -c lake test` |
| OTLP package pin/manifest/README check | `nix develop -c python3 packages/otlp/tests/check_pins.py` |
| Journald package build, smoke test and isolation check | `cd packages/journald && nix develop ../.. -c lake build`<br>`cd packages/journald && nix develop ../.. -c lake test`<br>`cd packages/journald && nix develop ../.. -c python3 tests/check_isolation.py` |
| Console/file-only application fixture build | `cd tests/apps/console-file && nix develop ../../.. -c lake build` |
| Console/file-only application contract | `cd <repository root> && nix develop -c python3 tests/apps/scenarios/check_console_file.py` |
| All-OTLP application fixture build | `cd tests/apps/all-otlp && nix develop ../../.. -c lake build` |
| All-OTLP application contract | `cd <repository root> && nix develop -c python3 tests/apps/scenarios/check_all_otlp.py` |
| Offline package-layout checks | `nix develop -c python3 tests/http/check_pins.py`<br>`nix develop -c python3 tests/http/check_transport_structure.py` |

The root, API and console/file-only application closures are transport-free; only the
`packages/otlp` gate and the all-OTLP fixture build link the released HTTP/TLS/gRPC/protobuf
dependency set. The OTLP package's provenance pin table is in
[packages/otlp/README.md](../packages/otlp/README.md); the journald isolation rules are in
[packages/journald/README.md](../packages/journald/README.md). The application fixture
contracts are in [tests/apps/apps.contract.md](../tests/apps/apps.contract.md), and the HTTP
adapter dependency/structure contracts are in
[tests/http.contract.md](../tests/http.contract.md).
