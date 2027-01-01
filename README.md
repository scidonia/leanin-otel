# leanin-otel

This repository provides four Lean 4 Lake packages: the dependency-light emission API, the
network-free core SDK that builds on it, an optional combined OTLP exporter package, and an
optional native journald log sink. See [docs/packages.md](docs/packages.md) for the final
package layout, library-versus-application dependency rules, all-protocol environment/TLS
behavior, application wiring and gate commands.

- `leanin-otel-api` under `packages/api` provides the dependency-light emission API:
  - an immutable telemetry model (`Otel.Value`, `Otel.Attributes`, `Otel.TraceContext`,
    `Otel.Data`, `Otel.Conventions`);
  - span, tracer, logger and metric handles with inert defaults (`Otel.Span`, `Otel.Tracer`,
    `Otel.Log`, `Otel.Metrics`), the telemetry handle bundle (`Otel.Telemetry`), the
    process-global slot and dynamic handles (`Otel.Global`), plus the bounded queue handle
    shape and statistics (`Otel.Queue`);
  - a protocol-adapter observer handle (`Otel.Observer`) with an inert default, client/server
    span lifecycle, validated low-cardinality route templates, structured HTTP metric updates,
    error/slow request logging, enabled/sampled gating and W3C propagation helpers;
  - the log sink contract (`Otel.Sink`, publicly imported by `Otel.Log`): `LogSink`,
    `LogSink.create`, `LogSink.disabled`, `LogSink.accepts`, `SinkDelivery`, `SinkStats`,
    `SinkError`, `SinkFailure`, `SinkFailureReporter` and `defaultSinkFailureReporter`;
  - LeanIn ambient-context integration (`Otel.LeanIn`): span combinators, W3C header
    propagation helpers, pinned combinators and a service handler wrapper.
- the root `leanin-otel` package provides the network-free core SDK and depends on
  `leanin-otel-api`:
  - the single environment parser and resource detection (`Otel.Config`, `Otel.Resource`),
    including the OTLP protocol, endpoint, header, timeout and TLS variables;
  - the bounded, background export queue implementation with explicit `flush` and `shutdown`
    (`Otel.Export`, including `ExportQueue.create`) and the transport-neutral OTLP backend
    seam (`Otel.Export.Backend`);
  - console, flat-JSON and rotating JSONL file exporters (`Otel.Export.Console`,
    `Otel.Export.Flat`, `Otel.Export.File`) and OTLP/JSON encoders (`Otel.Otlp`); the core
    SDK links no HTTP, TLS, gRPC, protobuf or transport package;
  - SDK providers (`Otel.Tracer.Provider`, `Otel.Log.Provider`, `Otel.Metrics.Provider`),
    including `LoggerProvider.withSinks` and the built-in log sinks `Otel.Log.stdoutSink`,
    `stderrSink`, `fileSink` and backend-provided `otlpSinkWithExporter`;
  - an installation entry point (`Otel.Install`) that turns configuration and a resource into
    a `Telemetry` bundle and selects OTLP exporters from `Options.otlpBackends` (empty by
    default);
  - test helpers (`Otel.Testing`).
- `leanin-otel-otlp` under `packages/otlp` is an optional standalone Lake package providing
  the combined OTLP exporters over the shared `Otel.Config` and the transport-neutral
  `Otel.Export.Backend` seam: `http/json` and `http/protobuf` HTTP exporters (with the default
  transport backed by the released `sc-http-lean` v0.34.3 `transport-std` adapter and pure
  proto3 encoders in `Otel.Otlp.Protobuf`) and `grpc` exporters for traces, logs and metrics
  over one reused `GrpcLeanin` channel with TLS. `Otel.Otlp.backends` is the single list an
  application passes to `Options.otlpBackends`; it contains one HTTP backend advertising
  `http/json` and `http/protobuf` and one gRPC backend advertising `grpc`. The standalone
  `packages/grpc` package and its duplicate package-local `Otel.Grpc.Config` parser are
  removed; all OTLP configuration comes from root `Otel.Config`. The package is pinned to the
  published `leanin-grpc` v0.2.1, `sc-http-lean` v0.34.3 (`http`, `transport-std`,
  `transport-leanin`), `sc_tls` v0.9.0, `protobuf` v0.4.0 and `LeanIn` v0.36.0 releases; its
  full pin table is in [packages/otlp/README.md](packages/otlp/README.md). Neither
  `leanin-otel-api` nor root `leanin-otel` depends on it.
- `leanin-otel-journald` under `packages/journald` is an optional standalone Lake package
  providing the native systemd journal log sink `Otel.Journald.sink`: it encodes each
  `LogRecord` with the native journal protocol and sends one Unix datagram per record to
  `/run/systemd/journal/socket` by default (configurable `socketPath`), using a libc-only C
  shim on Linux with a portable `ENOSYS` fallback elsewhere. It requires only
  `leanin-otel-api` by path and links no `libsystemd`, `libuv`, OpenSSL or new git
  dependency; neither `leanin-otel-api` nor root `leanin-otel` depends on it. See
  [packages/journald/README.md](packages/journald/README.md).

The API package's root module `Otel` publicly imports only API modules (`Otel.Value`,
`Otel.TraceContext`, `Otel.Clock`, `Otel.Data`, `Otel.Conventions`, `Otel.Global`,
`Otel.Telemetry`, `Otel.Span`, `Otel.Tracer`, `Otel.Log`, `Otel.Metrics`, `Otel.Observer` and
`Otel.LeanIn`); `Otel.Log` publicly imports `Otel.Sink`, so importing `Otel` also exposes the
log sink contract. It does not import `Otel.Install`,
`Otel.Config`, `Otel.Resource`, `Otel.Json`, `Otel.Otlp`, `Otel.Export`, `Otel.Testing` or
exporter modules. The root package does not declare a module `Otel`; SDK consumers import the
root modules they use explicitly. The API package's manifest contains only pinned LeanIn and
its inherited `leanin-core` path package, with no exporter, installation, HTTP/TLS, gRPC,
protobuf or journald dependency.

## Requirements and build

- Lean 4.35.0, pinned in the `lean-toolchain` files.
- The Nix dev shell in `flake.nix` supplies Lean 4.35.0 (for `x86_64-linux` and
  `aarch64-linux`) together with `lake`, `git`, `coreutils`, `zstd`, `libuv` (with
  `libuv.dev`), `go`, `bash`, a C compiler (`stdenv.cc`), `openssl` (with `openssl.dev`
  headers), `pkg-config` and `python3`. Use the dev shell rather than a host `lean`/`lake`
  installation.
- The LeanIn dependency is pinned from Git at revision
  `02b5feb520ee03e2a33eef7cb38591c84be6e70a` (LeanIn v0.36.0) in `lakefile.lean`,
  `packages/api/lakefile.lean`, `test/lakefile.toml` and `packages/otlp/lakefile.lean` (tag
  `v0.36.0`, resolved to the same revision in its manifest); the OTLP package's full release
  pin table is recorded in [packages/otlp/README.md](packages/otlp/README.md).
  `packages/journald/lakefile.lean` requires only `leanin-otel-api` by path, and its manifest
  inherits the same pinned LeanIn revision; see [packages/journald/README.md](packages/journald/README.md).
  The API-only consumer fixture and both application fixtures require only path packages and
  inherit the pinned LeanIn package in their manifests. Tracked manifests are
  `lake-manifest.json`, `test/lake-manifest.json`, `packages/api/lake-manifest.json`,
  `packages/otlp/lake-manifest.json`, `test/api-consumer/lake-manifest.json`,
  `packages/journald/lake-manifest.json`, `tests/apps/console-file/lake-manifest.json`,
  `tests/apps/all-otlp/lake-manifest.json` and `flake.lock`; the optional packages also track
  their own `lakefile.lean`, `lake-manifest.json`, `lean-toolchain` and `README.md` under
  `packages/otlp` and `packages/journald`.
- The root and API packages require no HTTP, TLS, gRPC or protobuf package. Root
  `lakefile.lean` and `lake-manifest.json` contain only the `packages/api` path edge, pinned
  LeanIn and inherited `leanin-core`; `packages/api/lake-manifest.json` contains only `leanin`
  and inherited `leanin-core`; `test/lakefile.toml` requires the root package and pinned
  LeanIn and links no OpenSSL libraries, and `test/lake-manifest.json` contains only
  `leanin-otel`, inherited `leanin`, `leanin-core` and `leanin-otel-api`. The optional
  `packages/otlp` package declares the released `leanin-grpc` v0.2.1, `sc-http-lean` v0.34.3
  (`http`, `transport-std`, `transport-leanin`), `sc_tls` v0.9.0 and `protobuf` v0.4.0 pins
  in `packages/otlp/lakefile.lean`, materialized in `packages/otlp/lake-manifest.json`; see
  the pin table in [packages/otlp/README.md](packages/otlp/README.md).
- The core package libraries (`Otel.LeanIn` in `packages/api` and `Otel.Install` at the root)
  are built with `warningAsError` enabled, and `packages/otlp/lakefile.lean` and
  `packages/journald/lakefile.lean` set `warningAsError` for the optional packages as well.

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

The optional packages build and test standalone from the repository root; the root gate does
not require either of them. The OTLP package's `lake test` driver runs the loopback
`grpc-h2c-smoke` and `grpc-otlp-smoke` executables and then `otlp-suite`; its pin check
verifies the manifest, README pin table, toolchain and removal of `packages/grpc` and
`Otel.Grpc.Config`. The journald package's `lake test` driver runs its encoder smoke
executable, its sink smoke executable and then the isolation check:

```bash
cd packages/otlp && nix develop ../.. -c lake build
cd packages/otlp && nix develop ../.. -c lake test
nix develop -c python3 packages/otlp/tests/check_pins.py
cd packages/journald && nix develop ../.. -c lake build
cd packages/journald && nix develop ../.. -c lake test
cd packages/journald && nix develop ../.. -c python3 tests/check_isolation.py
```

The two final-application fixtures under `tests/apps/` build standalone and have offline
contract scripts; the console/file fixture requires only the root package and the all-OTLP
fixture requires the root package plus `packages/otlp`:

```bash
cd tests/apps/console-file && nix develop ../../.. -c lake build
cd tests/apps/all-otlp && nix develop ../../.. -c lake build
nix develop -c python3 tests/apps/scenarios/check_console_file.py
nix develop -c python3 tests/apps/scenarios/check_all_otlp.py
```

The fixture contracts are in [tests/apps/apps.contract.md](tests/apps/apps.contract.md); the
consolidated dependency rules, protocol/TLS behavior and gate table are in
[docs/packages.md](docs/packages.md).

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

### Non-HTTP messaging adapters

A messaging library or other non-HTTP adapter such as `nats-lean` depends only on
`leanin-otel-api` and emits directly through `Otel.Tracer`, `Otel.Span` and `Otel.LeanIn`; it
does not require `Otel.Observer` (the HTTP protocol-adapter handle), the root SDK or exporters.
The full contract is documented in [packages/api/README.md](packages/api/README.md).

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

A final application that installs telemetry for console, flat-JSON or rotating JSONL file
export depends only on the root package, which declares the path dependency on the API
package. It links no HTTP, TLS, gRPC, protobuf or transport package:

```toml
[[require]]
name = "leanin-otel"
path = ".."
```

In Lean source, import `Otel` for the API declarations plus the root modules you use
explicitly:

```lean
import Otel
import Otel.Install
```

`Otel.Install` publicly imports `Otel.Config`, `Otel.Resource`, `Otel.Export`, `Otel.Export.*`,
`Otel.Global`, `Otel.Telemetry` and the provider modules (`Otel.Tracer.Provider`,
`Otel.Log.Provider`, `Otel.Metrics.Provider`). Import `Otel.Testing` separately when using
`InMemoryExporter` or `ManualClock`.

`Options.otlpBackends` defaults to `[]`, so no OTLP backend is linked. If the environment
requests `otlp` with a known protocol (`http/json`, `http/protobuf` or `grpc`), installation
emits an `unlinkedProtocol` install warning naming the signal and protocol, adds no OTLP
exporter for that signal, and still builds configured console, flat or file exporters. The
tracked fixture [tests/apps/console-file](tests/apps/console-file/lakefile.toml) is an example
of this wiring: it requires only `leanin-otel` at `../../..`, calls
`Otel.Install.installFromEnvironment` with default options, emits one span and one log, and
its materialized manifest contains only `leanin-otel`, `leanin-otel-api`, inherited `leanin`
and inherited `leanin-core`. Its behavior and closure are pinned by the `APP1` contract in
[tests/apps/apps.contract.md](tests/apps/apps.contract.md).

The test package under `test/` also declares a direct pinned `leanin` requirement because its
sources import `LeanIn.*` modules directly; an ordinary core-only application needs only the
`leanin-otel` path requirement.

### All-OTLP final applications

A final application that wants OTLP export over `http/json`, `http/protobuf` or `grpc` depends
on the root package and the optional combined OTLP package, and passes
`Otel.Otlp.backends` to installation:

```toml
[[require]]
name = "leanin-otel"
path = ".."

[[require]]
name = "leanin-otel-otlp"
path = "../packages/otlp"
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

`Otel.Otlp.backends` contains the HTTP backend advertising `http/json` and `http/protobuf` and
the gRPC backend advertising `grpc`; one built binary selects among them through
`OTEL_EXPORTER_OTLP_PROTOCOL`. Leaving `Options.otlpBackends` empty while requesting a known
OTLP protocol produces an `unlinkedProtocol` warning and omits that OTLP exporter. The tracked
fixture [tests/apps/all-otlp](tests/apps/all-otlp/lakefile.toml) requires those two path
packages, imports only `Otel`, `Otel.Install` and `Otel.Otlp.Backends`, and is pinned by the
`APP2` contract in [tests/apps/apps.contract.md](tests/apps/apps.contract.md). See
[docs/packages.md](docs/packages.md) for the full wiring, protocol/TLS and gate guide.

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
| `consoleWrite` | `String → IO Unit` | `IO.println` |
| `errorReporter` | `ErrorReporter` | `defaultErrorReporter` (one line on stderr) |
| `newTraceId` | `IO TraceId` | `TraceId.random` |
| `newSpanId` | `IO SpanId` | `SpanId.random` |
| `processName` | `Option String` | `none` |
| `scopeName` | `String` | `"leanin-otel"` |
| `scopeVersion` | `String` | `"0.1.0"` |
| `warn` | `String → IO Unit` | prints `otel install warning: <message>` on stderr |
| `stdoutWrite` | `String → IO Unit` | `IO.print` |
| `stderrWrite` | `String → IO Unit` | `IO.eprint` |
| `extraLogSinks` | `List LogSink` | `[]` |
| `otlpBackends` | `List OtlpBackend` | `[]` |

`Options.otlpBackends` is the transport-neutral OTLP backend seam (`Otel.Export.Backend`). It
defaults to `[]`, so the core SDK links no OTLP backend and no HTTP, TLS, gRPC or protobuf
package. An application that wants OTLP export passes `Otel.Otlp.backends` from the optional
`leanin-otel-otlp` package. For each signal requesting `otlp`, installation selects the first
backend in the list whose `protocols` contain the signal's resolved protocol, starts one
session per selected backend per installation (shared across signals and OTLP log-sink paths),
and shuts started sessions down once from `Telemetry.shutdown`. A known protocol with no
linked backend emits `InstallWarning.unlinkedProtocol` and adds no OTLP exporter for that
signal while configured console, flat or file exporters still build. The HTTP default
transport (`Otel.Export.Http.defaultTransport`, aliased by
`Otel.Export.Transport.defaultTransport`) and the injectable
`Otel.Export.Http.Transport` seam live in `packages/otlp`; the `Otel.Export.OtlpHttp`
constructors accept a custom `Transport` parameter, and `Otel.Install.Options` has no
`transport` field.

`Telemetry` (the SDK bundle `Otel.Install.Telemetry`, distinct from the API handle bundle
`Otel.Telemetry`) has the fields `tracer : Tracer`, `logger : Logger`, `meter : Meter`,
`resource : Resource`, `scope : Scope`, `activeSignals : List Signal`,
`warnings : List InstallWarning`, `isInert : Bool`, `flush : IO Unit` and
`shutdown : IO Unit`. `activeSignals` lists the active signals in canonical order
`[traces, logs, metrics]`; `isInert` is true exactly when `activeSignals` is empty.
`flush` collects metrics and drains the active queues and log sinks; `shutdown` stops the
periodic metric worker, performs a final metric collection, drains all active queues and log
sinks and stops them. Both are bounded and repeatable; shutdown is idempotent and records
produced afterwards are not exported.

Every installation entry point populates `Otel.Global` with the bundle's tracer, logger and
meter handles, even when the bundle is inert, and captures the slot generation it installed.
`shutdown` clears the global slot only when that generation is still current, so shutting down
an older bundle does not remove a newer installation and repeated shutdown is harmless.

`InstallWarning` has these constructors, each with a single-line `message`:

- `config (warning : Otel.Warning)` — a configuration warning preserved from parsing;
- `sdkDisabled` — `OTEL_SDK_DISABLED=true`;
- `noExporter (signals : List Signal)` — one grouped warning for all signals left inert;
- `exporterRefused (signal : Signal) (error : ExportError)` — an exporter constructor or backend
  session refused configuration;
- `unsupportedProtocol (signal : Signal) (protocol : String)` — a signal requested `otlp` with
  an unknown protocol value (message: `<signal>: unsupported protocol '<protocol>'; exporter
  omitted`);
- `unlinkedProtocol (signal : Signal) (protocol : String)` — a signal requested `otlp` with a
  known protocol for which no backend in `Options.otlpBackends` advertises that protocol
  (message: `<signal>: requested OTLP protocol '<protocol>' has no linked backend; exporter
  omitted`).

Warnings are returned in `Telemetry.warnings` and emitted once each through `Options.warn` in
the same order: parse warnings first, then `sdkDisabled`, or per-signal
`unsupportedProtocol`/`unlinkedProtocol`/`exporterRefused` in signal order, then one grouped
`noExporter` warning for the inert signals. Within the logs signal, env-exporter construction warnings precede
warnings from programmatic `Config.logSinks` entries; disabled entries emit no warning. With
`OTEL_SDK_DISABLED=true`, no exporters, queues or sinks are created and no `noExporter`
warning is added.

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
import Otel.Otlp.Backends

open Otel

def main : IO Unit := do
  let parsed := Otel.Config.parse
    [ ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://localhost:4318")
    , ("OTEL_SERVICE_NAME", "orders")
    ]
  -- The OTLP backends come from the optional leanin-otel-otlp dependency.
  let bundle ← Otel.Install.installFromParseResult parsed
    { otlpBackends := Otel.Otlp.backends }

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
`Otel.Install.installWithResource`. Pass `{ otlpBackends := Otel.Otlp.backends }` (and depend
on `packages/otlp`) whenever OTLP export is requested; without a linked backend a known OTLP
protocol emits an `unlinkedProtocol` warning and no OTLP exporter is created.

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

`Config.fromEnvironment` reads exactly the 50 variables listed below. `Config.parse` applies
the same semantics to an explicit list. Most values are ASCII-whitespace-trimmed before use,
and an empty (or whitespace-only) value is treated as unset except for `OTEL_FILE_PATH`
(where empty means no file path and causes the file exporter to refuse). Invalid values
produce a configuration warning and fall back as stated rather than being silently
approximated.

| Variable | Default | Semantics |
| --- | --- | --- |
| `OTEL_SDK_DISABLED` | `false` | Case-insensitive `true`/`false`; invalid nonempty value warns (`invalidBool`) and uses `false`. When true, installation creates no exporters or workers, returns inert handles, emits one `sdkDisabled` warning and no `noExporter` warning. |
| `OTEL_EXPORTER_OTLP_PROTOCOL` | `http/json` | Case-insensitive after trimming; `grpc`, `http/json` and `http/protobuf` are supported. Any other nonempty value warns (`unsupportedProtocol`) with a message naming all three supported protocols (`supported: grpc, http/json, http/protobuf`) and removes the `otlp` exporter from every signal that inherits it while non-OTLP exporters are preserved; no approximation or fallback occurs. |
| `OTEL_EXPORTER_OTLP_TRACES_PROTOCOL` | inherits generic | Signal-specific override of the OTLP protocol for traces; same values (`grpc`, `http/json`, `http/protobuf`) and warning behavior. |
| `OTEL_EXPORTER_OTLP_LOGS_PROTOCOL` | inherits generic | Signal-specific override of the OTLP protocol for logs; same values and warning behavior. |
| `OTEL_EXPORTER_OTLP_METRICS_PROTOCOL` | inherits generic | Signal-specific override of the OTLP protocol for metrics; same values and warning behavior. |
| `OTEL_EXPORTER_OTLP_HEADERS` | empty | Comma-separated `key=value` OTLP request headers. Keys and values are trimmed and percent-decoded; empty entries are skipped; malformed entries or empty decoded keys warn (`invalidHeader`) and are ignored; duplicate keys resolve to the last entry. |
| `OTEL_EXPORTER_OTLP_TRACES_HEADERS` | inherits generic | Signal-specific trace headers merged over the generic headers (signal-specific keys override generic keys). |
| `OTEL_EXPORTER_OTLP_LOGS_HEADERS` | inherits generic | Signal-specific log headers merged over the generic headers. |
| `OTEL_EXPORTER_OTLP_METRICS_HEADERS` | inherits generic | Signal-specific metric headers merged over the generic headers. |
| `OTEL_EXPORTER_OTLP_TIMEOUT` | `10000` | Generic OTLP request timeout in milliseconds (non-negative decimal integer; invalid warns `invalidDuration` and uses `10000`). Used as the per-request timeout for OTLP exports: for the HTTP default transport a positive value bounds the whole exchange (setup, connect/TLS, send and receive), and for gRPC it bounds the unary call deadline; `0` disables the deadline. |
| `OTEL_EXPORTER_OTLP_TRACES_TIMEOUT` | inherits generic | Trace-specific timeout in milliseconds; invalid warns and uses the resolved generic timeout. `0` disables the deadline. |
| `OTEL_EXPORTER_OTLP_LOGS_TIMEOUT` | inherits generic | Log-specific timeout in milliseconds; same parsing and fallback. `0` disables the deadline. |
| `OTEL_EXPORTER_OTLP_METRICS_TIMEOUT` | inherits generic | Metric-specific timeout in milliseconds; same parsing and fallback. `0` disables the deadline. |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | unset | Nonempty generic OTLP endpoint: for HTTP protocols (`http/json`, `http/protobuf`) enables OTLP for all three signals by default with `/v1/traces`, `/v1/logs` and `/v1/metrics` appended after stripping trailing slashes from the base; for `grpc` the generic endpoint is used with trailing slashes stripped and no path appended (and when no generic or signal-specific endpoint is set, `grpc` resolves to the default `http://localhost:4317` cleartext h2c endpoint). Present-but-empty counts as unset. With an HTTP protocol and no resolved endpoint, a requested `otlp` exporter is removed with a `missingOtlpEndpoint` warning. |
| `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` | unset | Nonempty trace-specific endpoint, used exactly as written (no path appended) for every protocol and overrides the generic endpoint for traces; enables traces only unless other signals are configured. Present-but-empty counts as unset. |
| `OTEL_EXPORTER_OTLP_LOGS_ENDPOINT` | unset | Nonempty log-specific endpoint, used exactly as written (no path appended) for every protocol; overrides the generic endpoint for logs and enables logs only unless other signals are configured. |
| `OTEL_EXPORTER_OTLP_METRICS_ENDPOINT` | unset | Nonempty metric-specific endpoint, used exactly as written (no path appended) for every protocol; overrides the generic endpoint for metrics and enables metrics only unless other signals are configured. |
| `OTEL_EXPORTER_OTLP_CERTIFICATE` | unset | Optional path to a PEM CA bundle added to the platform trust store for `https://` certificate verification by both the HTTP default transport and the gRPC TLS transport. Trimmed; empty/whitespace counts as unset. Inherited by all three signals; no parse warning is emitted for a missing or unreadable path — a load/trust failure is reported at TLS setup/export. |
| `OTEL_EXPORTER_OTLP_TRACES_CERTIFICATE` | inherits generic | Signal-specific CA file path for traces; a nonempty trimmed value overrides the generic certificate, while empty/whitespace inherits it. Same trimming and no-warning semantics. |
| `OTEL_EXPORTER_OTLP_LOGS_CERTIFICATE` | inherits generic | Signal-specific CA file path for logs; nonempty overrides the generic certificate, empty/whitespace inherits it. Same trimming and no-warning semantics. |
| `OTEL_EXPORTER_OTLP_METRICS_CERTIFICATE` | inherits generic | Signal-specific CA file path for metrics; nonempty overrides the generic certificate, empty/whitespace inherits it. Same trimming and no-warning semantics. |
| `OTEL_EXPORTER_OTLP_CLIENT_CERTIFICATE` | unset | Optional path to a PEM client certificate for mutual TLS on `https://` connections. Trimmed; empty/whitespace counts as unset. Inherited by all three signals; no parse warning for a missing or unreadable path. Honored by the gRPC transport together with `OTEL_EXPORTER_OTLP_CLIENT_KEY` (both must be set, otherwise configure refuses); ignored by the HTTP default transport. |
| `OTEL_EXPORTER_OTLP_TRACES_CLIENT_CERTIFICATE` | inherits generic | Signal-specific client certificate path for traces; nonempty overrides the generic value, empty/whitespace inherits it. Same pairing and transport semantics as the generic variable. |
| `OTEL_EXPORTER_OTLP_LOGS_CLIENT_CERTIFICATE` | inherits generic | Signal-specific client certificate path for logs; nonempty overrides the generic value, empty/whitespace inherits it. Same pairing and transport semantics. |
| `OTEL_EXPORTER_OTLP_METRICS_CLIENT_CERTIFICATE` | inherits generic | Signal-specific client certificate path for metrics; nonempty overrides the generic value, empty/whitespace inherits it. Same pairing and transport semantics. |
| `OTEL_EXPORTER_OTLP_CLIENT_KEY` | unset | Optional path to the PEM client private key paired with `OTEL_EXPORTER_OTLP_CLIENT_CERTIFICATE` for mutual TLS on `https://` connections. Trimmed; empty/whitespace counts as unset. Inherited by all three signals; no parse warning for missing/unreadable paths. Honored by the gRPC TLS transport only when the client certificate is also set; ignored by the HTTP default transport. |
| `OTEL_EXPORTER_OTLP_TRACES_CLIENT_KEY` | inherits generic | Signal-specific client private key path for traces; nonempty overrides the generic value, empty/whitespace inherits it. Same pairing and transport semantics. |
| `OTEL_EXPORTER_OTLP_LOGS_CLIENT_KEY` | inherits generic | Signal-specific client private key path for logs; nonempty overrides the generic value, empty/whitespace inherits it. Same pairing and transport semantics. |
| `OTEL_EXPORTER_OTLP_METRICS_CLIENT_KEY` | inherits generic | Signal-specific client private key path for metrics; nonempty overrides the generic value, empty/whitespace inherits it. Same pairing and transport semantics. |
| `OTEL_EXPORTER_OTLP_TLS_SERVER_NAME` | unset | Optional TLS server name override for `https://` verification. Trimmed; empty/whitespace counts as unset. Inherited by all three signals; no parse warning. Honored by the gRPC TLS transport, which validates the name and refuses an invalid server name at configure time; the HTTP default transport does not honor this override (it verifies against the URL hostname). |
| `OTEL_EXPORTER_OTLP_TRACES_TLS_SERVER_NAME` | inherits generic | Signal-specific TLS server name for traces; nonempty overrides the generic value, empty/whitespace inherits it. Same validation and transport semantics. |
| `OTEL_EXPORTER_OTLP_LOGS_TLS_SERVER_NAME` | inherits generic | Signal-specific TLS server name for logs; nonempty overrides the generic value, empty/whitespace inherits it. Same validation and transport semantics. |
| `OTEL_EXPORTER_OTLP_METRICS_TLS_SERVER_NAME` | inherits generic | Signal-specific TLS server name for metrics; nonempty overrides the generic value, empty/whitespace inherits it. Same validation and transport semantics. |
| `OTEL_TRACES_EXPORTER` | endpoint-gated `otlp` / none | Comma-separated, case-insensitive exporter list for traces: `none`, `otlp`, `console`, `flat`, `file`. Empty/unset defaults to `[otlp]` when the resolved trace endpoint is set, otherwise no exporter. An explicit list overrides the endpoint-gated default. Unknown tokens warn (`unsupportedExporter`) and are ignored. Duplicates are collapsed preserving first order. `none` alone yields no exporter and no warning; `none` combined with other tokens warns (`conflictingExporterNone`) and yields no exporter. `otlp` requires a resolved endpoint and a known protocol (`http/json`, `http/protobuf` or `grpc`); missing endpoint warns `missingOtlpEndpoint` and removes it; an unsupported protocol removes `otlp` while preserving non-OTLP exporters; a known protocol with no linked backend in `Options.otlpBackends` is omitted at install with an `unlinkedProtocol` warning. |
| `OTEL_LOGS_EXPORTER` | endpoint-gated `otlp` / none | Same exporter-list semantics for logs. |
| `OTEL_METRICS_EXPORTER` | endpoint-gated `otlp` / none | Same exporter-list semantics for metrics. |
| `OTEL_BSP_MAX_QUEUE_SIZE` | `2048` | Positive integer capacity of each signal's pending export queue and of each env-selected async log sink queue in multi-sink mode. Invalid (non-decimal or zero) warns (`invalidNumber`) and uses `2048`. When pending records reach the capacity, the newest record is dropped and `overflowDrops` is incremented. |
| `OTEL_BSP_MAX_EXPORT_BATCH_SIZE` | `512` | Positive integer maximum number of records per exported batch for signal queues and env-selected async log sinks (a batch is also sent when the export worker reaches this size). Invalid warns and uses `512`. |
| `OTEL_BSP_SCHEDULE_DELAY` | `5000` | Non-negative integer milliseconds before a pending batch is scheduled for export on signal queues and env-selected async log sinks. `0` exports as soon as records are pending. Invalid warns and uses `5000`. Explicit `flush`/`shutdown` bypass waiting. |
| `OTEL_BSP_EXPORT_TIMEOUT` | `30000` | Non-negative integer milliseconds parsed into `Config.batch.exportTimeoutMs` (invalid warns `invalidDuration` and uses `30000`). Bounds each trace/log batch export attempt on signal queues, env-selected async log sinks and async sinks built by the built-in `Otel.Log` constructors; `0` disables the deadline. A timed-out attempt is abandoned and reported as a structured export failure (operation `"export"`, message `export timed out after N ms`, `details = "timeout"`), leaves the queue or sink usable, and does not wedge `flush` or `shutdown`. Direct sink delivery, caller-supplied `Options.extraLogSinks` and direct `LogSink.create` sinks are outside this deadline; per-request OTLP timeouts come from the `OTEL_EXPORTER_OTLP*_TIMEOUT` variables. |
| `OTEL_METRIC_EXPORT_INTERVAL` | `60000` | Non-negative integer milliseconds between periodic metric collections. `0` disables the periodic metric worker (explicit `flush`/`shutdown` still collects). Invalid warns and uses `60000`. |
| `OTEL_METRIC_EXPORT_TIMEOUT` | `30000` | Non-negative integer milliseconds parsed into `Config.metricExportTimeoutMs` (invalid warns `invalidDuration` and uses `30000`). Bounds each metric collection attempt (operation `"collect"`, message `metric collection timed out after N ms`, `details = "timeout"`, reported as an `ExportFailure` for signal `metrics`) and each metric queue export attempt (operation `"export"`, message `export timed out after N ms`); `0` disables the deadline. A timed-out attempt leaves collection, `flush`, `shutdown` and the periodic collector able to proceed; per-request OTLP timeouts come from the `OTEL_EXPORTER_OTLP*_TIMEOUT` variables. |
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

- `otlp` selects the first backend in `Options.otlpBackends` whose `protocols` contain the
  signal's resolved protocol and builds the signal exporter from that backend session with the
  signal marked enabled. The backend session is started once per selected backend per
  installation and shared across signals and OTLP log-sink paths. With `Otel.Otlp.backends`
  from the optional package, `http/json` and `http/protobuf` use
  `Otel.Export.OtlpHttp.tracesExporter`/`logsExporter`/`metricsExporter` with the configured
  endpoint, headers, timeout and certificate (the CA file); `grpc` uses the shared
  `GrpcLeanin` channel with the endpoint, headers, timeout and TLS fields validated by
  `Otel.Grpc.Endpoint`. It requires a resolved endpoint and a known protocol (`http/json`,
  `http/protobuf` or `grpc`). With `http/json` the body is the JSON OTLP payload and the
  default `Content-Type` is `application/json`; with `http/protobuf` the body is proto3 wire
  bytes for
  `ExportTraceServiceRequest`/`ExportLogsServiceRequest`/`ExportMetricsServiceRequest` and the
  default `Content-Type` is `application/x-protobuf`. A configured `Content-Type` (matched
  case-insensitively) is kept once and no default is added. If the protocol is unsupported,
  installation emits `unsupportedProtocol` and omits it; if it is known but no linked backend
  advertises it, installation emits `unlinkedProtocol` and omits it; if backend session start
  or exporter construction refuses (for example a missing endpoint or invalid gRPC
  endpoint/TLS field), it emits `exporterRefused` and omits it. An `https://` endpoint uses
  verified TLS as described under [Collector sidecar wiring](#collector-sidecar-wiring).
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

For traces and metrics, and for logs in the legacy single-queue path, a signal with at least
one usable exporter gets one bounded export queue and an active handle. Multiple usable
exporters for one signal are combined into one exporter that attempts every listed exporter
for each batch, in list order, and returns the first error in list order (all exporters are
attempted even if an earlier one fails). If no usable exporter remains, the signal is inert.
All signals left inert are grouped into one `noExporter` warning in canonical `traces`, `logs`,
`metrics` order. This single combined log queue applies to the legacy log path; when
`Config.logSinks` or `Options.extraLogSinks` is nonempty, logs use the multi-sink path below
instead.

### Log sinks and multi-sink installation

`Otel.Config` carries a programmatic `logSinks : List LogSinkConfig := []` field (the last
field of `Config`, defaulted so existing structure literals remain valid). `LogSinkConfig`
holds `kind : LogSinkKind` (`stdout`, `stderr`, `file`, `otlp`), `enabled : Bool := true`,
`minSeverity : Severity := .unspecified` (severity number 0, accepting all severities),
`format : Option ConsoleFormat := none`, `delivery : SinkDelivery := .async`,
`file : FileConfig := {}` and `otlp : SignalConfig := {}`. `Config.parse` and `fromEnvironment`
are unchanged and leave `logSinks := []`; no environment variable configures programmatic
sinks.

The built-in sink constructors in `Otel.Log.Provider` return
`IO (Except ExportError LogSink)` and take `(config := {})`, `minSeverityNumber := 0`,
`enabled := true`, `delivery := .async`, a failure `reporter` (default
`defaultSinkFailureReporter`) and `clock := Clock.system`:

- `stdoutSink` writes console-formatted output for `config.console.format` (`pretty`, `otlp`
  or `flat`) through `write : String → IO Unit` (default `IO.print`) using the console
  exporter, and has the sink name `"stdout"`.
- `stderrSink` matches `stdoutSink` with default writer `IO.eprint` and sink name `"stderr"`.
- `fileSink` writes rotating flat JSONL through `Otel.Export.File.logsExporter config`. It
  requires `config.console.format == .flat` and otherwise refuses with an `ExportError` whose
  `operation` is `"configure"`; an empty path, zero `maxSizeBytes` or zero `maxSegments` also
  refuses without filesystem activity. Its sink name is `"file"`.
- `otlpSinkWithExporter` requires `config.console.format == .otlp` and otherwise refuses with
  a configure error, and takes a `makeExporter : Config → IO (Except ExportError LogExporter)`
  callback invoked with a copy of `config` whose `logs.enabled` is set to `true` (so only a
  missing endpoint or unsupported protocol refuses). Installation supplies a callback over the
  selected backend session from `Options.otlpBackends`; an unknown protocol produces an
  `unsupportedProtocol` warning, a known protocol with no linked backend produces an
  `unlinkedProtocol` warning, and a backend/exporter refusal produces `exporterRefused`, each
  omitting the sink. With `Otel.Otlp.backends`, `http/json` passes each `LogRecord` to
  `Otel.Otlp.encodeLogs` and `http/protobuf` passes it to `Otel.Otlp.Protobuf.encodeLogs`; a
  `Content-Type` configured in `config.logs.headers` (matched case-insensitively) is kept,
  otherwise the default is `application/json` for `http/json` and `application/x-protobuf` for
  `http/protobuf`; `grpc` encodes with `Otel.Otlp.Protobuf.encodeLogs` over the shared channel
  with the configured metadata headers. The OTLP paths preserve the OTLP envelope, typed
  bodies, ordered and duplicate attributes, timestamps, severity, span context, resource and
  scope. Its sink name is `"otlp"`.

Every built-in constructor checks `enabled` before format validation or exporter
construction: `enabled := false` returns `LogSink.disabled name minSeverityNumber` (an inert
handle with zero stats) without creating a file, path, queue worker or transport request.
Exporter failures are adapted into `SinkError` and reported as `SinkFailure` through the sink
reporter, and are counted in the sink's `SinkStats`.

Installation uses the multi-sink log path only when `config.logSinks` or
`options.extraLogSinks` is nonempty. Otherwise the legacy single-queue log path is unchanged:
the env-selected `OTEL_LOGS_EXPORTER` exporters are combined into one `ExportQueue`, the
logger has `queue.isSome`, empty `sinks` and empty `Logger.sinkStats`.

In the multi-sink path the logger's sinks are, in order:

1. one sink per exporter selected by `OTEL_LOGS_EXPORTER` (built from the env `Config.logs`,
   `Config.file` and `Config.console` and written through `Options.consoleWrite` for console
   and flat exporters), named `env-console`, `env-flat`, `env-file` and `env-otlp` (duplicate
   base names disambiguated with `#2`, `#3`, ...), at minimum severity 0 with delivery
   `.async (capacity := config.batch.maxQueueSize) (batchSize := config.batch.maxExportBatchSize)
   (batchDelayMillis := config.batch.scheduleDelayMs)`;
2. one sink per `Config.logSinks` entry in order, named `stdout`, `stderr`, `file` or `otlp`
   (duplicates disambiguated with `#2`, `#3`, ... against all earlier sink names). `format :=
   none` selects the kind default (`.pretty` for stdout/stderr, `.flat` for file, `.otlp` for
   OTLP). A file entry with an empty `path` uses `config.file`; an OTLP entry with no or empty
   endpoint uses `config.logs` with logs enabled, otherwise the entry's own `otlp` signal is
   used with logs enabled. Programmatic stdout/stderr entries write through
   `Options.stdoutWrite`/`Options.stderrWrite`; the OTLP entry uses the selected OTLP backend
   session from `Options.otlpBackends` through `otlpSinkWithExporter`. An enabled entry that
   refuses emits `exporterRefused`, an unknown OTLP protocol emits `unsupportedProtocol`, and
   a known protocol with no linked backend emits `unlinkedProtocol`, each omitting the entry;
   a disabled entry becomes a `LogSink.disabled` handle with severity `minSeverity.number`
   that remains in the sink list without validation, I/O or a worker;
3. `Options.extraLogSinks` appended verbatim in the supplied order, with their names and
   reporters unchanged.

The `logs` signal is active iff at least one sink in that final list is enabled; if all are
disabled, refused or omitted, logs is inert and included in the grouped `noExporter` warning
(disabled handles still appear in the logger's sink list with zero stats, so the logger is
inert but `Logger.sinkStats` lists them). Sinks constructed by installation bridge failures to
`Options.errorReporter` as `ExportFailure` with `signal := .logs` carrying the sink's
`SinkError` operation/message/details/status (the sink name is not part of `ExportFailure`);
`Options.extraLogSinks` keep whatever reporter they were created with.

## Collector sidecar wiring

The primary deployment is an OpenTelemetry Collector sidecar. Configure the sidecar's OTLP
receivers (typically port `4318` for HTTP and port `4317` for gRPC) and include traces, logs
and metrics pipelines fed from them. A signal's wire protocol is selected by
`OTEL_EXPORTER_OTLP_PROTOCOL` (default `http/json`, or `http/protobuf` / `grpc`), with
per-signal overrides. An all-OTLP application must link `leanin-otel-otlp` and pass
`Options.otlpBackends := Otel.Otlp.backends`; the core SDK alone has no OTLP backend.

### OTLP over HTTP (`http/json` and `http/protobuf`)

- method `POST`;
- URLs `http://localhost:4318/v1/traces`, `http://localhost:4318/v1/logs` and
  `http://localhost:4318/v1/metrics` when `OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4318`;
  HTTP protocols have no default endpoint, so an `otlp` request without a resolved endpoint is
  removed with a `missingOtlpEndpoint` parse warning; a signal-specific endpoint is used
  exactly as written;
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

The HTTP default transport (`Otel.Export.Http.defaultTransport`, aliased as
`Otel.Export.Transport.defaultTransport` in `packages/otlp`) is an adapter over the released
`sc-http-lean` v0.34.3 `transport-std` package. It accepts `http://` and `https://` URLs and
sends one HTTP/1.1 exchange per request over a one-shot connection with no ALPN offer (no
HTTP/2 negotiation). Each request head is rendered as `METHOD /path HTTP/1.1` (query
preserved), a generated `Host` header derived from the URL authority, the configured headers
in order, a generated `Content-Length` equal to the UTF-8 body byte count when the body or
method requires one (always for `POST`), and `Connection: close`. Managed framing
headers (`Host`, `Content-Length`, `Transfer-Encoding`, `Connection`) are validated by the
adapter rather than copied through: a supplied `Host` or `Content-Length` must match the URL
authority or body byte count, a supplied `Connection` is not copied through, and a supplied
`Transfer-Encoding` is refused. `Content-Type` is passed through from the configured headers
(`OtlpHttp` supplies its protocol default). For `https://`, the server hostname and peer
certificate are verified against the platform trust store plus the optional PEM CA file from
`HttpRequest.tlsCaFile`, populated from the signal's certificate variable; verification is
never disabled, and a hostname mismatch or untrusted certificate is reported as a transport
error. Client certificate/key variables and the TLS server name override are not honored by
this HTTP default transport. A malformed URL, method or header is rejected as a structured
transport error before any exchange. There is no automatic retry, connection pooling, redirect
following, proxy configuration, client-certificate/mTLS configuration, or HTTP/3 or HTTP/2
negotiation; pass a custom `Otel.Export.Http.Transport` to the `Otel.Export.OtlpHttp`
constructors for other transport needs.

### OTLP over gRPC (`grpc`)

The gRPC backend in `packages/otlp` starts one `Otel.Grpc.Client` per backend session, owning
one `GrpcLeanin` channel shared by all three signal exporters and any OTLP log sink built from
the session; session shutdown closes that client once and `Otel.Grpc.Client.close` is
idempotent.

- Endpoint: when neither a generic nor a signal-specific endpoint is set, `grpc` resolves to
  the default `http://localhost:4317` (cleartext h2c). A generic endpoint is used with
  trailing slashes stripped and no signal path appended; a signal-specific endpoint is used
  exactly as written. The endpoint scheme selects transport security: `http://` is cleartext
  h2c and `https://` is TLS. The default port is `4317`; the host must be nonempty, the path
  must be empty or `/`, and query, fragment and userinfo are refused. Validation uses the
  shared `Otel.Config` strings; invalid endpoints and TLS fields are configure refusals
  (`operation = "configure"`).
- Requests use the OTLP gRPC paths
  `/opentelemetry.proto.collector.trace.v1.TraceService/Export`,
  `/opentelemetry.proto.collector.logs.v1.LogsService/Export` and
  `/opentelemetry.proto.collector.metrics.v1.MetricsService/Export` with
  `Otel.Otlp.Protobuf` payloads and configured metadata headers; the per-request timeout is
  the signal's resolved `OTEL_EXPORTER_OTLP*_TIMEOUT` as the unary call deadline.
- TLS: `https://` honors `OTEL_EXPORTER_OTLP_CERTIFICATE` (CA file), the client certificate/key
  pair (`OTEL_EXPORTER_OTLP_CLIENT_CERTIFICATE` and `OTEL_EXPORTER_OTLP_CLIENT_KEY`, which
  must be set together) and the validated `OTEL_EXPORTER_OTLP_TLS_SERVER_NAME` override, with
  per-signal overrides. Cleartext `http://` uses no TLS configuration.

## Export semantics

### Queues, batching and drops

In the default and single-queue path every active signal has its own `ExportQueue` created
with one dedicated background worker. In multi-sink log mode each async log sink has its own
bounded queue and worker (`SinkDelivery.async`, with its own capacity, batch size and batch
delay), while a direct sink (`SinkDelivery.direct`) writes synchronously on the caller's
thread. Recording is off the caller's path:

- `span.endSpan` offers a `SpanData` to the trace queue once (idempotent completion; a
  non-recording/inert span does no export);
- `Logger.log` and its level helpers offer a `LogRecord` to the log queue, or in multi-sink
  mode fan it out to each accepted sink (`submit`); a direct sink writes before `Logger.log`
  returns;
- metric instruments accumulate locally and each collection offers `MetricData` to the metric
  queue.

Enqueueing never waits for an in-flight export or the exporter. Each queue is bounded by
`OTEL_BSP_MAX_QUEUE_SIZE` pending records (default 2048) for signal queues and env-selected
log sinks; programmatic `SinkDelivery.async` carries its own `capacity := 2048`,
`batchSize := 512` and `batchDelayMillis := 5000` defaults (a batch size below 1 is treated as
1). When the pending queue is full, the newest record is dropped and the queue's
`overflowDrops` counter is incremented; once shutdown has begun, new records are rejected and
`shutdownDrops` is incremented. `ExportQueue.stats` reports `accepted`, `exportedRecords`,
`failedRecords`, `failedBatches`, `overflowDrops`, `shutdownDrops`, `pendingRecords`,
`inFlightRecords` and lifecycle flags for callers using the queue seam directly. Log sinks
report `SinkStats` with `accepted`, `exportedRecords`, `failedRecords`, `failedBatches`,
`overflowDrops`, `shutdownDrops`, `pendingRecords`, `inFlightRecords`, `flushPending`,
`shutdownRequested` and `stopped`; direct sinks report `overflowDrops`, `pendingRecords` and
`inFlightRecords` as zero and increment `shutdownDrops` for post-shutdown submits.

The worker exports a batch of at most the sink or queue batch size when the batch size is
reached, when the schedule delay expires (`OTEL_BSP_SCHEDULE_DELAY` for signal queues and
env-selected sinks; `delivery.batchDelayMillis` for programmatic sinks, evaluated against the
sink clock), when the delay is `0`, or when `flush`/`shutdown` is requested. Batches are
sent as one exporter call; an OTLP exporter sends one request per batch (an HTTP `POST` for
`http/json`/`http/protobuf`, or a unary gRPC call for `grpc`; including an empty batch only if
an exporter is invoked directly with `[]`; queue workers only export nonempty batches).
Console and file exporters write nothing for an empty batch.

### Export timeouts

`OTEL_BSP_EXPORT_TIMEOUT` (`Config.batch.exportTimeoutMs`) bounds each trace and log batch
export attempt: the legacy single trace/log queues, env-selected async log sinks in multi-sink
mode, and async sinks built by the built-in `Otel.Log` constructors. Direct sink delivery
writes synchronously on the caller's thread and is not bounded by this setting, and
caller-supplied `Options.extraLogSinks` or sinks created directly with `LogSink.create` keep
their own behavior rather than the configured deadline.

`OTEL_METRIC_EXPORT_TIMEOUT` (`Config.metricExportTimeoutMs`) bounds each metric collection
attempt and each metric queue export attempt. Metric collection runs under the meter provider
clock; a timed-out collection reports an `ExportFailure` with `signal = metrics`, `operation =
"collect"`, message `metric collection timed out after N ms`, `details = "timeout"` and
`status = none` through the configured error reporter, releases its collection claim, and
leaves `flush`, `shutdown` and the periodic collector able to proceed. Queue and sink export
attempts time out with `operation = "export"`, message `export timed out after N ms`,
`details = "timeout"` and `status = none`.

A timed-out queue or sink export attempt is reported once through the normal failure path
(for queues as an `ExportFailure`; for sinks as a `SinkFailure` bridged by installation to an
`ExportFailure` with `signal = logs`) and counted once in `failedBatches`/`failedRecords`.
The attempt task is abandoned rather than interrupted, the batch is not retried, and
subsequent records continue to queue and export normally; `flush` and `shutdown` return
without waiting for the abandoned attempt. Setting either timeout to `0` disables the
deadline. These export timeouts are separate from the per-request OTLP protocol deadlines
from `OTEL_EXPORTER_OTLP_TIMEOUT` and its signal-specific overrides, which still bound each
HTTP exchange or gRPC unary call.

### Flush and shutdown

- `Telemetry.flush` flushes metrics through the meter provider (collect once, then flush the
  metric queue), then flushes the active trace queue and log path (`Logger.flush`: the legacy
  log queue or every configured log sink in order). A queue or async sink flush waits until
  all records accepted up to the call have settled and no batch is in flight.
- `Telemetry.shutdown` stops the periodic metric worker (idempotently; performs one final
  collection), then flushes the active trace, log and metric paths, then shuts down those
  paths in canonical order (`Logger.shutdown` shuts down every configured log sink, or the
  legacy log queue). Queue and sink shutdown drains queued records, stops the worker, and is
  idempotent; repeated `shutdown` returns without additional export. Records recorded after
  shutdown are rejected by the queue or sink (`shutdownDrops`) and are not exported.

### Failure reporting and fan-out

Exporter failures return an `ExportError` with `operation`, `message`, `details` and optional
`status`. The queue reports each failed batch once as an `ExportFailure` carrying the
`Signal` and `ExportError` through `Options.errorReporter` (default: one line on stderr with
signal, operation, message, details and status when present). Failed batches are counted in
`failedBatches`/`failedRecords` and are not retried automatically. Transport errors from the
OTLP package's HTTP default transport carry `operation = "transport"` and `status = none`;
`Otel.Export.OtlpHttp`
reports them with `operation = "export"` while preserving message, details and status. The
adapter maps each failure class to a structured error: unsupported scheme, malformed URL,
invalid method or header, name resolution failure, connect failure, send failure, receive
failure, TLS failure (including hostname verification), ALPN mismatch, protocol failure,
HTTP/2 exchange failure, cancellation, and an expired deadline reported with `timed out` when
a positive timeout is configured; the message names the failure class and `details` carries
the adapter error class and detail. An invalid UTF-8 response body or a response stream
without a completed head is also a structured transport error. Configuration refusals use
`operation = "configure"` and are surfaced as install warnings when construction is refused.

When several exporters are configured for one signal in the single-queue path, the combined
exporter attempts every exporter for the batch and reports the first error in configured list
order; a failing exporter does not prevent later exporters from receiving the batch.

In multi-sink log mode each `LogSink.create` sink normalizes writer exceptions and error
results into `SinkError` (`operation`, `message`, `details`, optional `status`; writer
exceptions become `operation = "export"` via `SinkError.ofException`), reports each failed
batch once as a `SinkFailure` (`sink : String`, `error : SinkError`) through its
`SinkFailureReporter` (default: one `otel log sink failure ...` line on stderr) and counts
`failedBatches`/`failedRecords`; failed batches are not retried. A failing sink never
prevents later sinks in configured order from receiving the same `LogRecord`, and the logger
isolates exceptions thrown by custom `LogSink` closures (the logger catches them without
reporting them itself).

### Inert handles and warnings

With `OTEL_SDK_DISABLED=true`, or when every signal has no usable exporter or enabled sink,
the bundle has inert handles: `tracer.isInert = true`, `tracer.startSpan` returns a
non-recording `Span.inert`, the logger is inert (`Logger.noop`, or a multi-sink logger whose
sink list contains only disabled handles), and the meter is an inert no-op meter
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

- `withSpanPinned`/`inSpanPinned` return `LeanIn.Runtime.Pinned α`; they read the pinned
  ambient `Local` via `Pinned.local` (source spelling `Pinned.«local»`), start the span,
  install the child `Local` via `Pinned.withLocal`, end the span on success, and record error
  status and an exception event on failure before propagating it.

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

## Protocol-adapter observer (`Otel.Observer`)

`Otel.Observer` is the API-package handle for protocol adapters such as HTTP servers and
clients. `Observer.inert` is the inert default: `enabled = false`, `gate` returns `.disabled`,
every span start returns `ObserverSpan.inert` (invalid context, `isRecording = false`, no-op
end) and metric/log operations are no-ops. `Observer.withTelemetry (telemetry)
(options := {})` constructs an active observer; `Observer.Options` has `enabled := true`,
`slowThresholdMs := 1000` and `clock := Clock.system`. With `enabled := false`,
`withTelemetry` creates no instruments and returns an inert observer.

Span lifecycle: `Observer.startServerSpan` and `Observer.startClientSpan` accept typed
`ServerStart`/`ClientStart` records and return an `ObserverSpan` with public `context`,
`isRecording` and an idempotent `endSpan` closure; `Observer.endSpan` delegates to that
closure. Server spans use kind `.server`, name `"<METHOD> <template>"` when given a validated
route template and `"HTTP <METHOD>"` otherwise, and attach `http.route` only for a validated
template. Client spans use kind `.client` and name `"HTTP <METHOD>"`. For a recording span the
start and end closures read the injected monotonic clock once each, record status (`.error`
for `error?` or a status code of at least 500, `.ok` for other status codes, and unset when
neither is supplied), record metrics and emit logs; repeated end calls read no clock and emit
no span, metric or log work. A span the provider returns as non-recording yields a
non-recording handle with a no-op end closure. One span represents one logical request or
call and ends at terminal completion, cancellation or failure, not when response headers
arrive; body-size observations record payload bytes actually transferred excluding headers
(when known, including observed bytes of streamed or aborted bodies), never a buffered or
declared size. No first-byte/TTFT semconv field is recorded.

Route templates: `Observer.RouteTemplate` is a proof-bearing validated value with readable
`RouteTemplate.value` and smart constructor `RouteTemplate.parse?`. Validation accepts a
path beginning `/` with at least one segment, at most 256 bytes, whose segments are `{name}`
placeholders, `*` wildcards or non-identifying literal ASCII segments, and refuses raw paths,
UUID-form or all-digit segments, query and fragment characters, percent escapes, whitespace
and other reserved characters, including repeated slashes. A refused path is passed to
`startServerSpan` as `none`, so no raw path is recorded.

Gating and zero work: `Observer.gate (observer) (parent? := none)` returns `.disabled` when
disabled, `.unsampled` when a valid parent context is not sampled and `.recording` otherwise.
Adapters check the gate before formatting request data. Disabled and unsampled paths perform
no formatting, clock read, tracer start, log queue offer or metric atomic operation, and
`Observer.recordMetric` and `Observer.log` return before any work when disabled;
`Observer.log` also returns early for a valid unsampled span context. Ending or logging on a
non-recording span performs no observer work either.

Typed span context: `ServerStart`, `ClientStart` and `SpanEnd` gain `http : HttpContext`
with optional `urlScheme`, `serverAddress`, `serverPort`, `networkProtocolName`,
`networkProtocolVersion` and `urlTemplate : Option RouteTemplate` fields; start records typed
context through `Conventions`, end records finish-only context fields plus nonempty
`error.type` and client-only positive `http.request.resend_count`, then explicit attributes.
A single logical client span carries optional `http.request.resend_count` for resends, and no
redirect or retry metric is invented. The error status rule is unchanged: `error?` or a status
code of at least 500 sets error status, while `errorType?` alone does not set error status.
`Conventions.urlTemplate`, `Conventions.httpRequestResendCount` and
`Conventions.httpParseError` expose these bounded keys and value.

Metrics: `Observer.MetricUpdate` carries structured updates: `requestDuration (direction :
Direction) (method : String) (route? : Option RouteTemplate := none) (statusCode? : Option
Nat := none) (durationSeconds : Float) (http : HttpContext := {}) (errorType? : Option String
:= none)`, `activeRequests (direction : Direction) (delta : Int) (method? : Option String :=
none) (route? : Option RouteTemplate := none) (http : HttpContext := {})` and `bodySize
(direction : Direction) (bodyKind : BodyKind) (method : String) (route? : Option RouteTemplate
:= none) (statusCode? : Option Nat := none) (bytes : Nat) (http : HttpContext := {})
(errorType? : Option String := none)`, with `Direction.server`/`Direction.client` and
`BodyKind.request`/`BodyKind.response`. Enabled construction creates eight instruments:
`http.server.request.duration` and `http.client.request.duration` histograms with unit `s`;
`http.server.active_requests` and `http.client.active_requests` up-down counters with unit
`{request}`; and `http.server.request.body.size`, `http.server.response.body.size`,
`http.client.request.body.size` and `http.client.response.body.size` histograms with unit
`By`. There is no requestCount constructor and no `http.*.request.count` counters: request
count is the duration histogram count. Attributes are bounded semconv only:
`http.request.method`, optional `http.route`, optional `http.response.status_code`, typed
context attributes (`url.scheme`, `server.address`, `server.port`,
`network.protocol.name`, `network.protocol.version`, `url.template` from `RouteTemplate`),
and optional `error.type`; raw paths, `url.path`, `url.full` and `url.query` are never
recorded. Ending a recording span issues only the duration update in seconds; slow and error
logs keep `duration_ms`.

Parse refusal: `Observer.parseRefusalStart` and `Observer.parseRefusalEnd` model requests
whose target could not be parsed with method `_OTHER`, no route or raw path, status 400,
`error.type=http.parse_error` (`Conventions.httpParseError`), a default `request parse
refused` message, and the normal error status and error log body `request failed`.

Intentional API breaks (unreleased v0.4.0): `MetricUpdate.requestCount` and the
`http.server.request.count`/`http.client.request.count` counters are removed;
`requestDuration`'s `durationMs` parameter is renamed `durationSeconds` and its unit changes
from `ms` to `s`; the active-requests unit changes from `1` to `{request}`; enabled
`withTelemetry` construction creates eight instruments instead of six.

Logging: ending a recording span emits a `.error` log with body `"request failed"` when the
end record carries `error?` or a status code of at least 500, and a `.warn` log with body
`"request slow"` when the duration reaches `slowThresholdMs`; when both apply, the error log is
emitted first. Both logs carry the span context, method, optional route, optional status code
and `duration_ms`, plus `error.message` for an explicit error. Normal fast requests emit no
request log.

W3C helpers: `Observer.extractSpanContext` and `Observer.injectSpanContext` delegate to the
existing `Otel.LeanIn` propagation helpers, so extraction, validation and injection follow the
same rules as the rest of the API package.

### sc-http-lean adapter wiring

Actual wiring for the sc-http-lean `transport-leanin` and `http-server-leanin` adapters lives
in the sc-http-lean repository, not here. Pinned LeanIn v0.36.0 provides `Pinned.local`/
`withLocal` (previously waited on `scidonia/leanin#334`), and this repository's pinned span
combinators use them. The `leanin-otel-api` package does not require sc-http-lean, and no
per-route accessor is implemented here.

### No-telemetry build contract

The strict zero-impact no-telemetry guarantee is defined for the adapter repository, which
provides a separate Lake target named `no-telemetry` that compiles the adapter with observer
wiring excluded at build time. No `no-telemetry` target is added to this repository. The
contract is verified in the adapter repository by:

- `lake build no-telemetry` succeeds;
- an import/source audit of the `no-telemetry` target's source closure shows zero `Otel` or
  `Otel.Observer` imports and zero references to the observer;
- the runtime disabled/inert contract (`Observer.inert` and `Observer.withTelemetry` with
  `enabled := false` perform no formatting, clock read, queue offer or metric atomic
  operation) remains pinned by the observer conformance suite in
  `test/OtelTest/Observer.lean`.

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
- `Logger` and `LoggerTarget` carry `sinks : List LogSink := []`. When the resolved target has
  sinks, `Logger.log` filters them with `LogSink.accepts severity.number` (`sink.enabled &&
  severityNumber >= sink.minSeverityNumber`) before reading the clock; if none accept, it
  returns without a clock read, record construction, formatting, enqueue or stats change. If
  at least one accepts, it builds one `LogRecord` once (timestamps follow the same explicit
  versus clock rules) and delivers it to each accepted sink in configured order through that
  sink's `submit`, isolating per-sink failures. `Logger.logSync` runs the same resolution and
  filtering but calls `submitSync`; `Logger.fatal` is `Logger.logSync` at fatal severity (21).
  For an async sink, `submitSync` first flushes pending queued records and then writes the
  record directly, so queued records precede the synchronous record. With no configured sinks,
  `Logger.log`, `Logger.logSync` and `Logger.fatal` use the legacy queue enqueue path
  unchanged, and a logger with neither queue nor sinks performs no work.
- `Logger.flush` flushes every configured sink in order (or the legacy queue), `Logger.shutdown`
  shuts down every configured sink in order (or the legacy queue), and `Logger.sinkStats`
  returns each configured sink's name and `SinkStats` snapshot in configured order (empty when
  no sinks are configured). `LoggerProvider.withSinks resource sinks clock` builds a
  `LoggerProvider` with `queue := none` and those sinks, and `Logger.dynamicWith` preserves
  the resolved target's sinks. `LogSink.create` builds an async or direct sink from a
  `List LogRecord → IO (Except SinkError Unit)` writer, and `LogSink.disabled name
  minSeverityNumber` builds an inert no-op handle; both default `minSeverityNumber := 0`.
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

- **Protocol:** the root SDK is network-free and links no HTTP, TLS, gRPC, protobuf or
  transport package; its `Otel.Install` selects OTLP exporters from
  `Options.otlpBackends` (empty by default). The optional `packages/otlp` package provides
  all three OTLP protocols: `http/json` (default) and `http/protobuf` over HTTP/1.1 on
  `http://` or `https://`, plus `grpc` over cleartext h2c (`http://`) or TLS (`https://`) on
  one reused `GrpcLeanin` channel, with default gRPC endpoint `http://localhost:4317` and
  default port `4317`. An all-OTLP application passes `Otel.Otlp.backends`. An unsupported
  protocol value produces an `unsupportedProtocol` warning and omits the affected OTLP
  exporter; a known protocol with no linked backend produces an `unlinkedProtocol` warning
  and omits it rather than approximating it. See [packages/otlp/README.md](packages/otlp/README.md).
- **Default HTTP transport:** `http://` and `https://` through the `packages/otlp` adapter
  over the released `sc-http-lean` `transport-std` package, HTTP/1.1 only (no ALPN offer or
  HTTP/2 negotiation). HTTPS verifies the server hostname and peer certificate against the
  platform trust store plus the optional PEM CA file from the certificate variables
  (`OTEL_EXPORTER_OTLP_CERTIFICATE` or the signal-specific override); the HTTP default
  transport does not honor client certificate/key variables or the TLS server name override.
  The gRPC TLS transport honors the CA file, the client certificate/key pair and the validated
  server name override. There is no connection pooling, redirect following, proxy
  configuration or dedicated authentication handling; other HTTP transport needs require a
  custom `Otel.Export.Http.Transport` passed to the `Otel.Export.OtlpHttp` constructors.
  Transport failures and HTTP status handling follow the transport contract described above.
- **No automatic retry:** failed export batches are reported once and counted; they are not
  retried automatically.
- **No persistent queue:** queues are in-memory and bounded; records not flushed or shut down
  before the process exits are lost. Overflow and post-shutdown drops are counted on the
  queue (`overflowDrops`, `shutdownDrops`) or on each log sink in `SinkStats`, not spooled to
  disk. Direct sinks write synchronously on the caller's thread, so a slow direct writer
  blocks the logging call.
- **File rotation locking:** file exporters serialize writes within one process using a
  process-wide mutex, so lines from multiple exporter instances in the same process do not
  interleave and same-process rotations do not race. Separate processes targeting the same
  path are not coordinated and may race on rotation. A single line larger than
  `OTEL_FILE_MAX_SIZE_BYTES` is written whole, never split.
- **Timeouts:** `OTEL_EXPORTER_OTLP_TIMEOUT` and signal-specific overrides bound the whole
  HTTP default-transport exchange, including setup, connect/TLS, send and receive, and bound
  each gRPC unary call's deadline (`0` disables the deadline). `OTEL_BSP_EXPORT_TIMEOUT`
  bounds trace/log batch export attempts on signal queues, env-selected async log sinks and
  async sinks built by the built-in `Otel.Log` constructors; `OTEL_METRIC_EXPORT_TIMEOUT`
  bounds metric collection attempts and metric queue export attempts; `0` disables either
  deadline. Timed-out queue/sink exports are reported as structured failures, leave the queue
  or sink usable and do not wedge `flush`/`shutdown`; direct sink delivery, caller-supplied
  `Options.extraLogSinks` and direct `LogSink.create` sinks are outside the config-driven
  deadline.
- **Ambient capture:** plain `Task.Async` has no failure channel; error status/exception
  recording covers typed `.error` results in `Task.EAsync`, synchronous `IO.Error` raises
  escaping the wrapper step, and the service handler's completion/failure callbacks.
- **Tests:** tests are deterministic and use fake `Transport`/`OtlpBackend` seams, in-memory
  sinks, writer callbacks, temporary directories cleaned by the test, `ManualClock` and
  loopback `127.0.0.1` HTTP, TLS and gRPC peer fixtures with committed test certificates; they
  never contact an external network or rely on external filesystem state.

## Tests

The root package has no test executable of its own: `lake test` in the repository root
invokes the separate Lake package under `test/` (`name = "otelTest"`, `testDriver = "test"`,
`precompileImports = true`, `warningAsError = true`), with a path dependency on the root
package and a pinned LeanIn requirement. The test manifest contains only `leanin-otel`,
inherited `leanin-otel-api`, inherited `leanin` and inherited `leanin-core`, and the test
package links no OpenSSL libraries. The test executable root is `OtelTest`, which registers
suites in `test/OtelTest.lean`: `foundation`, `conventions`, `export`, `testing`, `otlp`,
`config`, `resource`, `log`, `trace`, `metrics`, `console`, `file`, `leanin`, `install`,
`backend`, `global`, `apiPackage`, `apiSurface`, `dependency`, `observer` and `messaging`.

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
- `test/OtelTest/Observer.lean` drives a fake protocol adapter through the public
  `Otel.Observer` contract with counting tracer, logger, queue, meter and clock probes: inert
  and disabled zero work, client/server span lifecycle, W3C extraction/injection,
  route-template refusal of raw paths with fallback naming, structured metric updates with
  semconv units (`s`, `{request}`, `By`) and body-size histograms, typed HTTP context
  attributes, resend count with no redirect/retry metric, parse refusal (`_OTHER`, status 400,
  `http.parse_error`), error/slow logging, enabled/sampled gating, and OBS7 README
  synchronization of the observer lifetime, body-byte and no-TTFT documentation.
- `test/OtelTest/Messaging.lean` pins the current typed messaging constants and their
  deprecated aliases, the public API-only delivery recipe with a fake tracer, and the
  messaging adapter documentation contract.
- `test/OtelTest/Dependency.lean` checks the API-only consumer fixture under
  `test/api-consumer/`: its `lakefile.toml` declares one `leanin-otel-api` path requirement
  (`../../packages/api`), `warningAsError`, `precompileImports` and `packagesDir`;
  `Consumer.lean` imports only `Otel` and exercises API types, W3C helpers, inert handles and
  `Otel.LeanIn`; its manifest contains exactly `leanin-otel-api`, inherited `leanin` and
  inherited `leanin-core`; and the root and test manifests carry the API path edge. The
  fixture is a separate Lake package, built with
  `cd test/api-consumer && nix develop ../.. -c lake build`, and is not part of the `test/`
  executable.
- `test/OtelTest/Otlp.lean` checks JSON rendering and the OTLP/JSON encoder goldens for
  traces, logs and metrics; the protobuf encoder oracle moved to
  `packages/otlp/tests/OtelTest/Protobuf.lean` with the pure proto3 encoders.
- `test/OtelTest/Config.lean` covers environment parsing and warnings, including acceptance
  of `http/json`, `http/protobuf` and `grpc` (generic, trimmed/case-insensitive and
  signal-specific overrides), the unsupported-protocol warning naming all three supported
  protocols, generic and per-signal TLS field inheritance, gRPC default-endpoint resolution,
  and removal of `otlp` while preserving non-OTLP exporters.
- `test/OtelTest/Install.lean` drives `Otel.Install` deterministically with parsed environment
  lists, a `consoleWrite` sink, a `ManualClock`, fixed trace/span id draws and captured
  warnings/failures. It covers bundle composition, disabled mode, empty endpoints,
  signal-specific and generic endpoint enablement, unsupported protocols, explicit exporter
  lists (including flat and refused file), resource attributes, flush and shutdown, and
  post-shutdown rejection. It also covers default no-backend installation (unlinked OTLP
  warnings while console and file signals stay active), env-selected and programmatic sink
  coexistence, disabled/invalid `Config.logSinks` entries, `Options.extraLogSinks`, failure
  bridging to `Options.errorReporter`, sink stats/drops, `Telemetry.flush`/`shutdown` drain
  and idempotence, and legacy single-queue preservation.
- `test/OtelTest/Log.lean` adds multi-sink logger coverage: sink creation, disabled handling,
  per-sink threshold pre-filtering before clock reads, fan-out with failure isolation and
  reporting, async/direct delivery, drop and lifecycle stats, `Logger.logSync`/`fatal`,
  `flush`/`shutdown` and dynamic sink resolution. `test/OtelTest/Console.lean` covers the
  console exporter formats (including the `otlp` format and flat rows), the built-in
  stdout/stderr sinks, disabled no-work and sink failure isolation, and `test/OtelTest/File.lean`
  covers the built-in rotating file sink (rotation, refusals, disabled no-work and export
  failure).
- `test/OtelTest/Global.lean` covers the global telemetry slot and dynamic handles: late-bound
  resolution, explicit handle precedence over the slot, the metrics creation-before-install
  contract, and zero clock reads, formatting and enqueue on disabled dynamic and inert paths.
- `test/OtelTest/Backend.lean` drives `Otel.Install` backend selection with fake
  `OtlpBackend` entries passed through `Options.otlpBackends`: first-match protocol selection,
  one shared session per selected backend across signals, `unlinkedProtocol` for known
  protocols with no linked backend, backend-driven OTLP log sinks and session shutdown.
- `tests/http/` holds standalone offline checks and loopback TLS fixtures used by the optional
  package and application contracts: `check_pins.py` verifies the root/API/test closures,
  the `packages/otlp` pins and README pin table, the absence of `packages/grpc` and
  `Otel.Grpc.Config`, and the acyclic package graph; `check_transport_structure.py` verifies
  that the moved transport seam and adapter modules live under `packages/otlp`, root modules
  import no transport module, and the API import closure is clean; `tls_collector.py` is the
  loopback TLS collector fixture (modes `ok`, `status503`, `stall`) using the committed
  certificates under `tests/http/certs/`; and `scenarios/tls_loopback.lean` drives the
  loopback TLS export scenarios against the `packages/otlp` build tree. All peers bind
  loopback addresses and fixtures use temporary files.
- The pinned HTTP adapter checks and scenarios are documented in `tests/http.contract.md`.
- The migrated package suite lives under `packages/otlp/tests/`: `OtelTest.OtlpHttp`,
  `OtelTest.Collector`, `OtelTest.E2E`, `OtelTest.Backend`, `OtelTest.Install`,
  `OtelTest.Console` and `OtelTest.Protobuf` are run by `otlp-suite`, preceded by the
  `grpc-h2c-smoke` and `grpc-otlp-smoke` loopback executables. They cover the HTTP JSON and
  protobuf exporters with recording transports and loopback HTTP/TLS collectors, the gRPC
  smoke and backend routing, programmatic OTLP log sinks, protobuf wire goldens with an
  independent decoder, and the E2E OTLP JSON payload checks. See
  [packages/otlp/README.md](packages/otlp/README.md) and
  [packages/otlp/tests/otlp.contract.md](packages/otlp/tests/otlp.contract.md).
- The application fixtures under `tests/apps/` are separate Lake packages: `console-file`
  requires only the root SDK and `all-otlp` requires the root SDK plus `packages/otlp`. Their
  offline contract scripts `tests/apps/scenarios/check_console_file.py` and
  `tests/apps/scenarios/check_all_otlp.py` verify layout, source boundaries, manifest
  closures, loopback exports and protocol/TLS behavior; the contracts are in
  [tests/apps/apps.contract.md](tests/apps/apps.contract.md).
- The LeanIn suites under `test/OtelTest/LeanIn.lean` and `test/OtelTest/LeanIn/` exercise
  context conversion, active-local precedence, propagation, async/easync/pinned combinators,
  inert tracer/provider behavior and service handler seeding.

Run the gate from the repository root:

```bash
nix develop -c lake build
nix develop -c lake test
```

The optional packages (`packages/otlp`, `packages/journald`) have their own tests and are not
part of the root gate; their standalone build and test commands are under
[Requirements and build](#requirements-and-build). The application fixture builds and
contract scripts are listed there and in [docs/packages.md](docs/packages.md).
