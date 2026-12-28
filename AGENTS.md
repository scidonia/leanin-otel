# Repository guidance

## Toolchain and packages

- The Lean toolchain is pinned to Lean 4.35.0 and supplied by the Nix dev shell (`flake.nix`).
  Use `nix develop -c ...` for toolchain commands; do not rely on a host `lean` or `lake`.
- The root `Otel` library is built with `warningAsError` enabled on the package.
- The test suite is a separate Lake package in `test/` with its own manifest and toolchain file.
  The root `lake test` driver runs `lake test` in `test/`.

## Tests

- Contract suites live under `test/OtelTest/`, including subdirectories, and are registered
  via `test/OtelTest.lean` and subdirectory aggregators such as `test/OtelTest/LeanIn.lean`.
- Tests are deterministic: use injected clocks and random-draw sources. Suites may use loopback
  sockets and local temporary files/directories, but never contact an external network or rely
  on external filesystem state.
- Production modules (`Otel.lean` and `Otel/*.lean`) import Lean core/Std modules and sibling
  `Otel.*` modules only, except the LeanIn integration in `Otel/LeanIn.lean` and
  `Otel/LeanIn/`, which may import `LeanIn.*`. No production module imports the Lean
  compiler library, and there is no direct `leanin-core` requirement.
- `lake-manifest.json`, `test/lake-manifest.json`, and `flake.lock` are tracked and are
  regenerated only when dependencies change.

## Gate

```bash
nix develop -c lake build
nix develop -c lake test
```
