# Roadmap: leanin-otel 0.2 — instrumentation foundations

This roadmap covers the follow-up work opened as issues #1–#7: splitting the emission API from
the SDK, late-bound installation, multi-sink logging and journald, OTLP protobuf and optional
gRPC, replacing the hand-written HTTP transport with `sc-http-lean`, and publishing the
protocol-adapter telemetry contract. The 0.1 delivery remains in git history.

## Decisions

- **API-only package boundary.** `packages/api` is the narrow emission package (`leanin-otel-api`)
  and must not depend on exporters, `Otel.Install`, `sc-http-lean`, or `leanin-grpc`. The root
  `leanin-otel` package keeps SDK providers, queues, exporters, configuration and installation.
  Protocol packages can then depend on the API without creating a cycle when they are also used
  as exporter transports. The API package lakefile's explicit module globs are a shared surface
  for items that add API modules: A2 shares `packages/api/lakefile.lean` to register
  `Otel.Global` and `Otel.Telemetry` (amendment revision 2), and later API-module items record
  the same shared-surface amendment when they land. The root lakefile's explicit module globs
  are likewise shared for new SDK modules: P1 shares `lakefile.lean` to register
  `Otel.Otlp.Protobuf` (amendment revision 3). A2 shares `test/OtelTest/Collector.lean` and
  `test/OtelTest/E2E.lean` with its existing `test/OtelTest/Install.lean` ownership to qualify
  the caller references made ambiguous by the new API `Otel.Telemetry` export (amendments
  revisions 4 and 5). U1 shares `README.md` and `AGENTS.md` to update the package count,
  dev-shell tool list, pin-file inventory, package guidance and gate claims for the third
  `packages/grpc` package (amendments revisions 6 and 7). L1 and T1 also share
  `packages/api/lakefile.lean` to register `Otel.Sink` and `Otel.Observer` (amendment
  revision 8). H1 shares `test/lakefile.toml` and `test/lake-manifest.json` for the OpenSSL
  link arguments and inherited sc-http-lean/sc_tls dependencies required by the root gate
  (amendment revision 9). H1 also owns `tests/http.contract.md` and `tests/http/` for its
  Assurance behavior contract and fixtures (amendment revision 10). H1 also shares
  `Otel/Log/Provider.lean` to convert that module to
  non-`module` style alongside the HTTP adapter conversion (amendment revision 11). G1 shares
  `README.md` and `AGENTS.md` to distinguish the root SDK's HTTP-only limits from the optional
  `packages/grpc` OTLP/gRPC exporters and TLS support (amendment revision 12). J1 shares
  `README.md` and `AGENTS.md` to add the optional `packages/journald` package to the package
  count, overview, tracked manifests, warningAsError and gate guidance (amendment revision 13).
- **Late binding without abandoning explicit handles.** The API package provides inert defaults
  and an explicit optional global/current telemetry slot that `Otel.Install` can populate at
  startup. Explicit handles remain the deterministic path for tests and embedding and override
  the global slot. Metrics instruments follow the documented ordering or dynamic-proxy contract.
- **OTel log record is the canonical internal event.** Logging is a structured logger plus
  pluggable sinks/exporters, not a mandatory OTel exporter stack. Sinks have their own minimum
  severity, format, delivery mode (bounded async queue or direct/sync), stats and failure
  isolation. stdout, stderr, rotating file and OTLP are built-in sinks; journald is an optional
  Linux package. Standard `OTEL_LOGS_EXPORTER` selection remains available for standard sinks;
  extra sinks and per-sink policy are configured programmatically.
- **OTLP protobuf before gRPC.** OTLP protobuf encoding and `http/protobuf` over the HTTP
  transport land first. OTLP/gRPC is an optional `packages/grpc` package that depends on the
  released `leanin-grpc` client and reuses the protobuf encoder; it is never a core dependency.
- **No custom HTTP client in the core.** After the API split and protobuf/HTTP work, the
  hand-written HTTP/1.1 transport is replaced by a `sc-http-lean`-backed adapter. The injectable
  `Transport` seam remains for tests/fakes, but there is no second hand-written HTTP parser.
- **Adapter hooks are a contract, not local route workarounds.** This repository publishes the
  API-side protocol observer/telemetry handle contract and conformance harness for
  `sc-http-lean`. Actual instrumentation of `transport-leanin` and `http-server-leanin` lives in
  the `sc-http-lean` repository and follows typed `Task.Local.traceContext`. LeanIn v0.36.0 now
  provides `Pinned.local`/`withLocal` (`scidonia/leanin#334`); this roadmap pins LeanIn v0.35.0
  and does not require or consume them, while the separate `sc-http-lean` server adapter work
  can pin v0.36.0 rather than adding an incompatible per-route context accessor.
- **Wait on released prerequisites.** An item that needs an unreleased upstream feature has its
  own prerequisite boundary in this roadmap. `U1` waits for a published `leanin-grpc` release
  that includes LeanIn v0.35.0 / `sc-http-lean` v0.34.2 alignment and explicit cleartext h2c, and
  records the pin and an h2c smoke check. `G1` depends on `U1`; it must not be dispatched against
  a leanin-grpc commit or an unreleased branch. Other upstreams are already released at the
  start: LeanIn v0.35.0 and `sc-http-lean` v0.34.2.
- **Tests and gate.** The collector gate remains `nix develop -c lake build && nix develop -c lake
  test`. Tests use loopback peers, fake transports and fake sockets only; no external network or
  external filesystem state. Optional packages (`packages/journald`, `packages/grpc`) carry their
  own manifests and build/tests; their native link needs do not enter the core package.

## Kickoff parameters

Collector `dag/otel-0.2`, base `main`, merge `merge`, item delivery `branch`, CI `advisory`,
gate `nix develop -c lake build && nix develop -c lake test`.

```json
{
  "version": 2,
  "amendments": [
    {
      "revision": 2,
      "source": "#proposal",
      "reason": "A2 must register Otel.Global and Otel.Telemetry in the API package's explicit lakefile globs",
      "changes": [
        {
          "item": "A2",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "packages/api/Otel/Global.lean",
            "packages/api/Otel/Telemetry.lean",
            "packages/api/Otel/Tracer.lean",
            "packages/api/Otel/Log.lean",
            "packages/api/Otel/Metrics.lean",
            "packages/api/Otel.lean",
            "Otel/Install.lean",
            "test/OtelTest/Global.lean",
            "test/OtelTest/Install.lean",
            "test/OtelTest.lean",
            "README.md"
          ],
          "to": [
            "packages/api/Otel/Global.lean",
            "packages/api/Otel/Telemetry.lean",
            "packages/api/Otel/Tracer.lean",
            "packages/api/Otel/Log.lean",
            "packages/api/Otel/Metrics.lean",
            "packages/api/Otel.lean",
            "packages/api/lakefile.lean",
            "Otel/Install.lean",
            "test/OtelTest/Global.lean",
            "test/OtelTest/Install.lean",
            "test/OtelTest.lean",
            "README.md"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 3,
      "source": "#proposal",
      "reason": "P1 must register Otel.Otlp.Protobuf in the root lakefile's explicit Otel.Otlp globs",
      "changes": [
        {
          "item": "P1",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "Otel/Otlp.lean",
            "Otel/Otlp",
            "Otel/Config.lean",
            "Otel/Export/OtlpHttp.lean",
            "Otel/Install.lean",
            "test/OtelTest/Otlp.lean",
            "test/OtelTest/OtlpHttp.lean",
            "test/OtelTest/Config.lean",
            "test/OtelTest.lean",
            "README.md"
          ],
          "to": [
            "Otel/Otlp.lean",
            "Otel/Otlp",
            "Otel/Config.lean",
            "Otel/Export/OtlpHttp.lean",
            "Otel/Install.lean",
            "lakefile.lean",
            "test/OtelTest/Otlp.lean",
            "test/OtelTest/OtlpHttp.lean",
            "test/OtelTest/Config.lean",
            "test/OtelTest.lean",
            "README.md"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 4,
      "source": "#proposal",
      "reason": "A2's Otel.Telemetry API export makes unqualified Telemetry ambiguous in existing Install/Collector tests; A2 must qualify or alias the caller references",
      "changes": [
        {
          "item": "A2",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "packages/api/Otel/Global.lean",
            "packages/api/Otel/Telemetry.lean",
            "packages/api/Otel/Tracer.lean",
            "packages/api/Otel/Log.lean",
            "packages/api/Otel/Metrics.lean",
            "packages/api/Otel.lean",
            "packages/api/lakefile.lean",
            "Otel/Install.lean",
            "test/OtelTest/Global.lean",
            "test/OtelTest/Install.lean",
            "test/OtelTest.lean",
            "README.md"
          ],
          "to": [
            "packages/api/Otel/Global.lean",
            "packages/api/Otel/Telemetry.lean",
            "packages/api/Otel/Tracer.lean",
            "packages/api/Otel/Log.lean",
            "packages/api/Otel/Metrics.lean",
            "packages/api/Otel.lean",
            "packages/api/lakefile.lean",
            "Otel/Install.lean",
            "test/OtelTest/Global.lean",
            "test/OtelTest/Install.lean",
            "test/OtelTest/Collector.lean",
            "test/OtelTest.lean",
            "README.md"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 5,
      "source": "#proposal",
      "reason": "A2's Otel.Telemetry API export makes unqualified Telemetry ambiguous in test/OtelTest/E2E.lean; A2 must qualify its references",
      "changes": [
        {
          "item": "A2",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "packages/api/Otel/Global.lean",
            "packages/api/Otel/Telemetry.lean",
            "packages/api/Otel/Tracer.lean",
            "packages/api/Otel/Log.lean",
            "packages/api/Otel/Metrics.lean",
            "packages/api/Otel.lean",
            "packages/api/lakefile.lean",
            "Otel/Install.lean",
            "test/OtelTest/Global.lean",
            "test/OtelTest/Install.lean",
            "test/OtelTest/Collector.lean",
            "test/OtelTest.lean",
            "README.md"
          ],
          "to": [
            "packages/api/Otel/Global.lean",
            "packages/api/Otel/Telemetry.lean",
            "packages/api/Otel/Tracer.lean",
            "packages/api/Otel/Log.lean",
            "packages/api/Otel/Metrics.lean",
            "packages/api/Otel.lean",
            "packages/api/lakefile.lean",
            "Otel/Install.lean",
            "test/OtelTest/Global.lean",
            "test/OtelTest/Install.lean",
            "test/OtelTest/Collector.lean",
            "test/OtelTest/E2E.lean",
            "test/OtelTest.lean",
            "README.md"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 6,
      "source": "#proposal",
      "reason": "U1 introduces the third Lake package and adds gRPC/OpenSSL build inputs; its wiki stage must update the stale package-count, tool-list and pin-file statements in README.md",
      "changes": [
        {
          "item": "U1",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "packages/grpc",
            "flake.nix",
            "flake.lock"
          ],
          "to": [
            "packages/grpc",
            "flake.nix",
            "flake.lock",
            "README.md"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 7,
      "source": "#proposal",
      "reason": "U1 adds packages/grpc and its toolchain/manifests; AGENTS.md's package/manifest/gate claims are stale and U1 wiki must update them",
      "changes": [
        {
          "item": "U1",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "packages/grpc",
            "flake.nix",
            "flake.lock",
            "README.md"
          ],
          "to": [
            "packages/grpc",
            "flake.nix",
            "flake.lock",
            "README.md",
            "AGENTS.md"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 8,
      "source": "#proposal",
      "reason": "L1 adds API Otel.Sink and T1 adds API Otel.Observer; both must register their new modules in the shared API lakefile globs",
      "changes": [
        {
          "item": "L1",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "packages/api/Otel/Log.lean",
            "packages/api/Otel/Sink.lean",
            "Otel/Log",
            "Otel/Config.lean",
            "Otel/Install.lean",
            "Otel/Export/Console.lean",
            "Otel/Export/File.lean",
            "test/OtelTest/Log.lean",
            "test/OtelTest/Console.lean",
            "test/OtelTest/File.lean",
            "test/OtelTest/Install.lean",
            "test/OtelTest.lean",
            "README.md"
          ],
          "to": [
            "packages/api/Otel/Log.lean",
            "packages/api/Otel/Sink.lean",
            "packages/api/lakefile.lean",
            "Otel/Log",
            "Otel/Config.lean",
            "Otel/Install.lean",
            "Otel/Export/Console.lean",
            "Otel/Export/File.lean",
            "test/OtelTest/Log.lean",
            "test/OtelTest/Console.lean",
            "test/OtelTest/File.lean",
            "test/OtelTest/Install.lean",
            "test/OtelTest.lean",
            "README.md"
          ],
          "basis": "shared-surface"
        },
        {
          "item": "T1",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "packages/api/Otel/Observer.lean",
            "packages/api/Otel.lean",
            "test/OtelTest/Observer.lean",
            "test/OtelTest.lean",
            "README.md"
          ],
          "to": [
            "packages/api/Otel/Observer.lean",
            "packages/api/Otel.lean",
            "packages/api/lakefile.lean",
            "test/OtelTest/Observer.lean",
            "test/OtelTest.lean",
            "README.md"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 9,
      "source": "#proposal",
      "reason": "H1 adds root sc-http-lean/sc_tls dependencies; test/lake-manifest.json must regenerate and test/lakefile.toml needs OpenSSL link args for the root gate",
      "changes": [
        {
          "item": "H1",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "Otel/Export/Transport.lean",
            "Otel/Export/Http.lean",
            "Otel/Export/Http",
            "Otel/Export/OtlpHttp.lean",
            "Otel/Config.lean",
            "Otel/Install.lean",
            "lakefile.lean",
            "lake-manifest.json",
            "flake.nix",
            "flake.lock",
            "test/OtelTest/OtlpHttp.lean",
            "test/OtelTest/Collector.lean",
            "test/OtelTest/E2E.lean",
            "test/OtelTest.lean",
            "README.md"
          ],
          "to": [
            "Otel/Export/Transport.lean",
            "Otel/Export/Http.lean",
            "Otel/Export/Http",
            "Otel/Export/OtlpHttp.lean",
            "Otel/Config.lean",
            "Otel/Install.lean",
            "lakefile.lean",
            "lake-manifest.json",
            "flake.nix",
            "flake.lock",
            "test/lakefile.toml",
            "test/lake-manifest.json",
            "test/OtelTest/OtlpHttp.lean",
            "test/OtelTest/Collector.lean",
            "test/OtelTest/E2E.lean",
            "test/OtelTest.lean",
            "README.md"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 10,
      "source": "#proposal",
      "reason": "H1 Assurance behavior contracts need tests/http.contract.md and tests/http fixtures discoverable under a tests directory",
      "changes": [
        {
          "item": "H1",
          "field": "ownedPaths",
          "kind": "scope",
          "from": [
            "Otel/Export/Transport.lean",
            "Otel/Export/Http.lean",
            "Otel/Export/Http",
            "Otel/Export/OtlpHttp.lean",
            "Otel/Config.lean",
            "Otel/Install.lean",
            "lakefile.lean",
            "lake-manifest.json",
            "flake.nix",
            "flake.lock",
            "test/lakefile.toml",
            "test/lake-manifest.json",
            "test/OtelTest/OtlpHttp.lean",
            "test/OtelTest/Collector.lean",
            "test/OtelTest/E2E.lean",
            "test/OtelTest.lean",
            "README.md"
          ],
          "to": [
            "Otel/Export/Transport.lean",
            "Otel/Export/Http.lean",
            "Otel/Export/Http",
            "Otel/Export/OtlpHttp.lean",
            "Otel/Config.lean",
            "Otel/Install.lean",
            "lakefile.lean",
            "lake-manifest.json",
            "flake.nix",
            "flake.lock",
            "test/lakefile.toml",
            "test/lake-manifest.json",
            "test/OtelTest/OtlpHttp.lean",
            "test/OtelTest/Collector.lean",
            "test/OtelTest/E2E.lean",
            "test/OtelTest.lean",
            "tests/http.contract.md",
            "tests/http",
            "README.md"
          ]
        }
      ]
    },
    {
      "revision": 11,
      "source": "#proposal",
      "reason": "H1 converted Otel.Export.OtlpHttp/Transport to non-module style for sc-http-lean; L1's module-style Otel/Log/Provider.lean imports them and must convert to non-module to compile",
      "changes": [
        {
          "item": "H1",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "Otel/Export/Transport.lean",
            "Otel/Export/Http.lean",
            "Otel/Export/Http",
            "Otel/Export/OtlpHttp.lean",
            "Otel/Config.lean",
            "Otel/Install.lean",
            "lakefile.lean",
            "lake-manifest.json",
            "flake.nix",
            "flake.lock",
            "test/lakefile.toml",
            "test/lake-manifest.json",
            "test/OtelTest/OtlpHttp.lean",
            "test/OtelTest/Collector.lean",
            "test/OtelTest/E2E.lean",
            "test/OtelTest.lean",
            "tests/http.contract.md",
            "tests/http",
            "README.md"
          ],
          "to": [
            "Otel/Export/Transport.lean",
            "Otel/Export/Http.lean",
            "Otel/Export/Http",
            "Otel/Export/OtlpHttp.lean",
            "Otel/Config.lean",
            "Otel/Install.lean",
            "Otel/Log/Provider.lean",
            "lakefile.lean",
            "lake-manifest.json",
            "flake.nix",
            "flake.lock",
            "test/lakefile.toml",
            "test/lake-manifest.json",
            "test/OtelTest/OtlpHttp.lean",
            "test/OtelTest/Collector.lean",
            "test/OtelTest/E2E.lean",
            "test/OtelTest.lean",
            "tests/http.contract.md",
            "tests/http",
            "README.md"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 12,
      "source": "#proposal",
      "reason": "G1 adds OTLP/gRPC exporters and TLS to the optional packages/grpc package; root README and AGENTS package/limit claims must be updated to distinguish root SDK from the optional package",
      "changes": [
        {
          "item": "G1",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "packages/grpc"
          ],
          "to": [
            "packages/grpc",
            "README.md",
            "AGENTS.md"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 13,
      "source": "#proposal",
      "reason": "J1 adds the optional packages/journald package; root README and AGENTS package/overview/manifest/gate claims are stale and J1 owns no root docs",
      "changes": [
        {
          "item": "J1",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "packages/journald"
          ],
          "to": [
            "packages/journald",
            "README.md",
            "AGENTS.md"
          ],
          "basis": "shared-surface"
        }
      ]
    }
  ],
  "collector": "dag/otel-0.2",
  "base": "main",
  "merge": "merge",
  "delivery": "branch",
  "ci": "advisory",
  "gate": "nix develop -c lake build && nix develop -c lake test",
  "interfaces": [
    {
      "id": "API",
      "name": "emission API package and handles",
      "owner": "A1",
      "surface": [
        "packages/api/"
      ]
    },
    {
      "id": "GLOBAL",
      "name": "late-bound global telemetry slot and dynamic handles",
      "owner": "A2",
      "surface": [
        "packages/api/Otel/Global.lean",
        "packages/api/Otel/Telemetry.lean"
      ]
    },
    {
      "id": "LOG_SINK",
      "name": "log record sink contract",
      "owner": "L1",
      "surface": [
        "packages/api/Otel/Sink.lean",
        "Otel/Log/"
      ]
    },
    {
      "id": "PROTOBUF",
      "name": "OTLP protobuf encoder",
      "owner": "P1",
      "surface": [
        "Otel/Otlp/Protobuf.lean"
      ]
    },
    {
      "id": "OBSERVER",
      "name": "protocol adapter observer contract",
      "owner": "T1",
      "surface": [
        "packages/api/Otel/Observer.lean"
      ]
    },
    {
      "id": "GRPC_PKG",
      "name": "optional gRPC package scaffold and pin",
      "owner": "U1",
      "surface": [
        "packages/grpc/"
      ]
    }
  ],
  "settlements": [
    {
      "interface": "API",
      "commit": "1302091330a88926f8bda4f9fca7d34b0f8ead45"
    },
    {
      "interface": "GLOBAL",
      "commit": "b99355e2b82fc42727ac8028f51d111419db7829"
    },
    {
      "interface": "GRPC_PKG",
      "commit": "9263e264a167b3416feb1266a8512bd00963d189"
    },
    {
      "interface": "PROTOBUF",
      "commit": "f37f599e53d28fa6ce7c7785d4a935f35f155b95"
    },
    {
      "interface": "OBSERVER",
      "commit": "6b3856cfeccd3d2da9f3d50f0963aaf3cf9ddea1"
    },
    {
      "interface": "LOG_SINK",
      "commit": "76bfe4d926c413d9bc4f0878d614615f36a2a6ed"
    }
  ],
  "items": [
    {
      "id": "A1",
      "title": "Extract the dependency-light emission API package",
      "outcome": "The repository has a packages/api Lake package exposing the emission API, value and trace types, span/log/metric handles with inert defaults, W3C helpers and LeanIn ambient context, with no exporter, Otel.Install, sc-http-lean or leanin-grpc dependency; the root leanin-otel package keeps SDK providers, queues, exporters and installation and depends on the API package; existing public imports and test suites build and pass, and sc-http-lean can depend on the API package alone.",
      "dependsOn": [],
      "ownedPaths": [
        "packages/api/",
        "Otel/",
        "Otel.lean",
        "lakefile.lean",
        "lake-manifest.json",
        "flake.nix",
        "flake.lock",
        "test/",
        "AGENTS.md",
        "README.md"
      ],
      "profile": "Assurance",
      "workflow": "build-first",
      "evidence": [
        "packages/api/lake-manifest.json and its import closure contain no sc-http-lean, leanin-grpc or exporter modules",
        "the import audit compiles the API package standalone and the root package against it",
        "existing test suites pass through the new package boundary with no behavior change",
        "a consumer importing Otel gets the API package without pulling exporters"
      ],
      "commit": "otel: extract the emission API package"
    },
    {
      "id": "A2",
      "title": "Add late-bound telemetry installation and dynamic handles",
      "outcome": "The API package exposes an optional process-global telemetry slot and dynamic provider handles so code can emit before installation and after an explicit install; explicit handles override the global slot; metrics instruments either resolve the current provider at record time or follow the documented creation-before-install contract; disabled instrumentation performs no formatting, allocation, timestamp read or enqueue; explicit installation callers keep their existing behavior.",
      "dependsOn": [
        "A1"
      ],
      "consumes": [
        "API"
      ],
      "ownedPaths": [
        "packages/api/Otel/Global.lean",
        "packages/api/Otel/Telemetry.lean",
        "packages/api/Otel/Tracer.lean",
        "packages/api/Otel/Log.lean",
        "packages/api/Otel/Metrics.lean",
        "packages/api/Otel.lean",
        "packages/api/lakefile.lean",
        "Otel/Install.lean",
        "test/OtelTest/Global.lean",
        "test/OtelTest/Install.lean",
        "test/OtelTest/Collector.lean",
        "test/OtelTest/E2E.lean",
        "test/OtelTest.lean",
        "README.md"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "inert handles created before installation emit through the installed provider after late-bound installation",
        "an explicit handle overrides the global slot in a deterministic test",
        "metrics instrument behavior before and after install matches the documented contract",
        "the disabled path performs no clock read, formatting or enqueue",
        "the full root gate passes"
      ],
      "commit": "otel: add late-bound telemetry installation"
    },
    {
      "id": "L1",
      "title": "Support multiple log sinks with per-sink filtering and delivery modes",
      "outcome": "A structured log event feeds multiple sinks with per-sink minimum severity, format, delivery mode (bounded async queue or direct/sync write), independent failure handling and drop/export statistics; stdout, stderr, rotating file and OTLP are built-in sinks; standard OTEL_LOGS_EXPORTER selection still works while extra sinks and per-sink policy are configured programmatically; disabled or below-threshold entries perform no formatting, clock read or enqueue; flush/shutdown and a synchronous/fatal path work; OTel fields remain lossless for the OTLP sink.",
      "dependsOn": [
        "A1",
        "A2"
      ],
      "consumes": [
        "API",
        "GLOBAL"
      ],
      "ownedPaths": [
        "packages/api/Otel/Log.lean",
        "packages/api/Otel/Sink.lean",
        "packages/api/lakefile.lean",
        "Otel/Log",
        "Otel/Config.lean",
        "Otel/Install.lean",
        "Otel/Export/Console.lean",
        "Otel/Export/File.lean",
        "test/OtelTest/Log.lean",
        "test/OtelTest/Console.lean",
        "test/OtelTest/File.lean",
        "test/OtelTest/Install.lean",
        "test/OtelTest.lean",
        "README.md"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "multi-sink tests fan one log record to stdout, stderr, file and a fake OTLP sink with different levels and formats",
        "a disabled or below-threshold log performs no formatting, clock read or enqueue",
        "a failing sink reports an error without preventing another sink from receiving the same entry",
        "direct/fatal delivery and flush drain pending async sinks",
        "the full root gate passes"
      ],
      "commit": "otel: support multiple log sinks"
    },
    {
      "id": "J1",
      "title": "Add the optional journald log sink",
      "outcome": "An optional Linux package implements the journald log sink using the native journald protocol (with correct newline and binary-safe field encoding), maps OTel severity to PRIORITY, service/scope to SYSLOG_IDENTIFIER, body to MESSAGE, span context to TRACE_ID/SPAN_ID and structured attributes in a documented form, reports missing-socket or field failures without failing callers or other sinks, and leaves non-Linux builds untouched.",
      "dependsOn": [
        "L1"
      ],
      "consumes": [
        "API",
        "LOG_SINK"
      ],
      "ownedPaths": [
        "packages/journald",
        "README.md",
        "AGENTS.md"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "a loopback journald socket test verifies PRIORITY, SYSLOG_IDENTIFIER, MESSAGE, TRACE_ID, SPAN_ID and the structured attribute mapping",
        "a record with newline and binary-safe attributes is encoded correctly",
        "a missing journal socket produces a reported sink failure without failing the caller or other sinks",
        "non-Linux builds do not require the journald package or native libraries",
        "the optional package tests and the full root gate pass"
      ],
      "commit": "otel: add optional journald log sink"
    },
    {
      "id": "P1",
      "title": "Add OTLP protobuf encoding and OTLP/HTTP protobuf support",
      "outcome": "OTLP ExportTraceServiceRequest, ExportLogsServiceRequest and ExportMetricsServiceRequest are encoded in proto3 wire format for the existing trace/log/metric models, and OTLP/HTTP supports application/x-protobuf for all three signals alongside the unchanged JSON path; configuration accepts http/protobuf and the encoder has no gRPC or TLS dependency.",
      "dependsOn": [
        "A1"
      ],
      "consumes": [
        "API"
      ],
      "ownedPaths": [
        "Otel/Otlp.lean",
        "Otel/Otlp",
        "Otel/Config.lean",
        "Otel/Export/OtlpHttp.lean",
        "Otel/Install.lean",
        "lakefile.lean",
        "test/OtelTest/Otlp.lean",
        "test/OtelTest/OtlpHttp.lean",
        "test/OtelTest/Config.lean",
        "test/OtelTest.lean",
        "README.md"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "encoded requests decode with an independent OTLP protobuf oracle for traces, logs and sum/gauge/histogram metrics",
        "a loopback collector accepts http/protobuf exports for all three signals",
        "OTLP/JSON tests remain green",
        "the encoder does not require gRPC or TLS dependencies",
        "the full root gate passes"
      ],
      "commit": "otel: add OTLP protobuf encoding"
    },
    {
      "id": "H1",
      "title": "Replace the custom HTTP transport with a sc-http-lean adapter",
      "outcome": "The hand-written HTTP/1.1 client in Otel.Export.Transport is removed and OTLP/HTTP uses a sc-http-lean-backed adapter for plain HTTP and TLS (including hostname and timeout handling) while preserving the injectable Transport seam and structured ExportError reporting; the dependency direction keeps the API package free of sc-http-lean and the root package depends on a released sc-http-lean pin compatible with LeanIn v0.35.0; loopback HTTP and TLS tests pass.",
      "dependsOn": [
        "A1",
        "P1"
      ],
      "consumes": [
        "API",
        "PROTOBUF"
      ],
      "ownedPaths": [
        "Otel/Export/Transport.lean",
        "Otel/Export/Http.lean",
        "Otel/Export/Http",
        "Otel/Export/OtlpHttp.lean",
        "Otel/Config.lean",
        "Otel/Install.lean",
        "Otel/Log/Provider.lean",
        "lakefile.lean",
        "lake-manifest.json",
        "flake.nix",
        "flake.lock",
        "test/lakefile.toml",
        "test/lake-manifest.json",
        "test/OtelTest/OtlpHttp.lean",
        "test/OtelTest/Collector.lean",
        "test/OtelTest/E2E.lean",
        "test/OtelTest.lean",
        "tests/http.contract.md",
        "tests/http",
        "README.md"
      ],
      "profile": "Assurance",
      "workflow": "build-first",
      "evidence": [
        "Otel/Export/Transport.lean contains no hand-written HTTP/1.1 parser and the old wire client is removed",
        "plain HTTP and loopback TLS exports reach the collector through the sc-http-lean adapter",
        "unreachable, timeout and non-2xx failures preserve the structured ExportError contract",
        "the dependency audit shows API is free of sc-http-lean and no cycle exists",
        "the full root gate passes"
      ],
      "commit": "otel: replace custom HTTP transport with sc-http-lean"
    },
    {
      "id": "T1",
      "title": "Define the protocol-adapter telemetry contract and zero-impact build contract",
      "outcome": "The API package exposes an inert-default observer/telemetry handle contract for protocol adapters with client/server span lifecycle events, structured metric updates, log emission, enabled/sampled gating and W3C propagation helpers; a conformance harness verifies client/server span behavior, route-template requirements, error/slow logging and no work when disabled; documentation records that sc-http-lean adapter wiring lives in that repository and waits on LeanIn Pinned.local/withLocal, and defines a strict zero-impact no-telemetry build target.",
      "dependsOn": [
        "A1",
        "A2"
      ],
      "consumes": [
        "API",
        "GLOBAL"
      ],
      "ownedPaths": [
        "packages/api/Otel/Observer.lean",
        "packages/api/Otel.lean",
        "packages/api/lakefile.lean",
        "test/OtelTest/Observer.lean",
        "test/OtelTest.lean",
        "README.md"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "the observer contract compiles against the API package with no exporter or sc-http-lean dependency",
        "the fake-adapter conformance check covers client/server span lifecycle, W3C extraction/injection, route-template refusal of raw paths and error/slow logging",
        "the disabled/sampled-out path performs no formatting, clock read, queue offer or metric atomic",
        "the zero-impact build contract names a separate no-telemetry target and its verification method",
        "the full root gate passes"
      ],
      "commit": "otel: define protocol adapter telemetry contract"
    },
    {
      "id": "U1",
      "title": "Add the optional gRPC package scaffold pinned to a released leanin-grpc tag",
      "outcome": "A published leanin-grpc release exists with LeanIn v0.35.0 and sc-http-lean v0.34.2 alignment and an explicit cleartext h2c GrpcLeanin channel (HTTP/2 prior knowledge); packages/grpc is scaffolded as an optional Lake package pinned to that release, records the exact release tag and pins, and runs a loopback cleartext h2c smoke call through GrpcLeanin.unary including a zero-byte response; no core leanin-otel package depends on gRPC or its native libraries.",
      "dependsOn": [
        "A1"
      ],
      "consumes": [
        "API"
      ],
      "ownedPaths": [
        "packages/grpc",
        "flake.nix",
        "flake.lock",
        "README.md",
        "AGENTS.md"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "packages/grpc/README.md records the published leanin-grpc release tag, commit and LeanIn v0.35.0 / sc-http-lean v0.34.2 pins",
        "packages/grpc/lake-manifest.json resolves the released tag and no unreleased branch or commit",
        "the loopback cleartext h2c smoke call succeeds and accepts a zero-byte unary response",
        "root leanin-otel builds and tests without packages/grpc",
        "the optional package test and the full root gate pass"
      ],
      "commit": "grpc: add optional leanin-grpc package scaffold"
    },
    {
      "id": "G1",
      "title": "Add the optional OTLP/gRPC exporter",
      "outcome": "The optional packages/grpc package provides OTLP/gRPC exporters for traces, logs and metrics over GrpcLeanin.unary using the protobuf encoders, supports OTLP/gRPC configuration (protocol=grpc, port 4317, cleartext h2c and TLS), reuses one channel, maps non-OK statuses/deadlines/cancellation/empty responses to the export contract, and passes loopback gRPC peer and real collector smoke checks without changing the core package",
      "dependsOn": [
        "A1",
        "P1",
        "U1"
      ],
      "consumes": [
        "API",
        "PROTOBUF",
        "GRPC_PKG"
      ],
      "ownedPaths": [
        "packages/grpc",
        "README.md",
        "AGENTS.md"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "a loopback cleartext gRPC peer receives valid protobuf OTLP exports for traces, logs and metrics on a reused channel",
        "a real collector loopback smoke test accepts the OTLP/gRPC exports",
        "non-OK status, deadline, cancellation and empty-response tests pass",
        "core leanin-otel builds and tests without packages/grpc or its native dependencies",
        "the optional package tests and the full root gate pass"
      ],
      "commit": "grpc: add optional OTLP gRPC exporter"
    }
  ]
}
```
