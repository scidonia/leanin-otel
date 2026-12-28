# HTTP adapter dependency checks

### DEPS1

**Actor.** An external verifier or CI job at the repository root.

**Boundary.** The repository's build/manifest/source files on disk read by `python3 tests/http/check_pins.py` invoked from the repository root: root `lakefile.lean` and `lake-manifest.json`, `test/lakefile.toml` and `test/lake-manifest.json`, `packages/api/lakefile.lean` and `packages/api/lake-manifest.json`, `packages/otlp/lakefile.lean`, `packages/otlp/lake-manifest.json`, `packages/otlp/lean-toolchain` and `packages/otlp/README.md`, `test/api-consumer/lake-manifest.json`, and the Lean import lines under `packages/api` and `packages/otlp`. The check reads files only; it uses no network, clock, randomness, build tool, subprocess, or external state.

**Given.** A checkout of the repository with the `packages/otlp` optional package and the updated package-layout checkers.

**When.** The verifier runs `cd <repository root> && nix develop -c python3 tests/http/check_pins.py` from the repository root.

**Then.**

- Root `lakefile.lean` names the package `«leanin-otel»` and requires exactly `«leanin-otel-api»` from path `packages/api` and `leanin` from git `https://github.com/scidonia/leanin` at `02b5feb520ee03e2a33eef7cb38591c84be6e70a`; root `lake-manifest.json` names `«leanin-otel»` and contains only `leanin` (non-inherited git at the same rev/inputRev), `«leanin-otel-api»` (`packages/api`, non-inherited path), and inherited `«leanin-core»`; the declaration and manifest pins agree.
- Neither root `lakefile.lean` nor root `lake-manifest.json` nor `test/lakefile.toml` nor `test/lake-manifest.json` names or mentions `http`, `sc-http-lean`, `transport-std`, `transport-leanin`, `sc_tls`, `sc-tls-lean`, `leanin-grpc`, or `protobuf`.
- `test/lakefile.toml` declares the `test` executable with no `-lssl` or `-lcrypto` link arguments and requires `leanin` from `https://github.com/scidonia/leanin` at `02b5feb520ee03e2a33eef7cb38591c84be6e70a`; `test/lake-manifest.json` names the package `otelTest` and contains only `leanin` (non-inherited git at that rev/inputRev), `«leanin-otel»` (`..`, non-inherited path), inherited `«leanin-core»`, and inherited `«leanin-otel-api»` (`../packages/api`).
- `test/api-consumer/lake-manifest.json` names `otelApiConsumer` and keeps inherited `leanin` git at rev and inputRev `02b5feb520ee03e2a33eef7cb38591c84be6e70a`.
- `packages/api/lakefile.lean` names `«leanin-otel-api»` and requires only `leanin` from git `https://github.com/scidonia/leanin` at `02b5feb520ee03e2a33eef7cb38591c84be6e70a`; it has no `http`, `«transport-std»`, `sc_tls`, `sc-http-lean`, `«leanin-otel»`, or `leanin-grpc` requirement. `packages/api/lake-manifest.json` names `«leanin-otel-api»` and contains exactly `leanin` (non-inherited git at that pin) and `«leanin-core»` (inherited path), with no HTTP/TLS/OTLP package entry and no path resolving outside `packages/api`.
- Every `packages/api/**/*.lean` source file imports no module rooted at `TransportStd`, `Http`, or `Tls`, and no root-SDK module (`Otel.Install`, `Otel.Export` or submodule, `Otel.Otlp` or submodule, `Otel.Json`, `Otel.Config`, `Otel.Resource`, `Otel.Testing`); the comment-stripped `packages/api/Otel/LeanIn/Pinned.lean` uses `LeanIn.Runtime.Pinned.«local»` and `LeanIn.Runtime.Pinned.withLocal`, avoids `LeanIn.Runtime.Pinned.awaitTask LeanIn.Task.Async.«local»` and `Task.Async.withLocal`, and its presence/absence detectors carry affirmative and negative controls including the existing `LeanIn.Runtime.Pinned.handle` marker.
- `packages/otlp/lakefile.lean` declares `package «leanin-otel-otlp»` and requires exactly the root path `«leanin-otel»` at `../..`, `«leanin-grpc»` git `https://github.com/scidonia/leanin-grpc` at `v0.2.1`, `http` git `https://github.com/scidonia/sc-http-lean.git` at `v0.34.3`, `«transport-leanin»` git `https://github.com/scidonia/sc-http-lean.git` at `v0.34.3` subdirectory `packages/transport-leanin`, `«transport-std»` git `https://github.com/scidonia/sc-http-lean.git` at `v0.34.3` subdirectory `packages/transport-std`, `leanin` git `https://github.com/scidonia/leanin` at `v0.36.0`, `sc_tls` git `https://github.com/scidonia/sc-tls-lean.git` at `v0.9.0`, and `protobuf` git `https://github.com/Lean-zh/protobuf.git` at `v0.4.0`.
- `packages/otlp/lake-manifest.json` names `«leanin-otel-otlp»` and materializes exactly the direct pins with their manifest revisions and `inputRev` tags: `http` (rev `e51a749c06958cfa45f1b640d670bad9dcec1b6e`, `v0.34.3`), `«transport-leanin»` (same rev/tag), `«transport-std»` (same rev/tag, non-inherited), `«leanin-grpc»` (rev `9e0ff3af072a168b3a8003281e93884e581eb06c`, `v0.2.1`), `leanin` (rev `02b5feb520ee03e2a33eef7cb38591c84be6e70a`, `v0.36.0`), `sc_tls` (rev `d6496a88f9a08288b9fb418a40144095175deb86`, `v0.9.0`), and `protobuf` (rev `406da521c0ebb47207be28e3d9ef738de95a4dd3`, `v0.4.0`), plus root `«leanin-otel»` path `../..`, inherited `binary` git at rev `c1adb7380ea3a538cd800bc5974a1fa05d8b488e`, inherited `«leanin-core»`, and inherited `«leanin-otel-api»` path `../../packages/api`.
- `packages/otlp/lean-toolchain` and root `lean-toolchain` are `leanprover/lean4:v4.35.0`; `packages/otlp/README.md` has no duplicate pin table rows and each pin row's label, tag and commit match the manifest entry row-by-row (including the transitive `binary` entry at its pinned revision).
- `packages/grpc` is absent, no `Otel/Grpc/Config.lean` file exists anywhere in the checkout, and the duplicate-parser path detector matches a synthetic `Otel/Grpc/Config.lean` path while rejecting `Otel/Grpc/Client.lean`.
- The package graph parsed from the build declarations is acyclic; the package reachable from `«leanin-otel-api»` is exactly `{«leanin-otel-api», leanin}` and the root package closure is exactly `{«leanin-otel», «leanin-otel-api», leanin}`, reaching no HTTP/TLS/gRPC/protobuf package.
- The check prints `PASS <description>` for each satisfied relation and `FAIL <description>: <observed detail>` for each violated one, exiting 0 only when all relations hold and 1 otherwise; absent entries or fields are reported as failed assertions rather than parse or runtime errors. Same-run detector controls operate on the path/source/manifest/parser detectors: existing control files and parser inputs are positively found, synthetic sentinels are reported absent, and absence detectors carry affirmative and negative controls.

**Why.** Moved pin, closure, and API-boundary checks must assert the new package layout so the core closure cannot regain network/OTLP dependencies and the combined package pins stay materialized.

### SRC1

**Actor.** An external verifier or CI job at the repository root.

**Boundary.** The repository's Lean source files on disk read by `python3 tests/http/check_transport_structure.py` invoked from the repository root: moved `packages/otlp/Otel/Export/Transport.lean`, `packages/otlp/Otel/Export/Http/Types.lean`, `packages/otlp/Otel/Export/Http/TransportStd.lean`, `packages/otlp/Otel/Export/Http.lean`, `packages/otlp/Otel/Export/OtlpHttp.lean`, `packages/otlp/Otel/Export/OtlpHttpBackend.lean`, and `packages/otlp/Otel/Otlp/Protobuf.lean`; root `Otel/Install.lean`, `Otel/Log/Provider.lean`, and `Otel/Otlp.lean`; and all `packages/api/**/*.lean` files. The check reads files only; it uses no network, clock, randomness, build tool, subprocess, or external service.

**Given.** A checkout of the repository with the moved HTTP/TLS modules in `packages/otlp` and the extracted root package.

**When.** The verifier runs `cd <repository root> && nix develop -c python3 tests/http/check_transport_structure.py` from the repository root.

**Then.**

- The moved modules `packages/otlp/Otel/Export/Transport.lean`, `packages/otlp/Otel/Export/Http/Types.lean`, `packages/otlp/Otel/Export/Http/TransportStd.lean`, `packages/otlp/Otel/Export/Http.lean`, `packages/otlp/Otel/Export/OtlpHttp.lean`, `packages/otlp/Otel/Export/OtlpHttpBackend.lean`, and `packages/otlp/Otel/Otlp/Protobuf.lean` exist, while their root counterparts (`Otel/Export/Transport.lean`, `Otel/Export/Http.lean`, `Otel/Export/Http/`, `Otel/Export/OtlpHttp.lean`, `Otel/Export/OtlpHttpBackend.lean`, `Otel/Otlp/Protobuf.lean`) are absent.
- Root `Otel/Install.lean` and `Otel/Log/Provider.lean` import no `Otel.Export.Http`, `Otel.Export.Transport`, `Otel.Export.OtlpHttp`, `Otel.Export.OtlpHttpBackend`, `TransportStd`, `Http`, or `Tls` module; root `Otel/Otlp.lean` remains and does not import `Otel.Otlp.Protobuf`.
- `packages/otlp/Otel/Export/Transport.lean` imports `Otel.Export` and `Otel.Export.Http`, imports none of `Std.Async.TCP`, `Std.Async.Select`, or `Std.Async.Timer`, contains no legacy wire-client identifiers (`sendDefault`, `requestBytes`, `parseResponseHead`, `decodeChunked`, `decodeChunkedAux`, `findHeaderEnd`, `findHeaderEndAux`, `parseUrl`, `parseHost`, `parsePort`, `splitAuthorityPath`, `readResponse`, `runAsyncDeadline`, `recvDeadline`, `hasChunkedEncoding`, `parseHexNat`, `findCrlf`) and no `chunked`, `Transfer-Encoding`, or `\r\n\r\n` wire markers in its comment-stripped source, defines no `def`, `partial def`, `structure`, or `inductive` declarations, and binds the four seam abbreviations `HttpRequest`, `HttpResponse`, `Transport`, and `defaultTransport` to `Otel.Export.Http.HttpRequest`, `Otel.Export.Http.HttpResponse`, `Otel.Export.Http.Transport`, and `Otel.Export.Http.defaultTransport`.
- None of the moved/owned transport sources (`packages/otlp/Otel/Export/Transport.lean`, `Http/Types.lean`, `Http/TransportStd.lean`, `Http.lean`, `OtlpHttp.lean`) or root `Otel/Install.lean`/`Otel/Log/Provider.lean` contains a legacy wire-parser/client identifier (`requestBytes`, `parseResponseHead`, `decodeChunked`, `decodeChunkedAux`, `findHeaderEnd`, `findHeaderEndAux`, `parseUrl`, `parseHost`, `parsePort`, `splitAuthorityPath`, `readResponse`, `runAsyncDeadline`, `recvDeadline`, `hasChunkedEncoding`, `parseHexNat`, `findCrlf`) or a `chunked`, `Transfer-Encoding`, or `\r\n\r\n` marker in its comment-stripped source; `sendDefault` is forbidden only in `Transport.lean` above.
- `packages/otlp/Otel/Export/Http/Types.lean` exists, imports only `Otel.Export`, imports no module rooted at `TransportStd`, `Http`, or `Tls` and no import mentioning `sc-http-lean`, defines the seam structures `HttpRequest`, `HttpResponse`, and `Transport`, and declares `HttpRequest.tlsCaFile : Option String := none`.
- `packages/otlp/Otel/Export/Http/TransportStd.lean` exists, imports the upstream adapter module `TransportStd`, defines top-level `defaultTransport : Transport`, and drives `TransportStd.exchange`; `packages/otlp/Otel/Export/Http.lean` exists and imports `Otel.Export.Http.Types` and `Otel.Export.Http.TransportStd`.
- `packages/otlp/Otel/Export/OtlpHttp.lean` imports `Otel.Export.Transport` and the OTLP JSON encoders and package `Otel.Otlp.Protobuf`, and its `tracesExporter`, `logsExporter`, and `metricsExporter` declarations default their `transport` parameter to `defaultTransport` or `Otel.Export.Transport.defaultTransport`.
- `Otel/Install.lean` exists, imports no transport/HTTP/TLS module, and its `Options` structure has no `transport` field; `Otel/Log/Provider.lean` exists and imports no transport/HTTP/TLS module.
- The `packages/api/**/*.lean` scan outside `.lake` reaches at least 10 Lean files whose parsed imports include `LeanIn.Runtime.Net` and `Otel.Value`, and no parsed import is rooted at `TransportStd`, `Http`, or `Tls`.
- The check prints `PASS <description>` for each satisfied relation and `FAIL <description>: <observed detail>` for each violated one, exiting 0 only when all relations hold and 1 otherwise; absent files and missing declarations are reported as failed assertions rather than parse or runtime errors. Same-run detector controls positively exercise the forbidden-import, forbidden-module, root transport-import, legacy-symbol/wire-marker and structure/alias/declaration parsers and report a synthetic absent path as absent.

**Why.** The transport seam and adapters must live only in the optional package with root core free of transport modules and the API untouched.

### TLS1

**Actor.** An OTLP/HTTP traces exporter user at the repository root.

**Boundary.** The public `Otel.Config.parse` environment configuration and `packages/otlp`'s `Otel.Export.OtlpHttp.tracesExporter` default-transport export to the loopback TLS collector fixture `tests/http/tls_collector.py` (`ok` mode, `tests/http/certs/server.crt` and `tests/http/certs/server.key`, recording requests to a temporary JSONL file), driven by `tests/http/scenarios/tls_loopback.lean` with `TLS_SCENARIO=tls1`.

**Given.** A checkout containing the collector fixture and `tests/http/certs/{ca.pem,server.crt,server.key}` (the leaf certificate has SAN `DNS:localhost` only), built root, `packages/api` and `packages/otlp` library trees with materialized dependency libraries, a fresh temporary output path, and the environment entries `OTEL_TRACES_EXPORTER=otlp`, `OTEL_EXPORTER_OTLP_ENDPOINT=https://localhost:<port>`, `OTEL_EXPORTER_OTLP_CERTIFICATE=tests/http/certs/ca.pem`, and `OTEL_EXPORTER_OTLP_PROTOCOL=http/json`, where `<port>` is the loopback collector's ready address port.

**When.** From the repository root, with the root, `packages/api` and `packages/otlp` build trees built (`nix develop -c lake build` at the root, `nix develop ../.. -c lake build` in `packages/api` and `packages/otlp`), the driver runs the `tls1` scenario (`TLS_SCENARIO=tls1`) of `tests/http/scenarios/tls_loopback.lean` under `nix develop` by merging the root, `packages/api` and `packages/otlp` `lib/lean` build trees into a fresh temporary directory via `cp -rs`, prepending it to the `packages/otlp` Lake environment `LEAN_PATH`, and invoking `lean --run` with `--load-dynlib` for the `sc_tls` shared libraries (`libopenssl.so`, `libtls_Tls.so`):

```bash
cd <repository root>
tmp="$(mktemp -d)"
for t in .lake/build/lib/lean packages/api/.lake/build/lib/lean packages/otlp/.lake/build/lib/lean; do
  cp -rs "$PWD/$t"/. "$tmp/"
done
(cd packages/otlp && nix develop ../.. -c lake env bash -c \
  'cd ../.. && LEAN_PATH="'"$tmp"':$LEAN_PATH" TLS_SCENARIO=tls1 lean \
   --load-dynlib=packages/otlp/.lake/packages/sc_tls/.lake/build/lib/libopenssl.so \
   --load-dynlib=packages/otlp/.lake/packages/sc_tls/.lake/build/lib/libtls_Tls.so \
   --run tests/http/scenarios/tls_loopback.lean')
```

**Then.**

- `Otel.Config.parse` reports no warnings, the parsed traces endpoint equals `https://localhost:<port>/v1/traces`, and the traces signal is enabled.
- Exporting an empty trace batch through `Otel.Config.parse` + `Otel.Export.OtlpHttp.tracesExporter` with the default transport settles within a 5000 ms watchdog and returns `Except.ok ()`.
- The collector's JSONL output contains exactly one captured request record.
- That record's `method` is `POST`, `path` is `/v1/traces`, its `Host` header (case-insensitive lookup) equals `localhost:<port>`, its `Content-Type` header equals `application/json`, its `body` parses as JSON with a `resourceSpans` field, and its `bodyBytes` equals the UTF-8 byte length of `body`.

**Why.** Proves CA trust from the certificate environment variable carries an empty traces export over HTTPS through the default transport to the collector.

### TLS2

**Actor.** An OTLP/HTTP traces exporter user at the repository root.

**Boundary.** The public `Otel.Config.parse` and `packages/otlp`'s `Otel.Export.OtlpHttp.tracesExporter` default-transport export to one loopback TLS collector fixture `tests/http/tls_collector.py` (`ok` mode, `tests/http/certs/server.crt` and `tests/http/certs/server.key`, recording requests to a temporary JSONL file), driven by `tests/http/scenarios/tls_loopback.lean` with `TLS_SCENARIO=tls2`, first with endpoint `https://127.0.0.1:<port>` and then with endpoint `https://localhost:<port>`.

**Given.** A checkout containing the collector fixture and `tests/http/certs/{ca.pem,server.crt,server.key}` (the leaf certificate has SAN `DNS:localhost` only), built root, `packages/api` and `packages/otlp` library trees with materialized dependency libraries, a fresh temporary output path, and both configurations carrying `OTEL_TRACES_EXPORTER=otlp`, `OTEL_EXPORTER_OTLP_CERTIFICATE=tests/http/certs/ca.pem`, and `OTEL_EXPORTER_OTLP_PROTOCOL=http/json`.

**When.** From the repository root, with the root, `packages/api` and `packages/otlp` build trees built (`nix develop -c lake build` at the root, `nix develop ../.. -c lake build` in `packages/api` and `packages/otlp`), the driver runs the `tls2` scenario (`TLS_SCENARIO=tls2`) of `tests/http/scenarios/tls_loopback.lean` under `nix develop` by merging the root, `packages/api` and `packages/otlp` `lib/lean` build trees into a fresh temporary directory via `cp -rs`, prepending it to the `packages/otlp` Lake environment `LEAN_PATH`, and invoking `lean --run` with `--load-dynlib` for the `sc_tls` shared libraries (`libopenssl.so`, `libtls_Tls.so`):

```bash
cd <repository root>
tmp="$(mktemp -d)"
for t in .lake/build/lib/lean packages/api/.lake/build/lib/lean packages/otlp/.lake/build/lib/lean; do
  cp -rs "$PWD/$t"/. "$tmp/"
done
(cd packages/otlp && nix develop ../.. -c lake env bash -c \
  'cd ../.. && LEAN_PATH="'"$tmp"':$LEAN_PATH" TLS_SCENARIO=tls2 lean \
   --load-dynlib=packages/otlp/.lake/packages/sc_tls/.lake/build/lib/libopenssl.so \
   --load-dynlib=packages/otlp/.lake/packages/sc_tls/.lake/build/lib/libtls_Tls.so \
   --run tests/http/scenarios/tls_loopback.lean')
```

**Then.**

- The mismatch export to `https://127.0.0.1:<port>` settles within a 5000 ms watchdog and returns a structured `ExportError` with `operation` equal to `export` and `status` equal to `none`, whose `message` or `details` names a TLS/verification failure and names the hostname/verification failure.
- The collector's JSONL output records zero requests after the mismatch row.
- The trusted control export to `https://localhost:<port>` settles within a 5000 ms watchdog and returns `Except.ok ()`.
- The collector then records exactly one request, its `path` is `/v1/traces`, its `Host` header is `localhost:<port>`, and no recorded request has `Host` `127.0.0.1:<port>`.

**Why.** Proves hostname verification rejects a certificate naming only `localhost` when addressed as `127.0.0.1`, while the same CA trust succeeds for `localhost`.

### TLS3

**Actor.** An OTLP/HTTP traces exporter user at the repository root.

**Boundary.** The public `Otel.Config.parse` and `packages/otlp`'s `Otel.Export.OtlpHttp.tracesExporter` default-transport export to the loopback TLS collector fixture `tests/http/tls_collector.py` in `stall` mode (completes the TLS handshake, records the request, and never sends an HTTP response), driven by `tests/http/scenarios/tls_loopback.lean` with `TLS_SCENARIO=tls3`.

**Given.** A checkout containing the collector fixture and `tests/http/certs/{ca.pem,server.crt,server.key}`, built root, `packages/api` and `packages/otlp` library trees with materialized dependency libraries, a fresh temporary output path, and the environment entries `OTEL_TRACES_EXPORTER=otlp`, `OTEL_EXPORTER_OTLP_ENDPOINT=https://localhost:<port>`, `OTEL_EXPORTER_OTLP_CERTIFICATE=tests/http/certs/ca.pem`, `OTEL_EXPORTER_OTLP_PROTOCOL=http/json`, and `OTEL_EXPORTER_OTLP_TIMEOUT=150`.

**When.** From the repository root, with the root, `packages/api` and `packages/otlp` build trees built (`nix develop -c lake build` at the root, `nix develop ../.. -c lake build` in `packages/api` and `packages/otlp`), the driver runs the `tls3` scenario (`TLS_SCENARIO=tls3`) of `tests/http/scenarios/tls_loopback.lean` under `nix develop` by merging the root, `packages/api` and `packages/otlp` `lib/lean` build trees into a fresh temporary directory via `cp -rs`, prepending it to the `packages/otlp` Lake environment `LEAN_PATH`, and invoking `lean --run` with `--load-dynlib` for the `sc_tls` shared libraries (`libopenssl.so`, `libtls_Tls.so`):

```bash
cd <repository root>
tmp="$(mktemp -d)"
for t in .lake/build/lib/lean packages/api/.lake/build/lib/lean packages/otlp/.lake/build/lib/lean; do
  cp -rs "$PWD/$t"/. "$tmp/"
done
(cd packages/otlp && nix develop ../.. -c lake env bash -c \
  'cd ../.. && LEAN_PATH="'"$tmp"':$LEAN_PATH" TLS_SCENARIO=tls3 lean \
   --load-dynlib=packages/otlp/.lake/packages/sc_tls/.lake/build/lib/libopenssl.so \
   --load-dynlib=packages/otlp/.lake/packages/sc_tls/.lake/build/lib/libtls_Tls.so \
   --run tests/http/scenarios/tls_loopback.lean')
```

**Then.**

- `Otel.Config.parse` reports no warnings and `config.traces.timeoutMs` equals `150`.
- The export settles within a 5000 ms bounded watchdog and returns a structured `ExportError` (not success) with `operation` equal to `export` and `status` equal to `none`.
- The error's `message` or `details` names a timeout/deadline (`timed out`, `timeout`, or `deadlineExpired` wording) and does not name a TLS/trust failure.

**Why.** Proves the configured export deadline terminates a stalled TLS peer with a structured timeout error rather than a TLS or transport failure.

### TLS4

**Actor.** An OTLP/HTTP traces exporter user at the repository root.

**Boundary.** The public `Otel.Config.parse` and `packages/otlp`'s `Otel.Export.OtlpHttp.tracesExporter` default-transport export to two loopback TLS collector fixtures `tests/http/tls_collector.py`, one in `status503` mode (returns HTTP 503 with body `busy` for every request) and one in `ok` mode (returns HTTP 200 `{}` for `/v1/traces`), each configured with `https://localhost:<port>`, `tests/http/certs/{server.crt,server.key}`, `OTEL_EXPORTER_OTLP_CERTIFICATE=tests/http/certs/ca.pem`, `OTEL_TRACES_EXPORTER=otlp`, and `OTEL_EXPORTER_OTLP_PROTOCOL=http/json`, driven by `tests/http/scenarios/tls_loopback.lean` with `TLS_SCENARIO=tls4`.

**Given.** A checkout containing the collector fixture and `tests/http/certs/{ca.pem,server.crt,server.key}`, built root, `packages/api` and `packages/otlp` library trees with materialized dependency libraries, and a fresh temporary output path for each collector's JSONL records.

**When.** From the repository root, with the root, `packages/api` and `packages/otlp` build trees built (`nix develop -c lake build` at the root, `nix develop ../.. -c lake build` in `packages/api` and `packages/otlp`), the driver runs the `tls4` scenario (`TLS_SCENARIO=tls4`) of `tests/http/scenarios/tls_loopback.lean` under `nix develop` by merging the root, `packages/api` and `packages/otlp` `lib/lean` build trees into a fresh temporary directory via `cp -rs`, prepending it to the `packages/otlp` Lake environment `LEAN_PATH`, and invoking `lean --run` with `--load-dynlib` for the `sc_tls` shared libraries (`libopenssl.so`, `libtls_Tls.so`):

```bash
cd <repository root>
tmp="$(mktemp -d)"
for t in .lake/build/lib/lean packages/api/.lake/build/lib/lean packages/otlp/.lake/build/lib/lean; do
  cp -rs "$PWD/$t"/. "$tmp/"
done
(cd packages/otlp && nix develop ../.. -c lake env bash -c \
  'cd ../.. && LEAN_PATH="'"$tmp"':$LEAN_PATH" TLS_SCENARIO=tls4 lean \
   --load-dynlib=packages/otlp/.lake/packages/sc_tls/.lake/build/lib/libopenssl.so \
   --load-dynlib=packages/otlp/.lake/packages/sc_tls/.lake/build/lib/libtls_Tls.so \
   --run tests/http/scenarios/tls_loopback.lean')
```

**Then.**

- The 503 export settles within a 5000 ms bounded watchdog and returns a structured `ExportError` with `operation` equal to `export`, `status` equal to `some 503`, `message` containing `HTTP 503`, and `details` equal to `busy`.
- The affirmative 200 control export returns `Except.ok ()`.
- The control collector records exactly one request whose `path` is `/v1/traces`.

**Why.** Proves a non-2xx response over the trusted TLS route maps to the structured export error with status and response body while a 200 response over the same route succeeds.
