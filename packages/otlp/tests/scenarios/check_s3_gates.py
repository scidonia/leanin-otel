#!/usr/bin/env python3
"""Verify the root and optional package build/test gates independently.

Checks the required layout prerequisites, then runs the documented root, api, consumer,
journald and packages/otlp gate commands with explicit working directories and parses their
exit status, status lines and suite rows. Reads and executes the repository's own gate
commands; performs no edits and uses no network beyond loopback fixtures.
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[4]

SENTINEL_PATH = "packages/__s3_gates_sentinel_absent__"

LAYOUT_PRESENT = [
    "lakefile.lean",
    "test/lakefile.toml",
    "test/api-consumer/lakefile.toml",
    "packages/api/lakefile.lean",
    "packages/journald/tests/check_isolation.py",
    "packages/otlp/lakefile.lean",
    "packages/otlp/lean-toolchain",
    "packages/otlp/lake-manifest.json",
]

LAYOUT_ABSENT = [
    "packages/grpc",
]

CONTROL_PATHS = [
    "lakefile.lean",
    "test/lakefile.toml",
    "packages/api/lakefile.lean",
    "packages/journald/tests/check_isolation.py",
    "packages/journald/lakefile.lean",
]

REQUIRED_OTLP_PASS_LINES = [
    "PASS SMOKE-ECHO",
    "PASS SMOKE-EMPTY",
    "PASS CONFIG1",
    "PASS EXPORT1",
    "PASS BACKEND1",
    "PASS ERROR1",
    "PASS DEADLINE1",
    "PASS CANCEL1",
    "PASS EMPTY1",
    "PASS TLS1",
]

REQUIRED_OTLP_SUITES = [
    "otlphttp",
    "collector",
    "e2e",
    "backend",
    "install",
    "console",
    "protobuf",
]

SUITE_OK_RE = re.compile(r"^suite ([A-Za-z0-9_.-]+): ok \((\d+) checks\)$")

COMMAND_TIMEOUT_SECONDS = 900

failures: list[str] = []


def emit_pass(message: str) -> None:
    print(f"PASS {message}", flush=True)


def emit_fail(message: str) -> None:
    failures.append(message)
    print(f"FAIL {message}", flush=True)


def path_exists(rel: str) -> bool:
    return (ROOT / rel).exists()


def split_lines(output: str) -> list[str]:
    return output.splitlines()


def has_fail_line(lines: list[str]) -> bool:
    return any(line.startswith("FAIL ") for line in lines)


def ends_with_all_suites_ok(lines: list[str]) -> bool:
    non_empty = [line.strip() for line in lines if line.strip()]
    return bool(non_empty) and non_empty[-1] == "ALL SUITES OK"


def parse_suite_rows(lines: list[str]) -> dict[str, int]:
    rows: dict[str, int] = {}
    for line in lines:
        match = SUITE_OK_RE.match(line.strip())
        if match:
            rows[match.group(1)] = int(match.group(2))
    return rows


def has_exact_line(lines: list[str], text: str) -> bool:
    return any(line.strip() == text for line in lines)


def tail_text(output: str, limit: int = 20) -> str:
    lines = [line for line in split_lines(output) if line.strip()]
    tail = lines[-limit:]
    rendered = " | ".join(line.strip() for line in tail)
    if len(rendered) > 1200:
        rendered = rendered[-1200:]
    return rendered


def check_detector_controls() -> None:
    missing_controls = [rel for rel in CONTROL_PATHS if not path_exists(rel)]
    if missing_controls:
        emit_fail(
            "path detector positive control missing existing files: "
            + ", ".join(missing_controls)
        )
    else:
        emit_pass(
            "path detector positive control found existing "
            + ", ".join(CONTROL_PATHS)
        )

    if path_exists(SENTINEL_PATH):
        emit_fail(f"path detector reports synthetic sentinel {SENTINEL_PATH} present")
    else:
        emit_pass(f"path detector reports synthetic sentinel {SENTINEL_PATH} absent")

    # Same output-line and suite-row detectors used for the gate results.
    control_lines = [
        "PASS SMOKE-ECHO",
        "PASS PINS1",
        "suite control: ok (3 checks)",
        "ALL SUITES OK",
    ]
    if not (
        has_exact_line(control_lines, "PASS SMOKE-ECHO")
        and has_exact_line(control_lines, "PASS PINS1")
        and parse_suite_rows(control_lines).get("control") == 3
        and ends_with_all_suites_ok(control_lines)
        and not has_fail_line(control_lines)
    ):
        emit_fail("process result parser positive control did not parse control lines")
    else:
        emit_pass("process result parser positive control parses PASS, suite and ALL SUITES OK lines")

    negative_lines = ["FAIL SMOKE-ECHO: failure"]
    if not has_fail_line(negative_lines):
        emit_fail("process result parser negative control did not flag a FAIL line")
    else:
        emit_pass("process result parser negative control flags FAIL lines")


def check_layout_prerequisites() -> bool:
    ok = True
    for rel in LAYOUT_PRESENT:
        if path_exists(rel):
            emit_pass(f"layout prerequisite exists: {rel}")
        else:
            emit_fail(f"layout prerequisite exists: {rel}: path absent")
            ok = False
    for rel in LAYOUT_ABSENT:
        if path_exists(rel):
            emit_fail(f"layout prerequisite absent: {rel}: path present")
            ok = False
        else:
            emit_pass(f"layout prerequisite absent: {rel}")
    return ok


def run_command(label: str, cwd_rel: str, argv: list[str]) -> tuple[bool, int | None, str]:
    cwd = ROOT / cwd_rel if cwd_rel else ROOT
    try:
        completed = subprocess.run(
            argv,
            cwd=str(cwd),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=COMMAND_TIMEOUT_SECONDS,
            check=False,
        )
        return True, completed.returncode, completed.stdout
    except subprocess.TimeoutExpired as exc:
        output = exc.stdout or ""
        if isinstance(output, bytes):
            output = output.decode("utf-8", errors="replace")
        return False, None, output
    except OSError as exc:
        return False, None, f"OSError: {exc}"


def validate_generic(output: str) -> list[str]:
    lines = split_lines(output)
    problems: list[str] = []
    if has_fail_line(lines):
        problems.append("output contains a line starting with 'FAIL '")
    return problems


def validate_root_test(output: str) -> list[str]:
    lines = split_lines(output)
    problems = validate_generic(output)
    if not ends_with_all_suites_ok(lines):
        problems.append("output does not end with 'ALL SUITES OK'")
    return problems


def validate_otlp_test(output: str) -> list[str]:
    lines = split_lines(output)
    problems = validate_generic(output)
    for expected_line in REQUIRED_OTLP_PASS_LINES:
        if not has_exact_line(lines, expected_line):
            problems.append(f"missing required line '{expected_line}'")
    if not ends_with_all_suites_ok(lines):
        problems.append("output does not end with 'ALL SUITES OK'")
    suites = parse_suite_rows(lines)
    for suite in REQUIRED_OTLP_SUITES:
        count = suites.get(suite)
        if count is None:
            problems.append(f"missing parsed suite row for '{suite}'")
        elif count <= 0:
            problems.append(f"suite '{suite}' parsed with non-positive check count {count}")
    return problems


def validate_journald_isolation(output: str) -> list[str]:
    lines = split_lines(output)
    problems = validate_generic(output)
    if not has_exact_line(lines, "PASS ISOLATION1"):
        problems.append("missing required line 'PASS ISOLATION1'")
    return problems


def validate_pin_check(output: str, require_pins1: bool) -> list[str]:
    lines = split_lines(output)
    problems = validate_generic(output)
    if require_pins1 and not has_exact_line(lines, "PASS PINS1"):
        problems.append("missing required line 'PASS PINS1'")
    return problems


def gate_specs() -> list[tuple[str, str, list[str], object]]:
    return [
        ("root lake build", "", ["nix", "develop", "-c", "lake", "build"], validate_generic),
        ("root lake test", "", ["nix", "develop", "-c", "lake", "test"], validate_root_test),
        (
            "packages/otlp lake build",
            "packages/otlp",
            ["nix", "develop", "../..", "-c", "lake", "build"],
            validate_generic,
        ),
        (
            "packages/otlp lake test",
            "packages/otlp",
            ["nix", "develop", "../..", "-c", "lake", "test"],
            validate_otlp_test,
        ),
        (
            "packages/api lake build",
            "packages/api",
            ["nix", "develop", "../..", "-c", "lake", "build"],
            validate_generic,
        ),
        (
            "test/api-consumer lake build",
            "test/api-consumer",
            ["nix", "develop", "../..", "-c", "lake", "build"],
            validate_generic,
        ),
        (
            "packages/journald lake build",
            "packages/journald",
            ["nix", "develop", "../..", "-c", "lake", "build"],
            validate_generic,
        ),
        (
            "packages/journald lake test",
            "packages/journald",
            ["nix", "develop", "../..", "-c", "lake", "test"],
            validate_generic,
        ),
        (
            "packages/journald check_isolation.py",
            "packages/journald",
            ["nix", "develop", "../..", "-c", "python3", "tests/check_isolation.py"],
            validate_journald_isolation,
        ),
        (
            "tests/http/check_pins.py",
            "",
            ["nix", "develop", "-c", "python3", "tests/http/check_pins.py"],
            lambda output: validate_pin_check(output, False),
        ),
        (
            "tests/http/check_transport_structure.py",
            "",
            ["nix", "develop", "-c", "python3", "tests/http/check_transport_structure.py"],
            lambda output: validate_pin_check(output, False),
        ),
        (
            "packages/otlp/tests/check_pins.py",
            "",
            ["nix", "develop", "-c", "python3", "packages/otlp/tests/check_pins.py"],
            lambda output: validate_pin_check(output, True),
        ),
    ]


def main() -> int:
    global ROOT
    args = sys.argv[1:]
    if args:
        if len(args) == 2 and args[0] == "--root":
            ROOT = Path(args[1]).resolve()
        else:
            print("usage: check_s3_gates.py [--root <repository root>]", flush=True)
            return 2

    check_detector_controls()
    if not check_layout_prerequisites():
        print(
            "FAIL layout prerequisites: gate commands not run because required layout is absent",
            flush=True,
        )
        return 1

    for label, cwd_rel, argv, validator in gate_specs():
        started, returncode, output = run_command(label, cwd_rel, argv)
        if not started:
            emit_fail(f"{label}: exit={returncode} detail={tail_text(output)}")
            continue
        problems = validator(output)
        if returncode != 0:
            problems.insert(0, f"exit={returncode}")
        if problems:
            detail = "; ".join(problems)
            emit_fail(
                f"{label}: exit={returncode} detail={detail}; tail={tail_text(output)}"
            )
        else:
            emit_pass(f"{label}: exit=0")

    return 0 if not failures else 1


if __name__ == "__main__":
    sys.exit(main())
