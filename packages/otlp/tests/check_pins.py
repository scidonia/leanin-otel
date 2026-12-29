#!/usr/bin/env python3
"""Verify packages/otlp provenance pins in lake-manifest.json and README.md."""

import json
import os
import re
import sys

ROOT = os.path.dirname(
    os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
)
MANIFEST = os.path.join(ROOT, "packages", "otlp", "lake-manifest.json")
README = os.path.join(ROOT, "packages", "otlp", "README.md")
PACKAGE_ROOT = os.path.join(ROOT, "packages", "otlp")
PACKAGE_TOOLCHAIN = os.path.join(PACKAGE_ROOT, "lean-toolchain")
ROOT_TOOLCHAIN = os.path.join(ROOT, "lean-toolchain")
EXPECTED_TOOLCHAIN = "leanprover/lean4:v4.35.0"

EXPECTED_TOP_NAME = "«leanin-otel-otlp»"

EXPECTED_DIRECT = {
    "«leanin-grpc»": ("v0.2.1", "9e0ff3af072a168b3a8003281e93884e581eb06c"),
    "http": ("v0.34.3", "e51a749c06958cfa45f1b640d670bad9dcec1b6e"),
    "«transport-leanin»": ("v0.34.3", "e51a749c06958cfa45f1b640d670bad9dcec1b6e"),
    "«transport-std»": ("v0.34.3", "e51a749c06958cfa45f1b640d670bad9dcec1b6e"),
    "leanin": ("v0.36.0", "02b5feb520ee03e2a33eef7cb38591c84be6e70a"),
    "sc_tls": ("v0.9.0", "d6496a88f9a08288b9fb418a40144095175deb86"),
    "protobuf": ("v0.4.0", "406da521c0ebb47207be28e3d9ef738de95a4dd3"),
}

EXPECTED_INHERITED_BINARY_REV = "c1adb7380ea3a538cd800bc5974a1fa05d8b488e"

EXPECTED_DIRECT_TRANSPORT_STD = {
    "type": "git",
    "url": "https://github.com/scidonia/sc-http-lean.git",
    "subDir": "packages/transport-std",
    "inherited": False,
    "inputRev": "v0.34.3",
    "rev": "e51a749c06958cfa45f1b640d670bad9dcec1b6e",
}

EXPECTED_README = {
    "leanin-grpc": ("«leanin-grpc»", "v0.2.1", "9e0ff3af072a168b3a8003281e93884e581eb06c"),
    "sc-http-lean (http)": ("http", "v0.34.3", "e51a749c06958cfa45f1b640d670bad9dcec1b6e"),
    "transport-leanin (subpackage of sc-http-lean)": (
        "«transport-leanin»",
        "v0.34.3",
        "e51a749c06958cfa45f1b640d670bad9dcec1b6e",
    ),
    "transport-std (subpackage of sc-http-lean)": (
        "«transport-std»",
        "v0.34.3",
        "e51a749c06958cfa45f1b640d670bad9dcec1b6e",
    ),
    "LeanIn (leanin)": ("leanin", "v0.36.0", "02b5feb520ee03e2a33eef7cb38591c84be6e70a"),
    "sc_tls": ("sc_tls", "v0.9.0", "d6496a88f9a08288b9fb418a40144095175deb86"),
    "protobuf (Lean-zh/protobuf)": (
        "protobuf",
        "v0.4.0",
        "406da521c0ebb47207be28e3d9ef738de95a4dd3",
    ),
    "binary (Lean-zh/binary, transitive)": (
        "binary",
        "pinned revision",
        EXPECTED_INHERITED_BINARY_REV,
    ),
}

TAG_RE = re.compile(r"^v[0-9]+\.[0-9]+\.[0-9]+$")

failures = []


def fail(message):
    failures.append(message)


def strip_code(cell):
    text = cell.strip()
    if text.startswith("`") and text.endswith("`") and len(text) >= 2:
        text = text[1:-1]
    return text.strip()


def normalize_label(cell):
    return " ".join(cell.replace("`", "").split())


def check_manifest():
    with open(MANIFEST, "r", encoding="utf-8") as handle:
        manifest = json.load(handle)

    if manifest.get("name") != EXPECTED_TOP_NAME:
        fail(
            "manifest top-level name: expected %r, got %r"
            % (EXPECTED_TOP_NAME, manifest.get("name"))
        )

    packages = manifest.get("packages")
    if not isinstance(packages, list):
        fail("manifest packages: expected a list")
        return {}

    by_name = {}
    for entry in packages:
        if isinstance(entry, dict) and isinstance(entry.get("name"), str):
            by_name[entry["name"]] = entry

    direct = {}
    for entry in packages:
        if not isinstance(entry, dict):
            continue
        if entry.get("type") == "git" and entry.get("inherited") is False:
            direct[entry.get("name")] = entry

    expected_names = set(EXPECTED_DIRECT)
    actual_names = set(direct)
    for name in sorted(expected_names - actual_names):
        fail("manifest direct git requirement missing: %s" % name)
    for name in sorted(actual_names - expected_names):
        fail("manifest unexpected direct git requirement: %s" % name)

    for name, (expected_input, expected_rev) in EXPECTED_DIRECT.items():
        entry = direct.get(name)
        if entry is None:
            continue
        input_rev = entry.get("inputRev")
        rev = entry.get("rev")
        if not isinstance(input_rev, str) or not input_rev:
            fail("manifest %s inputRev: expected non-empty released tag, got %r" % (name, input_rev))
        elif not TAG_RE.match(input_rev):
            fail("manifest %s inputRev: expected released tag, got %r" % (name, input_rev))
        if input_rev != expected_input:
            fail(
                "manifest %s inputRev: expected %r, got %r"
                % (name, expected_input, input_rev)
            )
        if rev != expected_rev:
            fail("manifest %s rev: expected %r, got %r" % (name, expected_rev, rev))

    grpc_entry = by_name.get("«leanin-grpc»")
    if grpc_entry is None:
        fail("manifest entry «leanin-grpc» missing")
    else:
        expected = {
            "type": "git",
            "inherited": False,
            "inputRev": "v0.2.1",
            "rev": "9e0ff3af072a168b3a8003281e93884e581eb06c",
        }
        for field, value in expected.items():
            if grpc_entry.get(field) != value:
                fail(
                    "manifest «leanin-grpc» %s: expected %r, got %r"
                    % (field, value, grpc_entry.get(field))
                )

    binary = by_name.get("binary")
    if binary is None:
        fail("manifest inherited binary entry missing")
    else:
        if binary.get("inherited") is not True:
            fail(
                "manifest binary inherited: expected True, got %r"
                % (binary.get("inherited"),)
            )
        if binary.get("inputRev") is not None:
            fail(
                "manifest binary inputRev: expected None, got %r"
                % (binary.get("inputRev"),)
            )
        if binary.get("rev") != EXPECTED_INHERITED_BINARY_REV:
            fail(
                "manifest binary rev: expected %r, got %r"
                % (EXPECTED_INHERITED_BINARY_REV, binary.get("rev"))
            )

    transport_std = by_name.get("«transport-std»")
    if transport_std is None:
        fail("manifest «transport-std» entry missing")
    else:
        for field, value in EXPECTED_DIRECT_TRANSPORT_STD.items():
            if transport_std.get(field) != value:
                fail(
                    "manifest «transport-std» %s: expected %r, got %r"
                    % (field, value, transport_std.get(field))
                )

    return by_name


def parse_readme_table(text):
    rows = []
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


def check_readme(manifest_by_name):
    if not os.path.exists(README):
        fail("packages/otlp/README.md missing")
        return
    with open(README, "r", encoding="utf-8") as handle:
        text = handle.read()

    rows = parse_readme_table(text)
    by_first = {}
    for cells in rows:
        if len(cells) >= 3:
            first = normalize_label(cells[0])
            if first in by_first:
                fail("README duplicate pin row for %r" % first)
            by_first[first] = cells

    for label, (manifest_name, expected_tag, expected_commit) in EXPECTED_README.items():
        lookup = normalize_label(label)
        cells = by_first.get(lookup)
        if cells is None:
            fail("README pin row missing for %r" % lookup)
            continue
        tag_cell = strip_code(cells[1])
        commit_cell = strip_code(cells[2])
        if tag_cell != expected_tag:
            fail(
                "README row %r tag cell: expected %r, got %r"
                % (lookup, expected_tag, tag_cell)
            )
        if commit_cell != expected_commit:
            fail(
                "README row %r commit cell: expected %r, got %r"
                % (lookup, expected_commit, commit_cell)
            )
        entry = manifest_by_name.get(manifest_name)
        if entry is None:
            fail(
                "README row %r binds manifest entry %r, which is missing"
                % (lookup, manifest_name)
            )
            continue
        manifest_rev = entry.get("rev")
        if commit_cell != manifest_rev:
            fail(
                "README row %r commit cell %r disagrees with manifest %s rev %r"
                % (lookup, commit_cell, manifest_name, manifest_rev)
            )
        if manifest_name != "binary":
            manifest_input = entry.get("inputRev")
            if tag_cell != manifest_input:
                fail(
                    "README row %r tag cell %r disagrees with manifest %s inputRev %r"
                    % (lookup, tag_cell, manifest_name, manifest_input)
                )


def sanitize(message):
    return str(message).replace(ROOT, "<repo>")


def is_grpc_config_path(rel_path):
    normalized = rel_path.replace(os.sep, "/")
    return normalized.endswith("Otel/Grpc/Config.lean")


def check_absence():
    grpc_dir = os.path.join(ROOT, "packages", "grpc")
    if os.path.exists(grpc_dir):
        fail("packages/grpc is still present")
    if not os.path.exists(os.path.join(PACKAGE_ROOT, "lakefile.lean")):
        fail("path detector control failed: packages/otlp/lakefile.lean is missing")
    client_path = os.path.join(PACKAGE_ROOT, "Otel", "Grpc", "Client.lean")
    if not os.path.exists(client_path):
        fail("path detector control failed: packages/otlp/Otel/Grpc/Client.lean is missing")
    sentinel = os.path.join(ROOT, "packages", "__pins_absence_sentinel__")
    if os.path.exists(sentinel):
        fail("path detector negative control failed: synthetic sentinel exists")
    if not is_grpc_config_path("packages/grpc/Otel/Grpc/Config.lean"):
        fail("path detector affirmative control failed to match Otel/Grpc/Config.lean")
    if is_grpc_config_path("packages/otlp/Otel/Grpc/Client.lean"):
        fail("path detector negative control matched Otel/Grpc/Client.lean")
    hits = []
    for current, dirnames, filenames in os.walk(ROOT):
        dirnames[:] = sorted(d for d in dirnames if d not in (".lake", ".git"))
        for filename in sorted(filenames):
            full = os.path.join(current, filename)
            rel = os.path.relpath(full, ROOT)
            if is_grpc_config_path(rel):
                hits.append(rel.replace(os.sep, "/"))
    if hits:
        fail("duplicate Otel/Grpc/Config.lean present: %s" % ", ".join(hits))


def check_toolchain():
    try:
        with open(PACKAGE_TOOLCHAIN, "r", encoding="utf-8") as handle:
            package_toolchain = handle.read().strip()
        with open(ROOT_TOOLCHAIN, "r", encoding="utf-8") as handle:
            root_toolchain = handle.read().strip()
    except OSError as error:
        fail("toolchain files are readable: %s" % sanitize(error))
        return
    if package_toolchain != EXPECTED_TOOLCHAIN:
        fail(
            "packages/otlp/lean-toolchain: expected %r, got %r"
            % (EXPECTED_TOOLCHAIN, package_toolchain)
        )
    if root_toolchain != EXPECTED_TOOLCHAIN:
        fail(
            "root lean-toolchain: expected %r, got %r"
            % (EXPECTED_TOOLCHAIN, root_toolchain)
        )


def main():
    try:
        manifest_by_name = check_manifest()
        check_readme(manifest_by_name)
        check_absence()
        check_toolchain()
    except (OSError, ValueError) as error:
        print("FAIL PINS1: %s" % sanitize(error))
        return 1
    if failures:
        for message in failures:
            print("FAIL PINS1: %s" % sanitize(message))
        return 1
    print("PASS PINS1")
    return 0


if __name__ == "__main__":
    sys.exit(main())
