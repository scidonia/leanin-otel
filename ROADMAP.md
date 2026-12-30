# Roadmap: leanin-otel 0.5 — messaging conventions and export timeouts

This roadmap covers the next two open items after the v0.4.0 Observer release: the non-HTTP
messaging adapter contract and typed messaging conventions (issue #10), and enforcement of the
parsed batch/metric export timeouts (issue #11). The 0.1–0.4 deliveries remain in git history.

## Decisions

- **Non-HTTP adapters use the emission API directly.** Messaging libraries such as `nats-lean`
  depend only on `leanin-otel-api` (`packages/api`) and emit through `Otel.Tracer`, `Otel.Span`,
  and `Otel.LeanIn`; they do not require `Otel.Observer`, the root SDK or exporters. The
  documented contract defines span parenting, per-delivery `Task.Local`/`Pinned.local` handling,
  W3C propagation, bounded attributes, status/error mapping, and opt-in inert behavior.
- **Messaging conventions follow current OTel semconv.** Add typed `Otel.Conventions` constants
  for the current messaging attribute names, including `messaging.system.name`,
  `messaging.operation.type`, `messaging.operation.name`, destination/template/subscription and
  consumer-group names, message id/count/size/conversation attributes, and `error.type`; note the
  existing `messaging.system`/`messaging.operation` constants as deprecated aliases. Operation
  types are `create`, `send`, `receive`, `process`, `settle`; system-specific operation names are
  bounded values such as `publish`, `ack`, `nack`, `term`, `fetch`, `request`, `reply`.
- **Bounded destination policy.** Prefer `messaging.destination.template` for patterned or
  variable subjects; use `messaging.destination.name` only for low-cardinality configured
  literals, `messaging.destination.subscription.name` for named subscriptions and
  `messaging.consumer.group.name` for queue groups. Message identifiers stay on per-message
  spans, batch counts on batch operations, and no raw identifiers, payloads, credentials or
  unbounded error text are recorded.
- **Configured export timeouts are enforced.** `OTEL_BSP_EXPORT_TIMEOUT` (trace/log batch export
  attempts) and `OTEL_METRIC_EXPORT_TIMEOUT` (metric collection/export attempts) bound the
  respective queue/provider export operations, with `0` disabling the deadline. A timeout is a
  structured export failure, is reported through the normal error path, does not corrupt queue
  state, and cannot wedge `flush` or `shutdown`. Per-request OTLP protocol deadlines from
  `OTEL_EXPORTER_OTLP_*_TIMEOUT` remain distinct.
- **Shared documentation is advisory overlap.** M1 and T1 both update `README.md`,
  `docs/packages.md`, and `test/OtelTest.lean` in disjoint prose/suite regions; the conductor
  resolves any textual glue at landing while each item owns its own code and tests.
- **Tests and gate.** The collector gate remains `nix develop -c lake build && nix develop -c
  lake test`. Tests use deterministic fake exporters/clocks and local files only; no external
  network or external filesystem state. Optional packages keep their own manifests and tests.

## Kickoff parameters

Collector `dag/otel-0.5`, base `main`, merge `merge`, item delivery `branch`, CI `advisory`,
gate `nix develop -c lake build && nix develop -c lake test`.

```json
{
  "version": 2,
  "collector": "dag/otel-0.5",
  "base": "main",
  "merge": "merge",
  "delivery": "branch",
  "ci": "advisory",
  "gate": "nix develop -c lake build && nix develop -c lake test",
  "interfaces": [],
  "settlements": [],
  "items": [
    {
      "id": "M1",
      "title": "Define the non-HTTP messaging adapter contract and typed messaging conventions",
      "outcome": "leanin-otel-api documents and supports the API-only non-HTTP/messaging adapter contract (direct Tracer/Span/LeanIn emission, per-delivery Local/parent handling, W3C propagation, bounded attributes, status/error mapping, inert behavior, no Observer dependency), and Otel.Conventions exposes typed constants for the current OTel messaging semantic conventions with deprecation notes for the old messaging.system/messaging.operation names and the agreed operation and destination policies; a messaging library can depend on leanin-otel-api alone and follow the contract.",
      "dependsOn": [],
      "ownedPaths": [
        "packages/api/",
        "test/OtelTest/Conventions.lean",
        "test/OtelTest/Messaging.lean",
        "test/OtelTest.lean",
        "test/api-consumer/",
        "README.md",
        "docs/packages.md"
      ],
      "overlap": "advisory",
      "overlapNote": "README.md, docs/packages.md and test/OtelTest.lean are shared with T1; edits are in disjoint sections and the conductor resolves textual glue at landing",
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "Otel.Conventions contains the typed messaging constants and tests pin their names and the deprecated/current distinction",
        "API-package documentation defines the non-HTTP/messaging adapter contract, including per-delivery Local/parent handling, bounded destination/message policy and no Observer dependency",
        "API standalone build, api-consumer fixture and root lake build/test are green"
      ],
      "commit": "otel: define messaging adapter contract and conventions"
    },
    {
      "id": "T1",
      "title": "Enforce the configured batch and metric export timeouts",
      "outcome": "Trace/log batch export attempts honor OTEL_BSP_EXPORT_TIMEOUT (Config.batch.exportTimeoutMs) and metric collection/export attempts honor OTEL_METRIC_EXPORT_TIMEOUT (Config.metricExportTimeoutMs), with 0 disabling the deadline; a timed-out export is reported as a structured export failure, does not corrupt queue state, and does not wedge flush or shutdown, with deterministic fake-exporter tests and updated documentation.",
      "dependsOn": [],
      "ownedPaths": [
        "Otel/Config.lean",
        "Otel/Export.lean",
        "Otel/Install.lean",
        "Otel/Tracer/Provider.lean",
        "Otel/Log/Provider.lean",
        "Otel/Metrics/Provider.lean",
        "test/OtelTest/Export.lean",
        "test/OtelTest/Config.lean",
        "test/OtelTest/Install.lean",
        "test/OtelTest/Log.lean",
        "test/OtelTest/Metrics.lean",
        "test/OtelTest/Trace.lean",
        "test/OtelTest.lean",
        "README.md",
        "docs/packages.md"
      ],
      "overlap": "advisory",
      "overlapNote": "README.md, docs/packages.md and test/OtelTest.lean are shared with M1; edits are in disjoint timeout prose/test-registration regions and the conductor resolves textual glue at landing",
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "deterministic fake blocking-exporter tests show trace/log batch exports respect a nonzero OTEL_BSP_EXPORT_TIMEOUT, metric exports respect OTEL_METRIC_EXPORT_TIMEOUT, and 0 disables the deadline",
        "timed-out exports are reported as structured errors, queue state remains recoverable, and flush/shutdown do not hang",
        "root lake build/test and affected provider/install suites are green, and README/docs no longer claim the timeouts are stored but unenforced"
      ],
      "commit": "otel: enforce export timeout configuration"
    }
  ]
}
```
