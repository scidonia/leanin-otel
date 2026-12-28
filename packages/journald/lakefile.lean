import Lake
open System Lake DSL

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

/-- The journald protocol encoder, native socket binding and public log sink modules. -/
@[default_target]
lean_lib OtelJournald where
  srcDir := "."
  roots := #[`Otel.Journald, `Otel.Journald.Encode, `Otel.Journald.Socket, `Otel.Journald.Sink]
  globs := #[
    .one `Otel.Journald,
    .one `Otel.Journald.Encode,
    .one `Otel.Journald.Socket,
    .one `Otel.Journald.Sink
  ]

/-- The C shim: `c/journald_socket.c` compiled and archived by Lake with the toolchain C
compiler, using only libc and the Lean ABI headers (no libsystemd, libuv or OpenSSL). -/
@[default_target]
extern_lib journaldNative pkg := do
  let srcJob ← inputFile (pkg.dir / "c" / "journald_socket.c") true
  let oJob ← buildO (pkg.buildDir / "c" / "journald_socket.o") srcJob
    #["-fPIC", s!"-I{← getLeanIncludeDir}"] #["-O2"]
  buildStaticLib (pkg.buildDir / "lib" / nameToStaticLib "journaldNative") #[oJob]

/-- The package encoder smoke executable. -/
lean_exe «encode-smoke» where
  root := `EncodeSmoke
  srcDir := "tests"

/-- The package sink smoke executable. -/
lean_exe «sink-smoke» where
  root := `SinkSmoke
  srcDir := "tests"

/-- The package test driver: runs the encoder smoke executable, then the sink smoke executable. -/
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
  let first ← runExe "encode-smoke"
  if first != 0 then
    pure first
  else
    runExe "sink-smoke"
