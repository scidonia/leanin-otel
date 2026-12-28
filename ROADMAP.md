# Roadmap: leanin-otel 0.1 — OpenTelemetry for LeanIn programs

`leanin-otel` is a Lean 4 package that gives LeanIn programs OpenTelemetry logs, traces and
metrics with collector-compatible OTLP/JSON over HTTP. The primary deployment is a collector
sidecar: the application posts traces, logs and metrics to the sidecar's HTTP receiver (default
`http://localhost:4318`, paths `/v1/traces`, `/v1/logs` and `/v1/metrics`). Console, flat-JSON and
file exporters cover local use.

## Decisions

- **One foundation, parallel delivery.** O1 establishes the package's public value model, trace
  context, clock, export records and semantic-convention keys, pinned to LeanIn v0.35.0. O2
  (wire encoders), O3 (export queue and exporter seam) and O4 (configuration and resources)
  depend only on O1 and are independent of each other. O6, O7 and O8 (tracing, logging and
  metrics SDKs) build on the export seam in parallel; O5 (concrete exporters) builds on the
  encoders and configuration; O9 adds LeanIn ambient-context integration on the SDKs; O10 adds
  the installation entry point, end-to-end collector check and docs. The parallel frontier is
  O2-O4, then O5-O8 with O9 alongside O5; O10 is the integration boundary.
- **OTLP/JSON over HTTP in 0.1.** The supported protocol is `http/json`; `http/protobuf` and
  gRPC are not implemented. An unsupported requested protocol produces a warning and does not
  silently fall back. The default transport carries plain `http://` requests over the Lean/Std
  socket stack; other schemes are reported as unsupported unless a caller supplies a transport
  through the injectable seam.
- **Export is off the request path.** Recording enqueues into a bounded queue with a documented
  overflow drop policy and a reported drop count; a background worker drains batches to the
  exporter. `flush` and `shutdown` are explicit. Exporter failures are reported with the
  operation and status, and never crash or block the producing task. There is no automatic
  retry loop in 0.1.
- **Environment semantics follow the deployment.** `OTEL_SDK_DISABLED=true` disables the SDK. A
  nonempty `OTEL_EXPORTER_OTLP_ENDPOINT` selects OTLP for all three signals unless a signal's
  exporter variable overrides it; a nonempty signal-specific endpoint (`..._TRACES_ENDPOINT`,
  `..._LOGS_ENDPOINT`, `..._METRICS_ENDPOINT`) selects OTLP only for that signal. A present but
  empty endpoint counts as unset, so `OTEL_EXPORTER_OTLP_ENDPOINT=""` disables endpoint-driven
  export. With no endpoint or exporter configured, installation returns inert handles and
  reports a warning instead of posting to an unintended address. The generic endpoint appends
  `/v1/traces`, `/v1/logs` or `/v1/metrics`; a signal-specific endpoint is used as written.
- **Context.** `Otel.SpanContext` is a fixed-width value with W3C `traceparent`/`tracestate`
  parsing and rendering. Explicit span handles work in every LeanIn execution form. Ambient
  propagation uses `LeanIn.Task.Local` from the start: O1 pins LeanIn v0.35.0 (#327/#328), and
  O9 adds the `Task.Async`/`EAsync`/`Pinned` combinators, service handler seeding and header
  propagation helpers. Protocol-package adapters (HTTP server/client, messaging) consume those
  helpers in their own repositories and are outside this roadmap.
- **Tests and gate.** Production modules import Lean and Std only, plus LeanIn in `Otel.LeanIn`;
  the JSON writer is in-package and no compiler-library import enters the library. Focused
  checks live in the `test/` Lake package and run with `nix develop -c lake test`; the collector
  gate is `nix develop -c lake build && nix develop -c lake test`. All production modules build
  with `warningAsError`. O9 shares `test/lakefile.toml` (LeanIn native externs and precompiled
  test modules), `test/OtelTest/Foundation.lean` (the F11 import audit permits LeanIn imports
  only in `Otel/LeanIn.lean` and `Otel/LeanIn/`) and `AGENTS.md` (the LeanIn import reservation
  and contract-suite location wording are updated once O9 exists) with O1; the ownership
  decisions are recorded as amendment revisions 2 and 3. O10 also shares `AGENTS.md` to narrow
  the test wording: tests may use loopback sockets and local temporary directories but never
  external network or external state; recorded as amendment revision 4.

## LeanIn baseline

O1 pins the `scidonia/leanin` `v0.35.0` release, which contains #327 (carry `Task.Local`
through compiled machines and awaited op contexts) and #328 (add typed `TraceContext` to
`Task.Local`). The release is published as tag `v0.35.0` at merge
`919801f4aae2acb81992d727fce05d5dc84fe33e`. It provides `LeanIn.TraceContext`, the additive
`Task.Local.traceContext` field with the legacy `trace` string kept, hidden `Local` propagation
through generated machines, awaited op contexts and pinned routes, and per-entry `Local` service
handlers (`HandlerWithLocal`, `Service.handlerWithLocal`, `Service.newWithLocal`). The package
pins that release from the first commit; O9 consumes the surface.

## Kickoff parameters

Collector `dag/otel-0.1`, base `main`, merge `merge`, item delivery `branch`, CI `advisory`,
gate `nix develop -c lake build && nix develop -c lake test`. The repository needs an initial
commit on `main` before the collector branch is cut. If a GitHub remote and per-item pull
requests are wanted, set `delivery` to `pr` at kickoff.

```json
{
  "version": 2,
  "amendments": [
    {
      "revision": 2,
      "source": "#proposal",
      "reason": "Share test/lakefile.toml and test/OtelTest/Foundation.lean with O9 so Otel.LeanIn tests can link LeanIn externs and the F11 import audit permits LeanIn imports only in the O9 module.",
      "changes": [
        {
          "item": "O9",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "Otel/LeanIn.lean",
            "Otel/LeanIn",
            "test/OtelTest/LeanIn.lean",
            "test/OtelTest/LeanIn",
            "test/OtelTest.lean"
          ],
          "to": [
            "Otel/LeanIn.lean",
            "Otel/LeanIn",
            "test/OtelTest/LeanIn.lean",
            "test/OtelTest/LeanIn",
            "test/OtelTest.lean",
            "test/lakefile.toml",
            "test/OtelTest/Foundation.lean"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 3,
      "source": "#proposal",
      "reason": "Share AGENTS.md with O9 to correct stale LeanIn import reservation and test suite location claims after O9 introduces Otel/LeanIn and nested LeanIn suites.",
      "changes": [
        {
          "item": "O9",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "Otel/LeanIn.lean",
            "Otel/LeanIn",
            "test/OtelTest/LeanIn.lean",
            "test/OtelTest/LeanIn",
            "test/OtelTest.lean",
            "test/lakefile.toml",
            "test/OtelTest/Foundation.lean"
          ],
          "to": [
            "Otel/LeanIn.lean",
            "Otel/LeanIn",
            "test/OtelTest/LeanIn.lean",
            "test/OtelTest/LeanIn",
            "test/OtelTest.lean",
            "test/lakefile.toml",
            "test/OtelTest/Foundation.lean",
            "AGENTS.md"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 4,
      "source": "#proposal",
      "reason": "Share AGENTS.md with O10 to narrow the test network/filesystem claim: loopback sockets and local temp directories are used, external network and external state are forbidden.",
      "changes": [
        {
          "item": "O10",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "Otel/Install.lean",
            "Otel.lean",
            "README.md",
            "test/OtelTest.lean",
            "test/OtelTest/Install.lean",
            "test/OtelTest/Collector.lean",
            "test/OtelTest/E2E.lean"
          ],
          "to": [
            "Otel/Install.lean",
            "Otel.lean",
            "README.md",
            "test/OtelTest.lean",
            "test/OtelTest/Install.lean",
            "test/OtelTest/Collector.lean",
            "test/OtelTest/E2E.lean",
            "AGENTS.md"
          ],
          "basis": "shared-surface"
        }
      ]
    }
  ],
  "collector": "dag/otel-0.1",
  "base": "main",
  "merge": "merge",
  "delivery": "branch",
  "ci": "advisory",
  "gate": "nix develop -c lake build && nix develop -c lake test",
  "interfaces": [
    {
      "id": "ATTR",
      "name": "attribute values and attribute lists",
      "owner": "O1",
      "surface": [
        "Otel/Value.lean"
      ]
    },
    {
      "id": "TCTX",
      "name": "W3C trace context and identifiers",
      "owner": "O1",
      "surface": [
        "Otel/TraceContext.lean"
      ]
    },
    {
      "id": "CLOCK",
      "name": "injectable time source",
      "owner": "O1",
      "surface": [
        "Otel/Clock.lean"
      ]
    },
    {
      "id": "DATA",
      "name": "immutable export records",
      "owner": "O1",
      "surface": [
        "Otel/Data.lean"
      ]
    },
    {
      "id": "SEM",
      "name": "semantic convention keys",
      "owner": "O1",
      "surface": [
        "Otel/Conventions.lean"
      ]
    },
    {
      "id": "OTLP",
      "name": "OTLP JSON encoders",
      "owner": "O2",
      "surface": [
        "Otel/Json.lean",
        "Otel/Otlp.lean"
      ]
    },
    {
      "id": "EXPORT",
      "name": "exporter seam, bounded batch queue and capture",
      "owner": "O3",
      "surface": [
        "Otel/Export.lean",
        "Otel/Testing.lean"
      ]
    },
    {
      "id": "CONFIG",
      "name": "environment configuration and resource detection",
      "owner": "O4",
      "surface": [
        "Otel/Config.lean",
        "Otel/Resource.lean"
      ]
    },
    {
      "id": "EXPORTERS",
      "name": "concrete OTLP HTTP, console, flat and file exporters",
      "owner": "O5",
      "surface": [
        "Otel/Export/Transport.lean",
        "Otel/Export/OtlpHttp.lean",
        "Otel/Export/Console.lean",
        "Otel/Export/Flat.lean",
        "Otel/Export/File.lean"
      ]
    },
    {
      "id": "TRACE",
      "name": "span handle and tracing provider",
      "owner": "O6",
      "surface": [
        "Otel/Span.lean",
        "Otel/Tracer.lean"
      ]
    },
    {
      "id": "LOG",
      "name": "logger and log records",
      "owner": "O7",
      "surface": [
        "Otel/Log.lean"
      ]
    },
    {
      "id": "METRICS",
      "name": "metric instruments and aggregation",
      "owner": "O8",
      "surface": [
        "Otel/Metrics.lean"
      ]
    },
    {
      "id": "LEANIN",
      "name": "LeanIn Local context, span combinators and propagation helpers",
      "owner": "O9",
      "surface": [
        "Otel/LeanIn.lean"
      ]
    }
  ],
  "settlements": [],
  "items": [
    {
      "id": "O1",
      "title": "Core telemetry model and package foundation",
      "outcome": "leanin-otel is a Lean 4.35 Lake package with a Nix dev shell, a separate test package and warningAsError on, pinned to LeanIn v0.35.0 (release commit 919801f4aae2acb81992d727fce05d5dc84fe33e), exposing Otel.Value/Attributes, fixed-width TraceId/SpanId/SpanContext with W3C traceparent and tracestate parsing and rendering, Otel.Clock, immutable export records in Otel.Data (SpanData, LogRecord, Resource, Scope and metric point records) and semantic-convention key constants in Otel.Conventions. Foundation checks pass; production modules import no compiler library.",
      "dependsOn": [],
      "ownedPaths": [
        ".gitignore",
        "LICENSE",
        "NOTICE",
        "AGENTS.md",
        "lean-toolchain",
        "lakefile.lean",
        "lake-manifest.json",
        "flake.nix",
        "flake.lock",
        "test/lean-toolchain",
        "test/lakefile.toml",
        "test/lake-manifest.json",
        "Otel.lean",
        "Otel/Value.lean",
        "Otel/TraceContext.lean",
        "Otel/Clock.lean",
        "Otel/Data.lean",
        "Otel/Conventions.lean",
        "test/OtelTest.lean",
        "test/OtelTest/Foundation.lean",
        "test/OtelTest/Conventions.lean"
      ],
      "overlap": "advisory",
      "order": 1,
      "overlapNote": "Otel.lean takes additive imports shared with O10 and test/OtelTest.lean additive suite entries shared with O2-O8, O9 and O10; advisory because the edits are independent lines merged as textual glue.",
      "profile": "Assurance",
      "workflow": "build-first",
      "evidence": [
        "foundation suite: traceparent and tracestate round-trip and refusals (zero ids, uppercase, bad version, malformed), id hex formatting and nonzero random ids, attribute and value coercions, clock and record construction, semantic-convention key checks",
        "root and test Lake manifests materially resolve LeanIn to the v0.35.0 release commit 919801f4aae2acb81992d727fce05d5dc84fe33e; the pinned tree contains LeanIn/TraceContext.lean, Task.Local.traceContext and Service.handlerWithLocal",
        "nix develop -c lake build and nix develop -c lake test green on the scaffold; production import audit shows no Lean compiler-library import"
      ],
      "commit": "otel: add core value, trace context and export records"
    },
    {
      "id": "O2",
      "title": "OTLP/JSON encoders",
      "outcome": "Otel.Json renders JSON without the compiler library, and Otel.Otlp.encodeTraces, encodeLogs and encodeMetrics emit collector-acceptable OTLP/JSON: lowercase-hex trace and span ids, 64-bit integers as decimal strings, resource and scope envelopes, span kind, status, events and links, AnyValue arrays, kvlist and non-finite doubles, and sum, gauge and histogram metric data with temporality and explicit bounds. Empty resources, scopes and attributes produce valid envelopes.",
      "dependsOn": [
        "O1"
      ],
      "ownedPaths": [
        "Otel/Json.lean",
        "Otel/Otlp.lean",
        "test/OtelTest/Otlp.lean",
        "test/OtelTest.lean"
      ],
      "consumes": [
        "ATTR",
        "TCTX",
        "DATA"
      ],
      "overlap": "advisory",
      "order": 2,
      "overlapNote": "test/OtelTest.lean takes additive imports and suite entries shared with O1, O3-O8, O9 and O10; advisory because the edits are independent lines merged as textual glue.",
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "golden payload bytes plus field-level checks in test/OtelTest/Otlp.lean for traces, logs and metrics: hex ids, int64 strings, resource and scope envelope, events, links and status, AnyValue variants, gauge, sum and histogram temporality and buckets",
        "nix develop -c lake build and nix develop -c lake test green with warningAsError"
      ],
      "commit": "otel: add OTLP JSON encoders"
    },
    {
      "id": "O3",
      "title": "Export queue, exporter seam and in-memory capture",
      "outcome": "Otel.Export defines a structured ExportError and a signal-record exporter seam plus a bounded batch queue per signal: recording enqueues without blocking, overflow follows a documented drop policy and increments a reported drop count, a background worker drains batches with configured batch size and delay, exporter failures are reported with operation and details without crashing the process, flush waits for queued and in-flight batches, and shutdown stops the worker once. Otel.Testing provides an in-memory capturing exporter and a manual clock for deterministic tests.",
      "dependsOn": [
        "O1"
      ],
      "ownedPaths": [
        "Otel/Export.lean",
        "Otel/Testing.lean",
        "test/OtelTest/Export.lean",
        "test/OtelTest/Testing.lean",
        "test/OtelTest.lean"
      ],
      "consumes": [
        "DATA",
        "CLOCK"
      ],
      "overlap": "advisory",
      "order": 3,
      "overlapNote": "test/OtelTest.lean takes additive imports and suite entries shared with O1, O2, O4-O8, O9 and O10; advisory because the edits are independent lines merged as textual glue.",
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "export suite: a blocked exporter does not block enqueue; overflow drops are counted and reported; concurrent producers lose no accepted record; flush and shutdown ordering and idempotent shutdown; exporter rejection and synchronous exception surface through the reporting path",
        "capture suite: in-memory exporter returns exactly the recorded spans, logs and metrics; manual clock gives deterministic timestamps"
      ],
      "commit": "otel: add bounded export queue and capture exporter"
    },
    {
      "id": "O4",
      "title": "Environment configuration and resource detection",
      "outcome": "Otel.Config parses standard OTEL_* configuration into a typed config plus collected warnings: SDK disable, per-signal exporters (none, otlp, console, flat, file; comma-separated) and endpoint-gated defaults, generic and signal-specific OTLP endpoints with path rules and empty-as-unset, http/json protocol with other protocols warned and not approximated, generic and signal-specific headers and timeouts, batch size, delay, queue and timeout settings, metric export interval and timeout, console format and file settings, trace sampler always_on, always_off and traceidratio with unsupported samplers warned, service name and resource attributes with precedence. Otel.Resource builds service.name, telemetry.sdk.name/language/version and user attributes with percent-decoding.",
      "dependsOn": [
        "O1"
      ],
      "ownedPaths": [
        "Otel/Config.lean",
        "Otel/Resource.lean",
        "test/OtelTest/Config.lean",
        "test/OtelTest/Resource.lean",
        "test/OtelTest.lean"
      ],
      "consumes": [
        "ATTR",
        "SEM"
      ],
      "overlap": "advisory",
      "order": 4,
      "overlapNote": "test/OtelTest.lean takes additive imports and suite entries shared with O1-O3, O5-O8, O9 and O10; advisory because the edits are independent lines merged as textual glue.",
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "config and resource suite with table-driven env cases: empty versus unset endpoints, generic versus signal-specific enablement, endpoint path resolution with and without trailing slash, exporter lists and none, unsupported protocol warning, headers, timeouts, batch and metric settings, sampler parsing, resource precedence and percent-decoding",
        "nix develop -c lake build and nix develop -c lake test green"
      ],
      "commit": "otel: parse OTel environment config and resources"
    },
    {
      "id": "O5",
      "title": "OTLP/HTTP, console, flat and file exporters",
      "outcome": "Concrete exporters consume Otel.Config and the exporter seam: Otel.Export.OtlpHttp POSTs OTLP/JSON to each configured signal URL with configured headers and timeout through an injectable Transport seam and a default HTTP/1.1 plain-http transport over Std.Async sockets, returning structured errors for non-2xx status and transport failures; Console renders pretty text, OTLP JSON or flat JSON lines; Flat provides the documented flat-JSON row vocabulary; File writes rotating JSONL segments. Every exporter handles all three signals or reports an explicit refusal; no signal is silently ignored.",
      "dependsOn": [
        "O2",
        "O3",
        "O4"
      ],
      "ownedPaths": [
        "Otel/Export/",
        "test/OtelTest/OtlpHttp.lean",
        "test/OtelTest/Console.lean",
        "test/OtelTest/File.lean",
        "test/OtelTest.lean"
      ],
      "consumes": [
        "OTLP",
        "EXPORT",
        "CONFIG",
        "DATA"
      ],
      "overlap": "advisory",
      "order": 5,
      "overlapNote": "test/OtelTest.lean takes additive imports and suite entries shared with O1-O4, O6-O8, O9 and O10; advisory because the edits are independent lines merged as textual glue.",
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "fake-transport checks for method, URL, headers, body and timeout for traces, logs and metrics, and for 2xx, non-2xx and transport-failure reporting; loopback plain-http check with the default transport",
        "golden checks for console pretty, OTLP JSON and flat JSON output; file rotation checks across max size and max segments; suite green under lake test"
      ],
      "commit": "otel: add OTLP HTTP, console, flat and file exporters"
    },
    {
      "id": "O6",
      "title": "Tracing SDK",
      "outcome": "Otel.Span and Otel.Tracer provide inert and active span handles, attribute, event, link, name, status and exception recording, idempotent end, a TracerProvider configured with scope, resource, clock, sampler and export queue, explicit parent context resolution, child spans inheriting trace id and sampled flags, and sampling by always_on, always_off or traceidratio. Sampled spans are offered non-blockingly to the export queue on end; sampled-out spans carry valid context without export; inert handles are cheap and safe no-ops.",
      "dependsOn": [
        "O3"
      ],
      "ownedPaths": [
        "Otel/Span.lean",
        "Otel/Tracer.lean",
        "test/OtelTest/Trace.lean",
        "test/OtelTest.lean"
      ],
      "consumes": [
        "ATTR",
        "TCTX",
        "CLOCK",
        "DATA",
        "EXPORT"
      ],
      "overlap": "advisory",
      "order": 6,
      "overlapNote": "test/OtelTest.lean takes additive imports and suite entries shared with O1-O5, O7, O8, O9 and O10; advisory because the edits are independent lines merged as textual glue.",
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "trace suite: span lifecycle with attributes, events, links, status, exception and end-once; parent and child ids; sampler always_off and deterministic traceidratio; sampled-out context propagation without export; inert no-op; concurrent recording safety; non-blocking enqueue on end",
        "nix develop -c lake build and nix develop -c lake test green"
      ],
      "commit": "otel: add tracing SDK"
    },
    {
      "id": "O7",
      "title": "Logging SDK",
      "outcome": "Otel.Log defines OTel severity numbers and text with trace through fatal helpers, a Logger and LoggerProvider bound to scope, resource, clock and export queue, records with structured body, attributes, explicit or clock-supplied timestamps, observed time and optional SpanContext trace and span correlation fields, non-blocking delivery to the export queue and inert no-op handles.",
      "dependsOn": [
        "O3"
      ],
      "ownedPaths": [
        "Otel/Log.lean",
        "Otel/Log/",
        "test/OtelTest/Log.lean",
        "test/OtelTest.lean"
      ],
      "consumes": [
        "ATTR",
        "TCTX",
        "CLOCK",
        "DATA",
        "EXPORT"
      ],
      "overlap": "advisory",
      "order": 7,
      "overlapNote": "test/OtelTest.lean takes additive imports and suite entries shared with O1-O6, O8, O9 and O10; advisory because the edits are independent lines merged as textual glue.",
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "log suite: severity number and text mapping, structured body and attributes, timestamp injection and observed time, trace and span correlation fields, inert no-op, concurrent logging safety, non-blocking queue delivery",
        "nix develop -c lake build and nix develop -c lake test green"
      ],
      "commit": "otel: add logging SDK"
    },
    {
      "id": "O8",
      "title": "Metrics SDK",
      "outcome": "Otel.Metrics provides Counter, UpDownCounter, Histogram with explicit bucket bounds and Gauge instruments from a MeterProvider bound to scope, resource, clock, temporality and export queue. It aggregates cumulative and delta sums, gauge last values, and histogram count, sum, min, max and bucket counts with attribute-order-insensitive grouping, collects on flush and on the configured interval, resets delta state at collection, and offers MetricData non-blockingly to the export queue; when unconfigured it yields inert no-op instruments.",
      "dependsOn": [
        "O3"
      ],
      "ownedPaths": [
        "Otel/Metrics.lean",
        "Otel/Metrics/",
        "test/OtelTest/Metrics.lean",
        "test/OtelTest.lean"
      ],
      "consumes": [
        "ATTR",
        "CLOCK",
        "DATA",
        "EXPORT"
      ],
      "overlap": "advisory",
      "order": 8,
      "overlapNote": "test/OtelTest.lean takes additive imports and suite entries shared with O1-O7, O9 and O10; advisory because the edits are independent lines merged as textual glue.",
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "metrics suite: counter, updown counter, gauge and histogram aggregation including bucket boundaries, count, sum, min and max; attribute grouping independent of attribute order; cumulative versus delta collection and reset; periodic and flush collection; concurrent record safety; inert no-op path",
        "nix develop -c lake build and nix develop -c lake test green"
      ],
      "commit": "otel: add metrics SDK"
    },
    {
      "id": "O9",
      "title": "LeanIn ambient context, span combinators and propagation",
      "outcome": "Otel.LeanIn converts between Otel.SpanContext and LeanIn.TraceContext carried in Task.Local.traceContext, setting the legacy trace string to the same W3C traceparent with documented precedence. It provides withSpan and inSpan combinators for Task.Async and EAsync that start and end spans, install the child context through Async.withLocal so compiled async def machines and awaited op contexts observe it, record error status and exceptions on raise, and restore the enclosing Local; a Pinned wrapper using the pinned route's propagated Local; a helper for reading the active context inside compiled machines; a wrapper for Service handlers that seeds per-entry Local through HandlerWithLocal, Service.handlerWithLocal and Service.newWithLocal; and header-agnostic W3C traceparent and tracestate extract and inject helpers. No-op handles remain safe.",
      "dependsOn": [
        "O6",
        "O7",
        "O8"
      ],
      "ownedPaths": [
        "Otel/LeanIn.lean",
        "Otel/LeanIn",
        "test/OtelTest/LeanIn.lean",
        "test/OtelTest/LeanIn",
        "test/OtelTest.lean",
        "test/lakefile.toml",
        "test/OtelTest/Foundation.lean",
        "AGENTS.md"
      ],
      "consumes": [
        "TCTX",
        "TRACE",
        "LOG",
        "METRICS"
      ],
      "overlap": "advisory",
      "order": 9,
      "overlapNote": "test/OtelTest.lean takes additive imports and suite entries shared with O1-O8 and O10; advisory because the edits are independent lines merged as textual glue.",
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "LeanIn behavior checks: Async.withLocal at entry reaches a compiled async def machine and its awaited op context; per-op withLocal scope and restore; withSpan on Task.Async and EAsync success and raised-error status and exception; Pinned wrapper; Service per-entry Local through HandlerWithLocal; traceparent and tracestate extract and inject round-trip; no-op path",
        "nix develop -c lake build and nix develop -c lake test green"
      ],
      "commit": "otel: integrate LeanIn ambient context and span combinators"
    },
    {
      "id": "O10",
      "title": "Installation entry point, collector end-to-end check and docs",
      "outcome": "Otel.Install turns parsed configuration and resources into a telemetry bundle of Tracer, Logger and Meter over the configured exporters and queues, with flush and shutdown, inert handles and a reported warning when disabled or no exporter is configured, and per-signal enablement honouring empty-as-unset and signal-specific endpoints. An end-to-end check drives a LeanIn program against a loopback HTTP collector and verifies one span, one correlated log and one metric arrive on /v1/traces, /v1/logs and /v1/metrics with resource, scope, hex ids and int64 strings. Otel.lean re-exports the full public API and README.md documents installation, environment variables, sidecar wiring, export semantics and explicit versus ambient context.",
      "dependsOn": [
        "O5",
        "O6",
        "O7",
        "O8",
        "O9"
      ],
      "ownedPaths": [
        "Otel/Install.lean",
        "Otel.lean",
        "README.md",
        "test/OtelTest.lean",
        "test/OtelTest/Install.lean",
        "test/OtelTest/Collector.lean",
        "test/OtelTest/E2E.lean",
        "AGENTS.md"
      ],
      "consumes": [
        "ATTR",
        "DATA",
        "CONFIG",
        "EXPORT",
        "EXPORTERS",
        "TRACE",
        "LOG",
        "METRICS",
        "LEANIN"
      ],
      "overlap": "advisory",
      "order": 10,
      "overlapNote": "Otel.lean takes additive re-export lines shared with O1 and test/OtelTest.lean additive suite entries shared with O1-O8 and O9; advisory because the edits are independent lines merged as textual glue.",
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "install suite: disabled mode, empty endpoint inert with one warning, signal-specific endpoint enables only that signal, generic endpoint configures all, unsupported protocol warned, explicit exporter lists, resource attributes, flush and shutdown",
        "loopback collector end-to-end check: span, correlated log and metric payloads arrive on the three signal paths with expected resource, scope, hex ids, int64 strings and metric value",
        "README claims checked against the runnable commands and end-to-end check; full gate nix develop -c lake build && nix develop -c lake test green"
      ],
      "commit": "otel: add install entry point, collector check and docs"
    }
  ]
}
```
