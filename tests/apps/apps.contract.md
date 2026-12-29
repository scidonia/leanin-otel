# Console/file-only application checks

### APP1

**Actor.** An external final-application verifier or CI job at the repository root.

**Boundary.** The standalone fixture package on disk under `tests/apps/console-file/` (`lakefile.toml`, `lean-toolchain`, `lake-manifest.json`, `Main.lean`), the built `console-file-app` executable, its process stdout/stderr and exit status under an explicit `OTEL_*` environment, and the temporary JSONL file written by the file exporter. The check runs the final application as a process and reads its declared and manifested package closure and observable output; it uses no network, clock, randomness, or external filesystem state.

**Given.** A checkout containing `tests/apps/console-file/` with:

- `lakefile.toml` declaring package `otelConsoleFileApp`, default target `console-file-app`, one `[[require]]` for `leanin-otel` at path `../../..` and no other requirements, `warningAsError = true`, `precompileImports = true`, and `packagesDir = "../../../.lake/packages"`;
- `lean-toolchain` pinned to `leanprover/lean4:v4.35.0`;
- `lake-manifest.json` materializing only `«leanin-otel»` (non-inherited path `../../..`), inherited `leanin` (git `https://github.com/scidonia/leanin`, rev/inputRev `02b5feb520ee03e2a33eef7cb38591c84be6e70a`), inherited `«leanin-otel-api»` (path `../../../packages/api`), and inherited `«leanin-core»` (path under `../../../.lake/packages/leanin/`);
- `Main.lean` importing only `Otel` and `Otel.Install`, calling `Otel.Install.installFromEnvironment` with default `Options` (no `otlpBackends`), emitting trace span `"console-file-app.span"` with attribute `("app.name", Value.string "console-file-app")` and log body `"console-file-app.log"` with attribute `("app.name", Value.string "console-file-app")`, then flushing and shutting down.

A fresh temporary directory supplies `OTEL_FILE_PATH`; the child environment is derived from the ambient environment with all `OTEL_*` variables removed and exactly these entries added: `OTEL_SERVICE_NAME=console-file-app`, `OTEL_TRACES_EXPORTER=console`, `OTEL_LOGS_EXPORTER=file`, `OTEL_METRICS_EXPORTER=none`, `OTEL_CONSOLE_FORMAT=flat`, `OTEL_FILE_PATH=<temp dir>/app.jsonl`, `OTEL_BSP_SCHEDULE_DELAY=0`, and `OTEL_METRIC_EXPORT_INTERVAL=0`.

**When.** From the repository root the verifier runs:

```bash
cd <repository root> && nix develop -c python3 tests/apps/scenarios/check_console_file.py
```

The script first checks fixture layout, source boundary, and manifest closure, then builds the fixture with `lake build` in `tests/apps/console-file`, runs the built `console-file-app` executable with the explicit environment above, and inspects stdout, stderr, the temporary file, exit status, and manifest.

**Then.**

- Fixture layout: `tests/apps/console-file/lakefile.toml`, `lean-toolchain`, `lake-manifest.json`, and `Main.lean` exist and are nonempty; `lakefile.toml` declares package `otelConsoleFileApp`, target `console-file-app`, and exactly one requirement named `leanin-otel` with path `../../..` (no requirement for `leanin-otel-otlp`, `leanin-grpc`, `http`, `transport-std`, `transport-leanin`, `sc_tls`, or `protobuf`); `lean-toolchain` equals `leanprover/lean4:v4.35.0`; `Main.lean` carries the fixture's exact span, log, and application-name markers.
- Source boundary: `Main.lean` imports only `Otel` and `Otel.Install` (no `Otel.Otlp`, `Otel.Otlp.Backends`, `Otel.Grpc`, `Otel.Export.Http`, `Otel.Export.Transport`, `Otel.Export.OtlpHttp`, or transport/protobuf modules) and never passes `otlpBackends`.
- Materialized manifest and dependency closure: `lake-manifest.json` parses with top-level name `otelConsoleFileApp`; its package entries have exactly the names `«leanin-otel»`, `leanin`, `«leanin-otel-api»`, `«leanin-core»`; `«leanin-otel»` is a non-inherited path at `../../..`; `leanin` is an inherited git entry at `https://github.com/scidonia/leanin` with rev and inputRev `02b5feb520ee03e2a33eef7cb38591c84be6e70a`; `«leanin-otel-api»` is an inherited path at `../../../packages/api`; `«leanin-core»` is an inherited path under `../../../.lake/packages/leanin/`; scanning all manifest package names, URLs, subDirs, dirs, and raw JSON text finds none of `sc-http-lean`, `transport-std`, `transport-leanin`, `sc_tls`, `sc-tls-lean`, `leanin-grpc`, `protobuf`, or bare `http` package entries/URLs. Same-run detector controls on the same manifest and path parsers positively flag a synthetic manifest entry containing `sc-http-lean`, `leanin-grpc`, `protobuf`, and bare `http`, accept clean manifests, positively find existing control files (`lakefile.lean`, `test/api-consumer/lakefile.toml`, `test/api-consumer/Consumer.lean`, `test/api-consumer/lake-manifest.json`, `packages/otlp/lakefile.lean`, `Otel/Install.lean`) and existing `lean_exe`/`lean_lib` declarations, and report a synthetic absent sentinel as absent.
- Build: `lake build` in `tests/apps/console-file` exits 0 and the executable `tests/apps/console-file/.lake/build/bin/console-file-app` exists.
- Run and console export: running `console-file-app` with the explicit environment exits 0 and stderr prints exactly one `otel install warning:` line, the existing SDK `noExporter` warning for the disabled metrics signal, `otel install warning: no exporter configured for signals: metrics`, with no other install warning line (in particular no `unlinkedProtocol`, `unsupportedProtocol`, `exporterRefused`, `sdkDisabled`, or config warning) and no export failure line (`otel export failure` absent); stdout contains a line that parses as a structured JSON flat trace row carrying the exact span name `console-file-app.span` and attribute `app.name` value `console-file-app`.
- Run and file export: the temporary `OTEL_FILE_PATH` file contains at least one nonempty JSONL row; at least one parsed log row carries the exact body `console-file-app.log` and attribute `app.name` value `console-file-app`. The check does not assert on trace/span ids, timestamps, wall-clock values, or ambient random ids.
- The script prints `PASS APP1` and exits 0 only when every relation holds; any violated relation prints a failing row and `FAIL APP1: <detail>` and exits nonzero. A missing `lake` toolchain is reported as a setup failure, and absent fixture files are reported as failed fixture-layout assertions.

**Why.** Proves that a console/file-only final application depends only on the core SDK and runs console/file export without any HTTP, TLS, gRPC, protobuf, or transport package in its materialized closure.
