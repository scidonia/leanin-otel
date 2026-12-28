# Optional gRPC package behavior contract

## Scenarios

### PINS1 — Package provenance and manifest pin resolution

**Actor:** An external repository verifier (developer or CI) reading the optional package's
tracked metadata files through a process invocation.

**Boundary:** From the repository checkout root, the invocation
`nix develop -c python3 packages/grpc/tests/check_pins.py` reads
`packages/grpc/lake-manifest.json` as JSON and `packages/grpc/README.md` as Markdown.

**Given:** The `packages/grpc` package exists with tracked `lake-manifest.json` and `README.md`.

**When:** The verifier runs `nix develop -c python3 packages/grpc/tests/check_pins.py` from the
checkout root.

**Then:**
- The manifest's top-level `name` is `«leanin-otel-grpc»`.
- The manifest `packages` entry named `«leanin-grpc»` has `type == "git"`,
  `inherited == false`, `inputRev == "v0.2.0"`, and
  `rev == "47f739bb45db6a2705f1b6ecd4d2243f7b826680"`.
- Every direct git requirement in the manifest (`type == "git"` and `inherited == false`) binds
  its `name` to the exact `inputRev`/`rev` pair in the table below, and its `inputRev` is a
  non-empty released tag matching `^v[0-9]+\.[0-9]+\.[0-9]+$`:

  | Manifest `name` | `inputRev` | `rev` |
  | --- | --- | --- |
  | `«leanin-grpc»` | `v0.2.0` | `47f739bb45db6a2705f1b6ecd4d2243f7b826680` |
  | `http` | `v0.34.2` | `705c54b8b8ded60cf364067d30e15096d7cffcb0` |
  | `«transport-leanin»` | `v0.34.2` | `705c54b8b8ded60cf364067d30e15096d7cffcb0` |
  | `leanin` | `v0.35.0` | `919801f4aae2acb81992d727fce05d5dc84fe33e` |
  | `sc_tls` | `v0.9.0` | `d6496a88f9a08288b9fb418a40144095175deb86` |
  | `protobuf` | `v0.4.0` | `406da521c0ebb47207be28e3d9ef738de95a4dd3` |

- The inherited `binary` entry remains inherited (`inherited == true`, `inputRev == null`,
  `rev == "c1adb7380ea3a538cd800bc5974a1fa05d8b488e"`).
- In the README pin table, each Markdown table row binds its dependency label in the first cell
  to the tag/version cell and commit cell in that same row, matching the manifest entry for that
  dependency:

  | First cell (dependency) | Tag/version cell | Commit cell |
  | --- | --- | --- |
  | `leanin-grpc` | `v0.2.0` | `47f739bb45db6a2705f1b6ecd4d2243f7b826680` |
  | `sc-http-lean` (`http`) | `v0.34.2` | `705c54b8b8ded60cf364067d30e15096d7cffcb0` |
  | `transport-leanin` (subpackage of `sc-http-lean`) | `v0.34.2` | `705c54b8b8ded60cf364067d30e15096d7cffcb0` |
  | `LeanIn` (`leanin`) | `v0.35.0` | `919801f4aae2acb81992d727fce05d5dc84fe33e` |
  | `sc_tls` | `v0.9.0` | `d6496a88f9a08288b9fb418a40144095175deb86` |
  | `protobuf` (`Lean-zh/protobuf`) | `v0.4.0` | `406da521c0ebb47207be28e3d9ef738de95a4dd3` |
  | `binary` (`Lean-zh/binary`, transitive) | `pinned revision` | `c1adb7380ea3a538cd800bc5974a1fa05d8b488e` |

- The process exits 0 when every relation holds and nonzero when any manifest or README pin
  relation is broken.

**Why:** The optional package must be pinned to the published `leanin-grpc` release and its
released dependency tags, recorded consistently in its manifest and README.

### SMOKE1 — Loopback cleartext h2c unary smoke including zero-byte response

**Actor:** A developer or CI process invoking the optional package's test command.

**Boundary:** From `packages/grpc`, the invocation `nix develop ../.. -c lake test`, which runs
the `grpc-h2c-smoke` executable driving `GrpcLeanin.unary` over an explicit `.cleartext` channel
against the loopback h2c peer spawned from `packages/grpc/tests/peer` on `127.0.0.1:0`.

**Given:** A loopback h2c peer served by the package's stdlib-only Go fixture, using no TLS,
external network or certificates.

**When:** The developer runs `nix develop ../.. -c lake test` from `packages/grpc`.

**Then:**
- The process exits 0.
- Standard output contains the exact lines `PASS SMOKE-ECHO` then `PASS SMOKE-EMPTY`, one per
  line in that order, and no line starting with `FAIL `.
- `PASS SMOKE-ECHO` is emitted only after the echo unary call returns status `.ok`,
  `trailersOnly == false`, and a response payload byte-equal to the request payload `0a 02 68 69`.
- `PASS SMOKE-EMPTY` is emitted only after the empty-response unary call returns status `.ok`,
  `trailersOnly == false`, a response payload of size 0, and payload bytes equal to empty.
- On any failing row the executable prints `FAIL SMOKE-ECHO: <detail>` or
  `FAIL SMOKE-EMPTY: <detail>` and exits nonzero.

**Why:** The optional package's smoke path must demonstrate a working loopback cleartext h2c
unary call through `GrpcLeanin.unary` for both a non-empty response and a zero-byte response.
