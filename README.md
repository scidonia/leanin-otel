# leanin-otel

This repository provides three Lean 4 Lake packages: two provide OpenTelemetry traces, logs and
metrics for LeanIn programs, and the third is an optional gRPC client package:

- `leanin-otel-api` under `packages/api` provides the dependency-light emission API:
  - an immutable telemetry model (`Otel.Value`, `Otel.Attributes`, `Otel.TraceContext`,
    `Otel.Data`, `Otel.Conventions`);
  - span, tracer, logger and metric handles with inert defaults (`Otel.Span`, `Otel.Tracer`,
    `Otel.Log`, `Otel.Metrics`), the telemetry handle bundle (`Otel.Telemetry`), the
    process-global slot and dynamic handles (`Otel.Global`), plus the bounded queue handle
    shape and statistics (`Otel.Queue`);
  - LeanIn ambient-context integration (`Otel.LeanIn`): span combinators, W3C header
    propagation helpers, pinned combinators and a service handler wrapper.
- the root `leanin-otel` package provides the SDK and depends on `leanin-otel-api`:
  - OTLP encoders (`Otel.Otlp` for JSON and `Otel.Otlp.Protobuf` for proto3 wire format) and
    OTLP-over-HTTP (`http/json` and `http/protobuf`), console, flat-JSON and rotating JSONL
    file exporters;
  - the bounded, background export queue implementation with explicit `flush` and `shutdown`
    (`Otel.Export`, including `ExportQueue.create`);
  - environment configuration and resource detection (`Otel.Config`, `Otel.Resource`);
  - SDK providers (`Otel.Tracer.Provider`, `Otel.Log.Provider`, `Otel.Metrics.Provider`);
  - an installation entry point (`Otel.Install`) that turns configuration and a resource into
    a `Telemetry` bundle;
  - test helpers (`Otel.Testing`).
- `leanin-otel-grpc` under `packages/grpc` is an optional standalone Lake package for gRPC
  clients, pinned to the published `leanin-grpc` release; see
  [packages/grpc/README.md](packages/grpc/README.md). Neither `leanin-otel-api` nor root
  `leanin-otel` depends on it.

The API package's root module `Otel` publicly imports only API modules (`Otel.Value`,
`Otel.TraceContext`, `Otel.Clock`, `Otel.Data`, `Otel.Conventions`, `Otel.Global`,
`Otel.Telemetry`, `Otel.Span`, `Otel.Tracer`, `Otel.Log`, `Otel.Metrics` and `Otel.LeanIn`);
it does not import `Otel.Install`,
`Otel.Config`, `Otel.Resource`, `Otel.Json`, `Otel.Otlp`, `Otel.Export`, `Otel.Testing` or
exporter modules. The root package does not declare a module `Otel`; SDK consumers import the
root modules they use explicitly. The API package's manifest contains only pinned LeanIn and
its inherited `leanin-core` path package, with no exporter, installation, `sc-http-lean` or
`leanin-grpc` dependency.

## Requirements and build

- Lean 4.35.0, pinned in the `lean-toolchain` files.
- The Nix dev shell in `flake.nix` supplies Lean 4.35.0 (for `x86_64-linux` and
  `aarch64-linux`) together with `lake`, `git`, `coreutils`, `zstd`, `libuv` (with
  `libuv.dev`), `go`, `bash`, a C compiler (`stdenv.cc`), `openssl` (with `openssl.dev`
  headers), `pkg-config` and `python3`. Use the dev shell rather than a host `lean`/`lake`
  installation.
- The LeanIn dependency is pinned from Git at revision
  `919801f4aae2acb81992d727fce05d5dc84fe33e` (LeanIn v0.35.0) in `lakefile.lean`,
  `packages/api/lakefile.lean` and `test/lakefile.toml`; `packages/grpc/lakefile.lean` pins
  LeanIn for the optional package at tag `v0.35.0`, resolved to the same revision in its
  manifest, and its full release pin table is recorded in
  [packages/grpc/README.md](packages/grpc/README.md). The API-only consumer fixture requires
  only `leanin-otel-api` and inherits the pinned LeanIn package in its manifest.
  `lake-manifest.json`, `test/lake-manifest.json`, `packages/api/lake-manifest.json`,
  `test/api-consumer/lake-manifest.json`, `packages/grpc/lake-manifest.json` and `flake.lock`
  are tracked; the optional package also tracks its own `lakefile.lean`,
  `lake-manifest.json` and `lean-toolchain`.
- The root package additionally requires the released `sc-http-lean` v0.34.2 `http` package
  and its `«transport-std»` subpackage (subdirectory `packages/transport-std`) from
  `https://github.com/scidonia/sc-http-lean.git`, materialized at revision
  `705c54b8b8ded60cf364067d30e15096d7cffcb0`; the materialized closure also contains inherited
  `sc_tls` from `https://github.com/scidonia/sc-tls-lean.git` at v0.9.0 (revision
  `d6496a88f9a08288b9fb418a40144095175deb86`). The API package still requires only LeanIn, so
  `packages/api/lake-manifest.json` contains only `leanin` and inherited `leanin-core`, with no
  `sc-http-lean` or `sc_tls` dependency. `test/lake-manifest.json` carries the inherited `http`,
  `«transport-std»` and `sc_tls` entries, and `test/lakefile.toml` links the test executable
  against OpenSSL (`-lssl`, `-lcrypto`).
- The core package libraries (`Otel.LeanIn` in `packages/api` and `Otel.Install` at the root)
  are built with `warningAsError` enabled, and `packages/grpc/lakefile.lean` sets
  `warningAsError` for the optional package as well.

Build the SDK package and run the test package from the repository root (the `nix develop`
commands bring their own toolchain environment):

```bash
nix develop -c lake build
nix develop -c lake test
```

`lake test` forwards to the separate Lake package in `test/` through the root package's
`test_driver`; see [Tests](#tests). The API package and the API-only consumer fixture also
build standalone; run these from the repository root:

```bash
cd packages/api && nix develop ../.. -c lake build
```

```bash
cd test/api-consumer && nix develop ../.. -c lake build
```

## Installation and consumer wiring

There is no published remote package assumed here; consume this checkout as Lake path
dependencies. Choose the dependency that matches the modules you import.

### API-only consumers

A consumer that emits telemetry without installing exporters depends on `leanin-otel-api`
alone (adjust the path to point at this checkout's `packages/api`):

```toml
[[require]]
name = "leanin-otel-api"
path = "packages/api"
```

In Lean source, import the API root module:

```lean
import Otel
```

The API package declares the pinned LeanIn requirement itself, and its manifest contains only
`leanin` and the inherited `leanin-core` path package. The tracked fixture under
`test/api-consumer/` is an example of this wiring: its sole requirement is `leanin-otel-api`
at `../../packages/api`, its `lakefile.toml` sets `precompileImports = true` and points
`packagesDir` at `../../packages/api/.lake/packages` to reuse the API package's dependency
checkout, and its `Consumer.lean` imports only `Otel` and uses API types, W3C helpers, inert
handles and `Otel.LeanIn`. This route does not provide `Otel.Install`, `Otel.Config`,
`Otel.Resource`, `Otel.Otlp`, `Otel.Json`, `Otel.Export`, exporter implementations or
`Otel.Testing`.

### Full SDK consumers

A consumer that installs telemetry, configures exporters or uses the test helpers depends on
the root package, which declares the path dependency on the API package. The test package
uses the following `lakefile.toml` requirement entries (adjust the `leanin-otel` path to point
at this checkout):

```toml
[[require]]
name = "leanin-otel"
path = ".."

[[require]]
name = "leanin"
git = "https://github.com/scidonia/leanin"
rev = "919801f4aae2acb81992d727fce05d5dc84fe33e"
```

The root package requires pinned LeanIn itself; `test/` also declares the direct `leanin`
requirement because its sources import `LeanIn.*` modules directly. In Lean source, import
`Otel` for the API declarations plus the root modules you use explicitly:

```lean
import Otel
import Otel.Install
```

`Otel.Install` publicly imports `Otel.Config`, `Otel.Resource`, `Otel.Export`, `Otel.Export.*`,
`Otel.Global`, `Otel.Telemetry` and the provider modules (`Otel.Tracer.Provider`,
`Otel.Log.Provider`, `Otel.Metrics.Provider`). Import `Otel.Testing` separately when using
`InMemoryExporter` or `ManualClock`.

## Installing telemetry

`Otel.Config.parse` parses an explicit `List (String × String)` of environment entries (a
deterministic list, with duplicate keys resolving to the last occurrence) and returns a
`ParseResult` containing `config : Config` and `warnings : List Warning`.
`Otel.Config.fromEnvironment : IO ParseResult` reads only the recognized environment variable
names from the process environment and passes them to `parse`.

The four installation entry points in `Otel.Install` are:

```lean
def installWithResource (config : Config) (resource : Resource)
    (options : Options := {}) : IO Telemetry

def install (config : Config) (options : Options := {}) : IO Telemetry

def installFromParseResult (parsed : ParseResult) (options : Options := {}) : IO Telemetry

def installFromEnvironment (options : Options := {}) : IO Telemetry
```

- `installWithResource` uses the supplied `Resource` verbatim and has no parse warnings to
  preserve.
- `install` derives the resource with `Resource.build config options.processName` and has no
  parse warnings to preserve.
- `installFromParseResult` derives the resource with
  `Resource.build parsed.config options.processName` and preserves `parsed.warnings` as
  `InstallWarning.config` entries before any install warnings.
- `installFromEnvironment` is a thin wrapper over `Config.fromEnvironment` followed by
  `installFromParseResult`.

`Options` carries injectable seams and defaults:

| Field | Type | Default |
| --- | --- | --- |
| `clock` | `Clock` | `Clock.system` |
| `transport` | `Export.Transport.Transport` | `Export.Transport.defaultTransport` |
| `consoleWrite` | `String → IO Unit` | `IO.println` |
| `errorReporter` | `ErrorReporter` | `defaultErrorReporter` (one line on stderr) |
| `newTraceId` | `IO TraceId` | `TraceId.random` |
| `newSpanId` | `IO SpanId` | `SpanId.random` |
| `processName` | `Option String` | `none` |
| `scopeName` | `String` | `"leanin-otel"` |
| `scopeVersion` | `String` | `"0.1.0"` |
| `warn` | `String → IO Unit` | prints `otel install warning: <message>` on stderr |

`Options.transport` defaults to `Export.Transport.defaultTransport`, an alias for
`Otel.Export.Http.defaultTransport`, the released `sc-http-lean` v0.34.2 `transport-std`
adapter. The default transport sends one HTTP/1.1 exchange per request over plain `http://` or
`https://`, and verifies TLS for `https://` connections (server hostname and peer certificate
against the platform trust store plus the optional PEM CA file from the signal's certificate
variable). `Options.transport` and the `OtlpHttp` constructors' `transport` parameter remain
the injectable seam: supply any `Otel.Export.Transport.Transport` implementation for other
transport behavior.

`Telemetry` (the SDK bundle `Otel.Install.Telemetry`, distinct from the API handle bundle
`Otel.Telemetry`) has the fields `tracer : Tracer`, `logger : Logger`, `meter : Meter`,
`resource : Resource`, `scope : Scope`, `activeSignals : List Signal`,
`warnings : List InstallWarning`, `isInert : Bool`, `flush : IO Unit` and
`shutdown : IO Unit`. `activeSignals` lists the active signals in canonical order
`[traces, logs, metrics]`; `isInert` is true exactly when `activeSignals` is empty.
`flush` collects metrics and drains the active queues; `shutdown` stops the periodic metric
worker, performs a final metric collection, drains all active queues and stops them. Both are
bounded and repeatable; shutdown is idempotent and records produced afterwards are not
exported.

Every installation entry point populates `Otel.Global` with the bundle's tracer, logger and
meter handles, even when the bundle is inert, and captures the slot generation it installed.
`shutdown` clears the global slot only when that generation is still current, so shutting down
an older bundle does not remove a newer installation and repeated shutdown is harmless.

`InstallWarning` has these constructors, each with a single-line `message`:

- `config (warning : Otel.Warning)` — a configuration warning preserved from parsing;
- `sdkDisabled` — `OTEL_SDK_DISABLED=true`;
- `noExporter (signals : List Signal)` — one grouped warning for all signals left inert;
- `exporterRefused (signal : Signal) (error : ExportError)` — an exporter constructor refused
  configuration;
- `unsupportedProtocol (signal : Signal) (protocol : String)` — an OTLP exporter was requested
  for an unsupported protocol.

Warnings are returned in `Telemetry.warnings` and emitted once each through `Options.warn` in
the same order: parse warnings first, then `sdkDisabled`, or per-signal
`unsupportedProtocol`/`exporterRefused` in signal order, then one grouped `noExporter` warning
for the inert signals. With `OTEL_SDK_DISABLED=true`, no exporters or queues are created and
no `noExporter` warning is added.

### Late-bound global telemetry

`Otel.Global` owns one process-global slot holding an optional `Otel.Telemetry` bundle. The
slot is protected by a mutex, and its API is:

- `setTelemetry (telemetry : Otel.Telemetry) : IO Nat` installs a bundle, advances the slot
  generation and returns the new generation token;
- `clearIfGeneration (generation : Nat) : IO Unit` clears the slot only when the current
  generation equals the token;
- `clearTelemetry : IO Unit` clears the slot unconditionally while advancing the generation,
  for tests and explicit resets;
- `currentTelemetry : IO (Option Otel.Telemetry)` reads the current bundle;
- `tracer : Otel.Tracer`, `logger : Otel.Logger`, `meter : Otel.Meter` and
  `telemetry : Otel.Telemetry` are dynamic handles that resolve the current slot bundle.

Handles obtained before installation are inert while the slot is empty and emit through the
installed bundle once the slot is populated, so code can capture `Otel.Global.telemetry` (or an
individual dynamic handle) at startup and begin emitting after a later `Otel.Install` call.
Explicit handles returned by providers or constructed directly do not consult the slot and
override it even while the slot holds another bundle. `Tracer.startSpan` and `Logger.log`
return immediately with no provider work, clock read, record formatting or enqueue when a
dynamic handle resolves to `none`. The slot payload should contain concrete provider handles,
not the dynamic `Otel.Global.*` handles. The dynamic handle values themselves carry empty
metadata (`Meter.scope` and `Logger.scope` are `{}`); the scope, resource and clock of emitted
records come from the handle resolved out of the slot.

Metrics follow a creation-before-install contract: `Otel.Global.meter` (and `Meter.dynamicWith`)
resolves the current meter when an instrument is created, not when it records. An instrument
created while the slot is empty is a shared inert handle permanently and does not bind to a
provider installed later; an instrument created after installation binds to the installed meter
for its lifetime.

### Example: explicit API

```lean
import Otel
import Otel.Install

open Otel

def main : IO Unit := do
  let parsed := Otel.Config.parse
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://localhost:4318")
    , ("OTEL_SERVICE_NAME", "orders")
    ]
  let bundle ← Otel.Install.installFromParseResult parsed

  -- Explicit span handle: the parent is passed explicitly, and endSpan enqueues once.
  let span ← bundle.tracer.startSpan "handle-request" (kind := .server)
  span.recordAttribute "http.route" (Value.string "/orders")
  span.setStatus { code := .ok }
  span.endSpan

  -- Explicit log correlation: pass Some span.context (logger does not read ambient context).
  Logger.info bundle.logger (Value.string "order processed")
    [("order.id", Value.string "42")] none none (some span.context)

  -- Synchronous instruments; a counter adds integer or float increments with attributes.
  let counter ← bundle.meter.counter "requests" { description := "requests handled" }
  counter.addInt 1 [("route", Value.string "/orders")]

  bundle.flush
  bundle.shutdown
```

To read the process environment instead of an explicit list, call
`Otel.Install.installFromEnvironment`. To supply a prebuilt resource, call
`Otel.Install.installWithResource`.

For LeanIn programs, `Otel.LeanIn` provides ambient `Task.Local` span combinators:

```lean
import Otel
import Otel.Install
import LeanIn.Task.Basic

open Otel

def handleOrders (bundle : Otel.Install.Telemetry) : LeanIn.Task.Async Unit :=
  Otel.LeanIn.inSpan bundle.tracer "handle-request" (fun _span => do
    let ctx ← Otel.LeanIn.activeSpanContext
    LeanIn.Task.Async.ofIO
      (Logger.info bundle.logger (Value.string "order processed") [] none none ctx))
```

## Environment variables

`Config.fromEnvironment` reads exactly the 38 variables listed below. `Config.parse` applies
the same semantics to an explicit list. Most values are ASCII-whitespace-trimmed before use,
and an empty (or whitespace-only) value is treated as unset except for `OTEL_FILE_PATH`
(where empty means no file path and causes the file exporter to refuse). Invalid values
produce a configuration warning and fall back as stated rather than being silently
approximated.

| Variable | Default | Semantics |
| --- | --- | --- |
| `OTEL_SDK_DISABLED` | `false` | Case-insensitive `true`/`false`; invalid nonempty value warns (`invalidBool`) and uses `false`. When true, installation creates no exporters or workers, returns inert handles, emits one `sdkDisabled` warning and no `noExporter` warning. |
| `OTEL_EXPORTER_OTLP_PROTOCOL` | `http/json` | Case-insensitive after trimming; `http/json` and `http/protobuf` are supported. Any other nonempty value (for example `grpc`) warns (`unsupportedProtocol`) with a message naming both supported protocols (`supported: http/json, http/protobuf`) and removes the `otlp` exporter from every signal that inherits it while non-OTLP exporters are preserved; no approximation or fallback occurs. |
| `OTEL_EXPORTER_OTLP_TRACES_PROTOCOL` | inherits generic | Signal-specific override of the OTLP protocol for traces; same values and warning behavior. |
| `OTEL_EXPORTER_OTLP_LOGS_PROTOCOL` | inherits generic | Signal-specific override of the OTLP protocol for logs. |
| `OTEL_EXPORTER_OTLP_METRICS_PROTOCOL` | inherits generic | Signal-specific override of the OTLP protocol for metrics. |
| `OTEL_EXPORTER_OTLP_HEADERS` | empty | Comma-separated `key=value` OTLP request headers. Keys and values are trimmed and percent-decoded; empty entries are skipped; malformed entries or empty decoded keys warn (`invalidHeader`) and are ignored; duplicate keys resolve to the last entry. |
| `OTEL_EXPORTER_OTLP_TRACES_HEADERS` | inherits generic | Signal-specific trace headers merged over the generic headers (signal-specific keys override generic keys). |
| `OTEL_EXPORTER_OTLP_LOGS_HEADERS` | inherits generic | Signal-specific log headers merged over the generic headers. |
| `OTEL_EXPORTER_OTLP_METRICS_HEADERS` | inherits generic | Signal-specific metric headers merged over the generic headers. |
| `OTEL_EXPORTER_OTLP_TIMEOUT` | `10000` | Generic OTLP request timeout in milliseconds (non-negative decimal integer; invalid warns `invalidDuration` and uses `10000`). Used as the per-request timeout for OTLP/HTTP; a positive value bounds the whole default-transport exchange (setup, connect/TLS, send and receive), and `0` disables the deadline. |
| `OTEL_EXPORTER_OTLP_TRACES_TIMEOUT` | inherits generic | Trace-specific timeout in milliseconds; invalid warns and uses the resolved generic timeout. `0` disables the deadline. |
| `OTEL_EXPORTER_OTLP_LOGS_TIMEOUT` | inherits generic | Log-specific timeout in milliseconds; same parsing and fallback. `0` disables the deadline. |
| `OTEL_EXPORTER_OTLP_METRICS_TIMEOUT` | inherits generic | Metric-specific timeout in milliseconds; same parsing and fallback. `0` disables the deadline. |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | unset | Nonempty generic OTLP endpoint: enables OTLP for all three signals by default, with `/v1/traces`, `/v1/logs` and `/v1/metrics` appended after stripping trailing slashes from the base. Present-but-empty counts as unset. |
| `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` | unset | Nonempty trace-specific endpoint, used exactly as written (no path appended) and overrides the generic endpoint for traces; enables traces only unless other signals are configured. Present-but-empty counts as unset. |
| `OTEL_EXPORTER_OTLP_LOGS_ENDPOINT` | unset | Nonempty log-specific endpoint, used exactly as written; overrides the generic endpoint for logs and enables logs only unless other signals are configured. |
| `OTEL_EXPORTER_OTLP_METRICS_ENDPOINT` | unset | Nonempty metric-specific endpoint, used exactly as written; overrides the generic endpoint for metrics and enables metrics only unless other signals are configured. |
| `OTEL_EXPORTER_OTLP_CERTIFICATE` | unset | Optional path to a PEM CA bundle added to the platform trust store for `https://` certificate verification. Trimmed; empty/whitespace counts as unset. Inherited by all three signals; no parse warning is emitted for a missing or unreadable path — a load/trust failure is reported at TLS setup/export. |
| `OTEL_EXPORTER_OTLP_TRACES_CERTIFICATE` | inherits generic | Signal-specific CA file path for traces; a nonempty trimmed value overrides the generic certificate, while empty/whitespace inherits it. Same trimming and no-warning semantics. |
| `OTEL_EXPORTER_OTLP_LOGS_CERTIFICATE` | inherits generic | Signal-specific CA file path for logs; nonempty overrides the generic certificate, empty/whitespace inherits it. Same trimming and no-warning semantics. |
| `OTEL_EXPORTER_OTLP_METRICS_CERTIFICATE` | inherits generic | Signal-specific CA file path for metrics; nonempty overrides the generic certificate, empty/whitespace inherits it. Same trimming and no-warning semantics. |
| `OTEL_TRACES_EXPORTER` | endpoint-gated `otlp` / none | Comma-separated, case-insensitive exporter list for traces: `none`, `otlp`, `console`, `flat`, `file`. Empty/unset defaults to `[otlp]` when the resolved trace endpoint is set, otherwise no exporter. An explicit list overrides the endpoint-gated default. Unknown tokens warn (`unsupportedExporter`) and are ignored. Duplicates are collapsed preserving first order. `none` alone yields no exporter and no warning; `none` combined with other tokens warns (`conflictingExporterNone`) and yields no exporter. `otlp` requires a resolved endpoint and a supported protocol (`http/json` or `http/protobuf`); missing endpoint warns `missingOtlpEndpoint` and removes it; unsupported protocol removes `otlp` while preserving non-OTLP exporters. |
| `OTEL_LOGS_EXPORTER` | endpoint-gated `otlp` / none | Same exporter-list semantics for logs. |
| `OTEL_METRICS_EXPORTER` | endpoint-gated `otlp` / none | Same exporter-list semantics for metrics. |
| `OTEL_BSP_MAX_QUEUE_SIZE` | `2048` | Positive integer capacity of each signal's pending export queue. Invalid (non-decimal or zero) warns (`invalidNumber`) and uses `2048`. When pending records reach the capacity, the newest record is dropped and `overflowDrops` is incremented. |
| `OTEL_BSP_MAX_EXPORT_BATCH_SIZE` | `512` | Positive integer maximum number of records per exported batch (a batch is also sent when the export worker reaches this size). Invalid warns and uses `512`. |
| `OTEL_BSP_SCHEDULE_DELAY` | `5000` | Non-negative integer milliseconds before a pending batch is scheduled for export. `0` exports as soon as records are pending. Invalid warns and uses `5000`. Explicit `flush`/`shutdown` bypass waiting. |
| `OTEL_BSP_EXPORT_TIMEOUT` | `30000` | Non-negative integer milliseconds parsed into `Config.batch.exportTimeoutMs`. This field is stored but not enforced on queue exports in this version; per-request OTLP timeouts come from the `OTEL_EXPORTER_OTLP*_TIMEOUT` variables. |
| `OTEL_METRIC_EXPORT_INTERVAL` | `60000` | Non-negative integer milliseconds between periodic metric collections. `0` disables the periodic metric worker (explicit `flush`/`shutdown` still collects). Invalid warns and uses `60000`. |
| `OTEL_METRIC_EXPORT_TIMEOUT` | `30000` | Non-negative integer milliseconds parsed into `Config.metricExportTimeoutMs`. Stored but not enforced in this version. |
| `OTEL_TRACES_SAMPLER` | `always_on` | Case-insensitive `always_on`, `always_off` or `traceidratio`. Unsupported nonempty value warns (`unsupportedSampler`) and uses `always_on`. Sampling applies to root spans; child spans inherit the parent's sampled flag and are not re-sampled. |
| `OTEL_TRACES_SAMPLER_ARG` | `1.0` for ratio | Argument for `traceidratio`: finite decimal float in `[0, 1]`. Absent or empty uses `1.0`; invalid or out-of-range value warns (`invalidSamplerArg`) and falls back to `always_on`. Ignored for other samplers. |
| `OTEL_CONSOLE_FORMAT` | `pretty` | Case-insensitive `pretty`, `otlp` or `flat`; unsupported value warns (`unsupportedConsoleFormat`) and uses `pretty`. Applies to the `console` exporter; the `flat` exporter token always forces flat format. |
| `OTEL_FILE_PATH` | empty | Path of the active JSONL file for the `file` exporter. Trimmed; must be nonempty for a file exporter to be constructed (otherwise construction refuses with `exporterRefused`). Missing parent directories are created on export; existing files are appended. |
| `OTEL_FILE_MAX_SIZE_BYTES` | `10000000` | Positive integer maximum size of the active file before rotation; invalid warns and uses `10000000`. Rotation occurs before a line when the active file is nonempty and adding the line would exceed the limit; a single line larger than the limit is written whole into a fresh segment. |
| `OTEL_FILE_MAX_SEGMENTS` | `5` | Positive integer maximum number of file segments including the active file; invalid warns and uses `5`. `maxSegments > 1` rotates `path` to `path.1`, shifting numbered segments up and removing the oldest; `maxSegments = 1` truncates the active file on rotation. |
| `OTEL_RESOURCE_ATTRIBUTES` | empty | Comma-separated `key=value` resource attributes. Keys and values are trimmed and percent-decoded; empty entries are skipped; malformed entries or empty decoded keys warn (`invalidResourceAttribute`) and are ignored; duplicate keys resolve to the last value. Values become string attributes. `service.name` and the fixed `telemetry.sdk.*` keys are reserved and are not overridden by user attributes. |
| `OTEL_SERVICE_NAME` | from resource or process | Trimmed nonempty value sets `service.name`, overriding `service.name` from `OTEL_RESOURCE_ATTRIBUTES`. When absent/empty, a nonempty `service.name` in `OTEL_RESOURCE_ATTRIBUTES` is used; otherwise `Resource.build` derives `unknown_service` (or `unknown_service:<last path component>` when `Options.processName` is provided). |

### Exporter kinds and construction

Installation builds exporters in the configured list order for each active signal:

- `otlp` builds `Otel.Export.OtlpHttp.tracesExporter`/`logsExporter`/`metricsExporter` with
  the configured endpoint, headers, timeout, certificate and `Options.transport`, with the
  signal marked enabled. It requires an endpoint and a supported protocol (`http/json` or
  `http/protobuf`). An `https://` endpoint uses verified TLS as described under
  [Collector sidecar wiring](#collector-sidecar-wiring).
  With `http/json` the body is the JSON OTLP payload and the default `Content-Type` is
  `application/json`; with `http/protobuf` the body is proto3 wire bytes for
  `ExportTraceServiceRequest`/`ExportLogsServiceRequest`/`ExportMetricsServiceRequest` and the
  default `Content-Type` is `application/x-protobuf`. A configured `Content-Type` (matched
  case-insensitively) is kept once and no default is added. If the protocol is unsupported,
  installation emits `unsupportedProtocol` and omits it; if construction refuses (for example
  missing endpoint), it emits `exporterRefused` and omits it.
- `console` builds the console exporter with `config.console.format` (`pretty`, `otlp` or
  `flat`) and `Options.consoleWrite`. Empty batches write nothing; `otlp` writes one JSON
  payload line, `flat` writes one flat JSON row per record/point, and `pretty` writes one
  pretty line per record or metric point.
- `flat` builds the console exporter with the format forced to `.flat` regardless of
  `OTEL_CONSOLE_FORMAT`. There is no separate standalone flat exporter constructor;
  `Otel.Export.Flat` provides the row renderers.
- `file` builds `Otel.Export.File` over `config.file`, producing rotating JSONL from the flat
  row renderers. An empty path, zero `maxSizeBytes` or zero `maxSegments` refuses construction
  (`exporterRefused`).

A signal with at least one usable exporter gets one bounded export queue and an active handle.
Multiple usable exporters for one signal are combined into one exporter that attempts every
listed exporter for each batch, in list order, and returns the first error in list order (all
exporters are attempted even if an earlier one fails). If no usable exporter remains, the
signal is inert. All signals left inert are grouped into one `noExporter` warning in canonical
`traces`, `logs`, `metrics` order.

## Collector sidecar wiring

The primary deployment is an OpenTelemetry Collector sidecar. Configure the sidecar's OTLP
HTTP receiver (typically listening on port `4318` for HTTP) and include traces, logs and
metrics pipelines fed from that receiver. The SDK sends OTLP over HTTP/1.1 using either
`http/json` (default) or `http/protobuf`:

- method `POST`;
- URLs `http://localhost:4318/v1/traces`, `http://localhost:4318/v1/logs` and
  `http://localhost:4318/v1/metrics` when `OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4318`;
  a signal-specific endpoint is used exactly as written;
- body: for `http/json`, a JSON OTLP payload (`resourceSpans`/`scopeSpans`/`spans`,
  `resourceLogs`/`scopeLogs`/`logRecords`, `resourceMetrics`/`scopeMetrics`/`metrics`); for
  `http/protobuf`, the proto3 wire-format bytes of `ExportTraceServiceRequest`,
  `ExportLogsServiceRequest` or `ExportMetricsServiceRequest` for traces, logs or metrics
  (an empty batch is a zero-byte body);
- `Content-Type`: `application/json` by default for `http/json` and
  `application/x-protobuf` by default for `http/protobuf`;
- signal headers from `OTEL_EXPORTER_OTLP_HEADERS` plus the signal-specific overrides, with
  the protocol's default `Content-Type` prepended unless a configured `Content-Type`
  (matched case-insensitively) is present; a configured `Content-Type` is kept once in place;
- per-request timeout from `OTEL_EXPORTER_OTLP_TIMEOUT` / signal-specific overrides (applied
  by the default transport as an exchange deadline bounding setup, connect/TLS, send and
  receive; `0` disables the deadline).

A `2xx` response (`200 ≤ status < 300`) is accepted. Any other HTTP status is reported as an
export failure with the status code and a response body truncated to at most 512 UTF-8 bytes.
There is no automatic SDK retry; failed batches are reported through `Options.errorReporter`.

The default transport (`Otel.Export.Transport.defaultTransport`, an alias for
`Otel.Export.Http.defaultTransport`) is an adapter over the released `sc-http-lean` v0.34.2
`transport-std` package. It accepts `http://` and `https://` URLs and sends one HTTP/1.1
exchange per request over a one-shot connection with no ALPN offer (no HTTP/2 negotiation).
Each request head is rendered as `METHOD /path HTTP/1.1` (query preserved), a generated `Host`
header derived from the URL authority, the configured headers in order, a generated
`Content-Length` equal to the UTF-8 body byte count when the body or method requires one
(always for `POST`), and `Connection: close`. Managed framing
headers (`Host`, `Content-Length`, `Transfer-Encoding`, `Connection`) are validated by the
adapter rather than copied through: a supplied `Host` or `Content-Length` must match the URL
authority or body byte count, a supplied `Connection` is not copied through, and a supplied
`Transfer-Encoding` is refused. `Content-Type` is passed through from the configured headers
(`OtlpHttp` supplies its protocol default). For `https://`, the server hostname and peer
certificate are verified against the platform trust store plus the optional PEM CA file from
`HttpRequest.tlsCaFile`, populated from the signal's certificate variable; verification is
never disabled, and a hostname mismatch or untrusted certificate is reported as a transport
error. A malformed URL, method or header is rejected as a structured transport error before
any exchange. There is no automatic retry, connection pooling, redirect following, proxy
configuration, client-certificate/mTLS configuration, or HTTP/3 or HTTP/2 negotiation; supply
a custom `Otel.Export.Transport.Transport` through `Options.transport` for other transport
needs.

## Export semantics

### Queues, batching and drops

Every active signal has its own `ExportQueue` created with one dedicated background worker.
Recording is off the caller's path:

- `span.endSpan` offers a `SpanData` to the trace queue once (idempotent completion; a
  non-recording/inert span does no export);
- `Logger.log` and its level helpers offer a `LogRecord` to the log queue;
- metric instruments accumulate locally and each collection offers `MetricData` to the metric
  queue.

Enqueueing never waits for an in-flight export or the exporter. Each queue is bounded by
`OTEL_BSP_MAX_QUEUE_SIZE` pending records (default 2048). When the pending queue is full, the
newest record is dropped and the queue's `overflowDrops` counter is incremented; once shutdown
has begun, new records are rejected and `shutdownDrops` is incremented. `ExportQueue.stats`
reports `accepted`, `exportedRecords`, `failedRecords`, `failedBatches`, `overflowDrops`,
`shutdownDrops`, `pendingRecords`, `inFlightRecords` and lifecycle flags for callers using
the queue seam directly.

The worker exports a batch of at most `OTEL_BSP_MAX_EXPORT_BATCH_SIZE` records when the batch
size is reached, when the schedule delay expires (`OTEL_BSP_SCHEDULE_DELAY`, evaluated against
the queue clock), when the delay is `0`, or when `flush`/`shutdown` is requested. Batches are
sent as one exporter call; an OTLP exporter sends one `POST` per batch (including an empty
batch only if an exporter is invoked directly with `[]`; queue workers only export nonempty
batches). Console and file exporters write nothing for an empty batch.

### Flush and shutdown

- `Telemetry.flush` flushes metrics through the meter provider (collect once, then flush the
  metric queue), then flushes the active trace and log queues. A queue flush waits until all
  records accepted up to the call have settled and no batch is in flight.
- `Telemetry.shutdown` stops the periodic metric worker (idempotently; performs one final
  collection), then flushes the active trace, log and metric queues, then shuts down those
  queues in canonical order. Queue shutdown drains queued records, stops the worker, and is
  idempotent; repeated `shutdown` returns without additional export. Records recorded after
  shutdown are rejected by the queue (`shutdownDrops`) and are not exported.

### Failure reporting and fan-out

Exporter failures return an `ExportError` with `operation`, `message`, `details` and optional
`status`. The queue reports each failed batch once as an `ExportFailure` carrying the
`Signal` and `ExportError` through `Options.errorReporter` (default: one line on stderr with
signal, operation, message, details and status when present). Failed batches are counted in
`failedBatches`/`failedRecords` and are not retried automatically. Transport errors from the
default transport carry `operation = "transport"` and `status = none`; `Otel.Export.OtlpHttp`
reports them with `operation = "export"` while preserving message, details and status. The
adapter maps each failure class to a structured error: unsupported scheme, malformed URL,
invalid method or header, name resolution failure, connect failure, send failure, receive
failure, TLS failure (including hostname verification), ALPN mismatch, protocol failure,
HTTP/2 exchange failure, cancellation, and an expired deadline reported with `timed out` when
a positive timeout is configured; the message names the failure class and `details` carries
the adapter error class and detail. An invalid UTF-8 response body or a response stream
without a completed head is also a structured transport error. Configuration refusals use
`operation = "configure"` and are surfaced as install warnings when construction is refused.

When several exporters are configured for one signal, the combined exporter attempts every
exporter for the batch and reports the first error in configured list order; a failing
exporter does not prevent later exporters from receiving the batch.

### Inert handles and warnings

With `OTEL_SDK_DISABLED=true`, or when every signal has no usable exporter, the bundle has
inert handles: `tracer.isInert = true`, `tracer.startSpan` returns a non-recording
`Span.inert`, the logger has no queue (`Logger.noop`), and the meter is an inert no-op meter
(`Meter.inert`). Recording calls are no-ops, `flush`/`shutdown` perform no requests, and the
bundle reports `sdkDisabled` or the single grouped `noExporter` warning as described above.

## Explicit context versus ambient LeanIn context

### Explicit handles

The core SDK is explicit. `Tracer.startSpan` takes the span name and optional explicit
`parent : Option SpanContext`, `kind`, `attributes` and `links`; it returns a `Span` handle
exposing `context`, `isRecording`, `recordAttribute`, `recordAttributes`, `recordEvent`,
`recordLink`, `updateName`, `setStatus`, `recordException` and `endSpan`. Root spans draw a
trace id and span id and consult the sampler; child spans given a valid parent context inherit
the trace id, flags and trace state, draw a new span id, and are not re-sampled. An invalid
explicit parent is treated as a root. A non-recording span performs no recording or export.

`Logger.log` (and `Logger.trace`/`debug`/`info`/`warn`/`error`/`fatal`) takes an optional
explicit `spanContext : Option SpanContext`; pass `some span.context` to correlate the log.
The logger does not read ambient context on its own. Timestamps default to the logger's
injected clock; `timeUnixNano` and `observedTimeUnixNano` can be supplied explicitly.

### Ambient `Task.Local` context (`Otel.LeanIn`)

`Otel.LeanIn` carries the active span in LeanIn's ambient `LeanIn.Task.Local`. Helper
functions:

- `toTraceContext : Otel.SpanContext → LeanIn.TraceContext` and
  `ofTraceContext : LeanIn.TraceContext → Otel.SpanContext` convert one-to-one (an all-zero
  trace or span id becomes an invalid `SpanContext`);
- `localWithSpanContext (ctx) (base)` sets both the typed `Local.traceContext` and legacy
  `Local.trace` W3C `traceparent` for a valid context, preserves `requestId` and `deadline`,
  and clears both fields for an invalid context;
- `spanContextOfLocal : LeanIn.Task.Local → Otel.SpanContext` reads `traceContext` first; only
  when the typed `traceContext` is absent does it parse the legacy `trace` string with
  `SpanContext.parseTraceparent?`. The legacy string carries no `tracestate`. Thus
  `traceContext` takes precedence over legacy `trace` even when they differ;
- `activeLocal : LeanIn.Task.Async LeanIn.Task.Local` reads the current step's ambient
  `Local`; `activeSpanContext : LeanIn.Task.Async (Option Otel.SpanContext)` returns the valid
  active context (or `none`) using `spanContextOfLocal` precedence.

Propagation helpers are transport-agnostic (no HTTP types):

- `extractSpanContext (lookup : String → Option String) : Option Otel.SpanContext` looks up
  lowercase `"traceparent"` and optional `"tracestate"` and validates/canonicalizes them (an
  invalid tracestate rejects extraction; missing or malformed traceparent yields `none`);
- `injectSpanContext (ctx) : List (String × String)` emits `("traceparent", ...)` and, when
  the tracestate is valid and nonempty, `("tracestate", ...)`; an invalid context emits no
  headers and an invalid tracestate is omitted while a valid traceparent is still emitted;
- `localFromHeaders (lookup) (base)` builds a `Local` from headers preserving `base`'s
  `requestId` and `deadline` (returns `base` unchanged if no valid traceparent is present);
- `headersFromLocal (loc)` renders the active context using `spanContextOfLocal` precedence
  and `injectSpanContext`'s omission rules.

Span combinators for `Task.Async`:

- `withSpan (tracer) (name) (body : LeanIn.Task.Async α)` and
  `inSpan (tracer) (name) (body : Span → LeanIn.Task.Async α)`, with optional `kind`,
  `attributes` and explicit `parent : Option SpanContext`;
- `withSpanE`/`inSpanE` for `LeanIn.Task.EAsync ε α` (with `[ToString ε]`) carry the same
  options and record a typed `.error e` result as error status plus an exception event before
  returning the error.

Parent resolution: an explicit valid `parent` wins; otherwise a valid active context from the
local (with `spanContextOfLocal` precedence) is used; otherwise the span is a root. A
combinator installs the child `Local` through `Task.Async.withLocal`, so compiled `async def`
machines and awaited operations see the span context, restores the enclosing `Local` through
`withLocal`'s continuation context, and ends the span idempotently. A synchronous `IO.Error`
raise escaping the wrapper step records error status and an exception event, ends the span and
rethrows. Plain `Task.Async` has no failure channel, so an error raised asynchronously
elsewhere is not captured by the wrapper; `Task.EAsync` carries `.error ε` as a value and
records it.

Pinned combinators:

- `withSpanPinned`/`inSpanPinned` return `LeanIn.Runtime.Pinned α`; they read the calling
  pinned step's propagated `Local` via `Pinned.awaitTask`/`Task.Async.local`, start the span,
  run the body under the child `Local` through `Task.Async.withLocal` and
  `Pinned.awaitTask`, end the span on success, and record error status and an exception event
  on failure before propagating it.

Service handler wrapper:

- `handlerWithSpan (tracer) (name) (extract : Req → Option Otel.SpanContext) (body)` returns
  a `LeanIn.Async.Service.HandlerWithLocal Req Res`, installed with
  `LeanIn.Async.Service.newWithLocal`. Each entry's `runWithLocal` receives the entry
  `Local`; the parent is derived from `extract request` when valid, else from the valid
  `spanContextOfLocal entryLocal`, else root. The wrapper starts a span (default kind
  `.server`), computes `childLocal := localWithSpanContext span.context entryLocal` and calls
  `body childLocal push acc wrapped`, seeding compiled machine handlers and awaited operation
  contexts with the server span context. It ends the span on completion and records error
  status and an exception event on failure.

Inert path: all combinators check `tracer.isInert`. With an inert tracer (`Tracer.inert` or
`TracerProvider.inert.tracer`), `withSpan`/`withSpanE`/`withSpanPinned` run the body unchanged
(no span or provider work, `Pinned.awaitTask` for the pinned form), `inSpan`/`inSpanE`/
`inSpanPinned` pass `Span.inert`, and `handlerWithSpan` runs the body with the entry `Local`
unchanged. The `activeSpanContext` helper still reads the ambient local; no provider service
is touched.

## Metrics, logging, resource and scope details

### Metrics

`Telemetry.meter` is an `Otel.Meter` bound to the instrumentation scope. The dynamic
`Otel.Global.meter` resolves the installed meter when an instrument is created, so instruments
created before installation remain inert and instruments created afterwards record into the
installed provider. Instruments are
created with `meter.counter name options`, `meter.upDownCounter name options`,
`meter.gauge name options` and `meter.histogram name options` (`InstrumentOptions` carries
`description` and `unit`; `HistogramOptions` adds explicit bucket bounds, defaulting to
`[0, 5, 10, 25, 50, 100, 250, 500, 1000, 2500, 5000, 10000]`).

- `Counter.add` / `Counter.addInt` add floating-point or integer increments (monotonic sum);
- `UpDownCounter.add` / `UpDownCounter.addInt` add positive or negative increments
  (non-monotonic sum);
- `Gauge.recordFloat` / `Gauge.recordInt` retain the last observed value since the previous
  collection;
- `Histogram.record` records a float observation into the explicit buckets (bounds are
  inclusive on the upper side, `value ≤ bound`).

Instruments aggregate by attributes independent of attribute order (attributes are
canonicalized by key and value representation). Integer sums stay integer until a double is
mixed in. Installation creates the meter provider with cumulative temporality
(`AGGREGATION_TEMPORALITY_CUMULATIVE`) and periodic export bounded by
`OTEL_METRIC_EXPORT_INTERVAL` (disabled when `0`). Collection offers only instruments with
recorded data.

### Logging, tracing and correlation

- `Logger.log` records severity number/text (`Severity.unspecified` = 0, `trace`..`fatal` =
  1..24; `Severity.number` and `Severity.text` define the numeric and uppercase text forms),
  body as an `Otel.Value`, attributes, time and observed time from the injected clock, and
  the optional span context.
- When a log carries a `spanContext`, its payload includes `traceId`, `spanId` and `flags`
  matching the span context; omit it for uncorrelated logs. To correlate an ambient LeanIn
  span, pass `← Otel.LeanIn.activeSpanContext` as shown above.
- Spans carry name, trace/span id (32/16 lowercase hexadecimal characters), optional parent
  span id, start/end Unix nanoseconds, kind, status, attributes, events, links, resource and
  scope. Span recording is mutex-protected; `endSpan` is idempotent and offers one record
  only for recording spans.
- OTLP/JSON integers that are int64 protocol fields (`timeUnixNano`, `startTimeUnixNano`,
  `endTimeUnixNano`, `asInt`, `intValue`, etc.) are encoded as decimal JSON strings, and
  timestamps are decimal JSON strings; metric point values carry the exact recorded value.
  Resource and scope fields are encoded on each signal's resource/scope group.

### Resource and scope

`Resource.build (config) (processName := none)` produces fixed attributes in this order:
`service.name` (from `OTEL_SERVICE_NAME`, else nonempty `service.name` in
`OTEL_RESOURCE_ATTRIBUTES`, else `unknown_service` or `unknown_service:<last path component of
processName>`), `telemetry.sdk.name = "leanin-otel"`, `telemetry.sdk.language = "lean"`,
`telemetry.sdk.version = "0.1.0"`, followed by the user attributes from
`OTEL_RESOURCE_ATTRIBUTES` in order, excluding the reserved keys `service.name`,
`telemetry.sdk.name`, `telemetry.sdk.language` and `telemetry.sdk.version`. The active tracer
provider, logger handle and meter provider carry the bundle resource and scope;
`installWithResource` keeps a supplied resource verbatim. `Options.scopeName` and
`Options.scopeVersion` set the scope (default name `"leanin-otel"`, version `"0.1.0"`,
attributes `[]`).

## Limits

- **Protocol:** OTLP over HTTP/1.1 supports both `http/json` (default) and `http/protobuf`
  (proto3 wire format for traces, logs and metrics), over `http://` or `https://`. OTLP/gRPC
  is not part of the root package (the optional `packages/grpc` package is a separate gRPC
  client package); the protobuf encoder is pure Lean and adds no gRPC or TLS dependency. An
  unsupported protocol value produces a warning and omits the affected OTLP exporter rather
  than approximating it.
- **Default transport:** `http://` and `https://` through the `sc-http-lean` `transport-std`
  adapter, HTTP/1.1 only (no ALPN offer or HTTP/2 negotiation). HTTPS verifies the server
  hostname and peer certificate against the platform trust store plus the optional PEM CA
  file from the certificate variables (`OTEL_EXPORTER_OTLP_CERTIFICATE` or the signal-specific
  override). There is no connection pooling, redirect following, proxy configuration,
  client-certificate/mTLS configuration, or dedicated authentication handling; other transport
  needs require an injected `Otel.Export.Transport.Transport` through `Options.transport`.
  Transport failures and HTTP status handling follow the transport contract described above.
- **No automatic retry:** failed export batches are reported once and counted; they are not
  retried automatically.
- **No persistent queue:** queues are in-memory and bounded; records not flushed or shut down
  before the process exits are lost. Overflow and post-shutdown drops are counted on the
  queue (`overflowDrops`, `shutdownDrops`), not spooled to disk.
- **File rotation locking:** file exporters serialize writes within one process using a
  process-wide mutex, so lines from multiple exporter instances in the same process do not
  interleave and same-process rotations do not race. Separate processes targeting the same
  path are not coordinated and may race on rotation. A single line larger than
  `OTEL_FILE_MAX_SIZE_BYTES` is written whole, never split.
- **Timeouts:** `OTEL_EXPORTER_OTLP_TIMEOUT` and signal-specific overrides bound the whole
  default-transport exchange, including setup, connect/TLS, send and receive (`0` disables
  the deadline); `OTEL_BSP_EXPORT_TIMEOUT` and `OTEL_METRIC_EXPORT_TIMEOUT` are parsed and
  stored but not enforced on queue exports in this version.
- **Ambient capture:** plain `Task.Async` has no failure channel; error status/exception
  recording covers typed `.error` results in `Task.EAsync`, synchronous `IO.Error` raises
  escaping the wrapper step, and the service handler's completion/failure callbacks.
- **Tests:** tests are deterministic and use fake transports, in-memory sinks, `ManualClock`
  and loopback `127.0.0.1` HTTP and TLS collector fixtures with committed test certificates;
  they never contact an external network or rely on external filesystem state.

## Tests

The root package has no test executable of its own: `lake test` in the repository root
invokes the separate Lake package under `test/` (`name = "otelTest"`, `testDriver = "test"`,
`precompileImports = true`, `warningAsError = true`), with a path dependency on the root
package and a pinned LeanIn requirement. The test manifest also contains the inherited
`leanin-otel-api`, `http`, `«transport-std»` and `sc_tls` packages, and the test executable
links OpenSSL (`-lssl`, `-lcrypto`). The test executable root is `OtelTest`, which registers suites
in `test/OtelTest.lean`: `foundation`, `conventions`, `export`, `testing`, `otlp`, `config`,
`resource`, `log`, `trace`, `metrics`, `otlphttp`, `console`, `file`, `leanin`, `install`,
`global`, `collector`, `e2e`, `apiPackage`, `apiSurface` and `dependency`.

- `test/OtelTest/Foundation.lean` audits the root, test and API manifests (pinned LeanIn,
  inherited `leanin-core`) and production import rules across both packages.
- `test/OtelTest/ApiPackage.lean` checks the API package manifest has exactly pinned LeanIn
  and inherited `leanin-core`, API modules live under `packages/api/Otel/` with no duplicate
  root copies, API source imports avoid SDK/exporter/configuration/resource/JSON/OTLP/testing
  and compiler modules (allowing LeanIn imports only in `Otel.LeanIn*`), and the root manifest
  has a non-inherited path edge to `packages/api`.
- `test/OtelTest/ApiSurface.lean` imports API `Otel` and the root provider modules to check
  W3C `SpanContext` formatting, parsing and round-trips, inert `Span`/`Tracer`/`Logger`/`Meter`
  handles, `Otel.LeanIn` context conversion and header round-trips, root SDK module presence,
  root provider inert behavior, `ExportQueue.create` and `Otel.Install` behavior.
- `test/OtelTest/Dependency.lean` checks the API-only consumer fixture under
  `test/api-consumer/`: its `lakefile.toml` declares one `leanin-otel-api` path requirement
  (`../../packages/api`), `warningAsError`, `precompileImports` and `packagesDir`;
  `Consumer.lean` imports only `Otel` and exercises API types, W3C helpers, inert handles and
  `Otel.LeanIn`; its manifest contains exactly `leanin-otel-api`, inherited `leanin` and
  inherited `leanin-core`; and the root and test manifests carry the API path edge. The
  fixture is a separate Lake package, built with
  `cd test/api-consumer && nix develop ../.. -c lake build`, and is not part of the `test/`
  executable.
- `test/OtelTest/Otlp.lean` checks JSON rendering and the OTLP/JSON encoder goldens, and
  checks `Otel.Otlp.Protobuf.encodeTraces`/`encodeLogs`/`encodeMetrics` against an
  independent test-side protobuf wire decoder for traces, logs and sum/gauge/histogram
  metrics, including grouping, packed fields, oneof/optional-field presence, zero-byte empty
  input and the protobuf module's `Otel.Data`-only import.
- `test/OtelTest/Config.lean` covers environment parsing and warnings, including acceptance
  of `http/json` and `http/protobuf` (generic, trimmed/case-insensitive and signal-specific
  overrides), the unsupported-protocol warning naming both supported protocols, and
  removal of `otlp` while preserving non-OTLP exporters.
- `test/OtelTest/OtlpHttp.lean` drives the OTLP/HTTP exporters with a recording transport and
  binary-safe loopback HTTP/1.1 collectors, checking JSON and protobuf request URLs, semantic
  request-head assertions (request line, `Host`, `Content-Type`, `Content-Length` matching
  UTF-8 body bytes, configured headers and handled values), configuration refusals, adapter
  error mapping (malformed URLs, unsupported schemes, invalid headers, connection and timeout
  failures), exact body bytes (including zero-byte empty protobuf batches), protobuf bodies
  decoded by an independent protobuf wire decoder for all three signals, certificate
  configuration precedence, and loopback TLS rows: CA-trusted export to `https://localhost`,
  hostname-mismatch refusal with a trusted control, stalled-peer timeout, and non-2xx status
  over TLS.
- `test/OtelTest/Install.lean` drives `Otel.Install` deterministically with parsed environment
  lists, a recording `Transport` fake, a `consoleWrite` sink, a `ManualClock`, fixed
  trace/span id draws and captured warnings/failures. It covers bundle composition, disabled
  mode, empty endpoints, signal-specific and generic endpoint enablement, unsupported
  protocols, explicit exporter lists (including flat and refused file), resource attributes,
  flush and shutdown, and post-shutdown rejection.
- `test/OtelTest/Global.lean` covers the global telemetry slot and dynamic handles: late-bound
  resolution, explicit handle precedence over the slot, the metrics creation-before-install
  contract, and zero clock reads, formatting and enqueue on disabled dynamic and inert paths.
- `test/OtelTest/Collector.lean` starts a loopback HTTP/1.1 collector fixture on
  `127.0.0.1:0`, uses `Otel.Install` with `defaultTransport`, captures `POST` requests and
  checks the three signal paths, semantic request-head fields (request line, `Host`,
  `Content-Type`, `Content-Length`), bodies and bounded teardown.
- `tests/http/` holds standalone offline checks and loopback TLS fixtures: `check_pins.py`
  verifies the dependency pins, materialized root/test manifests, test OpenSSL link arguments,
  API manifest and import-closure boundary, and acyclic package graph; `check_transport_structure.py`
  verifies that `Otel/Export/Transport.lean` carries only seam aliases with no hand-written
  wire client, the adapter modules and defaults, and the API import closure; `tls_collector.py`
  is the loopback TLS collector fixture (modes `ok`, `status503`, `stall`) using the committed
  certificates under `tests/http/certs/`; and `scenarios/tls_loopback.lean` drives the loopback
  TLS export scenarios. All peers bind loopback addresses and fixtures use temporary files.
- The pinned HTTP adapter checks and scenarios are documented in `tests/http.contract.md`.
- `test/OtelTest/E2E.lean` drives a LeanIn `Task.Async` program through
  `Otel.LeanIn.inSpan` and `Otel.LeanIn.activeSpanContext` over an installed bundle and
  loopback collector, parsing the OTLP JSON payloads to check span, correlated log and metric
  content: resource attributes, scope name/version, lowercase hex ids, decimal JSON strings
  for int64 fields, cumulative aggregation temporality, monotonic flag and the exact metric
  value.
- The LeanIn suites under `test/OtelTest/LeanIn.lean` and `test/OtelTest/LeanIn/` exercise
  context conversion, active-local precedence, propagation, async/easync/pinned combinators,
  inert tracer/provider behavior and service handler seeding.

Run the gate from the repository root:

```bash
nix develop -c lake build
nix develop -c lake test
```
