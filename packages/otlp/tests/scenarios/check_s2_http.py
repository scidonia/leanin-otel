#!/usr/bin/env python3
"""Package ownership and migrated loopback suite verifier for S2 HTTP/TLS extraction.

Reads the repository tree with the Python standard library, checks the extracted package layout
and, only when the layout relations hold, runs the package `otlp-suite` executable once from
`packages/otlp` and validates its exit status and structured suite rows. Exits 0 only when every
relation holds.
"""

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[4]

SENTINEL_PATH = "packages/__s2_http_sentinel_absent__"
SENTINEL_SOURCE = "Otel.Export.__S2HttpSentinelAbsent__"
IMPORT_RE = re.compile(r"^\s*(?:public\s+)?import\s+([A-Za-z0-9_.]+)")
SUITE_OK_RE = re.compile(r"^suite ([A-Za-z0-9_.-]+): ok \((\d+) checks\)$")
SUITE_FAIL_RE = re.compile(r"^suite .*: FAIL\b")

PACKAGE_MODULES = [
    "packages/otlp/Otel/Export/OtlpHttp.lean",
    "packages/otlp/Otel/Export/OtlpHttpBackend.lean",
    "packages/otlp/Otel/Export/Http.lean",
    "packages/otlp/Otel/Export/Http/Types.lean",
    "packages/otlp/Otel/Export/Http/TransportStd.lean",
    "packages/otlp/Otel/Export/Transport.lean",
    "packages/otlp/Otel/Otlp/Protobuf.lean",
]
ROOT_ABSENT = [
    "Otel/Export/OtlpHttp.lean",
    "Otel/Export/OtlpHttpBackend.lean",
    "Otel/Export/Http.lean",
    "Otel/Export/Http",
    "Otel/Export/Transport.lean",
    "Otel/Otlp/Protobuf.lean",
]
LAKEFILE_ROOTS = [
    "Otel.Export.OtlpHttp",
    "Otel.Export.OtlpHttpBackend",
    "Otel.Export.Http",
    "Otel.Export.Http.Types",
    "Otel.Export.Http.TransportStd",
    "Otel.Export.Transport",
    "Otel.Otlp.Protobuf",
]
EXPECTED_SUITES = [
    "otlphttp",
    "collector",
    "e2e",
    "backend",
    "install",
    "console",
    "protobuf",
]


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
        match = IMPORT_RE.match(line)
        if match:
            imports.append(match.group(1))
    return imports


# --- Detector controls ---


def check_path_control():
    require(path_exists("Otel/Config.lean"), "positive control did not find Otel/Config.lean")
    s2_backends = "packages/otlp/Otel/Otlp/Backends.lean"
    if path_exists(s2_backends):
        found = f"Otel/Config.lean and {s2_backends}"
    else:
        require(
            path_exists("lakefile.lean"),
            "positive control did not find root lakefile.lean",
        )
        found = "Otel/Config.lean and lakefile.lean"
    require(path_exists("lakefile.lean"), "positive control did not find lakefile.lean")
    return f"path detector positive control found {found}"


def check_path_sentinel_control():
    require(
        not path_exists(SENTINEL_PATH),
        f"synthetic sentinel {SENTINEL_PATH} was unexpectedly reported present",
    )
    return f"path detector reports synthetic sentinel {SENTINEL_PATH} absent"


def source_control_file():
    candidates = [
        "packages/otlp/Otel/Export/OtlpHttp.lean",
        "Otel/Export/OtlpHttp.lean",
    ]
    for relative in candidates:
        if path_exists(relative):
            text = read_text(relative)
            require(
                "Otel.Export.OtlpHttp" in text,
                f"positive control source detector did not find Otel.Export.OtlpHttp in {relative}",
            )
            return relative, text
    raise CheckFailure("positive control source detector found no HTTP exporter source file")


def check_source_control():
    relative, _text = source_control_file()
    return f"source detector positive control found Otel.Export.OtlpHttp in {relative}"


def check_source_sentinel_control():
    relative, text = source_control_file()
    require(
        SENTINEL_SOURCE not in text,
        f"synthetic source sentinel {SENTINEL_SOURCE} was unexpectedly reported present in {relative}",
    )
    return f"source detector reports synthetic sentinel {SENTINEL_SOURCE} absent"


# --- Layout relations ---


def check_package_modules_present():
    missing = [
        relative
        for relative in PACKAGE_MODULES
        if not (ROOT / relative).is_file()
    ]
    require(
        not missing,
        f"missing package HTTP/OTLP modules: {', '.join(missing)}",
    )
    return None


def check_root_counterparts_absent():
    present = [relative for relative in ROOT_ABSENT if path_exists(relative)]
    require(
        not present,
        f"root checkout still contains HTTP/OTLP counterparts: {', '.join(present)}",
    )
    return None


def check_root_otlp_module():
    relative = "Otel/Otlp.lean"
    require((ROOT / relative).is_file(), f"{relative} is absent")
    imports = lean_imports(read_text(relative))
    require(
        "Otel.Otlp.Protobuf" not in imports,
        f"{relative} imports Otel.Otlp.Protobuf",
    )
    return None


def check_migrated_package_suite():
    relative = "packages/otlp/tests/OtelTest/OtlpHttp.lean"
    require((ROOT / relative).is_file(), f"{relative} is absent")
    text = read_text(relative)
    imports = lean_imports(text)
    require(
        "Otel.Export.OtlpHttp" in imports and "Otel.Export.OtlpHttpBackend" in imports,
        f"{relative} does not import both Otel.Export.OtlpHttp and Otel.Export.OtlpHttpBackend; saw {imports}",
    )
    require(
        re.search(r'"tests"\s*/\s*"http"\s*/\s*"tls_collector\.py"', text) is not None,
        f"{relative} does not construct the tests/http/tls_collector.py fixture path",
    )
    require(
        re.search(r'"tests"\s*/\s*"http"\s*/\s*"certs"', text) is not None,
        f"{relative} does not construct the tests/http/certs fixture path",
    )
    require(
        re.search(r'\(\s*"OTEL_EXPORTER_OTLP_CERTIFICATE"\s*,', text) is not None,
        f"{relative} has no OTEL_EXPORTER_OTLP_CERTIFICATE environment entry",
    )
    return None


def check_root_test_suite_absent():
    relative = "test/OtelTest/OtlpHttp.lean"
    require(
        not path_exists(relative),
        f"root test suite file {relative} is still present",
    )
    return None


def check_package_lakefile_roots():
    relative = "packages/otlp/lakefile.lean"
    require((ROOT / relative).is_file(), f"{relative} is absent")
    text = read_text(relative)
    missing = []
    for name in LAKEFILE_ROOTS:
        pattern = r"\.one\s+`" + re.escape(name) + r"(?![A-Za-z0-9_.])"
        if not re.search(pattern, text):
            missing.append(name)
    require(
        not missing,
        f"{relative} does not declare library roots: {', '.join(missing)}",
    )
    return None


# --- Suite process relation ---


def invoke_suite():
    try:
        completed = subprocess.run(
            ["nix", "develop", "../..", "-c", "lake", "exe", "otlp-suite"],
            cwd=str(ROOT / "packages/otlp"),
            capture_output=True,
            text=True,
            timeout=300,
        )
        return {
            "ok": True,
            "code": completed.returncode,
            "stdout": completed.stdout,
            "stderr": completed.stderr,
        }
    except Exception as exc:  # noqa: BLE001 - report launch failure as failed process row
        return {"ok": False, "error": str(exc)}


def check_process_exit(result):
    require(
        result.get("ok"),
        f"otlp-suite invocation failed to start: {result.get('error')}",
    )
    code = result["code"]
    if code != 0:
        output = (result.get("stdout") or "")[-2000:]
        errors = (result.get("stderr") or "")[-2000:]
        raise CheckFailure(
            f"otlp-suite exited {code}; stdout tail:\n{output}\nstderr tail:\n{errors}"
        )
    return "otlp-suite exited 0"


def check_process_status_line(result):
    require(result.get("ok"), f"otlp-suite did not start: {result.get('error')}")
    lines = [line.strip() for line in (result.get("stdout") or "").splitlines() if line.strip()]
    require(bool(lines), "otlp-suite produced no output status line")
    require(
        lines[-1] == "ALL SUITES OK",
        f"otlp-suite final status line was {lines[-1]!r}, expected 'ALL SUITES OK'",
    )
    return "otlp-suite final status line is ALL SUITES OK"


def check_process_no_fail_lines(result):
    require(result.get("ok"), f"otlp-suite did not start: {result.get('error')}")
    fail_lines = [
        line
        for line in (result.get("stdout") or "").splitlines()
        if line.startswith("FAIL ")
    ]
    require(
        not fail_lines,
        f"otlp-suite stdout printed FAIL lines: {fail_lines[:5]}",
    )
    return "otlp-suite printed no line starting with FAIL"


def check_process_suite_rows(result):
    require(result.get("ok"), f"otlp-suite did not start: {result.get('error')}")
    lines = (result.get("stdout") or "").splitlines()
    fail_rows = [line for line in lines if SUITE_FAIL_RE.match(line)]
    require(not fail_rows, f"otlp-suite printed FAIL suite rows: {fail_rows[:5]}")
    parsed = {}
    for line in lines:
        match = SUITE_OK_RE.match(line.strip())
        if match:
            name = match.group(1)
            count = int(match.group(2))
            parsed.setdefault(name, []).append(count)
    missing = []
    zero = []
    duplicates = []
    for name in EXPECTED_SUITES:
        if name not in parsed:
            missing.append(name)
            continue
        if len(parsed[name]) != 1:
            duplicates.append(name)
        if any(count <= 0 for count in parsed[name]):
            zero.append(name)
    require(not missing, f"missing ok suite rows: {', '.join(missing)}")
    require(not duplicates, f"duplicate suite rows: {', '.join(duplicates)}")
    require(not zero, f"suite rows with zero checks: {', '.join(zero)}")
    rendered = [f"suite {name}: ok ({parsed[name][0]} checks)" for name in EXPECTED_SUITES]
    return "; ".join(rendered)


def main():
    layout_rows = [
        ("control path detector positive control", check_path_control),
        ("control path detector synthetic sentinel absent", check_path_sentinel_control),
        ("control source detector positive control", check_source_control),
        ("control source detector synthetic sentinel absent", check_source_sentinel_control),
        ("package HTTP/OTLP modules present", check_package_modules_present),
        ("root HTTP/OTLP counterparts absent", check_root_counterparts_absent),
        ("root Otel/Otlp.lean present without Protobuf import", check_root_otlp_module),
        ("package migrated OtlpHttp suite imports and TLS fixture coverage",
         check_migrated_package_suite),
        ("root OtelTest/OtlpHttp.lean absent", check_root_test_suite_absent),
        ("package lakefile declares migrated HTTP/OTLP library roots",
         check_package_lakefile_roots),
    ]
    failures = 0
    for name, action in layout_rows:
        if not check(name, action):
            failures += 1
    if failures:
        print("FAIL process otlp-suite invocation: skipped because layout relations failed")
        return 1

    result = invoke_suite()
    process_rows = [
        ("process otlp-suite exit status", lambda: check_process_exit(result)),
        ("process otlp-suite final status line", lambda: check_process_status_line(result)),
        ("process otlp-suite printed no FAIL lines",
         lambda: check_process_no_fail_lines(result)),
        ("process otlp-suite suite rows", lambda: check_process_suite_rows(result)),
    ]
    for name, action in process_rows:
        if not check(name, action):
            failures += 1
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
