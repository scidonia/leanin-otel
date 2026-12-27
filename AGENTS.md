# Repository guidance

## Toolchain and packages

- The Lean toolchain is pinned to Lean 4.35.0 and supplied by the Nix dev shell (`flake.nix`).
  Use `nix develop -c ...` for toolchain commands; do not rely on a host `lean` or `lake`.
- The root `Otel` library is built with `warningAsError` enabled on the package.
- The test suite is a separate Lake package in `test/` with its own manifest and toolchain file.
  The root `lake test` driver runs `lake test` in `test/`.

## Tests

- Contract suites live in `test/OtelTest/*.lean` and are registered in `test/OtelTest.lean`.
- Tests are deterministic: use injected clocks and random-draw sources, and never reach the
  network or external filesystem state.
- Production modules (`Otel.lean` and `Otel/*.lean`) import Lean core/Std modules and sibling
  `Otel.*` modules only. LeanIn is reserved for the future `Otel/LeanIn.lean`; production
  modules do not import `LeanIn.*` or the Lean compiler library, and there is no direct
  `leanin-core` requirement.
- `lake-manifest.json`, `test/lake-manifest.json`, and `flake.lock` are tracked and are
  regenerated only when dependencies change.

## Gate

```bash
nix develop -c lake build
nix develop -c lake test
```
