import Lake
open Lake DSL

/-!
The optional `leanin-otel-otlp` package: OTLP exporters for traces, logs and metrics over the
shared `Otel.Config` and the transport-neutral `Otel.Export.Backend` seam. It requires the root
`leanin-otel` package by path and the pinned transport/protobuf dependencies, and is not required
by the root `leanin-otel` package or `packages/api`.
-/

package «leanin-otel-otlp» where
  version := v!"0.1.0"
  license := "Apache-2.0"
  fixedToolchain := true
  precompileImports := true
  leanOptions := #[⟨`warningAsError, true⟩]

/-- The root SDK package, supplying shared configuration, export interfaces and JSON encoders. -/
require «leanin-otel» from "../.."

/-- The gRPC client package, pinned to the published `v0.2.1` release tag. -/
require «leanin-grpc» from git "https://github.com/scidonia/leanin-grpc" @ "v0.2.1"

/-- The shared HTTP package, pinned to the `v0.34.3` release tag. -/
require http from git "https://github.com/scidonia/sc-http-lean.git" @ "v0.34.3"

/-- The LeanIn HTTP/2 and TLS client adapter, a subpackage of `sc-http-lean`. -/
require «transport-leanin» from git "https://github.com/scidonia/sc-http-lean.git" @ "v0.34.3" / "packages/transport-leanin"

/-- The `Std.Async` HTTP/1.1 and TLS transport adapter, a subpackage of `sc-http-lean`. -/
require «transport-std» from git "https://github.com/scidonia/sc-http-lean.git" @ "v0.34.3" / "packages/transport-std"

/-- LeanIn, pinned to the `v0.36.0` release tag. -/
require leanin from git "https://github.com/scidonia/leanin" @ "v0.36.0"

/-- The shared TLS session package, pinned to the `v0.9.0` release tag. -/
require sc_tls from git "https://github.com/scidonia/sc-tls-lean.git" @ "v0.9.0"

/-- Protobuf wire encoding and generated message support, pinned to `v0.4.0`. -/
require protobuf from git "https://github.com/Lean-zh/protobuf.git" @ "v0.4.0"

/-- The OTLP/gRPC exporters and the package backend list over the shared SDK seam. -/
@[default_target]
lean_lib OtelOtlp where
  srcDir := "."
  globs := #[
    .one `OtelOtlp,
    .one `Otel.Export.Http,
    .one `Otel.Export.Http.Types,
    .one `Otel.Export.Http.TransportStd,
    .one `Otel.Export.Transport,
    .one `Otel.Export.OtlpHttp,
    .one `Otel.Export.OtlpHttpBackend,
    .one `Otel.Grpc.Endpoint,
    .one `Otel.Grpc.Client,
    .one `Otel.Grpc.Exporter,
    .one `Otel.Grpc.Backend,
    .one `Otel.Otlp.Protobuf,
    .one `Otel.Otlp.Backends
  ]

/-- The loopback cleartext h2c smoke executable. It links libuv and OpenSSL for LeanIn and the
TLS bridge. -/
@[default_target]
lean_exe «grpc-h2c-smoke» where
  root := `Smoke
  srcDir := "tests"
  moreLinkArgs := #["-luv", "-lssl", "-lcrypto"]

/-- The loopback OTLP/gRPC smoke executable for configuration, export reuse, error mapping,
deadlines, cancellation, and empty-response cases. -/
@[default_target]
lean_exe «grpc-otlp-smoke» where
  root := `OtlpGrpcSmoke
  srcDir := "tests/otlp"
  moreLinkArgs := #["-luv", "-lssl", "-lcrypto"]

/-- The loopback behavior contract executable for the shared-config gRPC backend seam. -/
lean_exe «grpc-s1-contract» where
  root := `S1Grpc
  srcDir := "tests/scenarios"
  moreLinkArgs := #["-luv", "-lssl", "-lcrypto"]

/-- The loopback behavior contract executable for shared-config HTTP and gRPC backend selection. -/
lean_exe «backends-s2-contract» where
  root := `S2Backends
  srcDir := "tests/scenarios"
  moreLinkArgs := #["-luv", "-lssl", "-lcrypto"]

/-- The migrated HTTP, protobuf, OTLP and install test library run against the package build. -/
lean_lib OtlpTest where
  srcDir := "tests"
  globs := #[
    .one `OtlpTest,
    .one `OtelTest.Foundation,
    .one `OtelTest.LeanIn.Harness,
    .one `OtelTest.OtlpHttp,
    .one `OtelTest.Collector,
    .one `OtelTest.E2E,
    .one `OtelTest.Backend,
    .one `OtelTest.Install,
    .one `OtelTest.Console,
    .one `OtelTest.Protobuf
  ]

/-- The migrated package test suite executable. -/
lean_exe «otlp-suite» where
  root := `OtlpSuite
  srcDir := "tests"
  supportInterpreter := true
  moreLinkArgs := #["-luv", "-lssl", "-lcrypto"]

/-- The loopback real-collector smoke executable, invoked explicitly with the collector script. -/
lean_exe «grpc-collector-smoke» where
  root := `CollectorSmoke
  srcDir := "tests/collector"
  moreLinkArgs := #["-luv", "-lssl", "-lcrypto"]

/-- The package test driver: runs the loopback h2c smoke executable, then the OTLP/gRPC smoke. -/
@[test_driver]
script test (args) do
  let lake ← IO.appPath
  let runExe (name : String) : IO UInt32 := do
    let child ← IO.Process.spawn {
      cmd := lake.toString
      args := #["exe", name] ++ args.toArray
      cwd := some __dir__
      env := #[("LEAN_PATH", none), ("LEAN_SRC_PATH", none), ("LAKE", none), ("LAKE_HOME", none),
        ("LAKE_PKG_URL_MAP", none), ("ELAN_TOOLCHAIN", none)]
    }
    child.wait
  let first ← runExe "grpc-h2c-smoke"
  if first != 0 then
    pure first
  else
    let second ← runExe "grpc-otlp-smoke"
    if second != 0 then
      pure second
    else
      runExe "otlp-suite"
