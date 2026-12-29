# Optional OTLP package behavior contracts

## Scenarios

### GRPC1 — Shared-config OTLP/gRPC backend over one reused loopback channel

**Actor.** An OTLP/gRPC application verifier running the package scenario executable from
`packages/otlp` against a loopback gRPC peer.

**Boundary.** The public `Otel.Config.parse` configuration, `Otel.Otlp.backends` backend list,
`Otel.Export.Backend.OtlpBackend.start` / `OtlpBackendSession` seam operations, and the loopback
`otlp-peer` process on `127.0.0.1:0`, observed through the scenario executable's structured
assertions, stdout `PASS GRPC1` / `FAIL GRPC1: <detail>` lines, and exit status. The boundary is
external to the package modules: the executable crosses from user-supplied environment/config and
the backend seam into loopback network I/O and observes peer control state; it does not read
private client fields or internal implementation state.

**Given.** A checkout containing the S1 `packages/otlp` package, its `otlp-peer` stdlib-only Go
fixture, and the built `grpc-s1-contract` executable. A fresh loopback peer bound to `127.0.0.1`
ephemeral port; environment entries built as an explicit `List (String × String)` for
`Otel.Config.parse`: `OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:<port>`,
`OTEL_EXPORTER_OTLP_PROTOCOL=grpc`, `OTEL_TRACES_EXPORTER=otlp`, `OTEL_LOGS_EXPORTER=otlp`,
`OTEL_METRICS_EXPORTER=otlp`, generic header `x-generic=base`, per-signal headers
`x-traces=t1` / `x-logs=l1` / `x-metrics=m1`, `OTEL_EXPORTER_OTLP_TIMEOUT=2500` and
`OTEL_EXPORTER_OTLP_TRACES_TIMEOUT=1200`. No external network, LLM, clock/randomness dependence,
or filesystem state outside a local temporary directory; the Go fixture runs with `GOPROXY=off`,
`GOSUMDB=off`, `GOWORK=off`, `GOTOOLCHAIN=local`.

**When.** The verifier runs
`cd packages/otlp && nix develop ../.. -c lake exe grpc-s1-contract` from the repository
checkout root, which parses the environment through `Otel.Config.parse`, selects the gRPC
backend from
`Otel.Otlp.backends`, starts one backend session, constructs traces/logs/metrics exporters from
that session, exports one deterministic batch per signal over the shared channel, queries peer
control state, attempts a post-shutdown export, and shuts the session down twice.

**Then.**

- `Otel.Otlp.backends` contains a backend whose `protocols` contains `.grpc` and whose `name` is
  `otlp-grpc` (S1 seed list; the HTTP backends are added in S2, so HTTP protocol membership is not
  asserted here).
- The resolved configuration comes from `Otel.Config.parse` (protocol `.grpc`, endpoint authority
  matching the loopback peer, configured headers/timeouts/TLS fields); no module-local
  `Otel.Grpc.Config` parser exists or is referenced.
- One session start creates one shared channel reused by all three signal exporters: all three
  exports return `ok`, the peer control state binds `connections == 1` distinct TCP connections
  and `streams == 3`, and each recorded request's path and payload hex equal the corresponding
  signal path and `Otel.Otlp.Protobuf.encodeTraces` / `encodeLogs` / `encodeMetrics` payload for
  the deterministic sample records; every recorded request has `wireValid == true` and the
  metadata binds the configured headers for its signal.
- Session shutdown completes and is idempotent when called twice; `Client.close` is idempotent;
  an export attempted after close returns a structured error with `operation == "export"`,
  `status == none`, and `details == "client closed"` (or the session's post-shutdown refusal is
  observed with no additional peer connection/stream).
- A transport-specific validation refusal through the shared config (for example an invalid
  endpoint string or invalid TLS server name) is a structured configure error with
  `operation == "configure"`, `status == none`, `details == ""`, naming the invalid
  field/reason; no env parsing occurs in the package.
- The process exits 0, prints the exact line `PASS GRPC1`, and prints no line starting with
  `FAIL `. Any violated relation prints `FAIL GRPC1: <detail>` and exits nonzero.

**Why.** S1 must prove the new optional package's gRPC backend consumes the single shared
environment configuration and one channel lifecycle through the backend seam, rather than
re-creating the old package-local parser or a per-signal channel.

### REMOV1 — Standalone gRPC package and duplicate configuration parser removed

**Actor.** An external repository verifier (developer or CI) reading the checkout's tracked/on-disk
Lean package tree through a Python process invocation.

**Boundary.** The repository file tree on disk — package directories and Lean source/import lines
under `packages/` and root — read by the Python verifier script invoked from the repository root.
The script reads files only; it uses no network, clock, randomness, build tool, or subprocess.

**Given.** A checkout of the repository containing the new `packages/otlp` package and the S1
worktree changes.

**When.** The verifier runs the script against the checkout:
`cd <repository root> && nix develop -c python3 packages/otlp/tests/scenarios/check_removal.py`
(or, for the isolated base reconstruction, copies the script into a fresh temporary copy of base
`03715b867acfbf546d1d372fa73c4eacd5b6e8f2` and runs
`python3 <temp>/packages/otlp/tests/scenarios/check_removal.py`; the script resolves repository
root from its own location via `Path(__file__).resolve().parents[4]`).

**Then.**

- `packages/grpc` is absent (no directory/files at `packages/grpc`; no Lean/package file under
  that path).
- No duplicate `Otel.Grpc.Config` remains: no file ending `Otel/Grpc/Config.lean` anywhere in the
  checkout; no file under `packages/otlp` imports `Otel.Grpc.Config`; and
  `packages/otlp/Otel/Grpc/Client.lean` (present) imports `Otel.Config` and
  `packages/otlp/Otel/Grpc/Backend.lean` / `Exporter.lean` do not reference a package-local
  configuration parser module.
- `packages/otlp` provides the replacement gRPC sources (`Otel/Grpc/Endpoint.lean`, `Client.lean`,
  `Exporter.lean`, `Backend.lean`) and its `lakefile.lean` does not declare `Otel.Grpc.Config` as a
  library root/module.
- The script carries same-run detector controls: its path/source detector positively finds
  existing `lakefile.lean` and `packages/otlp/Otel/Grpc/Client.lean` (and at base finds the
  positive control paths), reports a synthetic missing sentinel as absent on the same detector,
  and confirms the import detector positively finds `import Otel.Config` in
  `packages/otlp/Otel/Grpc/Client.lean` before using the detector to assert the absence of
  `Otel.Grpc.Config` imports. One control cannot carry both roles.
- The process prints `PASS <description>` for every satisfied relation and
  `FAIL <description>: <observed detail>` for every violated relation, exits 0 only when all
  relations hold, and exits nonzero otherwise; absent entries or unreadable files are reported as
  failed assertions, not parse crashes.

**Why.** S1 must remove the standalone gRPC package and its duplicate environment parser, leaving
gRPC over the shared configuration and backend seam in the combined optional package.

### CORE1 — Core dependency closure contains no transport/OTLP stack

**Actor.** An external repository verifier/CI reader inspecting the checkout's build
declarations and manifests through a Python process invocation.

**Boundary.** Repository files on disk: root `lakefile.lean`, root `lake-manifest.json`,
`test/lakefile.toml`, `test/lake-manifest.json`, `packages/api/lakefile.lean` /
`lake-manifest.json`, and root `Otel/` source file paths, read by
`test/OtelTest/scenarios/check_core_closure.py` from the repository root. The script reads files
only; it uses no network, clock, randomness, build tool, subprocess, or external state.

**Given.** A checkout at the S2 worktree state.

**When.** The verifier runs
`cd <repository root> && nix develop -c python3 test/OtelTest/scenarios/check_core_closure.py`
(the script resolves the repository root from its own location via
`Path(__file__).resolve().parents[3]`).

**Then.**

- Root `lakefile.lean` package `«leanin-otel»` requires exactly `«leanin-otel-api»` from path
  `packages/api` and `leanin` from git `https://github.com/scidonia/leanin` at rev/input
  `02b5feb520ee03e2a33eef7cb38591c84be6e70a`; it contains no requirement for `http`,
  `«transport-std»`, `«transport-leanin»`, `sc_tls`, `«leanin-grpc»`, or `protobuf` (checked on
  comment-stripped require declarations).
- Root `lake-manifest.json` package `«leanin-otel»` names only `leanin`, `«leanin-otel-api»`
  (`packages/api`, path, non-inherited) and inherited `«leanin-core»`; no package entry
  name/URL/subdir names `sc-http-lean`, `transport-std`, `transport-leanin`, `sc-tls-lean`,
  `sc_tls`, `leanin-grpc`, or `protobuf`, and every declared pin matches `lakefile.lean`.
- `test/lakefile.toml` requires only `leanin-otel` path `..` and `leanin` git pinned at the same
  rev, and declares no `-lssl`/`-lcrypto` link args (or any OpenSSL link arg);
  `test/lake-manifest.json` names only `leanin`, `«leanin-otel»` (`..`), inherited
  `«leanin-core»`, and inherited `«leanin-otel-api»` (`../packages/api`), with no
  `http`/`transport-std`/`transport-leanin`/`sc_tls`/`leanin-grpc`/`protobuf` entries.
- Root `Otel/Export/OtlpHttp.lean`, `Otel/Export/OtlpHttpBackend.lean`, `Otel/Export/Http.lean`,
  `Otel/Export/Http/`, `Otel/Export/Transport.lean`, and `Otel/Otlp/Protobuf.lean` are absent;
  root `Otel/Otlp.lean` remains and does not import `Otel.Otlp.Protobuf`; `packages/api` remains
  requiring only LeanIn and its manifest contains no HTTP/TLS/exporter package.
- The script carries same-run detector controls: its path/require/manifest detectors positively
  find existing `lakefile.lean`, `test/lakefile.toml`, and `packages/api/lakefile.lean`; a
  synthetic sentinel requirement/package name is not reported present; and the parser positively
  finds the existing `leanin` requirement in root `lakefile.lean` before asserting absence of
  omitted packages.
- The process prints `PASS <description>` / `FAIL <description>: <detail>` per relation and exits
  0 only when all hold, nonzero otherwise; unreadable or missing files are failed assertions, not
  crashes.

**Why.** The core SDK must be free of the HTTP/TLS/gRPC/protobuf dependency closure so
console/flat/file-only applications need no network stack.

### CORE2 — Default no-backend install warns on requested OTLP and still writes console/file output

**Actor.** A core-SDK application verifier running a compiled Lean scenario executable using the
public installation surface.

**Boundary.** Public `Otel.Config.parse` and `Otel.Install.installFromParseResult` with an
`Options` value using only default/seam-injected fields (no OTLP backend passed), injected
console writer, warning sink, fixed clock, error reporter, and a fresh temporary file path,
observed through the scenario executable's structured assertions, stdout `PASS CORE2` /
`FAIL CORE2: <detail>`, and exit status. It does not inspect private install/queue state or call
network services.

**Given.** A checkout with the S2 core SDK (no OTLP backend linked by default) and compiled
`s2-core-contract` executable. Environment list for `Otel.Config.parse`:
`OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:9`, `OTEL_TRACES_EXPORTER=console,otlp`,
`OTEL_LOGS_EXPORTER=file,otlp`, `OTEL_METRICS_EXPORTER=none`, `OTEL_CONSOLE_FORMAT=flat`,
`OTEL_FILE_PATH=<fresh temp dir>/app.log`, `OTEL_BSP_SCHEDULE_DELAY=0`,
`OTEL_METRIC_EXPORT_INTERVAL=0`. `Options` sets `clock := Clock.fixed`, `consoleWrite`, `warn`,
`errorReporter`, fixed `newTraceId`/`newSpanId`, and `stdoutWrite`/`stderrWrite` refs; no
`transport`/`otlpBackends` field is mentioned so the same scenario source compiles against the
base as well as S2. The only network endpoint is the closed loopback port `127.0.0.1:9` (never
reached in S2 default no-backend install).

**When.** The verifier runs `cd <repository root>/test && nix develop .. -c lake exe
s2-core-contract`, which parses the environment, installs with default `Options`, emits one span
and one log record, flushes with a bounded watchdog, and checks warnings, console/file output,
and error state.

**Then.**

- Install returns a non-inert bundle with `activeSignals == [Signal.traces, Signal.logs]` and
  warnings exactly `InstallWarning.unlinkedProtocol Signal.traces "http/json"`,
  `InstallWarning.unlinkedProtocol Signal.logs "http/json"`, and
  `InstallWarning.noExporter [Signal.metrics]` (parse warnings empty).
- The warn sink receives exactly the three rendered messages in order, including the explicit
  wording `traces: requested OTLP protocol 'http/json' has no linked backend; exporter omitted`
  (and the corresponding logs message); no OTLP exporter is built.
- Flush completes within the bounded watchdog; console output contains the emitted span line with
  `s2-core-span`; the temporary file contains the emitted flat JSON log row with
  `"signal":"log"` and `s2-core-log` body; the error reporter records no export failure; no
  network request is attempted (no OTLP backend exists).
- The executable exits 0 printing the exact line `PASS CORE2` and no line starting with `FAIL `;
  a violation prints `FAIL CORE2: <detail>` and exits nonzero.

**Why.** Core install must remain useful with console/flat/file only and must tell an application
explicitly when it requested OTLP without linking a backend.

### SELECT1 — Shared-config backend list selects HTTP JSON, HTTP protobuf or gRPC

**Actor.** An all-OTLP application verifier running the package scenario executable from
`packages/otlp` with the same passed backend list against loopback HTTP and gRPC peers.

**Boundary.** Public `Otel.Config.parse`, `Otel.Otlp.backends`, and
`Otel.Install.installFromParseResult` with `Options.otlpBackends := Otel.Otlp.backends`,
loopback plain-HTTP peer fixture, and loopback Go `otlp-peer` on `127.0.0.1:0`; observed through
structured assertions, stdout `PASS SELECT1` / `FAIL SELECT1: <detail>`, exit status, and
peer-recorded requests/state. No private fields, no external network, collector, or LLM.

**Given.** A checkout with the S2 `packages/otlp` package (HTTP JSON/protobuf and gRPC backends
and `Otel.Otlp.backends = [OtlpHttpBackend.backend, Otel.Grpc.backend]`), compiled
`backends-s2-contract` executable, stdlib-only Go `otlp-peer`, and stdlib-only Python HTTP peer
fixture that binds an ephemeral 127.0.0.1 port, prints a JSON ready line, records each request
(method, path, headers, body hex, body length) to a temporary JSONL, and responds `200 {}` for
`/v1/traces`; fresh temp directories; Go fixture environment `GOPROXY=off`, `GOSUMDB=off`,
`GOWORK=off`, `GOTOOLCHAIN=local`.

**When.** The verifier runs
`cd packages/otlp && nix develop ../.. -c lake exe backends-s2-contract` from the repository
checkout root, which for each of three shared-config environment lists
(`OTEL_TRACES_EXPORTER=otlp`, logs/metrics `none`, and `OTEL_EXPORTER_OTLP_PROTOCOL` set to
`http/json`, `http/protobuf`, then `grpc`) parses config via `Otel.Config.parse`, installs with
`Options.otlpBackends := Otel.Otlp.backends`, emits one deterministic trace span, flushes, and
inspects the corresponding loopback peer.

**Then.**

- `Otel.Otlp.backends` is one list containing an HTTP backend advertising both `.httpJson` and
  `.httpProtobuf` and a gRPC backend advertising `.grpc`; passing that same list to
  `Otel.Install` yields no unsupported/unlinked protocol warnings for the selected protocol and
  an active traces signal for each environment.
- `http/json` run: the HTTP peer records exactly one request, method `POST`, path `/v1/traces`,
  `Content-Type` header `application/json`, body UTF-8 parses as JSON with
  `resourceSpans[0].scopeSpans[0].spans[0].name == "select-json-span"` (structured parsed JSON,
  not substring); no gRPC connection is opened.
- `http/protobuf` run: the HTTP peer records exactly one request, method `POST`, path
  `/v1/traces`, `Content-Type` header `application/x-protobuf`, and raw request body bytes are
  byte-equal to `Otel.Otlp.Protobuf.encodeTraces [sampleSpan "select-protobuf-span"]`; no gRPC
  connection.
- `grpc` run: the Go peer records exactly one request path
  `/opentelemetry.proto.collector.trace.v1.TraceService/Export`, payload hex equal to
  `Otel.Otlp.Protobuf.encodeTraces [sampleSpan "select-grpc-span"]`, `wireValid == true`, and
  control state binds `connections == 1`, `streams == 1`.
- The executable exits 0 printing the exact line `PASS SELECT1` and no line starting with
  `FAIL `; a violation prints `FAIL SELECT1: <detail>` and exits nonzero.

**Why.** Passing `Otel.Otlp.backends` must let one application/binary choose any of the three
protocols from the single shared environment configuration.

### HTTP1 — Migrated HTTP/TLS implementation and suite live and run in the optional package

**Actor.** An external repository verifier/CI job confirming the migrated HTTP/TLS
implementation and contract suite live in the optional package and execute green there.

**Boundary.** Repository file tree read by a stdlib-only Python verifier plus one process
invocation from `packages/otlp` of the precompiled package test executable `lake exe otlp-suite`
(which drives loopback HTTP/TLS behavior, including the migrated `OtelTest.OtlpHttp` TLS
collector scenarios, with no external network). `tests/http` scenario/contract checks remain S3
scope and are not required to be edited for S2; existing `tests/http/tls_collector.py` and
`tests/http/certs/*` fixtures are read-only fixtures used by the migrated tests.

**Given.** A checkout containing the S2 `packages/otlp` moved HTTP/TLS modules and migrated
`packages/otlp/tests/OtelTest/OtlpHttp.lean` suite, root with old HTTP files removed, and local
build cache/dependencies; loopback-only TLS collector fixture and certs present.

**When.** The verifier runs
`cd <repository root> && nix develop -c python3 packages/otlp/tests/scenarios/check_s2_http.py`
(the script resolves the repository root via `Path(__file__).resolve().parents[4]`; if layout
relations hold it invokes `nix develop ../.. -c lake exe otlp-suite` with cwd `packages/otlp`,
capturing exit status and stdout/stderr; if layout fails it records FAIL and exits nonzero
without invoking a build).

**Then.**

- Layout assertions: `packages/otlp/Otel/Export/OtlpHttp.lean`,
  `OtlpHttpBackend.lean`, `Http.lean`, `Http/Types.lean`, `Http/TransportStd.lean`,
  `Transport.lean`, and `Otel/Otlp/Protobuf.lean` exist; root counterparts
  `Otel/Export/OtlpHttp.lean`, `OtlpHttpBackend.lean`, `Http.lean`, `Http/`, `Transport.lean`,
  `Otel/Otlp/Protobuf.lean` are absent; root `Otel/Otlp.lean` remains and does not import
  `Otel.Otlp.Protobuf`; `packages/otlp/tests/OtelTest/OtlpHttp.lean` exists, imports
  `Otel.Export.OtlpHttp` / `OtlpHttpBackend`, and contains the migrated TLS loopback collector
  coverage (fixture `tests/http/tls_collector.py` and certificate env usage); root
  `test/OtelTest/OtlpHttp.lean` is absent; `packages/otlp/lakefile.lean` declares the
  `Otel.Export.OtlpHttp` / `OtlpHttpBackend` / `Http*` / `Transport` / `Otel.Otlp.Protobuf`
  library roots; `tests/http/scenarios/tls_loopback.lean` is not required to be updated in S2.
- Process assertion: `otlp-suite` exits 0; stdout's final status line is exactly
  `ALL SUITES OK`; no line starts with `FAIL `; structured suite lines
  `suite otlphttp: ok (...)`, `suite collector: ok (...)`, `suite e2e: ok (...)`,
  `suite backend: ok (...)`, `suite install: ok (...)`, `suite console: ok (...)`, and
  `suite protobuf: ok (...)` each parse with `ok` and >0 checks (relations parsed by suite and
  count, not substring alone; exact counts are not pinned so adding checks does not break; a
  FAIL suite row or nonzero exit fails).
- The verifier prints `PASS <description>` / `FAIL <description>: <detail>` rows for layout and
  process relations and exits 0 only when all hold; same-run detector controls: the path
  detector positively finds existing base/S2 control files (`Otel/Config.lean`,
  `packages/otlp/Otel/Otlp/Backends.lean` when present or root `lakefile.lean`), the source
  detector positively finds `Otel.Export.OtlpHttp` in an existing file, and a synthetic missing
  sentinel is reported absent.
- Note: `tests/http.contract.md` and `tests/http` check scripts updated to the new layout are S3
  work; HTTP1 asserts only the package-owned migrated HTTP/TLS behavior and layout plus fixture
  reuse.

**Why.** The extracted package must own the HTTP/TLS transport and exporter behavior and its
migrated loopback/TLS suite must remain green independent of root transport dependencies.

### PINS1 — Package provenance pins, README pin table, toolchain and duplicate-parser absence

**Actor.** An external repository verifier/CI reader invoking the package pin check.

**Boundary.** `packages/otlp/tests/check_pins.py` reading `packages/otlp/lake-manifest.json`,
`packages/otlp/README.md`, `packages/otlp/lean-toolchain`, root `lean-toolchain`, and repository
paths under `packages/`, invoked from the repository root. The check reads files only; it uses no
network, clock, randomness, build tool, subprocess, or external state.

**Given.** A checkout containing `packages/otlp/lake-manifest.json`, the `packages/otlp/README.md`
pin table, the package and root toolchain files, no `packages/grpc` directory, and no
`Otel/Grpc/Config.lean` file.

**When.** The verifier runs
`cd <repository root> && nix develop -c python3 packages/otlp/tests/check_pins.py` from the
repository root.

**Then.**

- The manifest top-level package name is `«leanin-otel-otlp»`; its direct git entries are exactly
  `«leanin-grpc»` (`v0.2.1`, rev `9e0ff3af072a168b3a8003281e93884e581eb06c`), `http` (`v0.34.3`,
  rev `e51a749c06958cfa45f1b640d670bad9dcec1b6e`), `«transport-leanin»` (`v0.34.3`, same rev,
  subdir `packages/transport-leanin`), `«transport-std»` (`v0.34.3`, same rev, subdir
  `packages/transport-std`, non-inherited), `leanin` (`v0.36.0`, rev
  `02b5feb520ee03e2a33eef7cb38591c84be6e70a`), `sc_tls` (`v0.9.0`, rev
  `d6496a88f9a08288b9fb418a40144095175deb86`), and `protobuf` (`v0.4.0`, rev
  `406da521c0ebb47207be28e3d9ef738de95a4dd3`); inherited `binary` is a git entry at rev
  `c1adb7380ea3a538cd800bc5974a1fa05d8b488e`; the path entries are root `«leanin-otel»` at
  `../..`, inherited `«leanin-core»`, and inherited `«leanin-otel-api»` at `../../packages/api`.
- Every manifest `inputRev`/`rev` matches its tag and commit, and the `packages/otlp/README.md`
  pin table has no duplicate rows and matches the manifest row-by-row (label, tag, commit,
  manifest `inputRev`/`rev`, including the transitive `binary` entry).
- `packages/otlp/lean-toolchain` and root `lean-toolchain` are `leanprover/lean4:v4.35.0`.
- `packages/grpc` is absent and no file ending `Otel/Grpc/Config.lean` exists anywhere in the
  checkout.
- Same-run detector controls: the path detector positively finds existing
  `packages/otlp/lakefile.lean` and `Otel/Grpc/Client.lean`, reports a synthetic sentinel path
  absent, and `is_grpc_config_path` matches a synthetic `Otel/Grpc/Config.lean` path while
  rejecting `Otel/Grpc/Client.lean`.
- The script prints `PASS PINS1` and exits 0 only when all relations hold; any violation prints
  `FAIL PINS1: <detail>` and exits 1, reported as a failed assertion rather than a parse crash.

**Why.** The combined package's released provenance pins, README pin table, toolchain, and
deletion of the duplicate gRPC parser/config must remain verifiable after `packages/grpc`
removal.

### GATES1 — Package checks green independently

**Actor.** A CI/developer verifier invoking the repository and optional-package build/test gates.

**Boundary.** Process invocations from the repository root and package directories using the
listed commands: root `nix develop -c lake build` and `nix develop -c lake test`; `cd packages/otlp && nix develop ../.. -c lake build` and `nix develop ../.. -c lake test`; `cd packages/api && nix develop ../.. -c lake build`; `cd test/api-consumer && nix develop ../.. -c lake build`; `cd packages/journald && nix develop ../.. -c lake build`, `nix develop ../.. -c lake test`, and `nix develop ../.. -c python3 tests/check_isolation.py`; and pin checks `nix develop -c python3 tests/http/check_pins.py`, `nix develop -c python3 tests/http/check_transport_structure.py`, and `nix develop -c python3 packages/otlp/tests/check_pins.py`. The verifier script observes exit codes, `ALL SUITES OK` / `PASS` rows, and absence of `FAIL` lines per command; it uses no external network beyond loopback fixtures and performs no edits.

**Given.** A checkout containing the materialized root, `packages/api`, `packages/otlp`,
`packages/journald` and test consumer packages with their dependency libraries and loopback
fixtures, and local build caches.

**When.** The verifier runs
`cd <repository root> && nix develop -c python3 packages/otlp/tests/scenarios/check_s3_gates.py`,
which first checks layout prerequisites and then sequentially runs the gate commands with cwd per
package, capturing exit status and output summary, and reports one `PASS`/`FAIL` row per command.

**Then.**

- Layout prerequisites: `lakefile.lean`, `test/lakefile.toml`, `test/api-consumer/lakefile.toml`,
  `packages/api/lakefile.lean`, `packages/journald/tests/check_isolation.py`,
  `packages/otlp/lakefile.lean`, `packages/otlp/lean-toolchain`, and
  `packages/otlp/lake-manifest.json` exist; `packages/grpc` is absent.
- Every gate command exits 0; root `lake test` output ends with `ALL SUITES OK` and has no line
  starting `FAIL `; `packages/otlp` `lake test` output includes exact lines `PASS SMOKE-ECHO`,
  `PASS SMOKE-EMPTY`, `PASS CONFIG1`, `PASS EXPORT1`, `PASS BACKEND1`, `PASS ERROR1`,
  `PASS DEADLINE1`, `PASS CANCEL1`, `PASS EMPTY1`, `PASS TLS1`, ends with `ALL SUITES OK`, has no
  line starting `FAIL `, and parses suite rows `suite otlphttp: ok (<n> checks)`,
  `suite collector: ok (<n> checks)`, `suite e2e: ok (<n> checks)`,
  `suite backend: ok (<n> checks)`, `suite install: ok (<n> checks)`,
  `suite console: ok (<n> checks)`, and `suite protobuf: ok (<n> checks)` each with a positive
  check count; `packages/journald` `check_isolation.py` exits 0 with exact line
  `PASS ISOLATION1` and no `FAIL ` line, and its build/test commands exit 0; API and
  api-consumer builds exit 0; all three pin/structure checks exit 0 with no `FAIL ` lines and the
  package pin check prints exact line `PASS PINS1`.
- Any command failure reports one `FAIL <command>: exit=<status> detail=<detail>` row; missing
  layout prerequisites report `FAIL layout prerequisite ...` rows and skip the gate commands, and
  the script exits nonzero.
- Same-run detector controls: the path detector positively finds existing `lakefile.lean`,
  `test/lakefile.toml`, `packages/api/lakefile.lean`,
  `packages/journald/tests/check_isolation.py`, and `packages/journald/lakefile.lean` and reports
  a synthetic sentinel path absent; the process result parser positively parses control lines
  `PASS SMOKE-ECHO`, `PASS PINS1`, `suite control: ok (3 checks)`, and `ALL SUITES OK` and
  flags a control `FAIL ` line.

**Why.** The root gate plus the API, OTLP and journald package checks must remain green
independently with the new package layout and moved checks.
