#!/usr/bin/env python3
"""Static and compiler isolation checks for the optional leanin-otel-journald package.

Verifies that:
  * the root package and the API package never reference packages/journald;
  * the journald package requires only the API path and no extra native/git dependencies;
  * its manifest has only the API path entry plus inherited LeanIn entries;
  * its Lean modules import only API, Std and sibling Otel.Journald modules;
  * the C shim guards Linux socket code and compiles off Linux with only libc/Lean headers;
  * the package lean-toolchain matches the root lean-toolchain.

Prints `PASS ISOLATION1` and exits 0 only when every check holds; otherwise prints
`FAIL ISOLATION1: <detail>` and exits nonzero. Uses the Python standard library only.
"""

import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

PACKAGE_DIR = Path(__file__).resolve().parent.parent
ROOT_DIR = PACKAGE_DIR.parent.parent
PIN_REV = "02b5feb520ee03e2a33eef7cb38591c84be6e70a"


class CheckFailure(Exception):
    pass


def fail(detail):
    raise CheckFailure(detail)


def read_text(path):
    try:
        return path.read_text(encoding="utf-8")
    except OSError as exc:
        fail(f"cannot read {path}: {exc}")


def strip_lean_comments(text):
    """Remove nested Lean block comments and line comments, preserving newlines."""
    out = []
    i = 0
    n = len(text)
    depth = 0
    in_string = False
    while i < n:
        if depth > 0:
            if text.startswith("/-", i):
                depth += 1
                i += 2
            elif text.startswith("-/", i):
                depth -= 1
                i += 2
            else:
                if text[i] == "\n":
                    out.append("\n")
                i += 1
        elif in_string:
            ch = text[i]
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
            else:
                if ch == '"':
                    in_string = False
                i += 1
        elif text.startswith("/-", i):
            depth = 1
            i += 2
        elif text.startswith("--", i):
            while i < n and text[i] != "\n":
                i += 1
        else:
            ch = text[i]
            if ch == '"':
                in_string = True
            out.append(ch)
            i += 1
    return "".join(out)


def strip_c_comments(text):
    """Remove C block and line comments, preserving newlines."""
    out = []
    i = 0
    n = len(text)
    in_string = False
    in_char = False
    while i < n:
        if in_string:
            ch = text[i]
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
            else:
                if ch == '"':
                    in_string = False
                i += 1
        elif in_char:
            ch = text[i]
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
            else:
                if ch == "'":
                    in_char = False
                i += 1
        elif text.startswith("/*", i):
            i += 2
            while i < n and not text.startswith("*/", i):
                if text[i] == "\n":
                    out.append("\n")
                i += 1
            i += 2
        elif text.startswith("//", i):
            while i < n and text[i] != "\n":
                i += 1
        else:
            ch = text[i]
            if ch == '"':
                in_string = True
            elif ch == "'":
                in_char = True
            out.append(ch)
            i += 1
    return "".join(out)


def check_root_and_api_isolation():
    targets = [ROOT_DIR / "lakefile.lean", ROOT_DIR / "lake-manifest.json"]
    for target in targets:
        if not target.is_file():
            fail(f"missing expected root file {target}")
    api_dir = ROOT_DIR / "packages" / "api"
    if not api_dir.is_dir():
        fail(f"missing API directory {api_dir}")
    for dirpath, dirnames, filenames in os.walk(api_dir):
        dirnames[:] = sorted(d for d in dirnames if d not in (".lake", ".git"))
        for filename in sorted(filenames):
            path = Path(dirpath) / filename
            if path.is_file():
                targets.append(path)
    for path in targets:
        text = read_text(path)
        if "journald" in text.lower():
            fail(f"{path} references journald")
    api_lakefile = read_text(api_dir / "lakefile.lean")
    if "packages/journald" in api_lakefile or "Otel.Journald" in api_lakefile:
        fail("packages/api/lakefile.lean references the journald package")


def check_package_lakefile():
    path = PACKAGE_DIR / "lakefile.lean"
    text = strip_lean_comments(read_text(path))
    requires = re.findall(r"(?m)^\s*require\b(.*)$", text)
    if len(requires) != 1:
        fail(f"{path} must have exactly one require statement, found {len(requires)}")
    require = " ".join(requires[0].split())
    if require != '«leanin-otel-api» from "../api"':
        fail(f"{path} requires {require!r}, expected only the API path ../api")
    if re.search(r"\bgit\b", text):
        fail(f"{path} contains a git dependency")
    for token in (
        "moreLinkArgs",
        "linkArgs",
        "moreLinkFlags",
        "libDirs",
        "pkg-config",
        "-lsystemd",
        "-luv",
        "-lssl",
        "-lcrypto",
        "-lcurl",
    ):
        if token in text:
            fail(f"{path} contains native/link dependency token {token!r}")


def normalize_package_name(name):
    if not isinstance(name, str):
        fail(f"manifest package name is not a string: {name!r}")
    return name.strip("«»")


def check_package_manifest():
    path = PACKAGE_DIR / "lake-manifest.json"
    try:
        manifest = json.loads(read_text(path))
    except json.JSONDecodeError as exc:
        fail(f"{path} is not valid JSON: {exc}")
    name = normalize_package_name(manifest.get("name"))
    if name != "leanin-otel-journald":
        fail(f"{path} package name is {name!r}, expected 'leanin-otel-journald'")
    packages = manifest.get("packages")
    if not isinstance(packages, list):
        fail(f"{path} has no packages list")
    direct = []
    names = set()
    for entry in packages:
        if not isinstance(entry, dict):
            fail(f"{path} has a non-object package entry")
        entry_name = normalize_package_name(entry.get("name"))
        names.add(entry_name)
        inherited = entry.get("inherited")
        if inherited is False:
            direct.append(entry)
            if (
                entry.get("type") != "path"
                or entry.get("dir") != "../api"
                or entry_name != "leanin-otel-api"
            ):
                fail(
                    f"{path} has unexpected direct dependency {entry_name!r}: {entry}"
                )
        elif entry.get("type") == "git":
            if inherited is not True:
                fail(f"{path} has a direct git dependency {entry_name!r}")
            if entry_name != "leanin":
                fail(f"{path} has unexpected git dependency {entry_name!r}")
            if entry.get("rev") != PIN_REV:
                fail(
                    f"{path} leanin pin is {entry.get('rev')!r}, expected {PIN_REV!r}"
                )
        elif entry.get("type") == "path":
            if entry_name != "leanin-core":
                fail(f"{path} has unexpected path dependency {entry_name!r}")
        else:
            fail(f"{path} has unexpected package dependency {entry_name!r}: {entry}")
    if len(direct) != 1:
        fail(f"{path} must have exactly one direct dependency (API path), found {len(direct)}")
    if names != {"leanin-otel-api", "leanin", "leanin-core"}:
        fail(f"{path} packages are {sorted(names)}, expected API plus inherited LeanIn")


def check_readme_pin_row():
    path = PACKAGE_DIR / "README.md"
    text = read_text(path)
    expected_cell = (
        "`https://github.com/scidonia/leanin` at "
        "`02b5feb520ee03e2a33eef7cb38591c84be6e70a` (LeanIn v0.36.0)"
    )
    for line in text.splitlines():
        if "|" not in line:
            continue
        cells = [cell.strip() for cell in line.split("|")]
        if cells and cells[0] == "":
            cells = cells[1:]
        if cells and cells[-1] == "":
            cells = cells[:-1]
        if (
            len(cells) >= 3
            and cells[0] == "`leanin` (`LeanIn`)"
            and cells[1] == "inherited git pin"
        ):
            if cells[2] != expected_cell:
                fail(
                    f"{path} leanin pin row cell is {cells[2]!r}, expected {expected_cell!r}"
                )
            return
    fail(f"{path} missing leanin inherited git pin row")


def api_module_names():
    api_dir = ROOT_DIR / "packages" / "api"
    modules = set()
    for dirpath, dirnames, filenames in os.walk(api_dir):
        dirnames[:] = [d for d in dirnames if d not in (".lake", ".git")]
        for filename in filenames:
            if filename.endswith(".lean"):
                rel = (Path(dirpath) / filename).relative_to(api_dir)
                modules.add(".".join(rel.with_suffix("").parts))
    return modules


def check_package_imports():
    otel_dir = PACKAGE_DIR / "Otel"
    module_files = []
    root_module = otel_dir / "Journald.lean"
    if root_module.is_file():
        module_files.append(root_module)
    journald_subdir = otel_dir / "Journald"
    if journald_subdir.is_dir():
        module_files.extend(sorted(journald_subdir.rglob("*.lean")))
    if not module_files:
        fail(f"no Otel.Journald modules found under {otel_dir}")
    allowed_api = api_module_names()
    import_re = re.compile(
        r"(?m)^\s*(?:public\s+|private\s+|meta\s+)*import\s+([A-Za-z0-9_.]+)"
    )
    for path in module_files:
        text = strip_lean_comments(read_text(path))
        for module in import_re.findall(text):
            allowed = (
                module == "Otel.Journald"
                or module.startswith("Otel.Journald.")
                or module == "Std"
                or module.startswith("Std.")
                or module in allowed_api
            )
            if not allowed:
                fail(f"{path} imports disallowed module {module!r}")


def find_linux_guards(text):
    """Return top-level `#if defined(__linux__)` guards as (start, else_at, endif) indices."""
    lines = text.splitlines()
    guards = []
    depth = 0
    current = None
    for idx, line in enumerate(lines):
        stripped = line.strip()
        if not stripped.startswith("#"):
            continue
        directive = stripped[1:].strip()
        if directive.startswith("if"):
            depth += 1
            if (
                depth == 1
                and re.match(r"if\s+defined\(\s*__linux__\s*\)", directive)
            ):
                current = [idx, None, None]
        elif directive.startswith("else") or directive.startswith("elif"):
            if current is not None and depth == 1 and current[1] is None:
                current[1] = idx
        elif directive.startswith("endif"):
            if current is not None and depth == 1:
                current[2] = idx
                guards.append(tuple(current))
                current = None
            depth -= 1
    if not guards:
        fail("C shim has no #if defined(__linux__) guard")
    if current is not None:
        fail("C shim #if defined(__linux__) guard has no matching #endif")
    return lines, guards


def check_c_shim():
    path = PACKAGE_DIR / "c" / "journald_socket.c"
    raw = read_text(path)
    text = strip_c_comments(raw)
    if re.search(r"systemd|sd_journal", text, re.IGNORECASE):
        fail(f"{path} references libsystemd")
    lines, guards = find_linux_guards(text)
    fallback_found = False
    for start, else_at, endif in guards:
        if else_at is None:
            continue
        else_text = "\n".join(lines[else_at + 1 : endif])
        if "ENOSYS" in else_text:
            if "#include" in else_text:
                fail(f"{path} #else fallback includes headers")
            fallback_found = True
    if not fallback_found:
        fail(f"{path} has no __linux__ #else fallback returning ENOSYS")

    def guarded_linux(idx):
        for start, else_at, endif in guards:
            if start < idx < endif:
                if else_at is None or idx < else_at:
                    return True
        return False

    for idx, line in enumerate(lines):
        if re.search(r"\bsocket\s*\(", line) or re.search(
            r"#include\s*<(sys/socket\.h|sys/un\.h|unistd\.h)>", line
        ):
            if not guarded_linux(idx):
                fail(f"{path}:{idx + 1} uses Linux-only API/header outside __linux__ guard")

    cc = shutil.which("cc")
    if cc is None:
        fail("C compiler 'cc' not found on PATH")
    lean = shutil.which("lean")
    if lean is None:
        fail("Lean compiler 'lean' not found on PATH")
    prefix_result = subprocess.run(
        [lean, "--print-prefix"], capture_output=True, text=True
    )
    if prefix_result.returncode != 0:
        fail(f"'lean --print-prefix' failed: {prefix_result.stderr.strip()}")
    include_dir = Path(prefix_result.stdout.strip()) / "include"
    if not include_dir.is_dir():
        fail(f"Lean include directory not found: {include_dir}")

    base = [cc, "-fsyntax-only", "-Wall", "-Wextra", "-Werror"]
    non_linux_cmd = base + ["-U__linux__", f"-I{include_dir}", str(path)]
    linux_cmd = base + [f"-I{include_dir}", str(path)]
    for label, cmd in (("non-Linux (-U__linux__)", non_linux_cmd), ("Linux", linux_cmd)):
        try:
            result = subprocess.run(cmd, capture_output=True, text=True)
        except OSError as exc:
            fail(f"cannot run C compiler for {label}: {exc}")
        if result.returncode != 0:
            detail = (result.stderr or result.stdout).strip().replace("\n", "; ")
            fail(f"{label} C compile failed: {detail}")


def check_toolchain():
    root_toolchain = read_text(ROOT_DIR / "lean-toolchain").strip()
    package_toolchain = read_text(PACKAGE_DIR / "lean-toolchain").strip()
    if not root_toolchain:
        fail("root lean-toolchain is empty")
    if package_toolchain != root_toolchain:
        fail(
            f"package lean-toolchain {package_toolchain!r} does not match root "
            f"{root_toolchain!r}"
        )


def main():
    checks = [
        check_root_and_api_isolation,
        check_package_lakefile,
        check_package_manifest,
        check_readme_pin_row,
        check_package_imports,
        check_c_shim,
        check_toolchain,
    ]
    try:
        for check in checks:
            check()
    except CheckFailure as exc:
        print(f"FAIL ISOLATION1: {exc}")
        return 1
    except Exception as exc:  # noqa: BLE001 - report any unexpected failure as a check failure
        print(f"FAIL ISOLATION1: unexpected error: {exc}")
        return 1
    print("PASS ISOLATION1")
    return 0


if __name__ == "__main__":
    sys.exit(main())
