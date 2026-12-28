import Lake
open System Lake DSL

package «leanin-otel» where
  version := v!"0.1.0"
  license := "Apache-2.0"
  licenseFiles := #["LICENSE", "NOTICE"]
  fixedToolchain := true
  leanOptions := #[⟨`warningAsError, true⟩]

require «leanin-otel-api» from "packages/api"
require leanin from git "https://github.com/scidonia/leanin" @ "02b5feb520ee03e2a33eef7cb38591c84be6e70a"

/-- The shared HTTP package, pinned to the `v0.34.3` release tag. -/
require http from git "https://github.com/scidonia/sc-http-lean.git" @ "v0.34.3"

/-- The `Std.Async` HTTP/1.1 and TLS transport adapter, a subpackage of `sc-http-lean`. -/
require «transport-std» from git "https://github.com/scidonia/sc-http-lean.git" @ "v0.34.3" / "packages/transport-std"

@[default_target]
lean_lib Otel.Install where
  globs := #[
    .one `Otel.Config,
    .andSubmodules `Otel.Export,
    .one `Otel.Install,
    .one `Otel.Json,
    .one `Otel.Log.Provider,
    .one `Otel.Metrics.Provider,
    .one `Otel.Otlp,
    .one `Otel.Otlp.Protobuf,
    .one `Otel.Resource,
    .one `Otel.Testing,
    .one `Otel.Tracer.Provider
  ]

/-- The suite is a separate package so its dependencies stay out of consumers' graphs. -/
@[test_driver]
script tests (args) do
  let lake ← IO.appPath
  let suite ← IO.Process.spawn {
    cmd := lake.toString
    args := #["test"] ++ args.toArray
    cwd := some (__dir__ / "test")
    env := #[("LEAN_PATH", none), ("LEAN_SRC_PATH", none), ("LAKE", none), ("LAKE_HOME", none),
      ("LAKE_PKG_URL_MAP", none), ("ELAN_TOOLCHAIN", none)]
  }
  suite.wait
