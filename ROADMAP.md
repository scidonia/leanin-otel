# Roadmap: leanin-otel 0.3 — LeanIn 0.36 and application-selected OTLP

This roadmap covers the follow-up work after 0.2: moving to LeanIn v0.36.0 and
`Pinned.local`/`Pinned.withLocal` (issue #8), making the core SDK independent of network
exporters, combining HTTP and gRPC OTLP export in one optional package, and proving that a
final application can select all normal OTLP protocols from standard environment variables.
The 0.1 and 0.2 deliveries remain in git history.

## Decisions

- **Libraries depend only on the emission API.** `packages/api` (`leanin-otel-api`) remains the
  only package a library or protocol implementation should require. It has no SDK, exporter,
  network, TLS or gRPC dependency.
- **The core SDK carries no network transport.** The `leanin-otel` package provides providers,
  export queues, configuration, resource detection, installation, `Otel.Testing`, and the
  console, flat and file exporters/sinks. It has no `sc-http-lean`, `transport-std`,
  `transport-leanin`, `sc_tls`, `leanin-grpc` or `protobuf` requirement and links no OpenSSL.
  A console/file-only application can therefore use the core SDK without any OTLP stack.
- **One combined OTLP backend package.** `leanin-grpc` already depends on `sc-http-lean`, so
  a separate HTTP version of the package saves no shared HTTP dependency and would force an
  application to choose a transport package before the environment chooses a protocol.
  `packages/otlp` (`leanin-otel-otlp`) is the single optional OTLP package providing HTTP JSON,
  HTTP protobuf and gRPC exporters. It replaces the root HTTP exporter and folds in
  `packages/grpc`; `packages/grpc` and its duplicate configuration parser are removed.
- **The final application chooses the backends it links.** `Otel.Install` takes the available
  OTLP backends as a value. Passing `Otel.Otlp.backends` makes `OTEL_EXPORTER_OTLP_PROTOCOL`
  select `http/json`, `http/protobuf` or `grpc` in the same binary; passing no backend keeps
  the application free of all OTLP dependencies and reports an explicit warning if an OTLP
  exporter is requested. Libraries never select a backend.
- **One shared environment configuration.** `Otel.Config` parses the standard OTLP variables
  for every transport, including `grpc`, protocol-appropriate endpoint/port defaults, general
  and per-signal endpoints, headers, timeouts, certificate, client certificate, client key and
  TLS server name. There is no second `Otel.Grpc.Config` parser. Backends consume the shared
  configuration and report structured configuration errors where transport-specific validation
  applies.
- **LeanIn v0.36.0 is the baseline.** The released LeanIn v0.36.0 provides
  `Pinned.local`/`Pinned.withLocal`; the pinned span combinators use those primitives instead of
  the 0.2 `Pinned.awaitTask Task.Async.local`/`Task.Async.withLocal` workaround. The release
  also requires `sc-http-lean` v0.34.3 and `leanin-grpc` v0.2.1 where those packages are
  present. No unreleased prerequisite remains.
- **Tests and gate.** The collector gate remains `nix develop -c lake build && nix develop -c
  lake test`. Tests use loopback peers, fake transports and local temporary files only; no
  external network or external filesystem state. Optional packages carry their own manifests,
  tests and native link needs.
- **Serialized landing after the first wave is intentional.** B1 and X1 are independent
  and run together: the pin/Pinned migration owns no shared file with the configuration and
  backend seam. X2 consumes both results and owns the package move; F1 then proves the exact
  final package composition and documents it, so it cannot be sliced before X2 lands.
- X1 shares `Otel/Export/OtlpHttp.lean` with B1 (amendment revision 2) to add the
  `Protocol.grpc` refusal arm required by the shared protocol type; the concurrent edits are
  advisory and resolved by the conductor if textual glue is needed.
- X2 shares `Otel/Export/Backend.lean` with X1 (amendment revision 3) and widens
  `OtlpBackend.start` to `Config → IO (Except ExportError OtlpBackendSession)` so gRPC client
  startup can run in IO; the backend seam tests move with that signature.
- F1 shares `packages/journald/README.md` with its B1-era owner (amendment revision 4) to
  remove the stale gRPC-package reference from the toolchain pin sentence while updating the
  root package documentation.

## Kickoff parameters

Collector `dag/otel-0.3`, base `main`, merge `merge`, item delivery `branch`, CI `advisory`,
gate `nix develop -c lake build && nix develop -c lake test`.

```json
{
  "version": 2,
  "amendments": [
    {
      "revision": 2,
      "source": "#proposal",
      "reason": "X1 adds Protocol.grpc in Otel/Config.lean; the exhaustive protocol match in Otel/Export/OtlpHttp.lean must also add a refusal arm for grpc",
      "changes": [
        {
          "item": "X1",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "Otel/Config.lean",
            "Otel/Install.lean",
            "Otel/Export/Backend.lean",
            "Otel/Export/OtlpHttpBackend.lean",
            "Otel/Log/Provider.lean",
            "test/OtelTest/Config.lean",
            "test/OtelTest/Install.lean",
            "test/OtelTest/Backend.lean",
            "test/OtelTest/Log.lean",
            "test/OtelTest.lean"
          ],
          "to": [
            "Otel/Config.lean",
            "Otel/Install.lean",
            "Otel/Export/Backend.lean",
            "Otel/Export/OtlpHttpBackend.lean",
            "Otel/Export/OtlpHttp.lean",
            "Otel/Log/Provider.lean",
            "test/OtelTest/Config.lean",
            "test/OtelTest/Install.lean",
            "test/OtelTest/Backend.lean",
            "test/OtelTest/Log.lean",
            "test/OtelTest.lean"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 3,
      "source": "#proposal",
      "reason": "X2 must widen OtlpBackend.start to IO (Except ExportError OtlpBackendSession) so gRPC client startup can run in IO, and update the backend tests accordingly",
      "changes": [
        {
          "item": "X2",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "packages/otlp",
            "packages/grpc",
            "Otel/Otlp.lean",
            "Otel/Otlp",
            "Otel/Export/Http.lean",
            "Otel/Export/Http",
            "Otel/Export/Transport.lean",
            "Otel/Export/OtlpHttp.lean",
            "Otel/Export/OtlpHttpBackend.lean",
            "Otel/Log/Provider.lean",
            "Otel/Config.lean",
            "Otel/Install.lean",
            "lakefile.lean",
            "lake-manifest.json",
            "test/lakefile.toml",
            "test/lake-manifest.json",
            "test/OtelTest",
            "tests/http",
            "tests/http.contract.md"
          ],
          "to": [
            "packages/otlp",
            "packages/grpc",
            "Otel/Otlp.lean",
            "Otel/Otlp",
            "Otel/Export/Http.lean",
            "Otel/Export/Http",
            "Otel/Export/Transport.lean",
            "Otel/Export/OtlpHttp.lean",
            "Otel/Export/OtlpHttpBackend.lean",
            "Otel/Export/Backend.lean",
            "Otel/Log/Provider.lean",
            "Otel/Config.lean",
            "Otel/Install.lean",
            "lakefile.lean",
            "lake-manifest.json",
            "test/lakefile.toml",
            "test/lake-manifest.json",
            "test/OtelTest",
            "tests/http",
            "tests/http.contract.md"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 4,
      "source": "#proposal",
      "reason": "F1 wiki found packages/journald/README.md still naming the removed gRPC package in the toolchain pin sentence; F1 updates the root package docs and should correct that stale claim",
      "changes": [
        {
          "item": "F1",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "tests/apps",
            "docs",
            "README.md",
            "AGENTS.md"
          ],
          "to": [
            "tests/apps",
            "docs",
            "README.md",
            "AGENTS.md",
            "packages/journald/README.md"
          ],
          "basis": "shared-surface"
        }
      ]
    }
  ],
  "collector": "dag/otel-0.3",
  "base": "main",
  "merge": "merge",
  "delivery": "branch",
  "ci": "advisory",
  "gate": "nix develop -c lake build && nix develop -c lake test",
  "interfaces": [
    {
      "id": "OTLP_CONFIG",
      "name": "shared OTLP environment configuration",
      "owner": "X1",
      "surface": [
        "Otel/Config.lean"
      ]
    },
    {
      "id": "OTLP_BACKEND",
      "name": "core OTLP exporter backend seam",
      "owner": "X1",
      "surface": [
        "Otel/Export/Backend.lean"
      ]
    },
    {
      "id": "SDK_CORE",
      "name": "network-free core SDK package",
      "owner": "X2",
      "surface": [
        "lakefile.lean",
        "Otel/"
      ]
    },
    {
      "id": "OTLP_PACKAGE",
      "name": "combined leanin-otel-otlp backend package",
      "owner": "X2",
      "surface": [
        "packages/otlp/"
      ]
    }
  ],
  "items": [
    {
      "id": "B1",
      "title": "Move to LeanIn v0.36.0 and Pinned.local/withLocal",
      "outcome": "The repository pins LeanIn v0.36.0 in every LeanIn requirement and materialized manifest, pins sc-http-lean v0.34.3 and leanin-grpc v0.2.1 where those packages are required, and the pinned span combinators use Pinned.local/Pinned.withLocal instead of the Pinned.awaitTask Task.Async.local/Task.Async.withLocal workaround; all existing behavior, manifests, pin checks and documentation claims are updated and green.",
      "dependsOn": [],
      "ownedPaths": [
        "lakefile.lean",
        "lake-manifest.json",
        "packages/api",
        "packages/grpc",
        "packages/journald",
        "test/lakefile.toml",
        "test/lake-manifest.json",
        "test/api-consumer",
        "test/OtelTest/Foundation.lean",
        "test/OtelTest/ApiPackage.lean",
        "test/OtelTest/Dependency.lean",
        "test/OtelTest/Observer.lean",
        "test/OtelTest/LeanIn",
        "tests/http",
        "tests/http.contract.md",
        "Otel/Export/Http.lean",
        "Otel/Export/Http/TransportStd.lean",
        "Otel/Export/OtlpHttp.lean",
        "Otel/Export/Transport.lean",
        "README.md",
        "AGENTS.md"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "root nix develop -c lake build && nix develop -c lake test is green on the bumped pins",
        "packages/api, test/api-consumer, packages/grpc and packages/journald standalone builds, tests and pin checks are green with LeanIn v0.36.0, sc-http-lean v0.34.3 and leanin-grpc v0.2.1",
        "Otel/LeanIn/Pinned.lean uses Pinned.local and Pinned.withLocal and no longer reads ambient local through Pinned.awaitTask Task.Async.local or installs it with Task.Async.withLocal",
        "the existing pinned-span parent, child-local, restore and error tests pass and manifest/pin assertions name the materialized revisions"
      ],
      "commit": "otel: bump LeanIn to v0.36.0 and use Pinned.local"
    },
    {
      "id": "X1",
      "title": "Unify OTLP configuration and add the backend seam",
      "outcome": "Otel.Config is the single environment parser for HTTP JSON, HTTP protobuf and gRPC OTLP settings, including protocol-aware endpoint defaults and the TLS/header/timeout variables previously parsed by Otel.Grpc.Config; Otel.Install accepts a list of transport-neutral OTLP backends, selects one by signal protocol, and reports an explicit warning when a requested protocol has no linked backend; the existing HTTP exporter is adapted to the seam and existing behavior remains green.",
      "dependsOn": [],
      "consumes": [],
      "ownedPaths": [
        "Otel/Config.lean",
        "Otel/Install.lean",
        "Otel/Export/Backend.lean",
        "Otel/Export/OtlpHttpBackend.lean",
        "Otel/Export/OtlpHttp.lean",
        "Otel/Log/Provider.lean",
        "test/OtelTest/Config.lean",
        "test/OtelTest/Install.lean",
        "test/OtelTest/Backend.lean",
        "test/OtelTest/Log.lean",
        "test/OtelTest.lean"
      ],
      "profile": "Assurance",
      "workflow": "build-first",
      "evidence": [
        "Otel.Config.parse accepts http/json, http/protobuf and grpc, resolves protocol-appropriate endpoint defaults, and parses the general and per-signal endpoints, headers, timeouts, certificate, client certificate, client key and TLS server name variables",
        "Otel.Install installs exporters from the passed backend list by matching each signal's protocol, and an unlinked protocol yields an explicit install warning with no OTLP exporter",
        "fake-backend tests prove protocol selection, per-signal exporter construction and shutdown ownership; the existing HTTP behavior stays green through the root HTTP backend adapter",
        "root nix develop -c lake build && nix develop -c lake test is green on the pre-split layout"
      ],
      "commit": "otel: unify OTLP configuration and add the backend seam"
    },
    {
      "id": "X2",
      "title": "Extract leanin-otel-otlp and remove transport from the core SDK",
      "outcome": "The core leanin-otel package has no sc-http-lean, sc_tls, leanin-grpc or protobuf dependency and provides console/flat/file export without any OTLP backend; one optional leanin-otel-otlp package under packages/otlp provides HTTP JSON, HTTP protobuf and gRPC exporters over the shared configuration and backend seam; packages/grpc and the duplicate Otel.Grpc.Config are removed; passing Otel.Otlp.backends lets the same application select any of the three protocols by environment.",
      "dependsOn": [
        "B1",
        "X1"
      ],
      "consumes": [
        "OTLP_CONFIG",
        "OTLP_BACKEND"
      ],
      "ownedPaths": [
        "packages/otlp",
        "packages/grpc",
        "Otel/Otlp.lean",
        "Otel/Otlp",
        "Otel/Export/Http.lean",
        "Otel/Export/Http",
        "Otel/Export/Transport.lean",
        "Otel/Export/OtlpHttp.lean",
        "Otel/Export/OtlpHttpBackend.lean",
        "Otel/Export/Backend.lean",
        "Otel/Log/Provider.lean",
        "Otel/Config.lean",
        "Otel/Install.lean",
        "lakefile.lean",
        "lake-manifest.json",
        "test/lakefile.toml",
        "test/lake-manifest.json",
        "test/OtelTest",
        "tests/http",
        "tests/http.contract.md"
      ],
      "profile": "Assurance",
      "workflow": "build-first",
      "evidence": [
        "packages/otlp builds and tests independently and exposes one backend list covering http/json, http/protobuf and grpc with one shared gRPC channel lifecycle and no duplicate environment parser",
        "the root leanin-otel lakefile and manifest closure contain no sc-http-lean, transport-std, transport-leanin, sc_tls, leanin-grpc or protobuf package, and a root install with no OTLP backend produces console/file output and reports an explicit warning if OTLP is requested",
        "with Otel.Otlp.backends passed, the shared configuration selects http/json, http/protobuf and grpc, and the migrated HTTP/gRPC contract suites and loopback smokes are green",
        "root gate plus the api, otlp and journald package checks are green, and moved pin/contract checks reference the new package layout"
      ],
      "commit": "otel: split the OTLP backend into leanin-otel-otlp"
    },
    {
      "id": "F1",
      "title": "Prove final-application composition and document the package split",
      "outcome": "Application fixtures prove that a console/file-only final application depends on the core SDK without any HTTP, TLS or gRPC package, while an all-OTLP final application depends on core plus leanin-otel-otlp and selects http/json, http/protobuf or grpc through standard OTEL environment variables in one binary; root documentation records the library-versus-application dependency rules, package layout, protocol/TLS environment behavior and updated gates.",
      "dependsOn": [
        "X2"
      ],
      "consumes": [
        "SDK_CORE",
        "OTLP_PACKAGE"
      ],
      "ownedPaths": [
        "tests/apps",
        "docs",
        "README.md",
        "AGENTS.md",
        "packages/journald/README.md"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "evidence": [
        "the console/file-only application fixture builds, runs a console/file export and its materialized manifest/dependency closure has no sc-http-lean, sc_tls, leanin-grpc, protobuf or transport package",
        "the all-OTLP application fixture builds with core plus leanin-otel-otlp and the same binary exports over loopback for OTEL_EXPORTER_OTLP_PROTOCOL=http/json, http/protobuf and grpc using standard endpoint, header and TLS variables",
        "the API-only consumer remains free of SDK, exporter and network dependencies",
        "root README.md and AGENTS.md describe the final package layout, application dependencies, all-protocol environment behavior and the updated build/test gates, and the root gate plus otlp package checks are green"
      ],
      "commit": "otel: add final application fixtures and package docs"
    }
  ],
  "settlements": [
    {
      "interface": "OTLP_CONFIG",
      "commit": "0f357770000a1785469b9df2bd74d0cd1e11ab90",
      "reason": "X1 config parser landed"
    },
    {
      "interface": "OTLP_BACKEND",
      "commit": "0f357770000a1785469b9df2bd74d0cd1e11ab90",
      "reason": "X1 backend seam landed"
    },
    {
      "interface": "SDK_CORE",
      "commit": "6eb105d34b1a510802fafa72e856731bd63adf2f",
      "reason": "X2 core SDK package landed"
    },
    {
      "interface": "OTLP_PACKAGE",
      "commit": "6eb105d34b1a510802fafa72e856731bd63adf2f",
      "reason": "X2 leanin-otel-otlp package landed"
    }
  ]
}
```
