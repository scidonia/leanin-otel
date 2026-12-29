# Repository guidance

## Toolchain and packages

- The Lean toolchain is pinned to Lean 4.35.0 and supplied by the Nix dev shell (`flake.nix`).
  Use `nix develop -c ...` for toolchain commands; do not rely on a host `lean` or `lake`.
- The root package `leanin-otel` is the network-free core SDK: it keeps the single
  `Otel.Config` environment parser, `Otel.Resource`, the export queue implementation and the
  transport-neutral `Otel.Export.Backend` seam, the console/flat/file exporters, the JSON
  `Otel.Otlp` encoders, the providers, `Otel.Testing`, `Otel.Install` and the backend-provided
  log sink constructor `otlpSinkWithExporter`. It requires only the emission API package
  `leanin-otel-api` from `packages/api` plus pinned LeanIn, and links no HTTP, TLS, gRPC,
  protobuf or transport package. `Options.otlpBackends` defaults to `[]`; a known OTLP
  protocol requested with no linked backend emits an `InstallWarning.unlinkedProtocol` warning
  and adds no OTLP exporter while console, flat and file exporters still run.
- The API package `leanin-otel-api` under `packages/api` exposes the emission API (types,
  handles, W3C helpers, `Otel.Observer`, the `Otel.Sink` contract and LeanIn integration) and
  requires only pinned LeanIn; it must not depend on exporters, `Otel.Install`, HTTP/TLS, gRPC,
  protobuf, `leanin-otel` or other packages.
- The optional combined OTLP package `leanin-otel-otlp` under `packages/otlp` provides the
  `http/json`, `http/protobuf` and `grpc` OTLP exporters over the shared root `Otel.Config`
  and the transport-neutral `Otel.Export.Backend` seam. It contains the pure proto3 encoders
  (`Otel.Otlp.Protobuf`), `Otel.Export.OtlpHttp`, the default HTTP transport
  (`Otel.Export.Http.defaultTransport`) backed by the released `sc-http-lean` v0.34.3
  `transport-std` adapter, the gRPC client/exporters over one reused `GrpcLeanin` channel
  (`Otel.Grpc.Client`, `Otel.Grpc.Exporter`) with endpoint/TLS validation
  (`Otel.Grpc.Endpoint`), and the single `Otel.Otlp.backends` list containing the HTTP and
  gRPC backends. It is a standalone Lake package pinned to the released `leanin-grpc` v0.2.1,
  `sc-http-lean` v0.34.3 (`http`, `transport-std`, `transport-leanin`), `sc_tls` v0.9.0,
  `protobuf` v0.4.0 and `LeanIn` v0.36.0 dependencies, with its own `lakefile.lean`,
  `lake-manifest.json`, `lean-toolchain` and `README.md`; it requires the root `leanin-otel`
  package by path, while the root and API packages never depend on it. The standalone
  `packages/grpc` package and its duplicate package-local `Otel.Grpc.Config` parser are
  removed; all OTLP configuration comes from the root `Otel.Config`. See
  `packages/otlp/README.md` and `docs/packages.md`.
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
  are built with `warningAsError` enabled on the package, and `packages/otlp/lakefile.lean`
  and `packages/journald/lakefile.lean` set `warningAsError` for the optional packages.
- The test suite is a separate Lake package in `test/` with its own manifest and toolchain
  file. The root `lake test` driver runs `lake test` in `test/`. The API-only consumer fixture
  under `test/api-consumer/` is a separate Lake package with its own manifest and toolchain
  file and requires only `leanin-otel-api`.

## Tests

- Contract suites live under `test/OtelTest/`, including subdirectories, and are registered
  via `test/OtelTest.lean` and subdirectory aggregators such as `test/OtelTest/LeanIn.lean`.
  The API package and split boundary are covered by `test/OtelTest/ApiPackage.lean`,
  `test/OtelTest/ApiSurface.lean` and `test/OtelTest/Dependency.lean`; backend selection and
  `unlinkedProtocol` are covered by `test/OtelTest/Backend.lean`; the README observer and
  no-telemetry phrases are pinned by `test/OtelTest/Observer.lean` (`OBS7`).
- Application fixtures live under `tests/apps/` as standalone Lake packages:
  `tests/apps/console-file` requires only the root package and `tests/apps/all-otlp` requires
  the root package plus `packages/otlp`. Their offline contracts are in
  `tests/apps/apps.contract.md` with scripts under `tests/apps/scenarios/`; new application
  routes must have their contract pinned there before being documented. The package test suite
  and contracts for the combined OTLP package live under `packages/otlp/tests/` and are not
  part of the root gate.
- Tests are deterministic: use injected clocks and random-draw sources, fake transport or
  backend seams, and loopback sockets/local temporary files only. Never contact an external
  network or rely on external filesystem state.
- Production modules are the root `Otel/*.lean` files, the API `packages/api/Otel.lean` and
  `packages/api/Otel/*.lean` files, and the OTLP package `packages/otlp/Otel/**/*.lean` files.
  API modules import Lean core/Std modules and sibling `Otel.*` modules only, except the LeanIn
  integration in `packages/api/Otel/LeanIn.lean` and `packages/api/Otel/LeanIn/`, which may
  import `LeanIn.*`; API modules do not import root SDK, exporter, configuration, resource,
  JSON, OTLP, testing or installation modules. Root modules may import API `Otel.*` modules and
  sibling root `Otel.*` modules, and must not import transport, HTTP, TLS, gRPC or protobuf
  packages or `packages/otlp` modules. No production module imports the Lean compiler library,
  and there is no direct `leanin-core` requirement.
- `lake-manifest.json`, `test/lake-manifest.json`, `packages/api/lake-manifest.json`,
  `packages/otlp/lake-manifest.json`, `test/api-consumer/lake-manifest.json`,
  `packages/journald/lake-manifest.json`, `tests/apps/console-file/lake-manifest.json`,
  `tests/apps/all-otlp/lake-manifest.json` and `flake.lock` are tracked and are regenerated
  only when dependencies change. The optional packages also track their own `lakefile.lean`,
  `lean-toolchain` and `README.md` under `packages/otlp` and `packages/journald`;
  `packages/otlp/tests/check_pins.py` checks the README pin table against
  `packages/otlp/lake-manifest.json` and the absence of `packages/grpc` and
  `Otel.Grpc.Config`, and `packages/journald/tests/check_isolation.py` checks the journald
  package's API-only path requirement, manifest pins, module imports, C-shim portability and
  toolchain match. `tests/http/check_pins.py` and `tests/http/check_transport_structure.py`
  check the root/API/test closures and the moved transport seam.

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

Optional OTLP package build, test and pin check:

```bash
cd packages/otlp && nix develop ../.. -c lake build
```

```bash
cd packages/otlp && nix develop ../.. -c lake test
```

```bash
nix develop -c python3 packages/otlp/tests/check_pins.py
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

Application fixture builds and offline contract checks (run from the repository root):

```bash
cd tests/apps/console-file && nix develop ../../.. -c lake build
```

```bash
cd tests/apps/all-otlp && nix develop ../../.. -c lake build
```

```bash
cd <repository root> && nix develop -c python3 tests/apps/scenarios/check_console_file.py
```

```bash
cd <repository root> && nix develop -c python3 tests/apps/scenarios/check_all_otlp.py
```

Offline package-layout checks:

```bash
nix develop -c python3 tests/http/check_pins.py
```

```bash
nix develop -c python3 tests/http/check_transport_structure.py
```
