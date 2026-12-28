import Lake
open Lake DSL

/-!
The optional `leanin-otel-grpc` package: a gRPC client on LeanIn pinned to the published
`leanin-grpc` `v0.2.0` release and its released dependency tags. It is standalone and is not
required by the root `leanin-otel` package or `packages/api`.
-/

package «leanin-otel-grpc» where
  version := v!"0.1.0"
  license := "Apache-2.0"
  fixedToolchain := true
  leanOptions := #[⟨`warningAsError, true⟩]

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

/-- The loopback cleartext h2c smoke executable. It links libuv and OpenSSL for LeanIn and the
TLS bridge. -/
@[default_target]
lean_exe «grpc-h2c-smoke» where
  root := `Smoke
  srcDir := "tests"
  moreLinkArgs := #["-luv", "-lssl", "-lcrypto"]

/-- The package test driver: builds and runs the loopback cleartext h2c smoke executable. -/
@[test_driver]
script test (args) do
  let lake ← IO.appPath
  let smoke ← IO.Process.spawn {
    cmd := lake.toString
    args := #["exe", "grpc-h2c-smoke"] ++ args.toArray
    cwd := some __dir__
    env := #[("LEAN_PATH", none), ("LEAN_SRC_PATH", none), ("LAKE", none), ("LAKE_HOME", none),
      ("LAKE_PKG_URL_MAP", none), ("ELAN_TOOLCHAIN", none)]
  }
  smoke.wait
