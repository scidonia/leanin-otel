#!/usr/bin/env python3
"""Check the console/file-only application fixture and its dependency closure."""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import tomllib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
FIXTURE_DIR = REPO_ROOT / "tests/apps/console-file"
FIXTURE_FILES = ("lakefile.toml", "lean-toolchain", "lake-manifest.json", "Main.lean")

PACKAGE_NAME = "otelConsoleFileApp"
APP_TARGET = "console-file-app"
TOOLCHAIN = "leanprover/lean4:v4.35.0"
LEANIN_URL = "https://github.com/scidonia/leanin"
LEANIN_REV = "02b5feb520ee03e2a33eef7cb38591c84be6e70a"
EXPECTED_INSTALL_WARNING = (
    "otel install warning: no exporter configured for signals: metrics"
)

EXPECTED_MANIFEST_PACKAGES = {
    "«leanin-otel»",
    "leanin",
    "«leanin-otel-api»",
    "«leanin-core»",
}
FORBIDDEN_REQUIRE_NAMES = {
    "leanin-otel-otlp",
    "leanin-grpc",
    "http",
    "transport-std",
    "transport-leanin",
    "sc_tls",
    "protobuf",
}
FORBIDDEN_MANIFEST_TOKENS = (
    "sc-http-lean",
    "transport-std",
    "transport-leanin",
    "sc_tls",
    "sc-tls-lean",
    "leanin-grpc",
    "protobuf",
)
BARE_HTTP_RE = re.compile(r"(?<![A-Za-z0-9_-])http(?![A-Za-z0-9_-])", re.IGNORECASE)

ALLOWED_IMPORTS = {"Otel", "Otel.Install"}
FORBIDDEN_IMPORT_ROOTS = (
    "Otel.Otlp",
    "Otel.Grpc",
    "Otel.Export.Http",
    "Otel.Export.Transport",
    "Otel.Export.OtlpHttp",
    "TransportStd",
    "Http",
    "Tls",
    "LeanIn",
    "Protobuf",
)

CONTROL_FILES = (
    "lakefile.lean",
    "test/api-consumer/lakefile.toml",
    "test/api-consumer/Consumer.lean",
    "test/api-consumer/lake-manifest.json",
    "packages/otlp/lakefile.lean",
    "Otel/Install.lean",
)
ABSENT_SENTINEL = "tests/apps/__synthetic_absent_sentinel__.lean"

failures: list[tuple[str, str]] = []


def report(ok: bool, description: str, detail: str = "") -> bool:
    if ok:
        print(f"PASS {description}")
    else:
        failures.append((description, detail))
        suffix = f": {detail}" if detail else ""
        print(f"FAIL {description}{suffix}")
    return ok


def read_text(path: Path) -> str | None:
    try:
        return path.read_text(encoding="utf-8")
    except OSError:
        return None


def read_fixture_text(name: str) -> str | None:
    return read_text(FIXTURE_DIR / name)


def read_repo_text(rel: str) -> str | None:
    return read_text(REPO_ROOT / rel)


def path_found(rel: str) -> bool:
    return (REPO_ROOT / rel).is_file()


def strip_lean_comments(text: str) -> str:
    out: list[str] = []
    i = 0
    n = len(text)
    depth = 0
    in_string = False
    while i < n:
        ch = text[i]
        if depth == 0 and not in_string:
            if text.startswith("/-", i):
                depth = 1
                i += 2
                continue
            if text.startswith("--", i):
                j = text.find("\n", i)
                if j == -1:
                    break
                i = j
                continue
            if ch == '"':
                in_string = True
            out.append(ch)
            i += 1
            continue
        if in_string:
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if ch == '"':
                in_string = False
            i += 1
            continue
        if text.startswith("/-", i):
            depth += 1
            i += 2
            continue
        if text.startswith("-/", i):
            depth -= 1
            i += 2
            continue
        i += 1
    return "".join(out)


IMPORT_RE = re.compile(
    r"^\s*(?:(?:public|private|meta)\s+)*import\s+([A-Za-z_][A-Za-z0-9_.']*)"
)
DECLARATION_RE = re.compile(
    r"(?m)^\s*(lean_exe|lean_lib)\s+(«[^»]+»|[A-Za-z0-9_.\-]+)"
)


def parse_imports(text: str) -> list[str]:
    imports: list[str] = []
    for line in strip_lean_comments(text).splitlines():
        match = IMPORT_RE.match(line)
        if match:
            imports.append(match.group(1))
    return imports


def declarations_in(text: str) -> set[tuple[str, str]]:
    return {
        (match.group(1), match.group(2))
        for match in DECLARATION_RE.finditer(strip_lean_comments(text))
    }


def forbidden_manifest_hits(packages: object, raw_text: str) -> set[str]:
    hits: set[str] = set()
    chunks = [raw_text]
    if isinstance(packages, list):
        for entry in packages:
            if not isinstance(entry, dict):
                continue
            for key in ("name", "url", "subDir", "dir"):
                value = entry.get(key)
                if isinstance(value, str):
                    chunks.append(value)
    for chunk in chunks:
        low = chunk.lower()
        for token in FORBIDDEN_MANIFEST_TOKENS:
            if token.lower() in low:
                hits.add(token)
        if BARE_HTTP_RE.search(chunk):
            hits.add("http")
    return hits


def snippet(text: str, limit: int = 400) -> str:
    text = text.strip()
    if len(text) <= limit:
        return text
    return text[:limit] + "...<truncated>"


def check_controls() -> None:
    missing_paths = [rel for rel in CONTROL_FILES if not path_found(rel)]
    report(
        not missing_paths,
        "control: path detector finds existing control files",
        f"missing {missing_paths}",
    )
    report(
        not path_found(ABSENT_SENTINEL),
        "control: path detector reports synthetic absent sentinel as absent",
        f"unexpectedly found {ABSENT_SENTINEL}",
    )

    root_lakefile = read_repo_text("lakefile.lean")
    otlp_lakefile = read_repo_text("packages/otlp/lakefile.lean")
    root_decls = declarations_in(root_lakefile) if root_lakefile is not None else set()
    otlp_decls = declarations_in(otlp_lakefile) if otlp_lakefile is not None else set()
    found_lib = ("lean_lib", "Otel.Install") in root_decls
    found_exe = ("lean_exe", "«grpc-h2c-smoke»") in otlp_decls
    sentinel_decl = ("lean_exe", "«absent-sentinel»") in (root_decls | otlp_decls)
    report(
        found_lib and found_exe and not sentinel_decl,
        "control: declaration detector finds existing lean_lib/lean_exe declarations and no sentinel",
        f"lean_lib={found_lib} lean_exe={found_exe} sentinel={sentinel_decl}",
    )

    install_text = read_repo_text("Otel/Install.lean")
    source_ok = (
        install_text is not None
        and "def installFromEnvironment" in install_text
        and "__synthetic_absent_marker__" not in install_text
    )
    report(
        source_ok,
        "control: source detector finds existing installFromEnvironment declaration and no sentinel",
        "Otel/Install.lean missing or control declaration not found",
    )

    synthetic_packages = [
        {"name": "sc-http-lean", "url": "https://example.invalid/sc-http-lean.git"},
        {"name": "leanin-grpc", "url": "https://example.invalid/leanin-grpc.git"},
        {"name": "protobuf", "url": "https://example.invalid/protobuf.git"},
        {"name": "http", "url": "https://example.invalid/http.git"},
    ]
    synthetic_raw = json.dumps({"packages": synthetic_packages})
    synthetic_hits = forbidden_manifest_hits(synthetic_packages, synthetic_raw)
    expected_synthetic = {"sc-http-lean", "leanin-grpc", "protobuf", "http"}
    missed = expected_synthetic - synthetic_hits
    report(
        not missed,
        "control: forbidden manifest detector flags synthetic forbidden entries",
        f"missed {sorted(missed)}",
    )

    clean_packages = [{"name": "«leanin-otel»", "type": "path", "dir": "../../.."}]
    clean_raw = json.dumps({"packages": clean_packages})
    clean_hits = forbidden_manifest_hits(clean_packages, clean_raw)
    report(
        not clean_hits,
        "control: forbidden manifest detector accepts clean synthetic manifest",
        f"flagged {sorted(clean_hits)}",
    )


def check_fixture() -> None:
    present = True
    for name in FIXTURE_FILES:
        path = FIXTURE_DIR / name
        ok = path.is_file() and path.stat().st_size > 0
        report(
            ok,
            f"fixture layout: tests/apps/console-file/{name} exists and is nonempty",
            f"missing or empty {path}",
        )
        present = present and ok

    lakefile_text = read_fixture_text("lakefile.toml")
    lakefile = None
    if lakefile_text is not None:
        try:
            lakefile = tomllib.loads(lakefile_text)
        except Exception as exc:
            report(
                False,
                "fixture layout: lakefile.toml parses as TOML",
                f"{type(exc).__name__}: {exc}",
            )
    if isinstance(lakefile, dict):
        report(
            lakefile.get("name") == PACKAGE_NAME,
            f"fixture layout: lakefile.toml declares package {PACKAGE_NAME}",
            f"observed {lakefile.get('name')!r}",
        )
        default_targets = lakefile.get("defaultTargets")
        exes = lakefile.get("lean_exe", [])
        if isinstance(exes, dict):
            exes = [exes]
        target_ok = (
            isinstance(default_targets, list)
            and default_targets == [APP_TARGET]
            and isinstance(exes, list)
            and any(
                isinstance(exe, dict)
                and exe.get("name") == APP_TARGET
                and exe.get("root") == "Main"
                for exe in exes
            )
        )
        report(
            target_ok,
            "fixture layout: lakefile.toml declares default target console-file-app rooted at Main",
            f"defaultTargets={default_targets!r} lean_exe={exes!r}",
        )
        lean_options = lakefile.get("leanOptions", {})
        options_ok = (
            isinstance(lean_options, dict)
            and lean_options.get("warningAsError") is True
            and lakefile.get("precompileImports") is True
            and lakefile.get("packagesDir") == "../../../.lake/packages"
        )
        report(
            options_ok,
            "fixture layout: lakefile.toml sets warningAsError, precompileImports, and packagesDir",
            f"leanOptions={lean_options!r} precompileImports={lakefile.get('precompileImports')!r} packagesDir={lakefile.get('packagesDir')!r}",
        )
        requires = lakefile.get("require", [])
        if isinstance(requires, dict):
            requires = [requires]
        req_names = {
            req.get("name")
            for req in requires
            if isinstance(req, dict) and isinstance(req.get("name"), str)
        }
        one_req = (
            isinstance(requires, list)
            and len(requires) == 1
            and isinstance(requires[0], dict)
            and requires[0].get("name") == "leanin-otel"
            and requires[0].get("path") == "../../.."
            and "url" not in requires[0]
            and "git" not in requires[0]
        )
        forbidden_reqs = req_names & FORBIDDEN_REQUIRE_NAMES
        report(
            one_req and not forbidden_reqs,
            "fixture layout: lakefile.toml requires only leanin-otel at ../../..",
            f"requires={requires!r} forbidden={sorted(forbidden_reqs)}",
        )
    else:
        for desc in (
            f"fixture layout: lakefile.toml declares package {PACKAGE_NAME}",
            "fixture layout: lakefile.toml declares default target console-file-app rooted at Main",
            "fixture layout: lakefile.toml sets warningAsError, precompileImports, and packagesDir",
            "fixture layout: lakefile.toml requires only leanin-otel at ../../..",
        ):
            report(False, desc, "lakefile.toml missing or unreadable")

    toolchain_text = read_fixture_text("lean-toolchain")
    report(
        toolchain_text is not None and toolchain_text.strip() == TOOLCHAIN,
        "fixture layout: lean-toolchain pinned to leanprover/lean4:v4.35.0",
        f"observed {toolchain_text.strip() if toolchain_text is not None else None!r}",
    )

    main_text = read_fixture_text("Main.lean")
    if main_text is not None:
        stripped = strip_lean_comments(main_text)
        imports = parse_imports(main_text)
        forbidden_imports = [
            module
            for module in imports
            if any(
                module == root or module.startswith(root + ".")
                for root in FORBIDDEN_IMPORT_ROOTS
            )
        ]
        report(
            set(imports) == ALLOWED_IMPORTS and not forbidden_imports,
            "source boundary: Main.lean imports only Otel and Otel.Install",
            f"imports={imports!r} forbidden={forbidden_imports!r}",
        )
        report(
            "Otel.Install.installFromEnvironment" in stripped
            and "otlpBackends" not in stripped,
            "source boundary: Main.lean calls installFromEnvironment without otlpBackends",
            "installFromEnvironment call missing or otlpBackends present",
        )
        markers = (
            '"console-file-app.span"',
            '"console-file-app.log"',
            '"console-file-app"',
        )
        missing_markers = [marker for marker in markers if marker not in stripped]
        report(
            not missing_markers,
            "source boundary: Main.lean carries the fixture span, log, and application markers",
            f"missing {missing_markers}",
        )
    else:
        for desc in (
            "source boundary: Main.lean imports only Otel and Otel.Install",
            "source boundary: Main.lean calls installFromEnvironment without otlpBackends",
            "source boundary: Main.lean carries the fixture span, log, and application markers",
        ):
            report(False, desc, "Main.lean missing or unreadable")

    manifest_text = read_fixture_text("lake-manifest.json")
    manifest = None
    if manifest_text is not None:
        try:
            manifest = json.loads(manifest_text)
            report(True, "manifest closure: lake-manifest.json parses as JSON")
        except Exception as exc:
            report(
                False,
                "manifest closure: lake-manifest.json parses as JSON",
                f"{type(exc).__name__}: {exc}",
            )
    if isinstance(manifest, dict) and manifest_text is not None:
        packages = manifest.get("packages")
        entries = (
            [entry for entry in packages if isinstance(entry, dict)]
            if isinstance(packages, list)
            else []
        )
        names = [entry.get("name") for entry in entries]
        write_ok = (
            manifest.get("name") == PACKAGE_NAME
            and isinstance(packages, list)
            and len(entries) == len(packages)
            and len(names) == len(EXPECTED_MANIFEST_PACKAGES)
            and len(set(names)) == len(names)
            and set(names) == EXPECTED_MANIFEST_PACKAGES
        )
        report(
            write_ok,
            "manifest closure: lake-manifest.json names otelConsoleFileApp and exactly the four expected packages",
            f"name={manifest.get('name')!r} packages={names!r}",
        )
        by_name = {
            entry.get("name"): entry
            for entry in entries
            if isinstance(entry.get("name"), str)
        }

        root_entry = by_name.get("«leanin-otel»", {})
        report(
            root_entry.get("type") == "path"
            and root_entry.get("inherited") is False
            and root_entry.get("dir") == "../../..",
            "manifest closure: «leanin-otel» is a non-inherited path at ../../..",
            f"entry={root_entry!r}",
        )

        leanin_entry = by_name.get("leanin", {})
        report(
            leanin_entry.get("type") == "git"
            and leanin_entry.get("inherited") is True
            and leanin_entry.get("url") == LEANIN_URL
            and leanin_entry.get("rev") == LEANIN_REV
            and leanin_entry.get("inputRev") == LEANIN_REV,
            "manifest closure: leanin is inherited git at the pinned rev and inputRev",
            f"entry={leanin_entry!r}",
        )

        api_entry = by_name.get("«leanin-otel-api»", {})
        report(
            api_entry.get("type") == "path"
            and api_entry.get("inherited") is True
            and api_entry.get("dir") == "../../../packages/api",
            "manifest closure: «leanin-otel-api» is an inherited path at ../../../packages/api",
            f"entry={api_entry!r}",
        )

        core_entry = by_name.get("«leanin-core»", {})
        core_dir = core_entry.get("dir")
        report(
            core_entry.get("type") == "path"
            and core_entry.get("inherited") is True
            and isinstance(core_dir, str)
            and core_dir.startswith("../../../.lake/packages/leanin/"),
            "manifest closure: «leanin-core» is an inherited path under the root LeanIn cache",
            f"entry={core_entry!r}",
        )

        hits = forbidden_manifest_hits(entries, manifest_text)
        report(
            not hits,
            "manifest closure: no forbidden HTTP/TLS/gRPC/protobuf package entries or URLs",
            f"found {sorted(hits)}",
        )
        report(
            not hits,
            "control: clean fixture manifest accepted by forbidden-closure detector",
            f"flagged {sorted(hits)}",
        )
    else:
        for desc in (
            "manifest closure: lake-manifest.json names otelConsoleFileApp and exactly the four expected packages",
            "manifest closure: «leanin-otel» is a non-inherited path at ../../..",
            "manifest closure: leanin is inherited git at the pinned rev and inputRev",
            "manifest closure: «leanin-otel-api» is an inherited path at ../../../packages/api",
            "manifest closure: «leanin-core» is an inherited path under the root LeanIn cache",
            "manifest closure: no forbidden HTTP/TLS/gRPC/protobuf package entries or URLs",
        ):
            report(False, desc, "lake-manifest.json missing or unreadable")
        print(
            "SKIP control: clean fixture manifest accepted by forbidden-closure detector "
            "(fixture manifest absent)"
        )

    return present


def parse_json_object_lines(text: str) -> list[dict]:
    rows: list[dict] = []
    for line in text.splitlines():
        stripped = line.strip()
        if not stripped:
            continue
        try:
            value = json.loads(stripped)
        except Exception:
            continue
        if isinstance(value, dict):
            rows.append(value)
    return rows


def main() -> int:
    check_controls()
    check_fixture()

    if failures:
        print(
            f"FAIL APP1: {len(failures)} relation(s) failed: "
            + "; ".join(description for description, _ in failures)
        )
        return 1

    lake = shutil.which("lake")
    if lake is None:
        print("FAIL setup: lake not found on PATH")
        print("FAIL APP1: setup error: lake not found on PATH")
        return 1

    try:
        build = subprocess.run(
            [lake, "build"],
            cwd=str(FIXTURE_DIR),
            capture_output=True,
            text=True,
            timeout=600,
        )
    except subprocess.TimeoutExpired:
        report(False, "fixture build: lake build exits 0", "timed out after 600s")
        print("FAIL APP1: fixture build timed out")
        return 1
    report(
        build.returncode == 0,
        "fixture build: lake build exits 0",
        f"returncode={build.returncode} stderr={snippet(build.stderr)}",
    )

    executable = FIXTURE_DIR / ".lake/build/bin" / APP_TARGET
    executable_ok = executable.is_file() and os.access(executable, os.X_OK)
    report(
        executable_ok,
        "fixture build: console-file-app executable exists",
        f"missing or not executable {executable}",
    )

    if failures:
        print(
            f"FAIL APP1: {len(failures)} relation(s) failed: "
            + "; ".join(description for description, _ in failures)
        )
        return 1

    with tempfile.TemporaryDirectory(prefix="otel-console-file-") as tmp:
        file_path = Path(tmp) / "app.jsonl"
        env = {
            key: value
            for key, value in os.environ.items()
            if not key.startswith("OTEL_")
        }
        env.update(
            {
                "OTEL_SERVICE_NAME": "console-file-app",
                "OTEL_TRACES_EXPORTER": "console",
                "OTEL_LOGS_EXPORTER": "file",
                "OTEL_METRICS_EXPORTER": "none",
                "OTEL_CONSOLE_FORMAT": "flat",
                "OTEL_FILE_PATH": str(file_path),
                "OTEL_BSP_SCHEDULE_DELAY": "0",
                "OTEL_METRIC_EXPORT_INTERVAL": "0",
            }
        )
        try:
            run = subprocess.run(
                [str(executable)],
                cwd=str(REPO_ROOT),
                env=env,
                capture_output=True,
                text=True,
                timeout=120,
            )
        except subprocess.TimeoutExpired:
            report(False, "application run: console-file-app exits 0", "timed out after 120s")
            print("FAIL APP1: application run timed out")
            return 1

        report(
            run.returncode == 0,
            "application run: console-file-app exits 0",
            f"returncode={run.returncode} stderr={snippet(run.stderr)}",
        )
        combined = run.stdout + "\n" + run.stderr
        stderr_warnings = [
            line
            for line in run.stderr.splitlines()
            if "otel install warning:" in line
        ]
        stdout_warnings = [
            line
            for line in run.stdout.splitlines()
            if "otel install warning:" in line
        ]
        report(
            stderr_warnings == [EXPECTED_INSTALL_WARNING] and not stdout_warnings,
            "application run: stderr prints exactly the expected metrics noExporter install warning line",
            f"stderr warnings={stderr_warnings!r} stdout warnings={stdout_warnings!r}",
        )
        failure_lines = [
            line for line in combined.splitlines() if "otel export failure" in line
        ]
        report(
            not failure_lines,
            "application run: no export failure line",
            f"found {failure_lines!r}",
        )

        console_rows = parse_json_object_lines(run.stdout)

        def console_span_ok(row: dict) -> bool:
            if row.get("signal") != "trace":
                return False
            if row.get("name") != "console-file-app.span":
                return False
            attributes = row.get("attributes")
            return (
                isinstance(attributes, dict)
                and attributes.get("app.name") == "console-file-app"
            )

        matching_console = [row for row in console_rows if console_span_ok(row)]
        report(
            bool(matching_console),
            "console export: stdout has a flat trace JSON row for console-file-app.span with app.name console-file-app",
            f"stdout={snippet(run.stdout)!r}",
        )

        if not file_path.is_file():
            report(
                False,
                "file export: OTEL_FILE_PATH JSONL file contains a console-file-app.log row",
                f"{file_path} was not created",
            )
        else:
            file_text = read_text(file_path) or ""
            nonempty_lines = [
                line for line in file_text.splitlines() if line.strip()
            ]
            report(
                bool(nonempty_lines),
                "file export: JSONL file contains at least one nonempty row",
                f"file text={snippet(file_text)!r}",
            )
            file_rows = parse_json_object_lines(file_text)

            def file_log_ok(row: dict) -> bool:
                if row.get("signal") != "log":
                    return False
                if row.get("body") != "console-file-app.log":
                    return False
                attributes = row.get("attributes")
                return (
                    isinstance(attributes, dict)
                    and attributes.get("app.name") == "console-file-app"
                )

            matching_file = [row for row in file_rows if file_log_ok(row)]
            report(
                bool(matching_file),
                "file export: JSONL row carries body console-file-app.log and app.name console-file-app",
                f"file text={snippet(file_text)!r}",
            )

    if failures:
        print(
            f"FAIL APP1: {len(failures)} relation(s) failed: "
            + "; ".join(description for description, _ in failures)
        )
        return 1
    print("PASS APP1")
    return 0


if __name__ == "__main__":
    sys.exit(main())
