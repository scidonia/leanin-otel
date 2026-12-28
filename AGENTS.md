# Repository guidance

## Toolchain and packages

- The Lean toolchain is pinned to Lean 4.35.0 and supplied by the Nix dev shell (`flake.nix`).
  Use `nix develop -c ...` for toolchain commands; do not rely on a host `lean` or `lake`.
- The root package `leanin-otel` keeps the SDK providers, export queue implementation,
  exporters, configuration and resource code, `Otel.Testing` and `Otel.Install`, and requires
  the emission API package `leanin-otel-api` from `packages/api` plus pinned LeanIn.
- The API package `leanin-otel-api` under `packages/api` exposes the emission API (types,
  handles, W3C helpers, LeanIn integration and queue handle shape) and requires only pinned
  LeanIn; it must not depend on exporters, `Otel.Install`, `sc-http-lean` or `leanin-grpc`.
- The optional gRPC package `leanin-otel-grpc` under `packages/grpc` provides OTLP/gRPC
  exporters for traces, logs and metrics over one reused `GrpcLeanin` channel
  (`Otel.Grpc.Client`, `Otel.Grpc.tracesExporter`/`logsExporter`/`metricsExporter`) and
  package-local OTLP/gRPC environment configuration (`Otel.Grpc.Config`: `grpc` protocol,
  default port `4317`, cleartext h2c and TLS). It is a standalone Lake package pinned to the
  published `leanin-grpc` release, with its own `lakefile.lean`, `lake-manifest.json` and
  `lean-toolchain`; it requires the root `leanin-otel` package by path for the
  `Otel.Otlp.Protobuf` encoders and `Otel.Export` interfaces, while the root and API packages
  never depend on it. Root `Otel.Config` and `Otel.Install` remain OTLP-over-HTTP only;
  OTLP/gRPC uses the package-local configuration and exporters. See `packages/grpc/README.md`.
- The optional journald package `leanin-otel-journald` under `packages/journald` provides the
  native systemd journal log sink `Otel.Journald.sink` over an `AF_UNIX`/`SOCK_DGRAM` socket
  (default `/run/systemd/journal/socket`), with pure-Lean native journal protocol encoding
  (`Otel.Journald.Encode`) and a libc-only C socket shim (`c/journald_socket.c`, Linux guarded
  with a portable `ENOSYS` fallback). It is a standalone Lake package with its own
  `lakefile.lean`, `lake-manifest.json` and `lean-toolchain`; it requires only
  `leanin-otel-api` by path and inherits the pinned LeanIn revision, with no `libsystemd`,
  `libuv`, OpenSSL or new git dependency, while the root and API packages never depend on it.
  See `packages/journald/README.md`.
- The core package libraries (`Otel.LeanIn` in `packages/api` and `Otel.Install` at the root)
  are built with `warningAsError` enabled on the package, and `packages/grpc/lakefile.lean`
  and `packages/journald/lakefile.lean` set `warningAsError` for the optional packages.
- The test suite is a separate Lake package in `test/` with its own manifest and toolchain
  file. The root `lake test` driver runs `lake test` in `test/`. The API-only consumer fixture
  under `test/api-consumer/` is a separate Lake package with its own manifest and toolchain
  file and requires only `leanin-otel-api`.

## Tests

- Contract suites live under `test/OtelTest/`, including subdirectories, and are registered
  via `test/OtelTest.lean` and subdirectory aggregators such as `test/OtelTest/LeanIn.lean`.
  The API package and split boundary are covered by `test/OtelTest/ApiPackage.lean`,
  `test/OtelTest/ApiSurface.lean` and `test/OtelTest/Dependency.lean`.
- Tests are deterministic: use injected clocks and random-draw sources. Suites may use loopback
  sockets and local temporary files/directories, but never contact an external network or rely
  on external filesystem state.
- Production modules are the root `Otel/*.lean` files and the API `packages/api/Otel.lean` and
  `packages/api/Otel/*.lean` files. API modules import Lean core/Std modules and sibling
  `Otel.*` modules only, except the LeanIn integration in `packages/api/Otel/LeanIn.lean` and
  `packages/api/Otel/LeanIn/`, which may import `LeanIn.*`; API modules do not import root SDK,
  exporter, configuration, resource, JSON, OTLP, testing or installation modules. Root modules
  may import API `Otel.*` modules and sibling root `Otel.*` modules. No production module
  imports the Lean compiler library, and there is no direct `leanin-core` requirement.
- `lake-manifest.json`, `test/lake-manifest.json`, `packages/api/lake-manifest.json`,
  `test/api-consumer/lake-manifest.json`, `packages/grpc/lake-manifest.json`,
  `packages/journald/lake-manifest.json` and `flake.lock` are tracked and are regenerated only
  when dependencies change. The optional packages also track their own `lakefile.lean`,
  `lean-toolchain` and `README.md` under `packages/grpc` and `packages/journald`;
  `packages/grpc/tests/check_pins.py` checks the README pin table against
  `packages/grpc/lake-manifest.json`, and `packages/journald/tests/check_isolation.py` checks
  the journald package's API-only path requirement, manifest pins, module imports, C-shim
  portability and toolchain match.

## Gate

```bash
nix develop -c lake build
nix develop -c lake test
```

Standalone builds of the API package and the API-only consumer fixture (run each from the
repository root):

```bash
cd packages/api && nix develop ../.. -c lake build
```

```bash
cd test/api-consumer && nix develop ../.. -c lake build
```

Optional package build, smoke test and pin check:

```bash
cd packages/grpc && nix develop ../.. -c lake build
```

```bash
cd packages/grpc && nix develop ../.. -c lake test
```

```bash
nix develop -c python3 packages/grpc/tests/check_pins.py
```

Optional journald package build, smoke test and isolation check:

```bash
cd packages/journald && nix develop ../.. -c lake build
```

```bash
cd packages/journald && nix develop ../.. -c lake test
```

```bash
cd packages/journald && nix develop ../.. -c python3 tests/check_isolation.py
```
