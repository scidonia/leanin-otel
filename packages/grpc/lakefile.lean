import Lake
open Lake DSL

/-!
The optional `leanin-otel-grpc` package: OTLP/gRPC exporters for traces, logs and metrics for
LeanIn pinned to the published `leanin-grpc` `v0.2.0` release and its released dependency tags.
It requires the root `leanin-otel` package by path for `Otel.Otlp.Protobuf` and `Otel.Export`,
and is not required by the root `leanin-otel` package or `packages/api`.
-/

package «leanin-otel-grpc» where
  version := v!"0.1.0"
  license := "Apache-2.0"
  fixedToolchain := true
  leanOptions := #[⟨`warningAsError, true⟩]

/-- The root SDK package, supplying the OTLP protobuf encoders and export interfaces. -/
require «leanin-otel» from "../.."

/-- The gRPC client package, pinned to the published `v0.2.0` release tag. -/
require «leanin-grpc» from git "https://github.com/scidonia/leanin-grpc" @ "v0.2.0"

/-- The shared HTTP package, pinned to the `v0.34.2` release tag. -/
require http from git "https://github.com/scidonia/sc-http-lean.git" @ "v0.34.2"

/-- The LeanIn HTTP/2 and TLS client adapter, a subpackage of `sc-http-lean`. -/
require «transport-leanin» from git "https://github.com/scidonia/sc-http-lean.git" @ "v0.34.2" / "packages/transport-leanin"

/-- LeanIn, pinned to the `v0.35.0` release tag. -/
require leanin from git "https://github.com/scidonia/leanin" @ "v0.35.0"

/-- The shared TLS session package, pinned to the `v0.9.0` release tag. -/
require sc_tls from git "https://github.com/scidonia/sc-tls-lean.git" @ "v0.9.0"

/-- Protobuf wire encoding and generated message support, pinned to `v0.4.0`. -/
require protobuf from git "https://github.com/Lean-zh/protobuf.git" @ "v0.4.0"

/-- The package-local OTLP/gRPC configuration and exporter modules over the root SDK encoders. -/
@[default_target]
lean_lib OtelGrpc where
  srcDir := "."
  roots := #[`Otel.Grpc.Config, `Otel.Grpc.Client, `Otel.Grpc.Exporter]
  globs := #[.one `Otel.Grpc.Config, .one `Otel.Grpc.Client, .one `Otel.Grpc.Exporter]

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
    runExe "grpc-otlp-smoke"
