# HTTP adapter dependency checks

### DEPS1

**Actor.** An external verifier or CI job at the repository root.

**Boundary.** The repository's build configuration on disk: root `lakefile.lean` and `lake-manifest.json`, `test/lakefile.toml` and `test/lake-manifest.json`, `packages/api/lakefile.lean` and `packages/api/lake-manifest.json`, and the Lean import lines of every `packages/api/**/*.lean` source file, read by `python3 tests/http/check_pins.py` invoked from the repository root. The check reads files only; it uses no network, clock, randomness, build tool, or external service.

**Given.** A checkout of the repository.

**When.** The verifier runs `python3 tests/http/check_pins.py` from the repository root.

**Then.**

- The root package `«leanin-otel»` requires `http` from `https://github.com/scidonia/sc-http-lean.git` at `v0.34.2`, and `«transport-std»` from the same URL and tag with subdirectory `packages/transport-std`; its `leanin` requirement stays pinned at `919801f4aae2acb81992d727fce05d5dc84fe33e` and its `«leanin-otel-api»` path requirement stays `packages/api`.
- Root `lake-manifest.json` names `«leanin-otel»` and materializes `http` and `«transport-std»` as non-inherited git packages at rev `705c54b8b8ded60cf364067d30e15096d7cffcb0` with `inputRev` `v0.34.2`, `sc_tls` as an inherited git package `https://github.com/scidonia/sc-tls-lean.git` at `v0.9.0` (rev `d6496a88f9a08288b9fb418a40144095175deb86`), and keeps `leanin`, `«leanin-otel-api»` (`packages/api`, non-inherited), and `«leanin-core»` (inherited path); each declared tag equals its manifest `inputRev`, the materialized `rev` equals the pinned revision, and the declaration and manifest URLs agree.
- `test/lakefile.toml` declares the `test` executable with `moreLinkArgs` containing the exact elements `-lssl` and `-lcrypto`.
- `test/lake-manifest.json` names the package `otelTest`, keeps `leanin`, `«leanin-otel»` (`..`, non-inherited), `«leanin-otel-api»` (`../packages/api`, inherited), and `«leanin-core»` (inherited), and includes `http`, `«transport-std»`, and `sc_tls` as inherited entries whose `url`, `rev`, `inputRev`, and `subDir` equal the corresponding root-manifest entries.
- `packages/api/lakefile.lean` names `«leanin-otel-api»` and requires only `leanin` from git `https://github.com/scidonia/leanin` at `919801f4aae2acb81992d727fce05d5dc84fe33e`; it has no `http`, `«transport-std»`, `sc_tls`, `sc-http-lean`, `«leanin-otel»`, or `leanin-grpc` requirement.
- `packages/api/lake-manifest.json` names `«leanin-otel-api»` and contains exactly `leanin` (git, pinned, non-inherited) and `«leanin-core»` (inherited path), with no `http`, `«transport-std»`, `sc_tls`, or URL mentioning `sc-http-lean` or `sc-tls-lean`, and no path entry resolving outside `packages/api`.
- Every `packages/api/**/*.lean` source file imports no module rooted at `TransportStd`, `Http`, or `Tls`, and no module `Otel.Install`, `Otel.Export` (or submodule), `Otel.Otlp` (or submodule), `Otel.Json`, `Otel.Config`, `Otel.Resource`, or `Otel.Testing`.
- The package graph parsed from the build declarations is acyclic, and the package reachable from `«leanin-otel-api»` is exactly `{«leanin-otel-api», leanin}`, reaching neither the root package, `http`, `«transport-std»`, `sc_tls`, nor `otelTest`.
- The check prints `PASS <description>` for each satisfied relation and `FAIL <description>: <observed detail>` for each violated one, exiting 0 only when all relations hold and 1 otherwise; absent entries or fields are reported as failed assertions rather than parse or runtime errors.

**Why.** The sc-http-lean adapter pin, its materialized package closure, and the API package boundary must remain verifiable independently of any build.
