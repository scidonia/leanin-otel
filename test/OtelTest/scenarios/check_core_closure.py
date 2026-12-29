#!/usr/bin/env python3
"""Filesystem verifier for the core SDK dependency closure.

Reads build declarations, manifests and source paths with the Python standard library only:
no network, clock, randomness, build tool, or subprocess. Resolves the repository root from
this script's own location so the same bytes can run against an isolated checkout copy.

Prints `PASS <description>` for each satisfied relation and
`FAIL <description>: <observed detail>` for each violated relation; exits 0 only when every
relation holds.
"""

import json
import re
import sys
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]

LEANIN_URL = "https://github.com/scidonia/leanin"
LEANIN_REV = "02b5feb520ee03e2a33eef7cb38591c84be6e70a"

FORBIDDEN_REQUIRES = {
    "http",
    "transport-std",
    "transport-leanin",
    "sc_tls",
    "leanin-grpc",
    "protobuf",
}
FORBIDDEN_MANIFEST_TOKENS = [
    "sc-http-lean",
    "transport-std",
    "transport-leanin",
    "sc-tls-lean",
    "sc_tls",
    "leanin-grpc",
    "protobuf",
]
FORBIDDEN_PACKAGES = {
    "http",
    "transport-std",
    "transport-leanin",
    "sc_tls",
    "leanin-grpc",
    "protobuf",
}

SENTINEL_PATH = "packages/__core_closure_sentinel_absent__"
SENTINEL_NAME = "core-closure-sentinel"

REQUIRE_RE = re.compile(
    r"^\s*require\s+(«[^»]+»|[A-Za-z0-9_.-]+)\s+from\s+(.+?)\s*$"
)
GIT_RE = re.compile(
    r'^git\s+"([^"]+)"(?:\s*@\s*"([^"]+)")?(?:\s*/\s*"([^"]+)")?$'
)
PATH_RE = re.compile(r'^"([^"]+)"$')
PACKAGE_RE = re.compile(
    r"^\s*package\s+(«[^»]+»|[A-Za-z0-9_.-]+)", re.MULTILINE
)
IMPORT_RE = re.compile(r"^\s*(?:public\s+)?import\s+([A-Za-z0-9_.]+)")


class CheckFailure(Exception):
    pass


def check(name, action):
    try:
        description = action()
        print(f"PASS {description if description else name}")
        return True
    except CheckFailure as exc:
        print(f"FAIL {name}: {exc}")
        return False
    except Exception as exc:  # noqa: BLE001 - report unexpected errors as failed rows
        print(f"FAIL {name}: unexpected error: {exc}")
        return False


def path_exists(relative):
    return (ROOT / relative).exists()


def require(condition, detail):
    if not condition:
        raise CheckFailure(detail)


def read_text(relative):
    path = ROOT / relative
    try:
        return path.read_text(encoding="utf-8")
    except OSError as exc:
        raise CheckFailure(f"cannot read {relative}: {exc}") from exc


def read_json(relative):
    text = read_text(relative)
    try:
        return json.loads(text)
    except json.JSONDecodeError as exc:
        raise CheckFailure(f"{relative} is not valid JSON: {exc}") from exc


def unquote_name(raw):
    if raw.startswith("«") and raw.endswith("»"):
        return raw[1:-1]
    return raw


def strip_lean_comments(text):
    out = []
    i = 0
    depth = 0
    n = len(text)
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
        else:
            if text.startswith("/-", i):
                depth = 1
                i += 2
            elif text.startswith("--", i):
                newline = text.find("\n", i)
                if newline == -1:
                    break
                out.append("\n")
                i = newline + 1
            else:
                out.append(text[i])
                i += 1
    return "".join(out)


def parse_requirements(relative):
    stripped = strip_lean_comments(read_text(relative))
    requirements = []
    for line in stripped.splitlines():
        match = REQUIRE_RE.match(line)
        if not match:
            continue
        name = unquote_name(match.group(1))
        source = match.group(2).strip()
        git_match = GIT_RE.match(source)
        if git_match:
            requirements.append(
                {
                    "name": name,
                    "kind": "git",
                    "url": git_match.group(1),
                    "rev": git_match.group(2),
                    "subDir": git_match.group(3),
                }
            )
            continue
        path_match = PATH_RE.match(source)
        if path_match:
            requirements.append(
                {"name": name, "kind": "path", "dir": path_match.group(1)}
            )
            continue
        requirements.append({"name": name, "kind": "unknown", "raw": source})
    return requirements


def require_by_name(requirements, name):
    matches = [requirement for requirement in requirements if requirement["name"] == name]
    require(
        len(matches) == 1,
        f"expected exactly one requirement named {name}, found {len(matches)}",
    )
    return matches[0]


def package_name(relative):
    match = PACKAGE_RE.search(strip_lean_comments(read_text(relative)))
    require(match is not None, f"{relative} declares no package")
    return unquote_name(match.group(1))


def manifest_packages(relative):
    data = read_json(relative)
    packages = data.get("packages")
    require(
        isinstance(packages, list),
        f"{relative} has no packages array",
    )
    return data, packages


def package_names(packages):
    return [unquote_name(str(package.get("name", ""))) for package in packages]


def forbidden_manifest_hits(packages):
    hits = []
    for package in packages:
        fields = [
            str(package.get("name", "")),
            str(package.get("url", "")),
            str(package.get("subDir", "")),
            str(package.get("dir", "")),
        ]
        lowered = " ".join(fields).lower()
        for token in FORBIDDEN_MANIFEST_TOKENS:
            if token.lower() in lowered:
                hits.append(
                    f"{package.get('name', '?')} matches token {token}"
                )
                break
    return hits


def lean_imports(text):
    imports = []
    for line in text.splitlines():
        match = IMPORT_RE.match(line)
        if match:
            imports.append(match.group(1))
    return imports


def collect_strings(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, list):
        for item in value:
            yield from collect_strings(item)
    elif isinstance(value, dict):
        for item in value.values():
            yield from collect_strings(item)


def parse_toml(relative):
    text = read_text(relative)
    try:
        return tomllib.loads(text)
    except tomllib.TOMLDecodeError as exc:
        raise CheckFailure(f"{relative} is not valid TOML: {exc}") from exc


# --- Detector controls ---


def check_path_control():
    required = ["lakefile.lean", "test/lakefile.toml", "packages/api/lakefile.lean"]
    missing = [relative for relative in required if not path_exists(relative)]
    require(
        not missing,
        f"path detector positive control did not find {', '.join(missing)}",
    )
    return f"path detector positive control found {', '.join(required)}"


def check_path_sentinel_control():
    require(
        not path_exists(SENTINEL_PATH),
        f"synthetic sentinel {SENTINEL_PATH} was unexpectedly reported present",
    )
    return f"path detector reports synthetic sentinel {SENTINEL_PATH} absent"


def check_require_control():
    requirements = parse_requirements("lakefile.lean")
    names = [requirement["name"] for requirement in requirements]
    require(
        "leanin" in names and "leanin-otel-api" in names,
        f"require parser positive control did not find leanin and leanin-otel-api; saw {names}",
    )
    leanin = require_by_name(requirements, "leanin")
    require(
        leanin.get("kind") == "git"
        and leanin.get("url") == LEANIN_URL
        and leanin.get("rev") == LEANIN_REV,
        f"require parser decoded leanin incorrectly: {leanin}",
    )
    return "require parser positive control found leanin git requirement and leanin-otel-api"


def check_require_sentinel_control():
    requirements = parse_requirements("lakefile.lean")
    names = [requirement["name"] for requirement in requirements]
    require(
        SENTINEL_NAME not in names,
        f"synthetic requirement {SENTINEL_NAME} was unexpectedly reported present",
    )
    return f"require detector reports synthetic requirement {SENTINEL_NAME} absent"


def check_manifest_control():
    found = []
    for relative in [
        "lake-manifest.json",
        "test/lake-manifest.json",
        "packages/api/lake-manifest.json",
    ]:
        _, packages = manifest_packages(relative)
        names = package_names(packages)
        require(
            "leanin" in names,
            f"manifest parser positive control found no leanin package in {relative}; saw {names}",
        )
        found.extend(f"{relative}:{name}" for name in names)
    require(
        any(entry.endswith(":leanin-otel-api") for entry in found),
        "manifest parser positive control found no leanin-otel-api package",
    )
    return f"manifest parser positive control found {len(found)} package entries including leanin and leanin-otel-api"


def check_manifest_sentinel_control():
    for relative in [
        "lake-manifest.json",
        "test/lake-manifest.json",
        "packages/api/lake-manifest.json",
    ]:
        _, packages = manifest_packages(relative)
        names = package_names(packages)
        require(
            SENTINEL_NAME not in names,
            f"synthetic package {SENTINEL_NAME} was unexpectedly reported present in {relative}",
        )
    return f"manifest detector reports synthetic package {SENTINEL_NAME} absent"


# --- Core closure relations ---


def check_root_lakefile_requires():
    require(
        package_name("lakefile.lean") == "leanin-otel",
        "root lakefile.lean package name is not leanin-otel",
    )
    requirements = parse_requirements("lakefile.lean")
    names = [requirement["name"] for requirement in requirements]
    require(
        sorted(names) == ["leanin", "leanin-otel-api"],
        f"root lakefile.lean requires {sorted(names)}; expected exactly leanin and leanin-otel-api",
    )
    api = require_by_name(requirements, "leanin-otel-api")
    require(
        api.get("kind") == "path" and api.get("dir") == "packages/api",
        f"root leanin-otel-api requirement is {api}; expected path packages/api",
    )
    leanin = require_by_name(requirements, "leanin")
    require(
        leanin.get("kind") == "git"
        and leanin.get("url") == LEANIN_URL
        and leanin.get("rev") == LEANIN_REV,
        f"root leanin requirement is {leanin}; expected git {LEANIN_URL} at {LEANIN_REV}",
    )
    forbidden = sorted(name for name in names if name in FORBIDDEN_REQUIRES)
    require(
        not forbidden,
        f"root lakefile.lean requires forbidden transport/OTLP packages: {', '.join(forbidden)}",
    )
    return None


def check_root_manifest():
    _, packages = manifest_packages("lake-manifest.json")
    names = package_names(packages)
    allowed = {"leanin", "leanin-otel-api", "leanin-core"}
    require(
        set(names) == allowed and len(names) == len(allowed),
        f"root manifest packages are {sorted(names)}; expected exactly {sorted(allowed)}",
    )
    hits = forbidden_manifest_hits(packages)
    require(
        not hits,
        f"root manifest contains forbidden transport/OTLP entries: {'; '.join(hits)}",
    )
    by_name = {unquote_name(str(package.get("name", ""))): package for package in packages}
    leanin = by_name["leanin"]
    require(
        leanin.get("type") == "git"
        and leanin.get("url") == LEANIN_URL
        and leanin.get("rev") == LEANIN_REV
        and leanin.get("inputRev") == LEANIN_REV
        and leanin.get("inherited") is False,
        f"root manifest leanin pin does not match lakefile.lean: {leanin}",
    )
    api = by_name["leanin-otel-api"]
    require(
        api.get("type") == "path"
        and api.get("dir") == "packages/api"
        and api.get("inherited") is False,
        f"root manifest leanin-otel-api entry is {api}",
    )
    core = by_name["leanin-core"]
    require(
        core.get("type") == "path"
        and core.get("dir") == ".lake/packages/leanin/leanin-core"
        and core.get("inherited") is True,
        f"root manifest leanin-core entry is {core}",
    )
    return None


def check_test_lakefile_requires():
    data = parse_toml("test/lakefile.toml")
    requirements = data.get("require", [])
    require(
        isinstance(requirements, list),
        "test/lakefile.toml has no [[require]] list",
    )
    names = [requirement.get("name") for requirement in requirements]
    require(
        sorted(str(name) for name in names) == ["leanin", "leanin-otel"],
        f"test/lakefile.toml requires {names}; expected exactly leanin-otel and leanin",
    )
    by_name = {requirement.get("name"): requirement for requirement in requirements}
    package_req = by_name["leanin-otel"]
    require(
        package_req.get("path") == ".."
        and "git" not in package_req
        and "rev" not in package_req,
        f"test leanin-otel requirement is {package_req}; expected path ..",
    )
    leanin = by_name["leanin"]
    require(
        leanin.get("git") == LEANIN_URL and leanin.get("rev") == LEANIN_REV,
        f"test leanin requirement is {leanin}; expected git {LEANIN_URL} at {LEANIN_REV}",
    )
    return None


def check_test_lakefile_link_args():
    data = parse_toml("test/lakefile.toml")
    forbidden_args = []
    for value in collect_strings(data):
        lowered = value.lower()
        if lowered in {"-lssl", "-lcrypto", "-lopenssl"} or "openssl" in lowered:
            forbidden_args.append(value)
    require(
        not forbidden_args,
        f"test/lakefile.toml declares OpenSSL link args: {', '.join(sorted(set(forbidden_args)))}",
    )
    return None


def check_test_manifest():
    _, packages = manifest_packages("test/lake-manifest.json")
    names = package_names(packages)
    allowed = {"leanin", "leanin-otel", "leanin-core", "leanin-otel-api"}
    require(
        set(names) == allowed and len(names) == len(allowed),
        f"test manifest packages are {sorted(names)}; expected exactly {sorted(allowed)}",
    )
    hits = forbidden_manifest_hits(packages)
    require(
        not hits,
        f"test manifest contains forbidden transport/OTLP entries: {'; '.join(hits)}",
    )
    by_name = {unquote_name(str(package.get("name", ""))): package for package in packages}
    leanin = by_name["leanin"]
    require(
        leanin.get("type") == "git"
        and leanin.get("url") == LEANIN_URL
        and leanin.get("rev") == LEANIN_REV
        and leanin.get("inputRev") == LEANIN_REV
        and leanin.get("inherited") is False,
        f"test manifest leanin pin does not match test lakefile: {leanin}",
    )
    package_entry = by_name["leanin-otel"]
    require(
        package_entry.get("type") == "path"
        and package_entry.get("dir") == ".."
        and package_entry.get("inherited") is False,
        f"test manifest leanin-otel entry is {package_entry}",
    )
    core = by_name["leanin-core"]
    require(
        core.get("type") == "path"
        and core.get("dir") == ".lake/packages/leanin/leanin-core"
        and core.get("inherited") is True,
        f"test manifest leanin-core entry is {core}",
    )
    api = by_name["leanin-otel-api"]
    require(
        api.get("type") == "path"
        and api.get("dir") == "../packages/api"
        and api.get("inherited") is True,
        f"test manifest leanin-otel-api entry is {api}",
    )
    return None


def check_root_otlp_sources_absent():
    forbidden_paths = [
        "Otel/Export/OtlpHttp.lean",
        "Otel/Export/OtlpHttpBackend.lean",
        "Otel/Export/Http.lean",
        "Otel/Export/Http",
        "Otel/Export/Transport.lean",
        "Otel/Otlp/Protobuf.lean",
    ]
    present = [relative for relative in forbidden_paths if path_exists(relative)]
    require(
        not present,
        f"root checkout still contains transport/OTLP sources: {', '.join(present)}",
    )
    return None


def check_root_otlp_json_module():
    relative = "Otel/Otlp.lean"
    require(path_exists(relative), f"{relative} is absent")
    imports = lean_imports(read_text(relative))
    require(
        "Otel.Otlp.Protobuf" not in imports,
        f"{relative} imports Otel.Otlp.Protobuf",
    )
    return None


def check_api_package_closure():
    require(
        package_name("packages/api/lakefile.lean") == "leanin-otel-api",
        "packages/api/lakefile.lean package name is not leanin-otel-api",
    )
    requirements = parse_requirements("packages/api/lakefile.lean")
    names = [requirement["name"] for requirement in requirements]
    require(
        names == ["leanin"],
        f"packages/api/lakefile.lean requires {names}; expected only leanin",
    )
    leanin = require_by_name(requirements, "leanin")
    require(
        leanin.get("kind") == "git"
        and leanin.get("url") == LEANIN_URL
        and leanin.get("rev") == LEANIN_REV,
        f"packages/api leanin requirement is {leanin}",
    )
    _, packages = manifest_packages("packages/api/lake-manifest.json")
    manifest_names = package_names(packages)
    allowed = {"leanin", "leanin-core"}
    require(
        set(manifest_names) == allowed,
        f"packages/api manifest packages are {sorted(manifest_names)}; expected {sorted(allowed)}",
    )
    hits = forbidden_manifest_hits(packages)
    require(
        not hits,
        f"packages/api manifest contains HTTP/TLS/exporter entries: {'; '.join(hits)}",
    )
    return None


def main():
    controls = [
        ("control path detector positive control", check_path_control),
        ("control path detector synthetic sentinel absent", check_path_sentinel_control),
        ("control require parser positive control", check_require_control),
        ("control require detector synthetic sentinel absent", check_require_sentinel_control),
        ("control manifest parser positive control", check_manifest_control),
        ("control manifest detector synthetic sentinel absent", check_manifest_sentinel_control),
    ]
    relations = [
        ("root lakefile.lean requires only API path and pinned leanin", check_root_lakefile_requires),
        ("root lake-manifest.json names only leanin, API path and inherited core", check_root_manifest),
        ("test/lakefile.toml requires only root path and pinned leanin", check_test_lakefile_requires),
        ("test/lakefile.toml declares no OpenSSL link args", check_test_lakefile_link_args),
        ("test/lake-manifest.json names only leanin, root, inherited core and API", check_test_manifest),
        ("root Otel/Export transport and OTLP protobuf sources absent", check_root_otlp_sources_absent),
        ("root Otel/Otlp.lean remains without Protobuf import", check_root_otlp_json_module),
        ("packages/api requires only LeanIn and has no HTTP/TLS/exporter manifest entries",
         check_api_package_closure),
    ]
    failures = 0
    for name, action in controls + relations:
        if not check(name, action):
            failures += 1
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
