#!/usr/bin/env python3
"""Check dependency pins, materialized manifests, and API package boundaries."""

from __future__ import annotations

import json
import os
import re
import sys
import tomllib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]

LEANIN_URL = "https://github.com/scidonia/leanin"
LEANIN_REV = "02b5feb520ee03e2a33eef7cb38591c84be6e70a"
HTTP_URL = "https://github.com/scidonia/sc-http-lean.git"
HTTP_TAG = "v0.34.3"
HTTP_REV = "e51a749c06958cfa45f1b640d670bad9dcec1b6e"
TLS_URL = "https://github.com/scidonia/sc-tls-lean.git"
TLS_TAG = "v0.9.0"
TLS_REV = "d6496a88f9a08288b9fb418a40144095175deb86"

ROOT_NODE = "«leanin-otel»"
API_NODE = "«leanin-otel-api»"
TRANSPORT_NODE = "«transport-std»"
TEST_NODE = "otelTest"

failures: list[tuple[str, str]] = []


def report(ok: bool, description: str, detail: str = "") -> bool:
    if ok:
        print(f"PASS {description}")
    else:
        failures.append((description, detail))
        suffix = f": {detail}" if detail else ""
        print(f"FAIL {description}{suffix}")
    return ok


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


REQUIRE_RE = re.compile(
    r"\brequire\s+(?P<name>«[^»]+»|[A-Za-z0-9_.\-]+)\s+from\s+"
    r"(?:git\s+\"(?P<url>[^\"]+)\""
    r"(?:\s+@\s*\"(?P<rev>[^\"]+)\")?"
    r"(?:\s*/\s*\"(?P<subdir>[^\"]+)\")?"
    r"|\"(?P<path>[^\"]+)\")"
)
PACKAGE_RE = re.compile(r"\bpackage\s+(«[^»]+»|[A-Za-z0-9_.\-]+)")
IMPORT_RE = re.compile(
    r"^\s*(?:(?:public|private|meta)\s+)*import\s+([A-Za-z_][A-Za-z0-9_.']*)"
)


def parse_requires(text: str) -> dict[str, dict[str, object]]:
    cleaned = strip_lean_comments(text)
    requires: dict[str, dict[str, object]] = {}
    for match in REQUIRE_RE.finditer(cleaned):
        name = match.group("name")
        if match.group("url") is not None:
            requires[name] = {
                "kind": "git",
                "url": match.group("url"),
                "rev": match.group("rev"),
                "subdir": match.group("subdir"),
            }
        else:
            requires[name] = {
                "kind": "path",
                "path": match.group("path"),
            }
    return requires


def parse_package_name(text: str) -> str | None:
    match = PACKAGE_RE.search(strip_lean_comments(text))
    return match.group(1) if match else None


def parse_imports(text: str) -> list[str]:
    modules: list[str] = []
    for line in strip_lean_comments(text).splitlines():
        match = IMPORT_RE.match(line)
        if match:
            modules.append(match.group(1))
    return modules


def read_text(rel: str) -> str | None:
    try:
        return (REPO_ROOT / rel).read_text(encoding="utf-8")
    except OSError as exc:
        report(False, f"{rel} is readable", f"{type(exc).__name__}: {exc}")
        return None


def load_json(rel: str) -> dict | None:
    text = read_text(rel)
    if text is None:
        return None
    try:
        data = json.loads(text)
    except Exception as exc:  # noqa: BLE001 - report malformed input as a failed check
        report(False, f"{rel} parses as JSON", f"{type(exc).__name__}: {exc}")
        return None
    if not isinstance(data, dict):
        report(False, f"{rel} has a JSON object at top level", f"observed {type(data).__name__}")
        return None
    return data


def manifest_map(data: dict | None) -> dict[str, dict]:
    if not isinstance(data, dict):
        return {}
    packages = data.get("packages")
    if not isinstance(packages, list):
        return {}
    result: dict[str, dict] = {}
    for pkg in packages:
        if isinstance(pkg, dict) and isinstance(pkg.get("name"), str):
            result[pkg["name"]] = pkg
    return result


def bind_pkg(
    pkgs: dict[str, dict],
    name: str,
    expected: dict[str, object],
    description: str,
    source: str,
) -> bool:
    pkg = pkgs.get(name)
    if pkg is None:
        return report(False, description, f"package {name!r} absent from {source}")
    problems: list[str] = []
    for field, want in expected.items():
        if field == "subDir" and want is None:
            if pkg.get("subDir") is not None:
                problems.append(f"subDir={pkg.get('subDir')!r} (expected absent or null)")
        else:
            got = pkg.get(field)
            if got != want:
                problems.append(f"{field}={got!r} (expected {want!r})")
    if problems:
        return report(False, description, "; ".join(problems))
    return report(True, description)


def subdir_equal(left: object, right: object) -> bool:
    left_norm = None if left is None else left
    right_norm = None if right is None else right
    return left_norm == right_norm


def canonical_name(name: str) -> str:
    bare = name.strip("«»")
    if bare == "leanin-otel":
        return ROOT_NODE
    if bare == "leanin-otel-api":
        return API_NODE
    if bare == "transport-std":
        return TRANSPORT_NODE
    return bare


def main() -> int:
    # --- Root lakefile.lean ---
    root_lakefile_text = read_text("lakefile.lean")
    root_requires: dict[str, dict[str, object]] = {}
    root_package: str | None = None
    if root_lakefile_text is not None:
        root_requires = parse_requires(root_lakefile_text)
        root_package = parse_package_name(root_lakefile_text)

    report(
        "leanin" in root_requires and API_NODE in root_requires,
        "root lakefile require parser finds the existing leanin and «leanin-otel-api» declarations",
        f"observed requires={sorted(root_requires)}",
    )
    report(
        root_package == "«leanin-otel»",
        "root lakefile package name is «leanin-otel»",
        f"observed {root_package!r}",
    )

    root_http_req = root_requires.get("http")
    if root_http_req is None:
        report(
            False,
            "root lakefile requires http from sc-http-lean at v0.34.3 without a subdirectory",
            "requirement 'http' absent from lakefile.lean",
        )
    else:
        problems = []
        if root_http_req.get("kind") != "git":
            problems.append(f"kind={root_http_req.get('kind')!r} (expected 'git')")
        if root_http_req.get("url") != HTTP_URL:
            problems.append(f"url={root_http_req.get('url')!r} (expected {HTTP_URL!r})")
        if root_http_req.get("rev") != HTTP_TAG:
            problems.append(f"rev={root_http_req.get('rev')!r} (expected {HTTP_TAG!r})")
        if root_http_req.get("subdir") is not None:
            problems.append(f"subdir={root_http_req.get('subdir')!r} (expected no subdirectory)")
        report(
            not problems,
            "root lakefile requires http from sc-http-lean at v0.34.3 without a subdirectory",
            "; ".join(problems),
        )

    root_transport_req = root_requires.get(TRANSPORT_NODE)
    if root_transport_req is None:
        report(
            False,
            "root lakefile requires «transport-std» from sc-http-lean at v0.34.3 in packages/transport-std",
            f"requirement {TRANSPORT_NODE!r} absent from lakefile.lean",
        )
    else:
        problems = []
        if root_transport_req.get("kind") != "git":
            problems.append(f"kind={root_transport_req.get('kind')!r} (expected 'git')")
        if root_transport_req.get("url") != HTTP_URL:
            problems.append(f"url={root_transport_req.get('url')!r} (expected {HTTP_URL!r})")
        if root_transport_req.get("rev") != HTTP_TAG:
            problems.append(f"rev={root_transport_req.get('rev')!r} (expected {HTTP_TAG!r})")
        if root_transport_req.get("subdir") != "packages/transport-std":
            problems.append(
                f"subdir={root_transport_req.get('subdir')!r} (expected 'packages/transport-std')"
            )
        report(
            not problems,
            "root lakefile requires «transport-std» from sc-http-lean at v0.34.3 in packages/transport-std",
            "; ".join(problems),
        )

    root_leanin_req = root_requires.get("leanin")
    if root_leanin_req is None:
        report(
            False,
            "root lakefile keeps the leanin pin at 02b5feb520ee03e2a33eef7cb38591c84be6e70a",
            "requirement 'leanin' absent from lakefile.lean",
        )
    else:
        problems = []
        if root_leanin_req.get("kind") != "git":
            problems.append(f"kind={root_leanin_req.get('kind')!r} (expected 'git')")
        if root_leanin_req.get("url") != LEANIN_URL:
            problems.append(f"url={root_leanin_req.get('url')!r} (expected {LEANIN_URL!r})")
        if root_leanin_req.get("rev") != LEANIN_REV:
            problems.append(f"rev={root_leanin_req.get('rev')!r} (expected {LEANIN_REV!r})")
        report(
            not problems,
            "root lakefile keeps the leanin pin at 02b5feb520ee03e2a33eef7cb38591c84be6e70a",
            "; ".join(problems),
        )

    root_api_req = root_requires.get(API_NODE)
    if root_api_req is None:
        report(
            False,
            "root lakefile keeps «leanin-otel-api» as a path requirement at packages/api",
            f"requirement {API_NODE!r} absent from lakefile.lean",
        )
    else:
        problems = []
        if root_api_req.get("kind") != "path":
            problems.append(f"kind={root_api_req.get('kind')!r} (expected 'path')")
        if root_api_req.get("path") != "packages/api":
            problems.append(f"path={root_api_req.get('path')!r} (expected 'packages/api')")
        report(
            not problems,
            "root lakefile keeps «leanin-otel-api» as a path requirement at packages/api",
            "; ".join(problems),
        )

    # --- Root lake-manifest.json ---
    root_manifest = load_json("lake-manifest.json")
    root_pkgs = manifest_map(root_manifest)

    report(
        isinstance(root_manifest, dict) and root_manifest.get("name") == "«leanin-otel»",
        "root manifest top-level package name is «leanin-otel»",
        f"observed {root_manifest.get('name') if isinstance(root_manifest, dict) else None!r}",
    )

    bind_pkg(
        root_pkgs,
        "http",
        {
            "type": "git",
            "url": HTTP_URL,
            "rev": HTTP_REV,
            "inputRev": HTTP_TAG,
            "subDir": None,
            "inherited": False,
        },
        "root manifest materializes http as non-inherited git at rev e51a749c06958cfa45f1b640d670bad9dcec1b6e inputRev v0.34.3",
        "lake-manifest.json",
    )
    bind_pkg(
        root_pkgs,
        TRANSPORT_NODE,
        {
            "type": "git",
            "url": HTTP_URL,
            "rev": HTTP_REV,
            "inputRev": HTTP_TAG,
            "subDir": "packages/transport-std",
            "inherited": False,
        },
        "root manifest materializes «transport-std» as non-inherited git in packages/transport-std at rev e51a749c06958cfa45f1b640d670bad9dcec1b6e inputRev v0.34.3",
        "lake-manifest.json",
    )
    bind_pkg(
        root_pkgs,
        "sc_tls",
        {
            "type": "git",
            "url": TLS_URL,
            "rev": TLS_REV,
            "inputRev": TLS_TAG,
            "subDir": None,
            "inherited": True,
        },
        "root manifest materializes sc_tls as inherited git at rev d6496a88f9a08288b9fb418a40144095175deb86 inputRev v0.9.0",
        "lake-manifest.json",
    )
    bind_pkg(
        root_pkgs,
        "leanin",
        {
            "type": "git",
            "url": LEANIN_URL,
            "rev": LEANIN_REV,
            "inputRev": LEANIN_REV,
            "inherited": False,
        },
        "root manifest keeps leanin as non-inherited git at rev 02b5feb520ee03e2a33eef7cb38591c84be6e70a",
        "lake-manifest.json",
    )
    bind_pkg(
        root_pkgs,
        API_NODE,
        {
            "type": "path",
            "dir": "packages/api",
            "inherited": False,
        },
        "root manifest keeps «leanin-otel-api» as a non-inherited path entry at packages/api",
        "lake-manifest.json",
    )
    bind_pkg(
        root_pkgs,
        "«leanin-core»",
        {
            "type": "path",
            "inherited": True,
        },
        "root manifest keeps «leanin-core» as an inherited path entry",
        "lake-manifest.json",
    )

    def check_root_relation(
        decl: dict[str, object] | None,
        decl_name: str,
        pkg: dict | None,
        description: str,
        expected_rev: str,
        require_url: str,
    ) -> None:
        if decl is None or pkg is None:
            missing = []
            if decl is None:
                missing.append(f"declaration {decl_name!r} absent from lakefile.lean")
            if pkg is None:
                missing.append(f"manifest entry {decl_name!r} absent from lake-manifest.json")
            report(False, description, "; ".join(missing))
            return
        problems = []
        if decl.get("rev") != pkg.get("inputRev"):
            problems.append(
                f"lakefile rev={decl.get('rev')!r} != manifest inputRev={pkg.get('inputRev')!r}"
            )
        if pkg.get("rev") != expected_rev:
            problems.append(f"manifest rev={pkg.get('rev')!r} (expected {expected_rev!r})")
        if decl.get("url") != pkg.get("url"):
            problems.append(f"lakefile url={decl.get('url')!r} != manifest url={pkg.get('url')!r}")
        if pkg.get("url") != require_url:
            problems.append(f"manifest url={pkg.get('url')!r} (expected {require_url!r})")
        report(not problems, description, "; ".join(problems))

    check_root_relation(
        root_http_req,
        "http",
        root_pkgs.get("http"),
        "root http declaration tag equals manifest inputRev and manifest rev equals e51a749c06958cfa45f1b640d670bad9dcec1b6e",
        HTTP_REV,
        HTTP_URL,
    )
    check_root_relation(
        root_transport_req,
        TRANSPORT_NODE,
        root_pkgs.get(TRANSPORT_NODE),
        "root «transport-std» declaration tag equals manifest inputRev and manifest rev equals e51a749c06958cfa45f1b640d670bad9dcec1b6e",
        HTTP_REV,
        HTTP_URL,
    )
    if root_leanin_req is None or root_pkgs.get("leanin") is None:
        missing = []
        if root_leanin_req is None:
            missing.append("declaration 'leanin' absent from lakefile.lean")
        if root_pkgs.get("leanin") is None:
            missing.append("manifest entry 'leanin' absent from lake-manifest.json")
        report(
            False,
            "root leanin declaration hash equals manifest rev and inputRev",
            "; ".join(missing),
        )
    else:
        leanin_pkg = root_pkgs["leanin"]
        problems = []
        if root_leanin_req.get("rev") != leanin_pkg.get("rev"):
            problems.append(
                f"lakefile rev={root_leanin_req.get('rev')!r} != manifest rev={leanin_pkg.get('rev')!r}"
            )
        if leanin_pkg.get("rev") != leanin_pkg.get("inputRev"):
            problems.append(
                f"manifest rev={leanin_pkg.get('rev')!r} != inputRev={leanin_pkg.get('inputRev')!r}"
            )
        report(
            not problems,
            "root leanin declaration hash equals manifest rev and inputRev",
            "; ".join(problems),
        )

    # --- Test lakefile.toml ---
    test_toml_text = read_text("test/lakefile.toml")
    test_toml: dict | None = None
    if test_toml_text is not None:
        try:
            parsed = tomllib.loads(test_toml_text)
        except Exception as exc:  # noqa: BLE001 - report malformed input as a failed check
            report(False, "test/lakefile.toml parses as TOML", f"{type(exc).__name__}: {exc}")
        else:
            if isinstance(parsed, dict):
                test_toml = parsed
            else:
                report(
                    False,
                    "test/lakefile.toml has a TOML table at top level",
                    f"observed {type(parsed).__name__}",
                )

    test_exes = (
        test_toml.get("lean_exe", []) if isinstance(test_toml, dict) else []
    )
    test_exe = None
    if isinstance(test_exes, list):
        for entry in test_exes:
            if isinstance(entry, dict) and entry.get("name") == "test":
                test_exe = entry
                break
    if test_exe is None:
        observed = [
            entry.get("name")
            for entry in test_exes
            if isinstance(entry, dict)
        ] if isinstance(test_exes, list) else test_exes
        report(
            False,
            "test/lakefile.toml test executable moreLinkArgs contains -lssl and -lcrypto",
            f"lean_exe 'test' absent; observed names={observed!r}",
        )
    else:
        link_args = test_exe.get("moreLinkArgs")
        is_list = isinstance(link_args, list)
        has_ssl = is_list and "-lssl" in link_args
        has_crypto = is_list and "-lcrypto" in link_args
        report(
            has_ssl and has_crypto,
            "test/lakefile.toml test executable moreLinkArgs contains -lssl and -lcrypto",
            f"observed moreLinkArgs={link_args!r}",
        )

    # --- Test lakefile.toml require ---
    test_requires = (
        test_toml.get("require", []) if isinstance(test_toml, dict) else []
    )
    test_leanin_req = None
    if isinstance(test_requires, list):
        for entry in test_requires:
            if isinstance(entry, dict) and entry.get("name") == "leanin":
                test_leanin_req = entry
                break
    test_leanin_description = (
        "test/lakefile.toml requires leanin from https://github.com/scidonia/leanin "
        "at 02b5feb520ee03e2a33eef7cb38591c84be6e70a"
    )
    if test_leanin_req is None:
        observed_reqs = [
            entry.get("name")
            for entry in test_requires
            if isinstance(entry, dict)
        ] if isinstance(test_requires, list) else test_requires
        report(
            False,
            test_leanin_description,
            f"require 'leanin' absent; observed requires={observed_reqs!r}",
        )
    else:
        req_problems = []
        if test_leanin_req.get("git") != LEANIN_URL:
            req_problems.append(
                f"git={test_leanin_req.get('git')!r} (expected {LEANIN_URL!r})"
            )
        if test_leanin_req.get("rev") != LEANIN_REV:
            req_problems.append(
                f"rev={test_leanin_req.get('rev')!r} (expected {LEANIN_REV!r})"
            )
        report(
            not req_problems,
            test_leanin_description,
            "; ".join(req_problems) if req_problems else f"observed {test_leanin_req!r}",
        )

    # --- Test lake-manifest.json ---
    test_manifest = load_json("test/lake-manifest.json")
    test_pkgs = manifest_map(test_manifest)

    report(
        isinstance(test_manifest, dict) and test_manifest.get("name") == "otelTest",
        "test manifest top-level package name is otelTest",
        f"observed {test_manifest.get('name') if isinstance(test_manifest, dict) else None!r}",
    )
    bind_pkg(
        test_pkgs,
        "leanin",
        {
            "type": "git",
            "url": LEANIN_URL,
            "rev": LEANIN_REV,
            "inputRev": LEANIN_REV,
            "inherited": False,
        },
        "test manifest keeps leanin as non-inherited git at rev 02b5feb520ee03e2a33eef7cb38591c84be6e70a",
        "test/lake-manifest.json",
    )
    bind_pkg(
        test_pkgs,
        "«leanin-otel»",
        {
            "type": "path",
            "dir": "..",
            "inherited": False,
        },
        "test manifest keeps «leanin-otel» as a non-inherited path entry at ..",
        "test/lake-manifest.json",
    )
    bind_pkg(
        test_pkgs,
        API_NODE,
        {
            "type": "path",
            "dir": "../packages/api",
            "inherited": True,
        },
        "test manifest keeps «leanin-otel-api» as an inherited path entry at ../packages/api",
        "test/lake-manifest.json",
    )
    bind_pkg(
        test_pkgs,
        "«leanin-core»",
        {
            "type": "path",
            "inherited": True,
        },
        "test manifest keeps «leanin-core» as an inherited path entry",
        "test/lake-manifest.json",
    )

    for closure_name, expected_subdir in (
        ("http", None),
        (TRANSPORT_NODE, "packages/transport-std"),
        ("sc_tls", None),
    ):
        test_entry = test_pkgs.get(closure_name)
        report(
            test_entry is not None and test_entry.get("inherited") is True,
            f"test manifest includes inherited closure entry {closure_name}",
            (
                f"package {closure_name!r} absent from test/lake-manifest.json"
                if test_entry is None
                else f"inherited={test_entry.get('inherited')!r}"
            ),
        )
        root_entry = root_pkgs.get(closure_name)
        if test_entry is None or root_entry is None:
            missing = []
            if root_entry is None:
                missing.append(f"root manifest entry {closure_name!r} absent")
            if test_entry is None:
                missing.append(f"test manifest entry {closure_name!r} absent")
            report(
                False,
                f"test manifest {closure_name} url, rev, inputRev, and subDir match root manifest",
                "; ".join(missing),
            )
            continue
        problems = []
        for field in ("url", "rev", "inputRev"):
            if test_entry.get(field) != root_entry.get(field):
                problems.append(
                    f"{field}: test={test_entry.get(field)!r} root={root_entry.get(field)!r}"
                )
        if test_entry.get("subDir") != expected_subdir:
            problems.append(f"test subDir={test_entry.get('subDir')!r} (expected {expected_subdir!r})")
        if root_entry.get("subDir") != expected_subdir:
            problems.append(f"root subDir={root_entry.get('subDir')!r} (expected {expected_subdir!r})")
        if not subdir_equal(test_entry.get("subDir"), root_entry.get("subDir")):
            problems.append("test and root subDir differ")
        report(
            not problems,
            f"test manifest {closure_name} url, rev, inputRev, and subDir match root manifest",
            "; ".join(problems),
        )

    # --- API-consumer manifest ---
    consumer_manifest = load_json("test/api-consumer/lake-manifest.json")
    consumer_pkgs = manifest_map(consumer_manifest)
    report(
        isinstance(consumer_manifest, dict) and consumer_manifest.get("name") == "otelApiConsumer",
        "api-consumer manifest top-level package name is otelApiConsumer",
        f"observed {consumer_manifest.get('name') if isinstance(consumer_manifest, dict) else None!r}",
    )
    bind_pkg(
        consumer_pkgs,
        "leanin",
        {
            "type": "git",
            "url": LEANIN_URL,
            "rev": LEANIN_REV,
            "inputRev": LEANIN_REV,
            "inherited": True,
        },
        "api-consumer manifest keeps inherited leanin git at rev 02b5feb520ee03e2a33eef7cb38591c84be6e70a inputRev 02b5feb520ee03e2a33eef7cb38591c84be6e70a",
        "test/api-consumer/lake-manifest.json",
    )

    # --- API boundary: packages/api/lakefile.lean ---
    api_lakefile_text = read_text("packages/api/lakefile.lean")
    api_requires: dict[str, dict[str, object]] = {}
    api_package: str | None = None
    if api_lakefile_text is not None:
        api_requires = parse_requires(api_lakefile_text)
        api_package = parse_package_name(api_lakefile_text)

    report(
        "leanin" in api_requires,
        "API lakefile require parser finds the existing leanin declaration",
        f"observed requires={sorted(api_requires)}",
    )
    report(
        api_package == API_NODE,
        "API lakefile package name is «leanin-otel-api»",
        f"observed {api_package!r}",
    )

    api_req_problems = []
    if set(api_requires) != {"leanin"}:
        api_req_problems.append(
            f"requires={sorted(api_requires)} (expected ['leanin'])"
        )
    api_leanin_req = api_requires.get("leanin")
    if api_leanin_req is None:
        api_req_problems.append("requirement 'leanin' absent")
    else:
        if api_leanin_req.get("kind") != "git":
            api_req_problems.append(f"kind={api_leanin_req.get('kind')!r} (expected 'git')")
        if api_leanin_req.get("url") != LEANIN_URL:
            api_req_problems.append(
                f"url={api_leanin_req.get('url')!r} (expected {LEANIN_URL!r})"
            )
        if api_leanin_req.get("rev") != LEANIN_REV:
            api_req_problems.append(
                f"rev={api_leanin_req.get('rev')!r} (expected {LEANIN_REV!r})"
            )
    report(
        not api_req_problems,
        "API lakefile requires exactly leanin from git at 02b5feb520ee03e2a33eef7cb38591c84be6e70a",
        "; ".join(api_req_problems),
    )

    forbidden_require_names = {
        "http",
        TRANSPORT_NODE,
        "transport-std",
        "sc_tls",
        "sc-http-lean",
        "«leanin-otel»",
        "leanin-otel",
        "leanin-grpc",
    }
    found_forbidden_reqs = sorted(set(api_requires) & forbidden_require_names)
    report(
        not found_forbidden_reqs,
        "API lakefile requires no http, transport-std, sc_tls, sc-http-lean, leanin-otel, or leanin-grpc",
        f"found {found_forbidden_reqs}",
    )

    # --- API boundary: packages/api/lake-manifest.json ---
    api_manifest = load_json("packages/api/lake-manifest.json")
    api_pkgs = manifest_map(api_manifest)

    report(
        "leanin" in api_pkgs and "«leanin-core»" in api_pkgs,
        "API manifest package-name detector finds existing leanin and «leanin-core» entries",
        f"observed names={sorted(api_pkgs)}",
    )
    report(
        isinstance(api_manifest, dict) and api_manifest.get("name") == API_NODE,
        "API manifest top-level package name is «leanin-otel-api»",
        f"observed {api_manifest.get('name') if isinstance(api_manifest, dict) else None!r}",
    )
    report(
        set(api_pkgs) == {"leanin", "«leanin-core»"},
        "API manifest packages are exactly leanin and «leanin-core»",
        f"observed names={sorted(api_pkgs)}",
    )
    bind_pkg(
        api_pkgs,
        "leanin",
        {
            "type": "git",
            "url": LEANIN_URL,
            "rev": LEANIN_REV,
            "inputRev": LEANIN_REV,
            "inherited": False,
        },
        "API manifest keeps leanin as non-inherited git at 02b5feb520ee03e2a33eef7cb38591c84be6e70a",
        "packages/api/lake-manifest.json",
    )
    bind_pkg(
        api_pkgs,
        "«leanin-core»",
        {
            "type": "path",
            "inherited": True,
        },
        "API manifest keeps «leanin-core» as an inherited path entry",
        "packages/api/lake-manifest.json",
    )

    forbidden_api_names = {"http", TRANSPORT_NODE, "transport-std", "sc_tls"}
    api_forbidden_hits = []
    for name, pkg in sorted(api_pkgs.items()):
        if name in forbidden_api_names:
            api_forbidden_hits.append(name)
        url = pkg.get("url")
        if isinstance(url, str) and ("sc-http-lean" in url or "sc-tls-lean" in url):
            api_forbidden_hits.append(f"{name} url={url!r}")
    report(
        not api_forbidden_hits,
        "API manifest has no http, «transport-std», sc_tls, or sc-http-lean/sc-tls-lean URL entry",
        f"found {sorted(api_forbidden_hits)}",
    )

    api_dir = (REPO_ROOT / "packages/api").resolve()
    api_path_escapes = []
    for name, pkg in sorted(api_pkgs.items()):
        if pkg.get("type") != "path":
            continue
        directory = pkg.get("dir")
        if not isinstance(directory, str):
            api_path_escapes.append(f"{name} dir={directory!r}")
            continue
        target = (api_dir / directory).resolve()
        if not (target == api_dir or api_dir in target.parents):
            api_path_escapes.append(f"{name} dir={directory!r} resolves to {str(target)!r}")
    report(
        not api_path_escapes,
        "API manifest has no path entry resolving outside packages/api to the repository root",
        "; ".join(api_path_escapes),
    )

    # --- API source import closure ---
    api_source_files: list[Path] = []
    if api_dir.is_dir():
        for current, dirnames, filenames in os.walk(api_dir):
            dirnames[:] = sorted(d for d in dirnames if d != ".lake")
            for filename in sorted(filenames):
                if filename.endswith(".lean"):
                    api_source_files.append(Path(current) / filename)

    imports_by_file: dict[str, list[str]] = {}
    for path in sorted(api_source_files):
        rel = path.relative_to(api_dir).as_posix()
        try:
            text = path.read_text(encoding="utf-8")
        except OSError as exc:
            report(False, f"API source {rel} is readable", f"{type(exc).__name__}: {exc}")
            continue
        imports_by_file[rel] = parse_imports(text)

    scanned_files = set(imports_by_file)
    leanin_imports = imports_by_file.get("Otel/LeanIn.lean", [])
    report(
        {"Otel/Value.lean", "Otel/LeanIn.lean"}.issubset(scanned_files)
        and "LeanIn.Runtime.Net" in leanin_imports
        and "Otel.Value" in leanin_imports,
        "API import scanner observes existing Otel/Value.lean, Otel/LeanIn.lean, LeanIn.Runtime.Net, and Otel.Value",
        f"scanned={sorted(scanned_files)}; Otel/LeanIn.lean imports={sorted(leanin_imports)}",
    )

    forbidden_module_roots = ("TransportStd", "Http", "Tls")
    forbidden_sdk_modules = (
        "Otel.Install",
        "Otel.Export",
        "Otel.Otlp",
        "Otel.Json",
        "Otel.Config",
        "Otel.Resource",
        "Otel.Testing",
    )

    def matches_prefix(module: str, prefix: str) -> bool:
        return module == prefix or module.startswith(prefix + ".")

    import_violations = []
    for rel in sorted(imports_by_file):
        for module in imports_by_file[rel]:
            if any(matches_prefix(module, root) for root in forbidden_module_roots):
                import_violations.append(f"{rel}: {module}")
            elif any(matches_prefix(module, sdk) for sdk in forbidden_sdk_modules):
                import_violations.append(f"{rel}: {module}")
    report(
        not import_violations,
        "API source imports contain no TransportStd, Http, Tls, or root-SDK module",
        "; ".join(import_violations),
    )

    # --- Pinned source-usage relation ---
    pinned_raw = read_text("packages/api/Otel/LeanIn/Pinned.lean")
    pinned_stripped = strip_lean_comments(pinned_raw) if pinned_raw is not None else None

    def has_old_local_workaround(text: str) -> bool:
        return (
            "LeanIn.Runtime.Pinned.awaitTask LeanIn.Task.Async.«local»" in text
            or "Task.Async.withLocal" in text
        )

    if pinned_stripped is None:
        report(
            False,
            "Otel/LeanIn/Pinned.lean uses LeanIn.Runtime.Pinned.«local»",
            "file read error",
        )
        report(
            False,
            "Otel/LeanIn/Pinned.lean uses LeanIn.Runtime.Pinned.withLocal",
            "file read error",
        )
        report(
            False,
            "Otel/LeanIn/Pinned.lean avoids LeanIn.Runtime.Pinned.awaitTask LeanIn.Task.Async.«local» and Task.Async.withLocal",
            "file read error",
        )
        report(
            False,
            "Otel/LeanIn/Pinned.lean Pinned presence detector finds existing LeanIn.Runtime.Pinned.handle",
            "file read error",
        )
    else:
        report(
            "LeanIn.Runtime.Pinned.«local»" in pinned_stripped,
            "Otel/LeanIn/Pinned.lean uses LeanIn.Runtime.Pinned.«local»",
            "pattern absent from comment-stripped source",
        )
        report(
            "LeanIn.Runtime.Pinned.withLocal" in pinned_stripped,
            "Otel/LeanIn/Pinned.lean uses LeanIn.Runtime.Pinned.withLocal",
            "pattern absent from comment-stripped source",
        )
        report(
            not has_old_local_workaround(pinned_stripped),
            "Otel/LeanIn/Pinned.lean avoids LeanIn.Runtime.Pinned.awaitTask LeanIn.Task.Async.«local» and Task.Async.withLocal",
            "old local workaround pattern present in comment-stripped source",
        )
        report(
            "LeanIn.Runtime.Pinned.handle" in pinned_stripped,
            "Otel/LeanIn/Pinned.lean Pinned presence detector finds existing LeanIn.Runtime.Pinned.handle",
            "pattern absent from comment-stripped source",
        )
    report(
        not ("LeanIn.Runtime.Pinned.handle" in ""),
        "Otel/LeanIn/Pinned.lean presence detector negative control on empty synthetic text yields not-found",
        "synthetic empty text unexpectedly matched",
    )
    report(
        has_old_local_workaround("LeanIn.Runtime.Pinned.awaitTask LeanIn.Task.Async.«local»"),
        "Otel/LeanIn/Pinned.lean absence detector affirmative control flags synthetic LeanIn.Runtime.Pinned.awaitTask LeanIn.Task.Async.«local»",
        "predicate returned False",
    )
    report(
        has_old_local_workaround("Task.Async.withLocal"),
        "Otel/LeanIn/Pinned.lean absence detector affirmative control flags synthetic Task.Async.withLocal",
        "predicate returned False",
    )
    report(
        not has_old_local_workaround("LeanIn.Runtime.Pinned.«local» LeanIn.Runtime.Pinned.withLocal"),
        "Otel/LeanIn/Pinned.lean absence detector negative control accepts synthetic pinned-local text",
        "predicate returned True",
    )

    # --- Package graph, cycle/direction check ---
    test_req_names: list[str] = []
    if isinstance(test_toml, dict):
        raw_requires = test_toml.get("require", [])
        if isinstance(raw_requires, list):
            for entry in raw_requires:
                if isinstance(entry, dict) and isinstance(entry.get("name"), str):
                    test_req_names.append(entry["name"])

    graph: dict[str, set[str]] = {
        canonical_name(root_package): {canonical_name(name) for name in root_requires},
        canonical_name(api_package or API_NODE): {
            canonical_name(name) for name in api_requires
        },
        TEST_NODE: {canonical_name(name) for name in test_req_names},
    }
    # Ensure the canonical root/API nodes are represented even when a package name is absent.
    graph.setdefault(ROOT_NODE, {canonical_name(name) for name in root_requires})
    graph.setdefault(API_NODE, {canonical_name(name) for name in api_requires})

    root_targets = graph.get(canonical_name(root_package or ROOT_NODE), set())
    api_targets = graph.get(canonical_name(api_package or API_NODE), set())
    test_targets = graph.get(TEST_NODE, set())
    control_missing = []
    if canonical_name(api_package or API_NODE) not in root_targets:
        control_missing.append("root->API")
    if canonical_name(root_package or ROOT_NODE) not in test_targets:
        control_missing.append("test->root")
    if "leanin" not in api_targets:
        control_missing.append("API->leanin")
    report(
        not control_missing,
        "package graph parser sees the existing root->API, test->root, and API->leanin edges",
        f"missing {control_missing}; graph={ {k: sorted(v) for k, v in sorted(graph.items())} }",
    )

    def find_cycle(g: dict[str, set[str]]) -> list[str] | None:
        color: dict[str, int] = {}

        def visit(node: str, stack: list[str]) -> list[str] | None:
            color[node] = 1
            for nxt in sorted(g.get(node, set())):
                state = color.get(nxt, 0)
                if state == 1:
                    return stack + [nxt]
                if state == 0:
                    found = visit(nxt, stack + [nxt])
                    if found is not None:
                        return found
            color[node] = 2
            return None

        for node in sorted(g):
            if color.get(node, 0) == 0:
                found = visit(node, [node])
                if found is not None:
                    return found
        return None

    cycle = find_cycle(graph)
    report(
        cycle is None,
        "package graph is acyclic",
        f"cycle: {' -> '.join(cycle)}" if cycle is not None else "",
    )

    def reachable(g: dict[str, set[str]], start: str) -> set[str]:
        seen = {start}
        stack = [start]
        while stack:
            node = stack.pop()
            for nxt in g.get(node, set()):
                if nxt not in seen:
                    seen.add(nxt)
                    stack.append(nxt)
        return seen

    api_closure = reachable(graph, canonical_name(api_package or API_NODE))
    expected_closure = {API_NODE, "leanin"}
    report(
        api_closure == expected_closure,
        "API reachable package closure is exactly {«leanin-otel-api», leanin}",
        f"observed {sorted(api_closure)}",
    )

    if failures:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
