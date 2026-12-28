import Lake
open Lake DSL

/-!
The optional `leanin-otel-journald` package: a native journald log sink for the emission API.
It requires only `leanin-otel-api` by path and is not required by the root `leanin-otel` package
or `packages/api`.
-/

package «leanin-otel-journald» where
  version := v!"0.1.0"
  license := "Apache-2.0"
  fixedToolchain := true
  leanOptions := #[⟨`warningAsError, true⟩]

/-- The emission API package, supplying `LogRecord`, `Value`, `SpanContext` and `LogSink`. -/
require «leanin-otel-api» from "../api"

/-- The pure Lean journald protocol encoder modules. -/
@[default_target]
lean_lib OtelJournald where
  srcDir := "."
  roots := #[`Otel.Journald, `Otel.Journald.Encode]
  globs := #[
    .one `Otel.Journald,
    .one `Otel.Journald.Encode
  ]

/-- The package encoder smoke executable. -/
lean_exe «encode-smoke» where
  root := `EncodeSmoke
  srcDir := "tests"

/-- The package test driver: runs the encoder smoke executable. -/
@[test_driver]
script test (args) do
  let lake ← IO.appPath
  let child ← IO.Process.spawn {
    cmd := lake.toString
    args := #["exe", "encode-smoke"] ++ args.toArray
    cwd := some __dir__
    env := #[("LEAN_PATH", none), ("LEAN_SRC_PATH", none), ("LAKE", none), ("LAKE_HOME", none),
      ("LAKE_PKG_URL_MAP", none), ("ELAN_TOOLCHAIN", none)]
  }
  child.wait
