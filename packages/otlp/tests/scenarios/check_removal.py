#!/usr/bin/env python3
"""Filesystem verifier for the removal of the standalone gRPC package and its duplicate config.

Reads files only using the Python standard library: no network, clock, randomness, build tool,
or subprocess. Resolves the repository root from this script's own location so the same bytes
can run against an isolated checkout copy.

Prints `PASS <description>` for each satisfied relation and `FAIL <description>: <observed
detail>` for each violated relation; exits 0 only when every relation holds.
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[4]

CLAUSE = re.compile(r"^\s*(?:public\s+)?import\s+([A-Za-z0-9_.]+)")
SENTINEL = "packages/__removal_sentinel_absent__"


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


def lean_imports(text):
    imports = []
    for line in text.splitlines():
        match = CLAUSE.match(line)
        if match:
            imports.append(match.group(1))
    return imports


def check_path_control():
    root_control = path_exists("lakefile.lean")
    markers = [
        "packages/otlp/Otel/Grpc/Client.lean",
        "packages/grpc/Otel/Grpc/Config.lean",
        "packages/grpc/lakefile.lean",
    ]
    found = [marker for marker in markers if path_exists(marker)]
    require(root_control, "positive control lakefile.lean was not found by the path detector")
    require(
        bool(found),
        "positive control found none of the expected package paths by the path detector",
    )
    return f"path detector positive control found lakefile.lean and {', '.join(found)}"


def check_sentinel_control():
    require(
        not path_exists(SENTINEL),
        f"synthetic sentinel {SENTINEL} was unexpectedly reported present",
    )
    return f"path detector reports synthetic sentinel {SENTINEL} absent"


def check_import_control():
    otlp_client = "packages/otlp/Otel/Grpc/Client.lean"
    if path_exists(otlp_client):
        imports = lean_imports(read_text(otlp_client))
        require(
            "Otel.Config" in imports,
            f"positive control import detector did not find `import Otel.Config` in {otlp_client}; saw {imports}",
        )
        return f"import detector positive control found `import Otel.Config` in {otlp_client}"
    base_candidates = [
        "packages/grpc/Otel/Grpc/Client.lean",
        "Otel/Export/Backend.lean",
    ]
    for candidate in base_candidates:
        if path_exists(candidate):
            imports = lean_imports(read_text(candidate))
            require(
                bool(imports),
                f"positive control import detector found no imports in {candidate}",
            )
            return f"import detector positive control found {len(imports)} imports in {candidate}"
    raise CheckFailure("positive control import detector found no existing base Lean file")


def check_grpc_package_absent():
    package_dir = ROOT / "packages/grpc"
    require(
        not package_dir.exists() and not package_dir.is_symlink(),
        "packages/grpc exists (directory or symlink present)",
    )
    return None


def check_config_file_absent():
    found = []
    for path in ROOT.rglob("Config.lean"):
        if ".git" in path.parts:
            continue
        if len(path.parts) >= 3 and path.parts[-3:] == ("Otel", "Grpc", "Config.lean"):
            found.append(str(path.relative_to(ROOT)))
    require(
        not found,
        f"found Otel/Grpc/Config.lean at {', '.join(sorted(found))}",
    )
    return None


def check_otlp_config_imports_absent():
    package_dir = ROOT / "packages/otlp"
    if not package_dir.exists():
        return None
    offending = []
    for path in package_dir.rglob("*.lean"):
        if ".lake" in path.parts:
            continue
        imports = lean_imports(path.read_text(encoding="utf-8", errors="replace"))
        if any(name == "Otel.Grpc.Config" or name.startswith("Otel.Grpc.Config.") for name in imports):
            offending.append(str(path.relative_to(ROOT)))
    require(
        not offending,
        f"files under packages/otlp import Otel.Grpc.Config: {', '.join(sorted(offending))}",
    )
    return None


def check_client_imports_shared_config():
    client = "packages/otlp/Otel/Grpc/Client.lean"
    require(path_exists(client), f"{client} is absent")
    imports = lean_imports(read_text(client))
    require(
        "Otel.Config" in imports,
        f"{client} does not import Otel.Config; saw {imports}",
    )
    return None


def check_exporters_have_no_local_parser():
    references = []
    for relative in [
        "packages/otlp/Otel/Grpc/Backend.lean",
        "packages/otlp/Otel/Grpc/Exporter.lean",
    ]:
        require(path_exists(relative), f"{relative} is absent")
        text = read_text(relative)
        if re.search(r"Otel\.Grpc\.Config|\bGrpc\.Config\b", text):
            references.append(relative)
    require(
        not references,
        f"files reference a package-local configuration parser module: {', '.join(references)}",
    )
    return None


def check_replacement_sources():
    missing = []
    for relative in [
        "packages/otlp/Otel/Grpc/Endpoint.lean",
        "packages/otlp/Otel/Grpc/Client.lean",
        "packages/otlp/Otel/Grpc/Exporter.lean",
        "packages/otlp/Otel/Grpc/Backend.lean",
    ]:
        if not path_exists(relative) or not (ROOT / relative).is_file():
            missing.append(relative)
        elif not read_text(relative).strip():
            missing.append(f"{relative} (empty)")
    require(not missing, f"missing replacement gRPC sources: {', '.join(missing)}")
    return None


def check_lakefile_declaration():
    lakefile = "packages/otlp/lakefile.lean"
    require(path_exists(lakefile), f"{lakefile} is absent")
    text = read_text(lakefile)
    require(
        "Otel.Grpc.Config" not in text,
        f"{lakefile} still declares Otel.Grpc.Config",
    )
    return None


def main():
    rows = [
        ("control path detector positive control", check_path_control),
        ("control path detector synthetic sentinel absent", check_sentinel_control),
        ("control import detector positive control", check_import_control),
        ("packages/grpc absent", check_grpc_package_absent),
        ("no Otel/Grpc/Config.lean file in checkout", check_config_file_absent),
        ("packages/otlp has no Otel.Grpc.Config imports", check_otlp_config_imports_absent),
        ("packages/otlp/Otel/Grpc/Client.lean imports Otel.Config", check_client_imports_shared_config),
        ("Backend.lean and Exporter.lean have no package-local config parser",
         check_exporters_have_no_local_parser),
        ("packages/otlp replacement gRPC sources present", check_replacement_sources),
        ("packages/otlp lakefile does not declare Otel.Grpc.Config", check_lakefile_declaration),
    ]
    failures = 0
    for name, action in rows:
        if not check(name, action):
            failures += 1
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
