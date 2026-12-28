# HTTP adapter dependency checks

### DEPS1

**Actor.** An external verifier or CI job at the repository root.

**Boundary.** The repository's build configuration on disk: root `lakefile.lean` and `lake-manifest.json`, `test/lakefile.toml` and `test/lake-manifest.json`, `packages/api/lakefile.lean` and `packages/api/lake-manifest.json`, and the Lean import lines of every `packages/api/**/*.lean` source file, read by `python3 tests/http/check_pins.py` invoked from the repository root. The check reads files only; it uses no network, clock, randomness, build tool, or external service.

**Given.** A checkout of the repository.

**When.** The verifier runs `python3 tests/http/check_pins.py` from the repository root.

**Then.**

- The root package `«leanin-otel»` requires `http` from `https://github.com/scidonia/sc-http-lean.git` at `v0.34.3`, and `«transport-std»` from the same URL and tag with subdirectory `packages/transport-std`; its `leanin` requirement stays pinned at `02b5feb520ee03e2a33eef7cb38591c84be6e70a` and its `«leanin-otel-api»` path requirement stays `packages/api`.
- Root `lake-manifest.json` names `«leanin-otel»` and materializes `http` and `«transport-std»` as non-inherited git packages at rev `e51a749c06958cfa45f1b640d670bad9dcec1b6e` with `inputRev` `v0.34.3`, `sc_tls` as an inherited git package `https://github.com/scidonia/sc-tls-lean.git` at `v0.9.0` (rev `d6496a88f9a08288b9fb418a40144095175deb86`), and keeps `leanin`, `«leanin-otel-api»` (`packages/api`, non-inherited), and `«leanin-core»` (inherited path); each declared tag equals its manifest `inputRev`, the materialized `rev` equals the pinned revision, and the declaration and manifest URLs agree.
- `test/lakefile.toml` declares the `test` executable with `moreLinkArgs` containing the exact elements `-lssl` and `-lcrypto`, and requires `leanin` from `https://github.com/scidonia/leanin` at rev `02b5feb520ee03e2a33eef7cb38591c84be6e70a`.
- `test/lake-manifest.json` names the package `otelTest`, keeps `leanin` at `02b5feb520ee03e2a33eef7cb38591c84be6e70a`, `«leanin-otel»` (`..`, non-inherited), `«leanin-otel-api»` (`../packages/api`, inherited), and `«leanin-core»` (inherited), and includes `http`, `«transport-std»`, and `sc_tls` as inherited entries whose `url`, `rev`, `inputRev`, and `subDir` equal the corresponding root-manifest entries.
- `test/api-consumer/lake-manifest.json` names `otelApiConsumer` and includes inherited `leanin` git at rev and inputRev `02b5feb520ee03e2a33eef7cb38591c84be6e70a`.
- `packages/api/lakefile.lean` names `«leanin-otel-api»` and requires only `leanin` from git `https://github.com/scidonia/leanin` at `02b5feb520ee03e2a33eef7cb38591c84be6e70a`; it has no `http`, `«transport-std»`, `sc_tls`, `sc-http-lean`, `«leanin-otel»`, or `leanin-grpc` requirement.
- `packages/api/lake-manifest.json` names `«leanin-otel-api»` and contains exactly `leanin` (git, pinned at `02b5feb520ee03e2a33eef7cb38591c84be6e70a`, non-inherited) and `«leanin-core»` (inherited path), with no `http`, `«transport-std»`, `sc_tls`, or URL mentioning `sc-http-lean` or `sc-tls-lean`, and no path entry resolving outside `packages/api`.
- Every `packages/api/**/*.lean` source file imports no module rooted at `TransportStd`, `Http`, or `Tls`, and no module `Otel.Install`, `Otel.Export` (or submodule), `Otel.Otlp` (or submodule), `Otel.Json`, `Otel.Config`, `Otel.Resource`, or `Otel.Testing`.
- Reading the comment-stripped `packages/api/Otel/LeanIn/Pinned.lean` source contains `LeanIn.Runtime.Pinned.«local»` and `LeanIn.Runtime.Pinned.withLocal`, avoids `LeanIn.Runtime.Pinned.awaitTask LeanIn.Task.Async.«local»` and `Task.Async.withLocal`, and its presence/absence detectors carry affirmative and negative controls on the same detector, including the existing `LeanIn.Runtime.Pinned.handle` marker.
- The package graph parsed from the build declarations is acyclic, and the package reachable from `«leanin-otel-api»` is exactly `{«leanin-otel-api», leanin}`, reaching neither the root package, `http`, `«transport-std»`, `sc_tls`, nor `otelTest`.
- The check prints `PASS <description>` for each satisfied relation and `FAIL <description>: <observed detail>` for each violated one, exiting 0 only when all relations hold and 1 otherwise; absent entries or fields are reported as failed assertions rather than parse or runtime errors.

**Why.** The sc-http-lean adapter pin, its materialized package closure, and the API package boundary must remain verifiable independently of any build.

### SRC1

**Actor.** An external verifier or CI job at the repository root.

**Boundary.** The repository's Lean source files on disk: `Otel/Export/Transport.lean`, `Otel/Export/Http/Types.lean`, `Otel/Export/Http/TransportStd.lean`, `Otel/Export/Http.lean`, `Otel/Export/OtlpHttp.lean`, `Otel/Install.lean`, and every `packages/api/**/*.lean` source file outside `.lake`, read by `python3 tests/http/check_transport_structure.py` invoked from the repository root. The check reads files only; it uses no network, clock, randomness, build tool, subprocess, or external service.

**Given.** A checkout of the repository.

**When.** The verifier runs `python3 tests/http/check_transport_structure.py` from the repository root.

**Then.**

- `Otel/Export/Transport.lean` imports `Otel.Export` and `Otel.Export.Http`, imports none of `Std.Async.TCP`, `Std.Async.Select`, or `Std.Async.Timer`, contains no legacy wire-client identifiers (`sendDefault`, `requestBytes`, `parseResponseHead`, `decodeChunked`, `decodeChunkedAux`, `findHeaderEnd`, `findHeaderEndAux`, `parseUrl`, `parseHost`, `parsePort`, `splitAuthorityPath`, `readResponse`, `runAsyncDeadline`, `recvDeadline`, `hasChunkedEncoding`, `parseHexNat`, `findCrlf`) and no `chunked`, `Transfer-Encoding`, or `\r\n\r\n` wire markers in its comment-stripped source, defines no `def`, `partial def`, `structure`, or `inductive` declarations, and binds the four seam abbreviations `HttpRequest`, `HttpResponse`, `Transport`, and `defaultTransport` to `Otel.Export.Http.HttpRequest`, `Otel.Export.Http.HttpResponse`, `Otel.Export.Http.Transport`, and `Otel.Export.Http.defaultTransport`.
- None of `Otel/Export/Transport.lean`, `Otel/Export/Http/Types.lean`, `Otel/Export/Http/TransportStd.lean`, `Otel/Export/Http.lean`, `Otel/Export/OtlpHttp.lean`, or `Otel/Install.lean` contains a legacy wire-parser/client identifier (`requestBytes`, `parseResponseHead`, `decodeChunked`, `decodeChunkedAux`, `findHeaderEnd`, `findHeaderEndAux`, `parseUrl`, `parseHost`, `parsePort`, `splitAuthorityPath`, `readResponse`, `runAsyncDeadline`, `recvDeadline`, `hasChunkedEncoding`, `parseHexNat`, `findCrlf`) or a `chunked`, `Transfer-Encoding`, or `\r\n\r\n` marker in its comment-stripped source; `sendDefault` is forbidden only in `Otel/Export/Transport.lean` above.
- `Otel/Export/Http/Types.lean` exists, imports only `Otel.Export`, imports no module rooted at `TransportStd`, `Http`, or `Tls` and no import mentioning `sc-http-lean`, defines the seam structures `HttpRequest`, `HttpResponse`, and `Transport`, and declares `HttpRequest.tlsCaFile : Option String := none`.
- `Otel/Export/Http/TransportStd.lean` exists, imports the upstream adapter module `TransportStd`, defines top-level `defaultTransport : Transport`, and drives `TransportStd.exchange`; `Otel/Export/Http.lean` exists and imports `Otel.Export.Http.Types` and `Otel.Export.Http.TransportStd`.
- `Otel/Export/OtlpHttp.lean` imports `Otel.Export.Transport`, and its `tracesExporter`, `logsExporter`, and `metricsExporter` declarations default their `transport` parameter to `defaultTransport` or `Otel.Export.Transport.defaultTransport`.
- `Otel/Install.lean` imports `Otel.Export.Transport`, and `Options.transport` defaults to `Export.Transport.defaultTransport`, `Otel.Export.Transport.defaultTransport`, or `defaultTransport`.
- The `packages/api/**/*.lean` scan outside `.lake` reaches at least 10 Lean files whose parsed imports include `LeanIn.Runtime.Net` and `Otel.Value`, and no parsed import is rooted at `TransportStd`, `Http`, or `Tls`.
- The check prints `PASS <description>` for each satisfied relation and `FAIL <description>: <observed detail>` for each violated one, exiting 0 only when all relations hold and 1 otherwise; absent files and missing declarations are reported as failed assertions rather than parse or runtime errors. Each absence detector has a positive control against a synthetic probe in the same run.

**Why.** The hand-written wire client is gone, the sc-http-lean adapter owns wire I/O, the seam is preserved, and the API package stays free of the transport dependency.

### TLS1

**Actor.** An OTLP/HTTP traces exporter user at the repository root.

**Boundary.** The public `Otel.Config.parse` environment configuration and `Otel.Export.OtlpHttp.tracesExporter` default-transport export to the loopback TLS collector fixture `tests/http/tls_collector.py` (`ok` mode, `tests/http/certs/server.crt` and `tests/http/certs/server.key`, recording requests to a temporary JSONL file), driven by `tests/http/scenarios/tls_loopback.lean` with `TLS_SCENARIO=tls1`.

**Given.** A checkout containing the collector fixture and `tests/http/certs/{ca.pem,server.crt,server.key}` (the leaf certificate has SAN `DNS:localhost` only), a fresh temporary output path, and the environment entries `OTEL_TRACES_EXPORTER=otlp`, `OTEL_EXPORTER_OTLP_ENDPOINT=https://localhost:<port>`, `OTEL_EXPORTER_OTLP_CERTIFICATE=tests/http/certs/ca.pem`, and `OTEL_EXPORTER_OTLP_PROTOCOL=http/json`, where `<port>` is the loopback collector's ready address port.

**When.** From the repository root, the driver runs the `tls1` scenario (`TLS_SCENARIO=tls1`) of `tests/http/scenarios/tls_loopback.lean` under `nix develop`, with a temporary merged directory of the root and `packages/api` `lib/lean` build trees prepended to `lake env printenv LEAN_PATH` and `--load-dynlib` for the `sc_tls` shared libraries (`libopenssl.so`, `libtls_Tls.so`).

**Then.**

- `Otel.Config.parse` reports no warnings, the parsed traces endpoint equals `https://localhost:<port>/v1/traces`, and the traces signal is enabled.
- Exporting an empty trace batch through `Otel.Config.parse` + `Otel.Export.OtlpHttp.tracesExporter` with the default transport settles within a 5000 ms watchdog and returns `Except.ok ()`.
- The collector's JSONL output contains exactly one captured request record.
- That record's `method` is `POST`, `path` is `/v1/traces`, its `Host` header (case-insensitive lookup) equals `localhost:<port>`, its `Content-Type` header equals `application/json`, its `body` parses as JSON with a `resourceSpans` field, and its `bodyBytes` equals the UTF-8 byte length of `body`.

**Why.** Proves CA trust from the certificate environment variable carries an empty traces export over HTTPS through the default transport to the collector.

### TLS2

**Actor.** An OTLP/HTTP traces exporter user at the repository root.

**Boundary.** The public `Otel.Config.parse` and `Otel.Export.OtlpHttp.tracesExporter` default-transport export to one loopback TLS collector fixture `tests/http/tls_collector.py` (`ok` mode, `tests/http/certs/server.crt` and `tests/http/certs/server.key`, recording requests to a temporary JSONL file), driven by `tests/http/scenarios/tls_loopback.lean` with `TLS_SCENARIO=tls2`, first with endpoint `https://127.0.0.1:<port>` and then with endpoint `https://localhost:<port>`.

**Given.** A checkout containing the collector fixture and `tests/http/certs/{ca.pem,server.crt,server.key}` (the leaf certificate has SAN `DNS:localhost` only), a fresh temporary output path, and both configurations carrying `OTEL_TRACES_EXPORTER=otlp`, `OTEL_EXPORTER_OTLP_CERTIFICATE=tests/http/certs/ca.pem`, and `OTEL_EXPORTER_OTLP_PROTOCOL=http/json`.

**When.** From the repository root, the driver runs the `tls2` scenario (`TLS_SCENARIO=tls2`) of `tests/http/scenarios/tls_loopback.lean` under `nix develop`, with a temporary merged directory of the root and `packages/api` `lib/lean` build trees prepended to `lake env printenv LEAN_PATH` and `--load-dynlib` for the `sc_tls` shared libraries (`libopenssl.so`, `libtls_Tls.so`).

**Then.**

- The mismatch export to `https://127.0.0.1:<port>` settles within a 5000 ms watchdog and returns a structured `ExportError` with `operation` equal to `export` and `status` equal to `none`, whose `message` or `details` names a TLS/verification failure and names the hostname/verification failure.
- The collector's JSONL output records zero requests after the mismatch row.
- The trusted control export to `https://localhost:<port>` settles within a 5000 ms watchdog and returns `Except.ok ()`.
- The collector then records exactly one request, its `path` is `/v1/traces`, its `Host` header is `localhost:<port>`, and no recorded request has `Host` `127.0.0.1:<port>`.

**Why.** Proves hostname verification rejects a certificate naming only `localhost` when addressed as `127.0.0.1`, while the same CA trust succeeds for `localhost`.

### TLS3

**Actor.** An OTLP/HTTP traces exporter user at the repository root.

**Boundary.** The public `Otel.Config.parse` and `Otel.Export.OtlpHttp.tracesExporter` default-transport export to the loopback TLS collector fixture `tests/http/tls_collector.py` in `stall` mode (completes the TLS handshake, records the request, and never sends an HTTP response), driven by `tests/http/scenarios/tls_loopback.lean` with `TLS_SCENARIO=tls3`.

**Given.** A checkout containing the collector fixture and `tests/http/certs/{ca.pem,server.crt,server.key}`, a fresh temporary output path, and the environment entries `OTEL_TRACES_EXPORTER=otlp`, `OTEL_EXPORTER_OTLP_ENDPOINT=https://localhost:<port>`, `OTEL_EXPORTER_OTLP_CERTIFICATE=tests/http/certs/ca.pem`, `OTEL_EXPORTER_OTLP_PROTOCOL=http/json`, and `OTEL_EXPORTER_OTLP_TIMEOUT=150`.

**When.** From the repository root, the driver runs the `tls3` scenario (`TLS_SCENARIO=tls3`) of `tests/http/scenarios/tls_loopback.lean` under `nix develop`, with a temporary merged directory of the root and `packages/api` `lib/lean` build trees prepended to `lake env printenv LEAN_PATH` and `--load-dynlib` for the `sc_tls` shared libraries (`libopenssl.so`, `libtls_Tls.so`).

**Then.**

- `Otel.Config.parse` reports no warnings and `config.traces.timeoutMs` equals `150`.
- The export settles within a 5000 ms bounded watchdog and returns a structured `ExportError` (not success) with `operation` equal to `export` and `status` equal to `none`.
- The error's `message` or `details` names a timeout/deadline (`timed out`, `timeout`, or `deadlineExpired` wording) and does not name a TLS/trust failure.

**Why.** Proves the configured export deadline terminates a stalled TLS peer with a structured timeout error rather than a TLS or transport failure.

### TLS4

**Actor.** An OTLP/HTTP traces exporter user at the repository root.

**Boundary.** The public `Otel.Config.parse` and `Otel.Export.OtlpHttp.tracesExporter` default-transport export to two loopback TLS collector fixtures `tests/http/tls_collector.py`, one in `status503` mode (returns HTTP 503 with body `busy` for every request) and one in `ok` mode (returns HTTP 200 `{}` for `/v1/traces`), each configured with `https://localhost:<port>`, `tests/http/certs/{server.crt,server.key}`, `OTEL_EXPORTER_OTLP_CERTIFICATE=tests/http/certs/ca.pem`, `OTEL_TRACES_EXPORTER=otlp`, and `OTEL_EXPORTER_OTLP_PROTOCOL=http/json`, driven by `tests/http/scenarios/tls_loopback.lean` with `TLS_SCENARIO=tls4`.

**Given.** A checkout containing the collector fixture and `tests/http/certs/{ca.pem,server.crt,server.key}`, and a fresh temporary output path for each collector's JSONL records.

**When.** From the repository root, the driver runs the `tls4` scenario (`TLS_SCENARIO=tls4`) of `tests/http/scenarios/tls_loopback.lean` under `nix develop`, with a temporary merged directory of the root and `packages/api` `lib/lean` build trees prepended to `lake env printenv LEAN_PATH` and `--load-dynlib` for the `sc_tls` shared libraries (`libopenssl.so`, `libtls_Tls.so`).

**Then.**

- The 503 export settles within a 5000 ms bounded watchdog and returns a structured `ExportError` with `operation` equal to `export`, `status` equal to `some 503`, `message` containing `HTTP 503`, and `details` equal to `busy`.
- The affirmative 200 control export returns `Except.ok ()`.
- The control collector records exactly one request whose `path` is `/v1/traces`.

**Why.** Proves a non-2xx response over the trusted TLS route maps to the structured export error with status and response body while a 200 response over the same route succeeds.
