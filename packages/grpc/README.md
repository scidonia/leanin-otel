# leanin-otel-grpc

An optional LeanIn OpenTelemetry gRPC package, scaffolded as a standalone Lake package and pinned
to the published `leanin-grpc` release.

## Release and pins

The package requires the published `leanin-grpc` release tag `v0.2.0`
(commit `47f739bb45db6a2705f1b6ecd4d2243f7b826680`). Its direct and transitive pins are:

| Dependency | Tag / version | Commit |
| --- | --- | --- |
| `leanin-grpc` | `v0.2.0` | `47f739bb45db6a2705f1b6ecd4d2243f7b826680` |
| `sc-http-lean` (`http`) | `v0.34.2` | `705c54b8b8ded60cf364067d30e15096d7cffcb0` |
| `transport-leanin` (subpackage of `sc-http-lean`) | `v0.34.2` | `705c54b8b8ded60cf364067d30e15096d7cffcb0` |
| `LeanIn` (`leanin`) | `v0.35.0` | `919801f4aae2acb81992d727fce05d5dc84fe33e` |
| `sc_tls` | `v0.9.0` | `d6496a88f9a08288b9fb418a40144095175deb86` |
| `protobuf` (`Lean-zh/protobuf`) | `v0.4.0` | `406da521c0ebb47207be28e3d9ef738de95a4dd3` |
| `binary` (`Lean-zh/binary`, transitive) | pinned revision | `c1adb7380ea3a538cd800bc5974a1fa05d8b488e` |

Lean itself is pinned to `leanprover/lean4:v4.35.0` in `lean-toolchain`.

## Optional-package isolation

This package has its own `lakefile.lean`, `lake-manifest.json` and `lean-toolchain`. The root
`leanin-otel` package, its `lakefile.lean`/`lake-manifest.json`, `packages/api` and the test suite
do not require `packages/grpc`, `leanin-grpc`, OpenSSL, libuv or Go, and no core package links
gRPC or native TLS libraries.

## Build, test and smoke

The root dev shell supplies the tools the optional package needs (`go` for the loopback peer,
`bash`, a C compiler, OpenSSL headers and libraries, `pkg-config`, and `python3` for the pin
check). Build and run the package from `packages/grpc`:

```bash
cd packages/grpc && nix develop ../.. -c lake build
cd packages/grpc && nix develop ../.. -c lake test
```

`lake test` runs the package's `test_driver`, which forwards to the `grpc-h2c-smoke` executable.
On success it prints the lines `PASS SMOKE-ECHO` then `PASS SMOKE-EMPTY` and exits 0. A failing
row prints `FAIL SMOKE-ECHO: <detail>` or `FAIL SMOKE-EMPTY: <detail>` and the executable exits
nonzero. The smoke executable can also be invoked directly:

```bash
cd packages/grpc && nix develop ../.. -c lake exe grpc-h2c-smoke
```

Run the pin check from the repository root; it reads `packages/grpc/lake-manifest.json` and
`packages/grpc/README.md`:

```bash
nix develop -c python3 packages/grpc/tests/check_pins.py
```

It prints `PASS PINS1` and exits 0 when every manifest pin and README pin row matches; any
mismatch prints `FAIL PINS1: <detail>` and exits nonzero.

## Layout

- `lakefile.lean` — package metadata, pinned requirements and the `grpc-h2c-smoke` executable.
- `tests/Smoke.lean` — loopback cleartext h2c unary smoke check over an explicit `.cleartext`
  `GrpcLeanin` channel: an echo call whose response payload must equal the request payload and an
  empty-response call whose response payload must be zero bytes.
- `tests/peer/` — stdlib-only Go loopback h2c peer serving the `Echo` and `Empty` unary paths on
  `127.0.0.1:0`.
- `tests/grpc.contract.md` — the package's provenance (`PINS1`) and loopback smoke (`SMOKE1`)
  behavior contract.
- `tests/check_pins.py` — Python stdlib check binding the manifest pins to the pin table above.
