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
`cd /home/maren/.omp/agent/work-dag/leanin-otel-0.3/x2/packages/otlp && nix develop ../.. -c lake exe grpc-s1-contract`,
which parses the environment through `Otel.Config.parse`, selects the gRPC backend from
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
`cd /home/maren/.omp/agent/work-dag/leanin-otel-0.3/x2 && nix develop -c python3 packages/otlp/tests/scenarios/check_removal.py`
(or, for the isolated base reconstruction, runs the same script from a fresh temporary copy of
base `03715b867acfbf546d1d372fa73c4eacd5b6e8f2` with its own path root resolution; the script
resolves repository root from its own location via `Path(__file__).resolve().parents[4]`).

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
