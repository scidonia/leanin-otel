#!/usr/bin/env python3
"""Check the all-OTLP application fixture, its dependency closure, and its protocol runs."""

from __future__ import annotations

import hashlib
import json
import os
import re
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import tomllib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
FIXTURE_DIR = REPO_ROOT / "tests/apps/all-otlp"
FIXTURE_FILES = ("lakefile.toml", "lean-toolchain", "lake-manifest.json", "Main.lean")

PACKAGE_NAME = "otelAllOtlpApp"
APP_TARGET = "all-otlp-app"
TOOLCHAIN = "leanprover/lean4:v4.35.0"
SPAN_NAME = "all-otlp-app.span"
APP_NAME = "all-otlp-app"
EXPECTED_INSTALL_WARNING = (
    "otel install warning: no exporter configured for signals: logs, metrics"
)

LEANIN_URL = "https://github.com/scidonia/leanin"
LEANIN_REV = "02b5feb520ee03e2a33eef7cb38591c84be6e70a"
HTTP_REV = "e51a749c06958cfa45f1b640d670bad9dcec1b6e"
HTTP_TAG = "v0.34.3"
TLS_REV = "d6496a88f9a08288b9fb418a40144095175deb86"
TLS_TAG = "v0.9.0"
GRPC_REV = "9e0ff3af072a168b3a8003281e93884e581eb06c"
GRPC_TAG = "v0.2.1"
PROTOBUF_REV = "406da521c0ebb47207be28e3d9ef738de95a4dd3"
PROTOBUF_TAG = "v0.4.0"
BINARY_REV = "c1adb7380ea3a538cd800bc5974a1fa05d8b488e"

EXPECTED_MANIFEST_PACKAGES = {
    "«leanin-otel-otlp»",
    "«leanin-otel»",
    "leanin",
    "«leanin-otel-api»",
    "«leanin-core»",
    "http",
    "«transport-std»",
    "«transport-leanin»",
    "sc_tls",
    "«leanin-grpc»",
    "protobuf",
    "binary",
}
FORBIDDEN_REQUIRE_NAMES = {
    "leanin",
    "leanin-grpc",
    "http",
    "transport-std",
    "transport-leanin",
    "sc_tls",
    "protobuf",
}

ALLOWED_IMPORTS = {"Otel", "Otel.Install", "Otel.Otlp.Backends"}
FORBIDDEN_IMPORT_ROOTS = (
    "Otel.Grpc",
    "Otel.Export.Http",
    "Otel.Export.Transport",
    "Otel.Export.OtlpHttp",
    "Otel.Otlp.Protobuf",
    "TransportStd",
    "TransportLeanin",
    "Http",
    "Tls",
    "LeanIn",
    "Protobuf",
    "Grpc",
)
REQUIRED_SOURCE_MARKERS = (
    '"all-otlp-app.span"',
    '"app.name"',
    '"all-otlp-app"',
    '"app.operation"',
    '"emit"',
)

CONTROL_FILES = (
    "lakefile.lean",
    "test/api-consumer/lakefile.toml",
    "test/api-consumer/lake-manifest.json",
    "packages/otlp/lakefile.lean",
    "packages/otlp/lake-manifest.json",
    "packages/otlp/Otel/Otlp/Backends.lean",
    "packages/otlp/tests/scenarios/S2Backends.lean",
    "tests/http/tls_collector.py",
    "packages/otlp/tests/otlp-peer/main.go",
)
ABSENT_SENTINEL = "tests/apps/__synthetic_absent_sentinel__.lean"
ABSENT_SENTINEL_PACKAGE = "«synthetic-absent-package»"

MANIFEST_DESCRIPTIONS = (
    "manifest closure: lake-manifest.json names otelAllOtlpApp and exactly the expected packages",
    "manifest closure: «leanin-otel-otlp» is a non-inherited path at ../../../packages/otlp",
    "manifest closure: «leanin-otel» is a non-inherited path at ../../..",
    "manifest closure: leanin is inherited git at the pinned rev and inputRev v0.36.0",
    "manifest closure: «leanin-otel-api» is an inherited path resolving to packages/api",
    "manifest closure: «leanin-core» is an inherited path under the packages/otlp LeanIn cache",
    "manifest closure: http is inherited git sc-http-lean at the pinned rev and v0.34.3",
    "manifest closure: «transport-std» is inherited git subDir packages/transport-std at the pinned rev and v0.34.3",
    "manifest closure: «transport-leanin» is inherited git subDir packages/transport-leanin at the pinned rev and v0.34.3",
    "manifest closure: sc_tls is inherited git sc-tls-lean at the pinned rev and v0.9.0",
    "manifest closure: «leanin-grpc» is inherited git at the pinned rev and v0.2.1",
    "manifest closure: protobuf is inherited git at the pinned rev and v0.4.0",
    "manifest closure: binary is inherited git at the pinned rev",
)

COMMON_ENV = {
    "OTEL_SERVICE_NAME": APP_NAME,
    "OTEL_TRACES_EXPORTER": "otlp",
    "OTEL_LOGS_EXPORTER": "none",
    "OTEL_METRICS_EXPORTER": "none",
    "OTEL_EXPORTER_OTLP_HEADERS": "x-app=base",
    "OTEL_EXPORTER_OTLP_TRACES_HEADERS": "x-trace=t1",
    "OTEL_BSP_SCHEDULE_DELAY": "0",
    "OTEL_METRIC_EXPORT_INTERVAL": "0",
}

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


def snippet(text: str, limit: int = 400) -> str:
    text = text.strip()
    if len(text) <= limit:
        return text
    return text[:limit] + "...<truncated>"


def git_entry(
    name: str,
    url: str,
    rev: str,
    input_rev: str | None,
    sub_dir: str | None = None,
    *,
    inherited: bool = True,
) -> dict:
    return {
        "type": "git",
        "scope": "",
        "name": name,
        "url": url,
        "rev": rev,
        "inputRev": input_rev,
        "subDir": sub_dir,
        "inherited": inherited,
        "manifestFile": "lake-manifest.json",
        "configFile": "lakefile.lean",
    }


def path_entry(name: str, directory: str, *, inherited: bool) -> dict:
    return {
        "type": "path",
        "scope": "",
        "name": name,
        "dir": directory,
        "inherited": inherited,
        "manifestFile": "lake-manifest.json",
        "configFile": "lakefile.lean",
    }


def synthetic_manifest() -> dict:
    return {
        "name": PACKAGE_NAME,
        "packages": [
            path_entry("«leanin-otel-otlp»", "../../../packages/otlp", inherited=False),
            path_entry("«leanin-otel»", "../../..", inherited=False),
            git_entry("leanin", LEANIN_URL, LEANIN_REV, "v0.36.0"),
            path_entry(
                "«leanin-otel-api»",
                "../../../packages/otlp/../../packages/api",
                inherited=True,
            ),
            path_entry(
                "«leanin-core»",
                "../../../packages/otlp/.lake/packages/leanin/leanin-core",
                inherited=True,
            ),
            git_entry(
                "http",
                "https://github.com/scidonia/sc-http-lean.git",
                HTTP_REV,
                HTTP_TAG,
            ),
            git_entry(
                "«transport-std»",
                "https://github.com/scidonia/sc-http-lean.git",
                HTTP_REV,
                HTTP_TAG,
                "packages/transport-std",
            ),
            git_entry(
                "«transport-leanin»",
                "https://github.com/scidonia/sc-http-lean.git",
                HTTP_REV,
                HTTP_TAG,
                "packages/transport-leanin",
            ),
            git_entry(
                "sc_tls",
                "https://github.com/scidonia/sc-tls-lean.git",
                TLS_REV,
                TLS_TAG,
            ),
            git_entry(
                "«leanin-grpc»",
                "https://github.com/scidonia/leanin-grpc",
                GRPC_REV,
                GRPC_TAG,
            ),
            git_entry(
                "protobuf",
                "https://github.com/Lean-zh/protobuf.git",
                PROTOBUF_REV,
                PROTOBUF_TAG,
            ),
            git_entry(
                "binary",
                "https://github.com/Lean-zh/binary.git",
                BINARY_REV,
                None,
            ),
        ],
    }


def manifest_package_names(manifest: object) -> list[str]:
    if not isinstance(manifest, dict):
        return []
    packages = manifest.get("packages")
    if not isinstance(packages, list):
        return []
    return [
        entry.get("name")
        for entry in packages
        if isinstance(entry, dict) and isinstance(entry.get("name"), str)
    ]


def manifest_relation_results(
    manifest: object, raw_text: str
) -> list[tuple[bool, str, str]]:
    results: list[tuple[bool, str, str]] = []

    def add(ok: bool, index: int, detail: str = "") -> None:
        results.append((ok, MANIFEST_DESCRIPTIONS[index], detail))

    packages = manifest.get("packages") if isinstance(manifest, dict) else None
    entries = (
        [entry for entry in packages if isinstance(entry, dict)]
        if isinstance(packages, list)
        else []
    )
    names = [entry.get("name") for entry in entries]
    names_ok = (
        isinstance(manifest, dict)
        and manifest.get("name") == PACKAGE_NAME
        and isinstance(packages, list)
        and len(entries) == len(packages)
        and len(names) == len(EXPECTED_MANIFEST_PACKAGES)
        and len(set(names)) == len(names)
        and set(names) == EXPECTED_MANIFEST_PACKAGES
    )
    add(
        names_ok,
        0,
        f"name={manifest.get('name') if isinstance(manifest, dict) else None!r} packages={names!r}",
    )
    by_name = {
        entry.get("name"): entry
        for entry in entries
        if isinstance(entry.get("name"), str)
    }

    entry = by_name.get("«leanin-otel-otlp»", {})
    add(
        entry.get("type") == "path"
        and entry.get("inherited") is False
        and entry.get("dir") == "../../../packages/otlp",
        1,
        f"entry={entry!r}",
    )

    entry = by_name.get("«leanin-otel»", {})
    add(
        entry.get("type") == "path"
        and entry.get("inherited") is False
        and entry.get("dir") == "../../..",
        2,
        f"entry={entry!r}",
    )

    entry = by_name.get("leanin", {})
    add(
        entry.get("type") == "git"
        and entry.get("inherited") is True
        and entry.get("url") == LEANIN_URL
        and entry.get("rev") == LEANIN_REV
        and entry.get("inputRev") == "v0.36.0",
        3,
        f"entry={entry!r}",
    )

    entry = by_name.get("«leanin-otel-api»", {})
    api_dir = entry.get("dir")
    api_resolved = (
        (FIXTURE_DIR / api_dir).resolve() if isinstance(api_dir, str) else None
    )
    add(
        entry.get("type") == "path"
        and entry.get("inherited") is True
        and api_resolved == (REPO_ROOT / "packages/api").resolve(),
        4,
        f"entry={entry!r} resolved={api_resolved!r}",
    )

    entry = by_name.get("«leanin-core»", {})
    core_dir = entry.get("dir")
    core_resolved = (
        (FIXTURE_DIR / core_dir).resolve() if isinstance(core_dir, str) else None
    )
    cache_root = (REPO_ROOT / "packages/otlp/.lake/packages/leanin").resolve()
    add(
        entry.get("type") == "path"
        and entry.get("inherited") is True
        and core_resolved is not None
        and core_resolved.is_relative_to(cache_root),
        5,
        f"entry={entry!r} resolved={core_resolved!r}",
    )

    entry = by_name.get("http", {})
    add(
        entry.get("type") == "git"
        and entry.get("inherited") is True
        and entry.get("url") == "https://github.com/scidonia/sc-http-lean.git"
        and entry.get("rev") == HTTP_REV
        and entry.get("inputRev") == HTTP_TAG,
        6,
        f"entry={entry!r}",
    )

    entry = by_name.get("«transport-std»", {})
    add(
        entry.get("type") == "git"
        and entry.get("inherited") is True
        and entry.get("url") == "https://github.com/scidonia/sc-http-lean.git"
        and entry.get("rev") == HTTP_REV
        and entry.get("inputRev") == HTTP_TAG
        and entry.get("subDir") == "packages/transport-std",
        7,
        f"entry={entry!r}",
    )

    entry = by_name.get("«transport-leanin»", {})
    add(
        entry.get("type") == "git"
        and entry.get("inherited") is True
        and entry.get("url") == "https://github.com/scidonia/sc-http-lean.git"
        and entry.get("rev") == HTTP_REV
        and entry.get("inputRev") == HTTP_TAG
        and entry.get("subDir") == "packages/transport-leanin",
        8,
        f"entry={entry!r}",
    )

    entry = by_name.get("sc_tls", {})
    add(
        entry.get("type") == "git"
        and entry.get("inherited") is True
        and entry.get("url") == "https://github.com/scidonia/sc-tls-lean.git"
        and entry.get("rev") == TLS_REV
        and entry.get("inputRev") == TLS_TAG,
        9,
        f"entry={entry!r}",
    )

    entry = by_name.get("«leanin-grpc»", {})
    add(
        entry.get("type") == "git"
        and entry.get("inherited") is True
        and entry.get("url") == "https://github.com/scidonia/leanin-grpc"
        and entry.get("rev") == GRPC_REV
        and entry.get("inputRev") == GRPC_TAG,
        10,
        f"entry={entry!r}",
    )

    entry = by_name.get("protobuf", {})
    add(
        entry.get("type") == "git"
        and entry.get("inherited") is True
        and entry.get("url") == "https://github.com/Lean-zh/protobuf.git"
        and entry.get("rev") == PROTOBUF_REV
        and entry.get("inputRev") == PROTOBUF_TAG,
        11,
        f"entry={entry!r}",
    )

    entry = by_name.get("binary", {})
    add(
        entry.get("type") == "git"
        and entry.get("inherited") is True
        and entry.get("url") == "https://github.com/Lean-zh/binary.git"
        and entry.get("rev") == BINARY_REV,
        12,
        f"entry={entry!r}",
    )
    return results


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

    backends_text = read_repo_text("packages/otlp/Otel/Otlp/Backends.lean")
    source_ok = (
        backends_text is not None
        and "def backends" in backends_text
        and "__synthetic_absent_marker__" not in backends_text
    )
    report(
        source_ok,
        "control: source detector finds existing OTLP backends declaration and no sentinel",
        "packages/otlp/Otel/Otlp/Backends.lean missing or control declaration not found",
    )

    synthetic = synthetic_manifest()
    synthetic_raw = json.dumps(synthetic)
    synthetic_results = manifest_relation_results(synthetic, synthetic_raw)
    synthetic_failures = [
        desc for ok, desc, _detail in synthetic_results if not ok
    ]
    report(
        not synthetic_failures,
        "control: manifest parser positively finds all expected entries on synthetic control manifest",
        f"failed {synthetic_failures}",
    )
    synthetic_names = manifest_package_names(synthetic)
    report(
        ABSENT_SENTINEL_PACKAGE not in synthetic_names,
        "control: manifest parser reports synthetic absent sentinel package as absent",
        f"unexpectedly found {ABSENT_SENTINEL_PACKAGE}",
    )


def check_fixture() -> None:
    for name in FIXTURE_FILES:
        path = FIXTURE_DIR / name
        ok = path.is_file() and path.stat().st_size > 0
        report(
            ok,
            f"fixture layout: tests/apps/all-otlp/{name} exists and is nonempty",
            f"missing or empty {path}",
        )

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
            "fixture layout: lakefile.toml declares default target all-otlp-app rooted at Main",
            f"defaultTargets={default_targets!r} lean_exe={exes!r}",
        )
        exe_link_args = None
        for exe in exes if isinstance(exes, list) else []:
            if isinstance(exe, dict) and exe.get("name") == APP_TARGET:
                exe_link_args = exe.get("moreLinkArgs")
        report(
            exe_link_args == ["-luv", "-lssl", "-lcrypto"],
            "fixture layout: lakefile.toml links all-otlp-app with -luv, -lssl, -lcrypto",
            f"moreLinkArgs={exe_link_args!r}",
        )
        lean_options = lakefile.get("leanOptions", {})
        options_ok = (
            isinstance(lean_options, dict)
            and lean_options.get("warningAsError") is True
            and lakefile.get("precompileImports") is True
            and lakefile.get("packagesDir") == "../../../packages/otlp/.lake/packages"
        )
        report(
            options_ok,
            "fixture layout: lakefile.toml sets warningAsError, precompileImports, and packagesDir",
            f"leanOptions={lean_options!r} precompileImports={lakefile.get('precompileImports')!r} packagesDir={lakefile.get('packagesDir')!r}",
        )
        requires = lakefile.get("require", [])
        if isinstance(requires, dict):
            requires = [requires]
        expected_requires = {
            "leanin-otel": "../../..",
            "leanin-otel-otlp": "../../../packages/otlp",
        }
        requires_ok = (
            isinstance(requires, list)
            and len(requires) == 2
            and all(
                isinstance(req, dict)
                and req.get("name") in expected_requires
                and req.get("path") == expected_requires[req.get("name", "")]
                and "url" not in req
                and "git" not in req
                for req in requires
            )
            and {req.get("name") for req in requires if isinstance(req, dict)}
            == set(expected_requires)
        )
        req_names = {
            req.get("name")
            for req in requires
            if isinstance(req, dict) and isinstance(req.get("name"), str)
        }
        forbidden_reqs = req_names & FORBIDDEN_REQUIRE_NAMES
        report(
            requires_ok and not forbidden_reqs,
            "fixture layout: lakefile.toml requires exactly leanin-otel and leanin-otel-otlp as paths",
            f"requires={requires!r} forbidden={sorted(forbidden_reqs)}",
        )
    else:
        for desc in (
            f"fixture layout: lakefile.toml declares package {PACKAGE_NAME}",
            "fixture layout: lakefile.toml declares default target all-otlp-app rooted at Main",
            "fixture layout: lakefile.toml links all-otlp-app with -luv, -lssl, -lcrypto",
            "fixture layout: lakefile.toml sets warningAsError, precompileImports, and packagesDir",
            "fixture layout: lakefile.toml requires exactly leanin-otel and leanin-otel-otlp as paths",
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
            "source boundary: Main.lean imports only Otel, Otel.Install, and Otel.Otlp.Backends",
            f"imports={imports!r} forbidden={forbidden_imports!r}",
        )
        report(
            "Otel.Install.installFromEnvironment" in stripped
            and "otlpBackends := Otel.Otlp.backends" in stripped,
            "source boundary: Main.lean calls installFromEnvironment with otlpBackends := Otel.Otlp.backends",
            "installFromEnvironment call or otlpBackends := Otel.Otlp.backends missing",
        )
        missing_markers = [
            marker for marker in REQUIRED_SOURCE_MARKERS if marker not in stripped
        ]
        report(
            not missing_markers,
            "source boundary: Main.lean carries the exact span, attribute, and application markers",
            f"missing {missing_markers}",
        )
    else:
        for desc in (
            "source boundary: Main.lean imports only Otel, Otel.Install, and Otel.Otlp.Backends",
            "source boundary: Main.lean calls installFromEnvironment with otlpBackends := Otel.Otlp.backends",
            "source boundary: Main.lean carries the exact span, attribute, and application markers",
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
    else:
        report(False, "manifest closure: lake-manifest.json parses as JSON", "missing or unreadable")

    if isinstance(manifest, dict) and manifest_text is not None:
        for ok, description, detail in manifest_relation_results(manifest, manifest_text):
            report(ok, description, detail)
    else:
        for description in MANIFEST_DESCRIPTIONS:
            report(False, description, "lake-manifest.json missing or unreadable")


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


def header_values(record: dict, name: str) -> list[str]:
    headers = record.get("headers")
    if not isinstance(headers, list):
        return []
    values: list[str] = []
    for pair in headers:
        if (
            isinstance(pair, list)
            and len(pair) == 2
            and isinstance(pair[0], str)
            and isinstance(pair[1], str)
            and pair[0].lower() == name.lower()
        ):
            values.append(pair[1])
    return values


def header_is(record: dict, name: str, expected: str) -> bool:
    return header_values(record, name) == [expected]


def find_trace_span(body_obj: object) -> bool:
    if not isinstance(body_obj, dict):
        return False
    resource_spans = body_obj.get("resourceSpans")
    if not isinstance(resource_spans, list) or not resource_spans:
        return False
    for resource_span in resource_spans:
        if not isinstance(resource_span, dict):
            continue
        scope_spans = resource_span.get("scopeSpans")
        if not isinstance(scope_spans, list):
            continue
        for scope_span in scope_spans:
            if not isinstance(scope_span, dict):
                continue
            spans = scope_span.get("spans")
            if not isinstance(spans, list):
                continue
            for span in spans:
                if not isinstance(span, dict) or span.get("name") != SPAN_NAME:
                    continue
                attributes = span.get("attributes")
                if not isinstance(attributes, list):
                    continue
                for attribute in attributes:
                    if not isinstance(attribute, dict) or attribute.get("key") != "app.name":
                        continue
                    value = attribute.get("value")
                    if (
                        isinstance(value, dict)
                        and value.get("stringValue") == APP_NAME
                    ):
                        return True
    return False


def read_varint(data: bytes, offset: int) -> tuple[int, int] | None:
    value = 0
    for i in range(min(10, len(data) - offset)):
        byte = data[offset + i]
        if i == 9 and byte > 1:
            return None
        value |= (byte & 0x7F) << (7 * i)
        if byte < 0x80:
            return value, i + 1
    return None


def protobuf_wire_valid(data: bytes) -> bool:
    if not data:
        return False
    i = 0
    while i < len(data):
        tag_result = read_varint(data, i)
        if tag_result is None:
            return False
        tag, n = tag_result
        if tag == 0:
            return False
        field = tag >> 3
        wire = tag & 7
        if field == 0:
            return False
        i += n
        if wire == 0:
            result = read_varint(data, i)
            if result is None:
                return False
            _, n = result
            i += n
        elif wire == 1:
            if len(data) - i < 8:
                return False
            i += 8
        elif wire == 2:
            result = read_varint(data, i)
            if result is None:
                return False
            length, n = result
            i += n
            if length > len(data) - i:
                return False
            i += length
        elif wire == 5:
            if len(data) - i < 4:
                return False
            i += 4
        else:
            return False
    return True


def parse_http_request_bytes(raw: bytes) -> dict | None:
    head_end = raw.find(b"\r\n\r\n")
    if head_end == -1:
        return None
    head = raw[:head_end]
    rest = raw[head_end + 4 :]
    lines = head.split(b"\r\n")
    parts = lines[0].decode("latin-1").split(" ")
    if len(parts) != 3:
        return None
    method, path, _version = parts
    headers: list[tuple[str, str]] = []
    content_length = 0
    for line in lines[1:]:
        if b":" not in line:
            continue
        name_b, value_b = line.split(b":", 1)
        name = name_b.decode("latin-1").strip()
        value = value_b.decode("latin-1").strip()
        headers.append((name, value))
        if name.lower() == "content-length":
            try:
                content_length = int(value)
            except ValueError:
                return None
    if len(rest) < content_length:
        return None
    return {
        "method": method,
        "path": path,
        "headers": headers,
        "body": rest[:content_length],
        "trailing": rest[content_length:],
    }


def build_child_env(extra: dict[str, str]) -> dict[str, str]:
    env = {
        key: value for key, value in os.environ.items() if not key.startswith("OTEL_")
    }
    env.update(COMMON_ENV)
    env.update(extra)
    return env


def read_stdout_line(proc: subprocess.Popen, timeout: float) -> bytes:
    assert proc.stdout is not None
    buffer = bytearray()
    deadline = time.monotonic() + timeout
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError(f"timed out waiting for ready line after {timeout}s")
        ready, _, _ = select.select([proc.stdout], [], [], remaining)
        if not ready:
            raise TimeoutError(f"timed out waiting for ready line after {timeout}s")
        chunk = os.read(proc.stdout.fileno(), 4096)
        if not chunk:
            raise RuntimeError("process exited before printing ready line")
        buffer.extend(chunk)
        newline = buffer.find(b"\n")
        if newline != -1:
            return bytes(buffer[:newline])


def stop_process(proc: subprocess.Popen) -> None:
    try:
        if proc.stdin is not None:
            proc.stdin.close()
    except OSError:
        pass
    try:
        proc.wait(timeout=5)
        return
    except subprocess.TimeoutExpired:
        pass
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except OSError:
        pass
    try:
        proc.wait(timeout=5)
        return
    except subprocess.TimeoutExpired:
        pass
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except OSError:
        pass
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        pass


def drain_stderr(proc: subprocess.Popen) -> str:
    try:
        if proc.stderr is None:
            return ""
        data = proc.stderr.read() or b""
        return data.decode("utf-8", errors="replace")
    except Exception:
        return ""


def start_http_collector(
    python3: str,
    temp_root: Path,
    helper_dir: Path,
    label: str,
) -> tuple[subprocess.Popen, int, Path, Path]:
    out_path = temp_root / f"collector-{label}.jsonl"
    raw_path = temp_root / f"collector-{label}.raw"
    env = dict(os.environ)
    existing = env.get("PYTHONPATH")
    env["PYTHONPATH"] = (
        str(helper_dir) if not existing else str(helper_dir) + os.pathsep + existing
    )
    env["ALL_OTLP_RAW_CAPTURE"] = str(raw_path)
    proc = subprocess.Popen(
        [
            python3,
            "-B",
            str(REPO_ROOT / "tests/http/tls_collector.py"),
            "--cert",
            str(REPO_ROOT / "tests/http/certs/server.crt"),
            "--key",
            str(REPO_ROOT / "tests/http/certs/server.key"),
            "--mode",
            "ok",
            "--out",
            str(out_path),
            "--watch-stdin",
        ],
        cwd=str(REPO_ROOT),
        env=env,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        start_new_session=True,
    )
    try:
        line = read_stdout_line(proc, 30.0).decode("utf-8")
        ready = json.loads(line)
        addr = ready["addr"]
        host, port_text = addr.rsplit(":", 1)
        if host != "127.0.0.1":
            raise RuntimeError(f"collector bound unexpected host {host!r}")
        return proc, int(port_text), out_path, raw_path
    except Exception:
        stop_process(proc)
        detail = drain_stderr(proc)
        raise RuntimeError(f"collector failed to start: {detail}")


def read_collector_records(out_path: Path) -> tuple[list[dict], list[str]]:
    records: list[dict] = []
    errors: list[str] = []
    try:
        text = out_path.read_text(encoding="utf-8")
    except OSError as exc:
        return [], [f"cannot read {out_path}: {exc}"]
    for line in text.splitlines():
        stripped = line.strip()
        if not stripped:
            continue
        try:
            value = json.loads(stripped)
        except Exception as exc:
            errors.append(f"invalid JSONL line {stripped!r}: {exc}")
            continue
        if not isinstance(value, dict):
            errors.append(f"JSONL line is not an object: {stripped!r}")
            continue
        records.append(value)
    return records, errors


def check_process_output(run: subprocess.CompletedProcess, label: str) -> None:
    report(
        run.returncode == 0,
        f"{label}: application exits 0",
        f"returncode={run.returncode} stderr={snippet(run.stderr)} stdout={snippet(run.stdout)}",
    )
    stderr_warnings = [
        line for line in run.stderr.splitlines() if "otel install warning:" in line
    ]
    stdout_warnings = [
        line for line in run.stdout.splitlines() if "otel install warning:" in line
    ]
    report(
        stderr_warnings == [EXPECTED_INSTALL_WARNING] and not stdout_warnings,
        f"{label}: stderr prints exactly the grouped noExporter warning for logs, metrics and no other install warning",
        f"stderr warnings={stderr_warnings!r} stdout warnings={stdout_warnings!r}",
    )
    failure_lines = [
        line
        for line in (run.stdout + "\n" + run.stderr).splitlines()
        if "otel export failure" in line or "all-otlp-app failure:" in line
    ]
    report(
        not failure_lines,
        f"{label}: no export failure or all-otlp-app failure line",
        f"found {failure_lines!r}",
    )


def check_http_protocol(
    executable: Path,
    python3: str,
    temp_root: Path,
    helper_dir: Path,
    protocol: str,
) -> None:
    label = protocol
    try:
        collector, port, out_path, raw_path = start_http_collector(
            python3, temp_root, helper_dir, protocol.replace("/", "-")
        )
    except Exception as exc:
        report(False, f"{label}: HTTPS loopback collector starts", str(exc))
        return
    try:
        env = build_child_env(
            {
                "OTEL_EXPORTER_OTLP_PROTOCOL": protocol,
                "OTEL_EXPORTER_OTLP_ENDPOINT": f"https://localhost:{port}",
                "OTEL_EXPORTER_OTLP_CERTIFICATE": str(
                    (REPO_ROOT / "tests/http/certs/ca.pem").resolve()
                ),
                "OTEL_EXPORTER_OTLP_TLS_SERVER_NAME": "localhost",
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
            report(False, f"{label}: application exits 0", "timed out after 120s")
            return
        stop_process(collector)
        check_process_output(run, label)
        records, errors = read_collector_records(out_path)
        report(
            not errors and len(records) == 1,
            f"{label}: collector JSONL contains exactly one captured request",
            f"errors={errors!r} record count={len(records)}",
        )
        if len(records) != 1:
            return
        record = records[0]
        report(
            record.get("method") == "POST",
            f"{label}: captured request method is POST",
            f"method={record.get('method')!r}",
        )
        report(
            record.get("path") == "/v1/traces",
            f"{label}: captured request path is /v1/traces",
            f"path={record.get('path')!r}",
        )
        report(
            header_is(record, "Host", f"localhost:{port}"),
            f"{label}: Host header equals localhost:{port}",
            f"host={header_values(record, 'Host')!r}",
        )
        expected_content_type = (
            "application/json"
            if protocol == "http/json"
            else "application/x-protobuf"
        )
        report(
            header_is(record, "Content-Type", expected_content_type),
            f"{label}: Content-Type header equals {expected_content_type}",
            f"content-type={header_values(record, 'Content-Type')!r}",
        )
        report(
            header_is(record, "x-app", "base") and header_is(record, "x-trace", "t1"),
            f"{label}: captured headers bind x-app=base and x-trace=t1",
            f"x-app={header_values(record, 'x-app')!r} x-trace={header_values(record, 'x-trace')!r}",
        )

        raw_present = raw_path.is_file()
        raw_data = raw_path.read_bytes() if raw_present else b""
        raw_request = parse_http_request_bytes(raw_data) if raw_present else None
        report(
            raw_request is not None
            and raw_request.get("trailing") == b""
            and raw_request.get("method") == "POST"
            and raw_request.get("path") == "/v1/traces",
            f"{label}: peer received one TLS handshake-completed HTTP request (CA and localhost server name accepted)",
            f"raw_present={raw_present} raw_len={len(raw_data)}",
        )
        raw_body = (
            raw_request["body"]
            if isinstance(raw_request, dict) and isinstance(raw_request.get("body"), bytes)
            else None
        )
        if raw_body is not None:
            report(
                record.get("bodyBytes") == len(raw_body),
                f"{label}: captured body byte length matches raw request body",
                f"bodyBytes={record.get('bodyBytes')!r} raw_len={len(raw_body)}",
            )

        if protocol == "http/json":
            body_text = record.get("body")
            body_obj = None
            if isinstance(body_text, str):
                try:
                    body_obj = json.loads(body_text)
                except Exception:
                    body_obj = None
            report(
                isinstance(body_obj, dict) and "resourceSpans" in body_obj,
                f"{label}: captured body parses as JSON with resourceSpans",
                f"body={snippet(str(body_text))!r}",
            )
            report(
                find_trace_span(body_obj),
                f"{label}: JSON resourceSpans carries span {SPAN_NAME} with app.name={APP_NAME}",
                f"body={snippet(str(body_text))!r}",
            )
        else:
            wire_source = raw_body
            report(
                wire_source is not None and len(wire_source) > 0,
                f"{label}: captured protobuf body is nonempty",
                f"raw_body_len={None if wire_source is None else len(wire_source)}",
            )
            report(
                wire_source is not None and protobuf_wire_valid(wire_source),
                f"{label}: captured protobuf body passes minimal wire-format sanity check",
                f"raw_body_hex={None if wire_source is None else wire_source.hex()!r}",
            )
            report(
                wire_source is not None
                and SPAN_NAME.encode("utf-8") in wire_source,
                f"{label}: captured protobuf body contains exact UTF-8 bytes of {SPAN_NAME}",
                f"raw_body_hex={None if wire_source is None else wire_source.hex()!r}",
            )
    finally:
        stop_process(collector)


def write_go_control_helper(helper_dir: Path) -> None:
    helper_dir.mkdir(parents=True, exist_ok=True)
    (helper_dir / "go.mod").write_text(
        "module allotlpctl\n\ngo 1.27.5\n", encoding="utf-8"
    )
    (helper_dir / "main.go").write_text(
        r'''package main

import (
	"crypto/tls"
	"crypto/x509"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"time"
)

func main() {
	if len(os.Args) != 4 {
		fmt.Fprintln(os.Stderr, "usage: helper <addr> <ca> <server-name>")
		os.Exit(2)
	}
	addr, caPath, serverName := os.Args[1], os.Args[2], os.Args[3]
	caPEM, err := os.ReadFile(caPath)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM(caPEM) {
		fmt.Fprintln(os.Stderr, "failed to parse CA certificate")
		os.Exit(1)
	}
	cfg := &tls.Config{
		RootCAs:    pool,
		ServerName: serverName,
		MinVersion: tls.VersionTLS12,
		NextProtos: []string{"h2"},
	}
	transport := &http.Transport{
		TLSClientConfig:   cfg,
		ForceAttemptHTTP2: true,
	}
	client := &http.Client{Transport: transport, Timeout: 20 * time.Second}
	url := "https://" + addr + "/leanin.otel.grpc.smoke.OtlpControl/State"
	req, err := http.NewRequest("POST", url, strings.NewReader("\x00\x00\x00\x00\x00"))
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	req.Header.Set("Content-Type", "application/grpc")
	req.Header.Set("TE", "trailers")
	resp, err := client.Do(req)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	body, readErr := io.ReadAll(resp.Body)
	resp.Body.Close()
	if readErr != nil {
		fmt.Fprintln(os.Stderr, readErr)
		os.Exit(1)
	}
	payload := []byte(nil)
	if len(body) >= 5 && body[0] == 0 {
		length := binary.BigEndian.Uint32(body[1:5])
		if uint64(length) <= uint64(len(body)-5) {
			payload = body[5 : 5+int(length)]
		}
	}
	grpcStatus := resp.Trailer.Get("grpc-status")
	if grpcStatus == "" {
		grpcStatus = resp.Header.Get("grpc-status")
	}
	tlsVerified := resp.TLS != nil && resp.TLS.HandshakeComplete && len(resp.TLS.VerifiedChains) > 0
	tlsServerName := ""
	if resp.TLS != nil {
		tlsServerName = resp.TLS.ServerName
	}
	out := map[string]any{
		"ok":             true,
		"httpStatus":     resp.StatusCode,
		"proto":          resp.Proto,
		"contentType":    resp.Header.Get("Content-Type"),
		"grpcStatus":     grpcStatus,
		"tlsVerified":    tlsVerified,
		"tlsServerName":  tlsServerName,
		"bodyHex":        hex.EncodeToString(body),
		"payload":        string(payload),
	}
	encoder := json.NewEncoder(os.Stdout)
	if err := encoder.Encode(out); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
''',
        encoding="utf-8",
    )


def start_grpc_peer(
    go: str, temp_root: Path, label: str
) -> tuple[subprocess.Popen, dict]:
    cert_dir = temp_root / f"grpc-certs-{label}"
    cert_dir.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ)
    env.update(
        {
            "GOPROXY": "off",
            "GOSUMDB": "off",
            "GOWORK": "off",
            "GOTOOLCHAIN": "local",
        }
    )
    proc = subprocess.Popen(
        [
            go,
            "run",
            "-C",
            str(REPO_ROOT / "packages/otlp/tests/otlp-peer"),
            ".",
            "-tls",
            "-cert-dir",
            str(cert_dir),
        ],
        cwd=str(REPO_ROOT),
        env=env,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        start_new_session=True,
    )
    try:
        line = read_stdout_line(proc, 120.0).decode("utf-8")
        ready = json.loads(line)
        if not isinstance(ready, dict):
            raise RuntimeError(f"invalid ready record {line!r}")
        return proc, ready
    except Exception:
        stop_process(proc)
        detail = drain_stderr(proc)
        raise RuntimeError(f"gRPC peer failed to start: {detail}")


def query_grpc_control(
    go: str, helper_dir: Path, addr: str, ca_path: str
) -> tuple[dict | None, str]:
    env = dict(os.environ)
    env.update(
        {
            "GOPROXY": "off",
            "GOSUMDB": "off",
            "GOWORK": "off",
            "GOTOOLCHAIN": "local",
        }
    )
    try:
        result = subprocess.run(
            [go, "run", ".", addr, ca_path, "localhost"],
            cwd=str(helper_dir),
            env=env,
            capture_output=True,
            text=True,
            timeout=120,
        )
    except subprocess.TimeoutExpired:
        return None, "control helper timed out after 120s"
    if result.returncode != 0:
        return None, f"control helper exited {result.returncode}: {snippet(result.stderr)}"
    try:
        parsed = json.loads(result.stdout)
    except Exception as exc:
        return None, f"control helper output is not JSON: {exc}: {snippet(result.stdout)}"
    if not isinstance(parsed, dict):
        return None, f"control helper output is not an object: {snippet(result.stdout)}"
    return parsed, ""


def check_grpc_protocol(
    executable: Path,
    go: str,
    temp_root: Path,
    helper_dir: Path,
) -> None:
    label = "grpc"
    try:
        peer, ready = start_grpc_peer(go, temp_root, label)
    except Exception as exc:
        report(False, f"{label}: TLS loopback peer starts and emits ready record", str(exc))
        return
    try:
        addr = ready.get("addr")
        scheme = ready.get("scheme")
        ca_path = ready.get("ca")
        ready_ok = (
            isinstance(addr, str)
            and addr.startswith("127.0.0.1:")
            and scheme == "https"
            and isinstance(ca_path, str)
            and Path(ca_path).is_file()
        )
        report(
            ready_ok,
            f"{label}: peer ready record binds https on 127.0.0.1 with a CA file",
            f"ready={ready!r}",
        )
        if not ready_ok:
            return
        assert isinstance(addr, str) and isinstance(ca_path, str)
        port = addr.rsplit(":", 1)[1]
        env = build_child_env(
            {
                "OTEL_EXPORTER_OTLP_PROTOCOL": "grpc",
                "OTEL_EXPORTER_OTLP_ENDPOINT": f"https://127.0.0.1:{port}",
                "OTEL_EXPORTER_OTLP_CERTIFICATE": str(Path(ca_path).resolve()),
                "OTEL_EXPORTER_OTLP_TLS_SERVER_NAME": "localhost",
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
            report(False, f"{label}: application exits 0", "timed out after 120s")
            return
        check_process_output(run, label)

        control, control_error = query_grpc_control(go, helper_dir, addr, ca_path)
        report(
            control is not None,
            f"{label}: peer control RPC answers over verified TLS HTTP/2",
            control_error,
        )
        if control is None:
            return
        report(
            control.get("httpStatus") == 200
            and isinstance(control.get("proto"), str)
            and control["proto"].startswith("HTTP/2")
            and control.get("grpcStatus") == "0"
            and control.get("tlsVerified") is True
            and control.get("tlsServerName") == "localhost",
            f"{label}: control RPC confirms TLS handshake with server name localhost and gRPC status 0",
            f"control={ {k: control.get(k) for k in ('httpStatus', 'proto', 'grpcStatus', 'tlsVerified', 'tlsServerName')} !r}",
        )
        try:
            state = json.loads(control.get("payload", ""))
        except Exception as exc:
            report(
                False,
                f"{label}: peer control payload parses as JSON state",
                f"{exc}: {snippet(str(control.get('payload')))}",
            )
            return
        if not isinstance(state, dict):
            report(False, f"{label}: peer control payload parses as JSON state", "payload is not an object")
            return
        requests = state.get("requests")
        report(
            state.get("connections") == 1
            and state.get("streams") == 1
            and isinstance(requests, list)
            and len(requests) == 1,
            f"{label}: peer accepted one TLS OTLP request over one connection/stream",
            f"connections={state.get('connections')!r} streams={state.get('streams')!r} request_count={len(requests) if isinstance(requests, list) else None!r}",
        )
        if not isinstance(requests, list) or len(requests) != 1:
            return
        record = requests[0]
        if not isinstance(record, dict):
            report(False, f"{label}: peer recorded request object", f"record={record!r}")
            return
        report(
            record.get("path")
            == "/opentelemetry.proto.collector.trace.v1.TraceService/Export",
            f"{label}: recorded request path is the OTLP TraceService Export path",
            f"path={record.get('path')!r}",
        )
        metadata = record.get("metadata")
        metadata_ok = isinstance(metadata, dict) and all(
            isinstance(key, str) and key == key.lower() for key in metadata
        )
        report(
            metadata_ok
            and metadata.get("x-app") == "base"
            and metadata.get("x-trace") == "t1",
            f"{label}: recorded metadata is lowercased and includes x-app=base and x-trace=t1",
            f"metadata={metadata!r}",
        )
        payload_hex = record.get("payloadHex")
        payload = None
        if isinstance(payload_hex, str):
            try:
                payload = bytes.fromhex(payload_hex)
            except ValueError:
                payload = None
        report(
            payload is not None and len(payload) > 0,
            f"{label}: recorded payload is nonempty",
            f"payload_len={None if payload is None else len(payload)}",
        )
        report(
            payload is not None
            and protobuf_wire_valid(payload)
            and record.get("wireValid") is True,
            f"{label}: recorded payload passes minimal protobuf wire-format sanity check",
            f"wireValid={record.get('wireValid')!r} payload_hex={payload_hex!r}",
        )
        report(
            payload is not None and SPAN_NAME.encode("utf-8") in payload,
            f"{label}: recorded payload contains exact UTF-8 bytes of {SPAN_NAME}",
            f"payload_hex={payload_hex!r}",
        )
    finally:
        stop_process(peer)


def file_identity(path: Path) -> tuple[str, int, int, int]:
    stat = path.stat()
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    return (digest, stat.st_ino, stat.st_size, stat.st_mtime_ns)


def main() -> int:
    check_controls()
    check_fixture()

    if failures:
        print(
            f"FAIL APP2: {len(failures)} relation(s) failed: "
            + "; ".join(description for description, _ in failures)
        )
        return 1

    lake = shutil.which("lake")
    python3 = shutil.which("python3")
    go = shutil.which("go")
    missing_tools = [
        tool
        for tool, path in (("lake", lake), ("python3", python3), ("go", go))
        if path is None
    ]
    if missing_tools:
        message = f"missing toolchain prerequisite(s): {', '.join(missing_tools)}"
        print(f"FAIL setup: {message}")
        print(f"FAIL APP2: setup error: {message}")
        return 1
    assert lake is not None and python3 is not None and go is not None

    try:
        build = subprocess.run(
            [lake, "build"],
            cwd=str(FIXTURE_DIR),
            capture_output=True,
            text=True,
            timeout=900,
        )
    except subprocess.TimeoutExpired:
        report(False, "fixture build: lake build exits 0 once", "timed out after 900s")
        print("FAIL APP2: fixture build timed out")
        return 1
    report(
        build.returncode == 0,
        "fixture build: lake build exits 0 once",
        f"returncode={build.returncode} stderr={snippet(build.stderr)} stdout={snippet(build.stdout)}",
    )
    executable = FIXTURE_DIR / ".lake/build/bin" / APP_TARGET
    executable_ok = executable.is_file() and os.access(executable, os.X_OK)
    report(
        executable_ok,
        "fixture build: all-otlp-app executable exists",
        f"missing or not executable {executable}",
    )
    if failures:
        print(
            f"FAIL APP2: {len(failures)} relation(s) failed: "
            + "; ".join(description for description, _ in failures)
        )
        return 1

    identity_before = file_identity(executable)
    print(
        f"INFO executable identity before runs: path={executable} "
        f"sha256={identity_before[0]} inode={identity_before[1]} "
        f"size={identity_before[2]} mtime_ns={identity_before[3]}"
    )

    with tempfile.TemporaryDirectory(prefix="otel-all-otlp-") as tmp:
        temp_root = Path(tmp)
        helper_dir = temp_root / "helpers"
        helper_dir.mkdir()
        (helper_dir / "sitecustomize.py").write_text(
            r'''import os
import ssl
import threading

_capture_path = os.environ.get("ALL_OTLP_RAW_CAPTURE")
if _capture_path:
    _lock = threading.Lock()
    _orig_recv = ssl.SSLSocket.recv

    def _recording_recv(self, buflen, flags=0):
        data = _orig_recv(self, buflen, flags)
        if data:
            with _lock:
                with open(_capture_path, "ab") as handle:
                    handle.write(data)
        return data

    ssl.SSLSocket.recv = _recording_recv
''',
            encoding="utf-8",
        )
        go_helper_dir = temp_root / "go-control"
        write_go_control_helper(go_helper_dir)

        check_http_protocol(executable, python3, temp_root, helper_dir, "http/json")
        check_http_protocol(executable, python3, temp_root, helper_dir, "http/protobuf")
        check_grpc_protocol(executable, go, temp_root, go_helper_dir)

    identity_after = file_identity(executable)
    report(
        identity_before == identity_after,
        "binary identity: same all-otlp-app executable path and identity used for all three protocol runs and unchanged after runs",
        f"before={identity_before!r} after={identity_after!r}",
    )

    if failures:
        print(
            f"FAIL APP2: {len(failures)} relation(s) failed: "
            + "; ".join(description for description, _ in failures)
        )
        return 1
    print("PASS APP2")
    return 0


if __name__ == "__main__":
    sys.exit(main())
