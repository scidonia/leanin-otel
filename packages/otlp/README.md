# leanin-otel-otlp

Optional OTLP exporter package for the `leanin-otel` SDK. It provides the `http/json`,
`http/protobuf` and `grpc` OTLP exporters over the shared `Otel.Config` and the
transport-neutral `Otel.Export.Backend` seam. The core `leanin-otel` package and
`packages/api` do not depend on this package, and this package links no OTLP backend unless an
application passes `Otel.Otlp.backends` explicitly.

## Package layout

- `Otel/Otlp/Protobuf.lean` — pure proto3 wire encoders for traces, logs and metrics.
- `Otel/Otlp/Backends.lean` — the single `Otel.Otlp.backends` list covering HTTP JSON,
  HTTP protobuf and gRPC.
- `Otel/Export/Http/Types.lean` — transport-neutral `HttpRequest`, `HttpResponse` and
  `Transport` seam values.
- `Otel/Export/Http/TransportStd.lean` — the default `Transport` backed by the released
  `sc-http-lean` `transport-std` adapter.
- `Otel/Export/Http.lean` — the HTTP transport seam and default adapter re-export.
- `Otel/Export/Transport.lean` — the `Otel.Export.Transport` compatibility aliases over the
  seam.
- `Otel/Export/OtlpHttp.lean` — the OTLP/HTTP exporters for `http/json` and `http/protobuf`
  over an injectable `Transport` defaulting to `defaultTransport`.
- `Otel/Export/OtlpHttpBackend.lean` — the `OtlpBackend` advertising `http/json` and
  `http/protobuf` with a no-op session shutdown.
- `Otel/Grpc/Endpoint.lean` — transport-specific endpoint and TLS validation over the shared
  configuration strings; it is not an environment parser.
- `Otel/Grpc/Client.lean` — the opaque gRPC client owning one channel and executor lifecycle.
- `Otel/Grpc/Exporter.lean` — the traces, logs and metrics gRPC exporters over one shared client.
- `Otel/Grpc/Backend.lean` — the `OtlpBackend` advertising `grpc`, starting one client per
  session and closing it once on shutdown.

The standalone `packages/grpc` package and its duplicate package-local `Otel.Grpc.Config`
environment parser are removed. All configuration comes from `Otel.Config.parse` in the root SDK.

## Shared configuration and backend seam

`Otel.Config` in the root SDK is the only environment parser for OTLP settings (endpoint,
protocol, headers, timeout, TLS certificate fields and signal enablement). The gRPC endpoint
module only validates the already-resolved strings and reports structured
`operation = "configure"` export errors.

Both backends implement `Otel.Export.Backend.OtlpBackend`: `start : Config → IO (Except
ExportError OtlpBackendSession)` creates the session, which exposes pure per-signal exporter
constructors and an `IO Unit` shutdown. `Otel.Otlp.backends` is the one list an application
passes to `Otel.Install.Options.otlpBackends`; it contains the HTTP backend (advertising
`http/json` and `http/protobuf`) and the gRPC backend (advertising `grpc`).

When `Options.otlpBackends` is left at its empty default and a signal requests `otlp`,
installation emits an `unlinkedProtocol` install warning naming the signal and resolved protocol,
adds no OTLP exporter for that signal, and still builds any configured console, flat or file
exporters.

The gRPC backend starts one `Otel.Grpc.Client` per session, owning one `GrpcLeanin` channel and
executor shared by all three signal exporters and any OTLP log sink built from the session. Its
session shutdown closes that client exactly once, and `Otel.Grpc.Client.close` is idempotent.
The HTTP backend is stateless apart from its injectable `Transport` and uses a no-op shutdown.

## Provenance pins

Direct dependencies are declared in `lakefile.lean` at released tags and materialized in
`lake-manifest.json`; `binary` is inherited transitively through the dependency closure.

| Dependency | Tag | Commit |
| --- | --- | --- |
| `leanin-grpc` | `v0.2.1` | `9e0ff3af072a168b3a8003281e93884e581eb06c` |
| `sc-http-lean (http)` | `v0.34.3` | `e51a749c06958cfa45f1b640d670bad9dcec1b6e` |
| `transport-leanin (subpackage of sc-http-lean)` | `v0.34.3` | `e51a749c06958cfa45f1b640d670bad9dcec1b6e` |
| `transport-std (subpackage of sc-http-lean)` | `v0.34.3` | `e51a749c06958cfa45f1b640d670bad9dcec1b6e` |
| `LeanIn (leanin)` | `v0.36.0` | `02b5feb520ee03e2a33eef7cb38591c84be6e70a` |
| `sc_tls` | `v0.9.0` | `d6496a88f9a08288b9fb418a40144095175deb86` |
| `protobuf (Lean-zh/protobuf)` | `v0.4.0` | `406da521c0ebb47207be28e3d9ef738de95a4dd3` |
| `binary (Lean-zh/binary, transitive)` | pinned revision | `c1adb7380ea3a538cd800bc5974a1fa05d8b488e` |

The `transport-leanin` and `transport-std` entries are subpackages of the `sc-http-lean`
repository at `packages/transport-leanin` and `packages/transport-std`. The package toolchain is
Lean 4.35 (`leanprover/lean4:v4.35.0`), matching the root SDK.

## Build, test and pin checks

From the repository root:

```bash
cd packages/otlp
nix develop ../.. -c lake build
nix develop ../.. -c lake test
```

From the repository root, the package pin check verifies `lake-manifest.json`, the pin table
above, the toolchain pin, and the absence of `packages/grpc` and `Otel.Grpc.Config`:

```bash
nix develop -c python3 packages/otlp/tests/check_pins.py
```

## Tests and smokes

- `tests/OtelTest/` — migrated package test modules: `Backend`, `Collector`, `Console`,
  `E2E`, `Foundation`, `Install`, `LeanIn/Harness`, `OtlpHttp` and `Protobuf`, driven by
  `tests/OtlpSuite.lean`. They cover the HTTP JSON/protobuf exporters, the shared-config backend
  selection and install routing, and the migrated HTTP/TLS loopback collector suite.
- `tests/Smoke.lean` — the loopback cleartext h2c smoke executable (`grpc-h2c-smoke`).
- `tests/otlp/OtlpGrpcSmoke.lean` — the loopback OTLP/gRPC smoke executable
  (`grpc-otlp-smoke`) covering configuration, channel reuse, error mapping, deadlines,
  cancellation and empty-response cases.
- `tests/collector/CollectorSmoke.lean` plus `tests/otelcol-smoke.sh` — the explicit real-collector
  smoke (`grpc-collector-smoke`), invoked with an executable `OTELCOL_BIN` outside `lake test`.
- `tests/peer/` and `tests/otlp-peer/` — stdlib-only Go loopback h2c and OTLP peers.
- `tests/scenarios/` — scenario executables and Python check scripts for the package behavior
  contracts, documented in `tests/otlp.contract.md`.

`lake test` runs `grpc-h2c-smoke`, then `grpc-otlp-smoke`, then `otlp-suite`. It uses loopback
peers and local fixtures only and makes no external network calls.
