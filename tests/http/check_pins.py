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
GRPC_URL = "https://github.com/scidonia/leanin-grpc"
GRPC_TAG = "v0.2.1"
GRPC_REV = "9e0ff3af072a168b3a8003281e93884e581eb06c"
PROTOBUF_URL = "https://github.com/Lean-zh/protobuf.git"
PROTOBUF_TAG = "v0.4.0"
PROTOBUF_REV = "406da521c0ebb47207be28e3d9ef738de95a4dd3"
LEANIN_TAG = "v0.36.0"
BINARY_REV = "c1adb7380ea3a538cd800bc5974a1fa05d8b488e"

ROOT_NODE = "«leanin-otel»"
API_NODE = "«leanin-otel-api»"
OTLP_NODE = "«leanin-otel-otlp»"
TRANSPORT_NODE = "«transport-std»"
TEST_NODE = "otelTest"

FORBIDDEN_ROOT_REQUIRES = {
    "http",
    TRANSPORT_NODE,
    "transport-std",
    "«transport-leanin»",
    "transport-leanin",
    "sc_tls",
    "«leanin-grpc»",
    "leanin-grpc",
    "protobuf",
}
FORBIDDEN_MANIFEST_TOKENS = (
    "sc-http-lean",
    "transport-std",
    "transport-leanin",
    "sc-tls-lean",
    "sc_tls",
    "leanin-grpc",
    "protobuf",
)

OTLP_REQUIREMENTS = {
    ROOT_NODE: {"kind": "path", "path": "../.."},
    "«leanin-grpc»": {
        "kind": "git",
        "url": GRPC_URL,
        "rev": GRPC_TAG,
        "subdir": None,
    },
    "http": {
        "kind": "git",
        "url": HTTP_URL,
        "rev": HTTP_TAG,
        "subdir": None,
    },
    "«transport-leanin»": {
        "kind": "git",
        "url": HTTP_URL,
        "rev": HTTP_TAG,
        "subdir": "packages/transport-leanin",
    },
    TRANSPORT_NODE: {
        "kind": "git",
        "url": HTTP_URL,
        "rev": HTTP_TAG,
        "subdir": "packages/transport-std",
    },
    "leanin": {
        "kind": "git",
        "url": LEANIN_URL,
        "rev": LEANIN_TAG,
        "subdir": None,
    },
    "sc_tls": {
        "kind": "git",
        "url": TLS_URL,
        "rev": TLS_TAG,
        "subdir": None,
    },
    "protobuf": {
        "kind": "git",
        "url": PROTOBUF_URL,
        "rev": PROTOBUF_TAG,
        "subdir": None,
    },
}

OTLP_DEPENDENCIES = {
    "http": {
        "url": HTTP_URL,
        "tag": HTTP_TAG,
        "rev": HTTP_REV,
        "subDir": None,
    },
    "«transport-leanin»": {
        "url": HTTP_URL,
        "tag": HTTP_TAG,
        "rev": HTTP_REV,
        "subDir": "packages/transport-leanin",
    },
    TRANSPORT_NODE: {
        "url": HTTP_URL,
        "tag": HTTP_TAG,
        "rev": HTTP_REV,
        "subDir": "packages/transport-std",
    },
    "«leanin-grpc»": {
        "url": GRPC_URL,
        "tag": GRPC_TAG,
        "rev": GRPC_REV,
        "subDir": None,
    },
    "leanin": {
        "url": LEANIN_URL,
        "tag": LEANIN_TAG,
        "rev": LEANIN_REV,
        "subDir": None,
    },
    "sc_tls": {
        "url": TLS_URL,
        "tag": TLS_TAG,
        "rev": TLS_REV,
        "subDir": None,
    },
    "protobuf": {
        "url": PROTOBUF_URL,
        "tag": PROTOBUF_TAG,
        "rev": PROTOBUF_REV,
        "subDir": None,
    },
}

EXPECTED_OTLP_README = {
    "leanin-grpc": ("«leanin-grpc»", "v0.2.1", GRPC_REV),
    "sc-http-lean (http)": ("http", "v0.34.3", HTTP_REV),
    "transport-leanin (subpackage of sc-http-lean)": (
        "«transport-leanin»",
        "v0.34.3",
        HTTP_REV,
    ),
    "transport-std (subpackage of sc-http-lean)": (
        TRANSPORT_NODE,
        "v0.34.3",
        HTTP_REV,
    ),
    "LeanIn (leanin)": ("leanin", "v0.36.0", LEANIN_REV),
    "sc_tls": ("sc_tls", "v0.9.0", TLS_REV),
    "protobuf (Lean-zh/protobuf)": ("protobuf", "v0.4.0", PROTOBUF_REV),
    "binary (Lean-zh/binary, transitive)": ("binary", "pinned revision", BINARY_REV),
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


def error_detail(exc: BaseException) -> str:
    text = f"{type(exc).__name__}: {exc}"
    return text.replace(str(REPO_ROOT), "<repo>")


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
        report(False, f"{rel} is readable", error_detail(exc))
        return None


def load_json(rel: str) -> dict | None:
    text = read_text(rel)
    if text is None:
        return None
    try:
        data = json.loads(text)
    except Exception as exc:  # noqa: BLE001 - report malformed input as a failed check
        report(False, f"{rel} parses as JSON", error_detail(exc))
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


def forbidden_manifest_hits(
    pkgs: dict[str, dict], tokens: tuple[str, ...] = FORBIDDEN_MANIFEST_TOKENS
) -> list[str]:
    hits: list[str] = []
    for name, pkg in sorted(pkgs.items()):
        fields = [
            str(name),
            str(pkg.get("url") or ""),
            str(pkg.get("subDir") or ""),
            str(pkg.get("dir") or ""),
        ]
        joined = " ".join(fields).lower()
        for token in tokens:
            if token.lower() in joined:
                hits.append(f"{name}:{token}")
    return hits


def ssl_link_args(entries: object) -> list[str]:
    hits: list[str] = []
    if not isinstance(entries, list):
        return hits
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        args = entry.get("moreLinkArgs")
        if not isinstance(args, list):
            continue
        for arg in args:
            if isinstance(arg, str) and arg in ("-lssl", "-lcrypto"):
                hits.append(arg)
    return hits


def canonical_name(name: str) -> str:
    bare = name.strip("«»")
    if bare == "leanin-otel":
        return ROOT_NODE
    if bare == "leanin-otel-api":
        return API_NODE
    if bare == "leanin-otel-otlp":
        return OTLP_NODE
    if bare == "transport-std":
        return TRANSPORT_NODE
    return bare


def normalize_label(cell: str) -> str:
    return " ".join(cell.replace("`", "").split())


def strip_code(cell: str) -> str:
    text = cell.strip()
    if text.startswith("`") and text.endswith("`") and len(text) >= 2:
        text = text[1:-1]
    return text.strip()


def parse_markdown_table(text: str) -> list[list[str]]:
    rows: list[list[str]] = []
    for line in text.splitlines():
        stripped = line.strip()
        if not stripped.startswith("|"):
            continue
        cells = [cell.strip() for cell in stripped.strip("|").split("|")]
        if not cells:
            continue
        if all(re.fullmatch(r":?-+:?", cell.replace(" ", "")) for cell in cells if cell):
            continue
        rows.append(cells)
    return rows


def find_grpc_config_files() -> list[str]:
    hits: list[str] = []
    for current, dirnames, filenames in os.walk(REPO_ROOT):
        dirnames[:] = sorted(d for d in dirnames if d not in (".lake", ".git"))
        for filename in sorted(filenames):
            full = Path(current) / filename
            rel = full.relative_to(REPO_ROOT).as_posix()
            if rel.endswith("Otel/Grpc/Config.lean"):
                hits.append(rel)
    return hits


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
    probe_requires = parse_requires(
        'require http from git "https://example.invalid/sc-http-lean" @ "v0.34.3"\n'
        'require protobuf from git "https://example.invalid/protobuf" @ "v0.4.0"\n'
    )
    report(
        {"http", "protobuf"} <= set(probe_requires),
        "root lakefile require detector flags synthetic http and protobuf requirements",
        f"observed {sorted(probe_requires)}",
    )
    report(
        root_package == "«leanin-otel»",
        "root lakefile package name is «leanin-otel»",
        f"observed {root_package!r}",
    )
    report(
        set(root_requires) == {API_NODE, "leanin"},
        "root lakefile requires only leanin and «leanin-otel-api»",
        f"observed requires={sorted(root_requires)}",
    )
    forbidden_root_reqs = sorted(set(root_requires) & FORBIDDEN_ROOT_REQUIRES)
    report(
        not forbidden_root_reqs,
        "root lakefile requires no http, transport-std, transport-leanin, sc_tls, leanin-grpc, or protobuf",
        f"found {forbidden_root_reqs}",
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
    report(
        set(root_pkgs) == {"leanin", API_NODE, "«leanin-core»"},
        "root manifest packages are exactly leanin, «leanin-otel-api», and inherited «leanin-core»",
        f"observed names={sorted(root_pkgs)}",
    )
    root_forbidden_hits = forbidden_manifest_hits(root_pkgs)
    report(
        not root_forbidden_hits,
        "root manifest has no http, transport-std, transport-leanin, sc_tls, leanin-grpc, or protobuf entry",
        f"found {root_forbidden_hits}",
    )
    probe_forbidden = forbidden_manifest_hits(
        {
            "probe-http": {"url": "https://example.invalid/sc-http-lean.git"},
            "protobuf": {"type": "git"},
            "probe-clean": {"type": "path", "dir": "packages/api"},
        }
    )
    report(
        {"probe-http:sc-http-lean", "protobuf:protobuf"} <= set(probe_forbidden)
        and not any(hit.startswith("probe-clean:") for hit in probe_forbidden),
        "manifest closure detector flags synthetic sc-http-lean and protobuf entries and accepts a clean entry",
        f"observed {probe_forbidden}",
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
            report(False, "test/lakefile.toml parses as TOML", error_detail(exc))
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
    report(
        test_exe is not None,
        "test/lakefile.toml declares the test executable",
        f"observed names={[entry.get('name') for entry in test_exes if isinstance(entry, dict)] if isinstance(test_exes, list) else test_exes!r}",
    )
    observed_link_args = ssl_link_args(test_exes)
    report(
        not observed_link_args,
        "test/lakefile.toml has no -lssl or -lcrypto moreLinkArgs",
        f"observed {observed_link_args}",
    )
    probe_link_args = ssl_link_args(
        [{"name": "probe", "moreLinkArgs": ["-luv", "-lssl", "-lcrypto"]}]
    )
    report(
        probe_link_args == ["-lssl", "-lcrypto"]
        and ssl_link_args([{"name": "clean", "moreLinkArgs": ["-luv"]}]) == [],
        "OpenSSL link-arg detector flags synthetic -lssl and -lcrypto and accepts -luv",
        f"observed {probe_link_args}",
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
    report(
        set(test_pkgs) == {"leanin", "«leanin-otel»", API_NODE, "«leanin-core»"},
        "test manifest packages are exactly leanin, «leanin-otel», «leanin-otel-api», and «leanin-core»",
        f"observed names={sorted(test_pkgs)}",
    )
    test_forbidden_hits = forbidden_manifest_hits(test_pkgs)
    report(
        not test_forbidden_hits,
        "test manifest has no http, transport-std, transport-leanin, sc_tls, leanin-grpc, or protobuf entry",
        f"found {test_forbidden_hits}",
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
            api_path_escapes.append(f"{name} dir={directory!r} resolves outside packages/api")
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
            report(False, f"API source {rel} is readable", error_detail(exc))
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

    # --- Removed gRPC package and duplicate parser ---
    report(
        not (REPO_ROOT / "packages/grpc").exists(),
        "packages/grpc is absent",
        "path exists",
    )
    report(
        (REPO_ROOT / "lakefile.lean").is_file()
        and (REPO_ROOT / "packages/api").is_dir()
        and (REPO_ROOT / "packages/otlp").is_dir(),
        "path detector positively finds existing lakefile.lean, packages/api, and packages/otlp",
        "control path missing",
    )
    report(
        not (REPO_ROOT / "packages/__pins_absence_sentinel__").exists(),
        "path detector reports synthetic packages/__pins_absence_sentinel__ absent",
        "sentinel exists",
    )
    grpc_config_hits = find_grpc_config_files()
    report(
        not grpc_config_hits,
        "no Otel/Grpc/Config.lean file exists anywhere in the checkout",
        f"found {grpc_config_hits}",
    )
    report(
        "packages/grpc/Otel/Grpc/Config.lean".endswith("Otel/Grpc/Config.lean")
        and not "packages/otlp/Otel/Grpc/Client.lean".endswith("Otel/Grpc/Config.lean"),
        "duplicate-parser path detector matches synthetic Otel/Grpc/Config.lean and rejects Otel/Grpc/Client.lean",
        "detector control failed",
    )

    # --- packages/otlp lakefile.lean ---
    otlp_lakefile_text = read_text("packages/otlp/lakefile.lean")
    otlp_requires: dict[str, dict[str, object]] = {}
    otlp_package: str | None = None
    if otlp_lakefile_text is not None:
        otlp_requires = parse_requires(otlp_lakefile_text)
        otlp_package = parse_package_name(otlp_lakefile_text)

    report(
        otlp_package == OTLP_NODE,
        "packages/otlp lakefile package name is «leanin-otel-otlp»",
        f"observed {otlp_package!r}",
    )
    report(
        set(otlp_requires) == set(OTLP_REQUIREMENTS),
        "packages/otlp lakefile requires exactly the root path and pinned OTLP dependency set",
        f"observed requires={sorted(otlp_requires)}",
    )
    for name, expected in OTLP_REQUIREMENTS.items():
        decl = otlp_requires.get(name)
        description = (
            f"packages/otlp lakefile pins {name} as {expected['kind']} "
            + (
                f"{expected['path']}"
                if expected["kind"] == "path"
                else f"{expected['url']} at {expected['rev']}"
                + (f" in {expected['subdir']}" if expected.get("subdir") else "")
            )
        )
        if decl is None:
            report(False, description, f"requirement {name!r} absent from packages/otlp/lakefile.lean")
            continue
        problems = []
        for field, want in expected.items():
            if field == "subdir" and want is None:
                if decl.get("subdir") is not None:
                    problems.append(f"subdir={decl.get('subdir')!r} (expected none)")
            elif decl.get(field) != want:
                problems.append(f"{field}={decl.get(field)!r} (expected {want!r})")
        report(not problems, description, "; ".join(problems))

    # --- packages/otlp lake-manifest.json ---
    otlp_manifest = load_json("packages/otlp/lake-manifest.json")
    otlp_pkgs = manifest_map(otlp_manifest)

    report(
        isinstance(otlp_manifest, dict) and otlp_manifest.get("name") == OTLP_NODE,
        "packages/otlp manifest top-level package name is «leanin-otel-otlp»",
        f"observed {otlp_manifest.get('name') if isinstance(otlp_manifest, dict) else None!r}",
    )
    expected_otlp_names = set(OTLP_DEPENDENCIES) | {
        ROOT_NODE,
        "binary",
        "«leanin-core»",
        API_NODE,
    }
    report(
        set(otlp_pkgs) == expected_otlp_names,
        "packages/otlp manifest packages are exactly the direct pins, path root, inherited binary, leanin-core, and leanin-otel-api",
        f"observed names={sorted(otlp_pkgs)}",
    )
    for name, expected in OTLP_DEPENDENCIES.items():
        bind_pkg(
            otlp_pkgs,
            name,
            {
                "type": "git",
                "url": expected["url"],
                "rev": expected["rev"],
                "inputRev": expected["tag"],
                "subDir": expected["subDir"],
                "inherited": False,
            },
            f"packages/otlp manifest materializes {name} as non-inherited git at rev {expected['rev']} inputRev {expected['tag']}",
            "packages/otlp/lake-manifest.json",
        )
    bind_pkg(
        otlp_pkgs,
        ROOT_NODE,
        {
            "type": "path",
            "dir": "../..",
            "inherited": False,
        },
        "packages/otlp manifest keeps «leanin-otel» as a non-inherited path entry at ../..",
        "packages/otlp/lake-manifest.json",
    )
    bind_pkg(
        otlp_pkgs,
        "binary",
        {
            "type": "git",
            "rev": BINARY_REV,
            "inputRev": None,
            "inherited": True,
        },
        "packages/otlp manifest keeps binary as an inherited git entry at rev c1adb7380ea3a538cd800bc5974a1fa05d8b488e",
        "packages/otlp/lake-manifest.json",
    )
    bind_pkg(
        otlp_pkgs,
        "«leanin-core»",
        {
            "type": "path",
            "inherited": True,
        },
        "packages/otlp manifest keeps «leanin-core» as an inherited path entry",
        "packages/otlp/lake-manifest.json",
    )
    bind_pkg(
        otlp_pkgs,
        API_NODE,
        {
            "type": "path",
            "dir": "../../packages/api",
            "inherited": True,
        },
        "packages/otlp manifest keeps «leanin-otel-api» as an inherited path entry at ../../packages/api",
        "packages/otlp/lake-manifest.json",
    )

    # --- packages/otlp/README.md pin table ---
    otlp_readme_text = read_text("packages/otlp/README.md")
    if otlp_readme_text is not None:
        probe_rows = parse_markdown_table(
            "| Dependency | Tag | Commit |\n"
            "| --- | --- | --- |\n"
            "| `probe` | `v1.0.0` | `abc` |\n"
        )
        probe_by_first = {
            normalize_label(cells[0]): cells
            for cells in probe_rows
            if len(cells) >= 3
        }
        probe_cells = probe_by_first.get("probe")
        report(
            probe_cells is not None
            and strip_code(probe_cells[1]) == "v1.0.0"
            and strip_code(probe_cells[2]) == "abc",
            "README pin-table parser finds a synthetic probe row and its tag and commit cells",
            f"observed {probe_rows}",
        )
        readme_rows = parse_markdown_table(otlp_readme_text)
        readme_by_first: dict[str, list[str]] = {}
        duplicates: list[str] = []
        for cells in readme_rows:
            if len(cells) < 3:
                continue
            label = normalize_label(cells[0])
            if label in readme_by_first:
                duplicates.append(label)
            readme_by_first[label] = cells
        report(
            not duplicates,
            "packages/otlp/README.md has no duplicate pin table rows",
            f"duplicates {duplicates}",
        )
        for label, (manifest_name, expected_tag, expected_commit) in EXPECTED_OTLP_README.items():
            lookup = normalize_label(label)
            description = (
                f"packages/otlp/README.md pin row {lookup!r} matches manifest {manifest_name!r} "
                f"at tag {expected_tag} commit {expected_commit}"
            )
            cells = readme_by_first.get(lookup)
            if cells is None:
                report(False, description, "row absent")
                continue
            tag_cell = strip_code(cells[1])
            commit_cell = strip_code(cells[2])
            problems = []
            if tag_cell != expected_tag:
                problems.append(f"tag={tag_cell!r} (expected {expected_tag!r})")
            if commit_cell != expected_commit:
                problems.append(f"commit={commit_cell!r} (expected {expected_commit!r})")
            entry = otlp_pkgs.get(manifest_name)
            if entry is None:
                problems.append(f"manifest entry {manifest_name!r} missing")
            else:
                if entry.get("rev") != commit_cell:
                    problems.append(
                        f"manifest rev={entry.get('rev')!r} != commit cell {commit_cell!r}"
                    )
                if manifest_name != "binary" and entry.get("inputRev") != tag_cell:
                    problems.append(
                        f"manifest inputRev={entry.get('inputRev')!r} != tag cell {tag_cell!r}"
                    )
            report(not problems, description, "; ".join(problems))

    # --- Package graph, cycle/direction check ---
    test_req_names: list[str] = []
    if isinstance(test_toml, dict):
        raw_requires = test_toml.get("require", [])
        if isinstance(raw_requires, list):
            for entry in raw_requires:
                if isinstance(entry, dict) and isinstance(entry.get("name"), str):
                    test_req_names.append(entry["name"])

    root_node_key = canonical_name(root_package or ROOT_NODE)
    api_node_key = canonical_name(api_package or API_NODE)
    otlp_node_key = canonical_name(otlp_package or OTLP_NODE)
    graph: dict[str, set[str]] = {
        root_node_key: {canonical_name(name) for name in root_requires},
        api_node_key: {
            canonical_name(name) for name in api_requires
        },
        TEST_NODE: {canonical_name(name) for name in test_req_names},
        otlp_node_key: {canonical_name(name) for name in otlp_requires},
    }
    # Ensure the canonical root/API/OTLP nodes are represented even when a package name is absent.
    graph.setdefault(ROOT_NODE, {canonical_name(name) for name in root_requires})
    graph.setdefault(API_NODE, {canonical_name(name) for name in api_requires})
    graph.setdefault(OTLP_NODE, {canonical_name(name) for name in otlp_requires})

    root_targets = graph.get(root_node_key, set())
    api_targets = graph.get(api_node_key, set())
    test_targets = graph.get(TEST_NODE, set())
    otlp_targets = graph.get(otlp_node_key, set())
    control_missing = []
    if api_node_key not in root_targets:
        control_missing.append("root->API")
    if root_node_key not in test_targets:
        control_missing.append("test->root")
    if "leanin" not in api_targets:
        control_missing.append("API->leanin")
    if root_node_key not in otlp_targets:
        control_missing.append("otlp->root")
    report(
        not control_missing,
        "package graph parser sees the existing root->API, test->root, API->leanin, and otlp->root edges",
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

    api_closure = reachable(graph, api_node_key)
    expected_closure = {API_NODE, "leanin"}
    report(
        api_closure == expected_closure,
        "API reachable package closure is exactly {«leanin-otel-api», leanin}",
        f"observed {sorted(api_closure)}",
    )
    root_closure = reachable(graph, root_node_key)
    expected_root_closure = {ROOT_NODE, API_NODE, "leanin"}
    report(
        root_closure == expected_root_closure,
        "root reachable package closure is exactly {«leanin-otel», «leanin-otel-api», leanin}",
        f"observed {sorted(root_closure)}",
    )

    if failures:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
