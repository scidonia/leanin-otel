#!/usr/bin/env python3
"""Check root documentation for final package layout, protocol/TLS behavior, and OBS7 preservation."""

from __future__ import annotations

import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
OWNED_DOCS = ("README.md", "AGENTS.md", "docs/packages.md")
OBSERVER_TEST = "test/OtelTest/Observer.lean"

TLS_VARIABLES = (
    "OTEL_EXPORTER_OTLP_CLIENT_CERTIFICATE",
    "OTEL_EXPORTER_OTLP_TRACES_CLIENT_CERTIFICATE",
    "OTEL_EXPORTER_OTLP_LOGS_CLIENT_CERTIFICATE",
    "OTEL_EXPORTER_OTLP_METRICS_CLIENT_CERTIFICATE",
    "OTEL_EXPORTER_OTLP_CLIENT_KEY",
    "OTEL_EXPORTER_OTLP_TRACES_CLIENT_KEY",
    "OTEL_EXPORTER_OTLP_LOGS_CLIENT_KEY",
    "OTEL_EXPORTER_OTLP_METRICS_CLIENT_KEY",
    "OTEL_EXPORTER_OTLP_TLS_SERVER_NAME",
    "OTEL_EXPORTER_OTLP_TRACES_TLS_SERVER_NAME",
    "OTEL_EXPORTER_OTLP_LOGS_TLS_SERVER_NAME",
    "OTEL_EXPORTER_OTLP_METRICS_TLS_SERVER_NAME",
)

STALE_PATTERNS: dict[str, list[tuple[str, str]]] = {
    "standalone-grpc": [
        ("standalone gRPC README link", r"\[packages/grpc/README\.md\]"),
        ("packages/grpc/lakefile.lean tracked-manifest claim", r"packages/grpc/lakefile\.lean"),
        (
            "packages/grpc/lake-manifest.json tracked-manifest claim",
            r"packages/grpc/lake-manifest\.json",
        ),
        ("packages/grpc/tests/check_pins.py gate command", r"packages/grpc/tests/check_pins\.py"),
        ("cd packages/grpc gate command", r"cd packages/grpc &&"),
        (
            "optional gRPC package leanin-otel-grpc exists claim",
            r"`leanin-otel-grpc` under `packages/grpc`",
        ),
        (
            "standalone gRPC package-local environment configuration claim",
            r"package-local OTLP/gRPC environment configuration",
        ),
        (
            "OTLP/gRPC uses package-local configuration claim",
            r"OTLP/gRPC uses the package-local configuration",
        ),
        (
            "The optional gRPC package leanin-otel-grpc exists claim",
            r"The optional gRPC package `leanin-otel-grpc` under `packages/grpc`",
        ),
    ],
    "root-transport": [
        (
            "root additional sc-http-lean requirement",
            r"The root package additionally requires the released `sc-http-lean` v0\.34\.3",
        ),
        (
            "test manifest inherited http/transport/sc_tls claim",
            r"`test/lake-manifest\.json` carries the inherited `http`",
        ),
        (
            "test manifest inherited http/transport/sc_tls claim (closure form)",
            r"test/lake-manifest\.json`?[^.]{0,160}(?:`http`|`«transport-std»`|`sc_tls`)",
        ),
        (
            "test manifest contains inherited http packages claim",
            r"The test manifest also contains the inherited `leanin-otel-api`, `http`, `«transport-std»` and `sc_tls` packages",
        ),
        ("test executable links OpenSSL -lssl claim", r"-lssl"),
        ("test executable links OpenSSL -lcrypto claim", r"-lcrypto"),
    ],
    "protocol-options": [
        ("38 variables count claim", r"\b38 variables\b"),
        ("exactly 38 variables claim", r"reads exactly the 38 variables"),
        (
            "old protocol row unsupported grpc claim",
            r"`http/json` and `http/protobuf` are supported\. Any other nonempty value \(for example `grpc`\)",
        ),
        ("old protocol row (for example grpc) claim", r"\(for example `grpc`\)"),
        (
            "old protocol warning naming both protocols",
            r"supported protocols \(`supported: http/json, http/protobuf`\)",
        ),
        ("old protocol warning naming both supported protocols", r"naming both supported protocols"),
        ("OTLP/gRPC not part of root SDK claim", r"OTLP/gRPC is not part of the root SDK"),
        ("root remains OTLP-over-HTTP only claim", r"remain OTLP-over-HTTP only"),
        (
            "root supports only those HTTP protocols claim",
            r"Root `Otel\.Config` and `Otel\.Install` support only those HTTP protocols",
        ),
        (
            "Options.transport table row",
            r"\| `transport` \| `Export\.Transport\.Transport` \|",
        ),
        ("Options.transport defaults-to claim", r"`Options\.transport` defaults to"),
        ("Options.transport injectable seam claim", r"through `Options\.transport`"),
        (
            "Options.transport remains seam claim",
            r"`Options\.transport` and the `OtlpHttp` constructors",
        ),
    ],
}

OBS7_HEADINGS = {
    "main": "## Protocol-adapter observer (`Otel.Observer`)",
    "wiring": "### sc-http-lean adapter wiring",
    "no-telemetry": "### No-telemetry build contract",
}
OBS7_NEXT_BOUNDARY = "## Metrics, logging, resource and scope details"
OBS7_OVERVIEW_PHRASES = (
    "- `leanin-otel-api` under `packages/api`",
    "- a protocol-adapter observer handle (`Otel.Observer`) with an inert default, client/server span lifecycle, validated low-cardinality route templates, structured HTTP metric updates, error/slow request logging, enabled/sampled gating and W3C propagation helpers;",
)

failures: list[str] = []


def report(ok: bool, description: str, detail: str = "") -> bool:
    if ok:
        print(f"PASS {description}")
    else:
        suffix = f": {detail}" if detail else ""
        print(f"FAIL {description}{suffix}")
        failures.append(description)
    return ok


def norm(text: str) -> str:
    return re.sub(r"\s+", " ", text).strip()


def rel_path(rel: str) -> Path:
    return REPO_ROOT / rel


def path_found(rel: str) -> bool:
    return rel_path(rel).is_file()


def read_text(rel: str) -> str | None:
    try:
        return rel_path(rel).read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError):
        return None


def missing_terms(text: str, terms: tuple[str, ...] | list[str]) -> list[str]:
    n = norm(text or "")
    return [term for term in terms if norm(term) not in n]


def window_contains(
    text: str,
    anchor: str,
    terms: tuple[str, ...] | list[str],
    *,
    before: int = 120,
    after: int = 320,
    case_insensitive: bool = False,
) -> bool:
    n = norm(text or "")
    if case_insensitive:
        n = n.lower()
        anchor = anchor.lower()
        terms = [term.lower() for term in terms]
    pos = 0
    while True:
        index = n.find(anchor, pos)
        if index < 0:
            return False
        window = n[max(0, index - before) : index + len(anchor) + after]
        if all(term in window for term in terms):
            return True
        pos = index + 1


def pair_related(text: str, first: str, second: str, window: int = 220) -> bool:
    n = norm(text or "")
    for anchor, other in ((first, second), (second, first)):
        pos = 0
        while True:
            index = n.find(anchor, pos)
            if index < 0:
                break
            surrounding = n[max(0, index - window) : index + len(anchor) + window]
            if other in surrounding:
                return True
            pos = index + 1
    return False


def section_by_heading(content: str, heading: str) -> str | None:
    lines = content.splitlines()
    target = heading.strip()
    collecting = False
    heading_level = 0
    collected: list[str] = []
    for line in lines:
        stripped = line.strip()
        match = re.match(r"^(#{1,6}) ", stripped)
        level = len(match.group(1)) if match else None
        if not collecting:
            if stripped == target:
                collecting = True
                heading_level = level if level is not None else 1
                collected.append(line)
            continue
        if level is not None and level <= heading_level:
            break
        collected.append(line)
    return "\n".join(collected) if collecting else None


def readme_preamble(content: str) -> str:
    collected: list[str] = []
    for line in content.splitlines():
        match = re.match(r"^(#{1,6}) ", line.strip())
        if match and len(match.group(1)) == 2:
            break
        collected.append(line)
    return "\n".join(collected)


def env_table_rows(readme: str) -> dict[str, str]:
    rows: dict[str, str] = {}
    lines = readme.splitlines()
    collecting = False
    for line in lines:
        stripped = line.strip()
        if stripped.startswith("| Variable | Default | Semantics |"):
            collecting = True
            continue
        if collecting:
            if not stripped.startswith("|"):
                break
            match = re.match(r"^\|\s*`([A-Z0-9_]+)`\s*\|", stripped)
            if match:
                rows[match.group(1)] = stripped
    return rows


def options_table_rows(readme: str) -> list[str]:
    rows: list[str] = []
    lines = readme.splitlines()
    index = 0
    while index < len(lines):
        stripped = lines[index].strip()
        if stripped.startswith("| Field | Type | Default |"):
            index += 1
            while index < len(lines) and lines[index].strip().startswith("|"):
                rows.append(lines[index].strip())
                index += 1
            continue
        index += 1
    return rows


def has_removal_relation(text: str) -> bool:
    n = norm(text or "")
    for segment in re.split(r"(?<=[.!?])\s+", n):
        lowered = segment.lower()
        if (
            "packages/grpc" in segment
            and "otel.grpc.config" in lowered
            and any(word in lowered for word in ("removed", "removal", "no longer", "absent"))
        ):
            return True
    return False


def stale_findings(text: str) -> list[tuple[str, str, str]]:
    n = norm(text or "")
    findings: list[tuple[str, str, str]] = []
    for group, patterns in STALE_PATTERNS.items():
        for name, pattern in patterns:
            match = re.search(pattern, n)
            if match:
                start = max(0, match.start() - 40)
                end = min(len(n), match.end() + 60)
                findings.append((group, name, n[start:end]))
    return findings


def stale_group_names(text: str, group: str) -> list[str]:
    n = norm(text or "")
    return [
        name
        for name, pattern in STALE_PATTERNS[group]
        if re.search(pattern, n)
    ]


def decode_lean_string(literal: str) -> str:
    if len(literal) < 2 or literal[0] != '"' or literal[-1] != '"':
        return literal
    body = literal[1:-1]
    mapping = {
        "n": "\n",
        "t": "\t",
        "r": "\r",
        '"': '"',
        "\\": "\\",
        "'": "'",
    }
    out: list[str] = []
    index = 0
    while index < len(body):
        char = body[index]
        if char != "\\":
            out.append(char)
            index += 1
            continue
        index += 1
        if index >= len(body):
            break
        escape = body[index]
        if escape in mapping:
            out.append(mapping[escape])
            index += 1
        elif escape == "u" and index + 4 < len(body):
            try:
                out.append(chr(int(body[index + 1 : index + 5], 16)))
            except ValueError:
                out.append(escape)
            index += 5
        else:
            out.append(escape)
            index += 1
    return "".join(out)


def extract_obs7_phrases(observer_text: str) -> dict[str, list[str]]:
    sections: dict[str, list[str]] = {
        "mainNorm": [],
        "wiringNorm": [],
        "noTelNorm": [],
        "preambleNorm": [],
    }
    pattern = re.compile(
        r'obs7Contains\s+h\s+"(?:[^"\\]|\\.)*"\s+'
        r"(mainNorm|wiringNorm|noTelNorm|preambleNorm)\s+"
        r'("(?:[^"\\]|\\.)*")',
        re.S,
    )
    for match in pattern.finditer(observer_text):
        sections[match.group(1)].append(decode_lean_string(match.group(2)))
    return sections


def check_required_layout_claims(docs: dict[str, str]) -> None:
    for label in OWNED_DOCS:
        text = docs[label]
        report(
            pair_related(text, "`leanin-otel-api`", "`packages/api`"),
            f"{label}: final layout pairs leanin-otel-api with packages/api",
        )
        report(
            pair_related(text, "`leanin-otel`", "root")
            and "network-free" in text.lower(),
            f"{label}: final layout states network-free core SDK leanin-otel at repository root",
        )
        report(
            pair_related(text, "`leanin-otel-otlp`", "`packages/otlp`"),
            f"{label}: final layout pairs leanin-otel-otlp with packages/otlp",
        )
        report(
            pair_related(text, "`leanin-otel-journald`", "`packages/journald`"),
            f"{label}: final layout pairs leanin-otel-journald with packages/journald",
        )
        report(
            has_removal_relation(text),
            f"{label}: states standalone packages/grpc and duplicate Otel.Grpc.Config parser are removed",
        )
        report(
            "unlinkedProtocol" in text,
            f"{label}: states known protocol with no linked backend produces unlinkedProtocol",
        )
        report(
            missing_terms(
                text,
                (
                    "packages/otlp/tests/check_pins.py",
                    "test/api-consumer",
                    "nix develop -c lake build",
                    "nix develop -c lake test",
                    "tests/apps/scenarios/check_console_file.py",
                    "tests/apps/scenarios/check_all_otlp.py",
                ),
            )
            == [],
            f"{label}: documents root, API consumer, OTLP pin, and tests/apps fixture gates",
            f"missing {missing_terms(text, ('packages/otlp/tests/check_pins.py', 'test/api-consumer', 'nix develop -c lake build', 'nix develop -c lake test', 'tests/apps/scenarios/check_console_file.py', 'tests/apps/scenarios/check_all_otlp.py'))!r}",
        )


def check_dependency_rules(docs: dict[str, str]) -> None:
    readme = docs["README.md"]
    agents = docs["AGENTS.md"]
    packages = docs["docs/packages.md"]

    report(
        missing_terms(
            packages,
            (
                "Libraries, adapters and protocol integrations depend only on `leanin-otel-api`.",
                "Console/file-only final applications depend only on the core SDK",
                "All-OTLP final applications add `leanin-otel-otlp` and pass `Otel.Otlp.backends`",
                "No linked backend for a known protocol produces `unlinkedProtocol`",
            ),
        )
        == [],
        "docs/packages.md: library-versus-application dependency rules",
        f"missing {missing_terms(packages, ('Libraries, adapters and protocol integrations depend only on `leanin-otel-api`.', 'Console/file-only final applications depend only on the core SDK', 'All-OTLP final applications add `leanin-otel-otlp` and pass `Otel.Otlp.backends`', 'No linked backend for a known protocol produces `unlinkedProtocol`'))!r}",
    )

    readme_api = section_by_heading(readme, "### API-only consumers") or ""
    report(
        "depends on `leanin-otel-api` alone" in norm(readme_api),
        "README: API-only consumers depend only on leanin-otel-api",
        f"section={norm(readme_api)[:160]!r}",
    )
    readme_console = section_by_heading(readme, "### Console/file-only final applications") or ""
    report(
        "depends only on the root package" in norm(readme_console)
        and "links no HTTP, TLS, gRPC, protobuf or transport package" in norm(readme_console),
        "README: console/file-only final applications depend only on core SDK and link no transport packages",
        f"section={norm(readme_console)[:200]!r}",
    )
    readme_otlp = section_by_heading(readme, "### All-OTLP final applications") or ""
    report(
        window_contains(
            readme_otlp,
            "Otel.Otlp.backends",
            ["leanin-otel-otlp", "otlpBackends"],
            before=400,
            after=600,
        )
        and "packages/otlp" in norm(readme_otlp)
        and "unlinkedProtocol" in norm(readme_otlp),
        "README: all-OTLP final applications depend on root plus packages/otlp and pass Otel.Otlp.backends",
        f"section={norm(readme_otlp)[:240]!r}",
    )

    report(
        "links no HTTP, TLS, gRPC, protobuf or transport package" in norm(agents)
        and "must not depend on" in norm(agents)
        and "`leanin-otel` or other packages" in norm(agents),
        "AGENTS.md: API and library dependency rules and transport-free core SDK",
    )
    report(
        "`Otel.Otlp.backends`" in agents
        and "Options.otlpBackends" in agents
        and "unlinkedProtocol" in agents,
        "AGENTS.md: all-OTLP backend wiring and unlinkedProtocol warning",
    )

    packages_rules = section_by_heading(
        packages, "## Library-versus-application dependency rules"
    ) or ""
    packages_console = section_by_heading(
        packages, "### Console/file-only final applications"
    ) or ""
    packages_otlp = section_by_heading(packages, "### All-OTLP final applications") or ""
    packages_api = section_by_heading(packages, "### API-only consumer") or ""
    console_depends = "depends only on the core SDK" in norm(packages_console) or (
        "Console/file-only final applications depend only on the core SDK"
        in norm(packages_rules)
    )
    console_closure = (
        "links no HTTP, TLS, gRPC, protobuf or transport package" in norm(packages_console)
        or "contain no HTTP, TLS, gRPC, protobuf or transport package"
        in norm(packages_rules)
    )
    report(
        console_depends and console_closure,
        "docs/packages.md: console/file-only dependency rule and transport-free closure",
        f"depends={console_depends} closure={console_closure}",
    )
    report(
        "Otel.Otlp.backends" in packages_otlp
        and "otlpBackends" in packages_otlp
        and "leanin-otel-otlp" in packages_otlp,
        "docs/packages.md: all-OTLP wiring passes Otel.Otlp.backends",
    )
    report(
        "leanin-otel-api" in packages_api and "test/api-consumer" in packages_api,
        "docs/packages.md: API-only consumer wiring fixture",
    )


def check_protocol_tls_claims(docs: dict[str, str]) -> None:
    readme = docs["README.md"]
    packages = docs["docs/packages.md"]
    readme_rows = env_table_rows(readme)

    report(
        len(readme_rows) == 50,
        "README: environment variable table lists exactly 50 recognized variables",
        f"found {len(readme_rows)} rows",
    )
    report(
        "reads exactly the 50 variables" in norm(readme),
        "README: states Config.fromEnvironment reads exactly 50 variables",
    )
    report(
        all(var in readme_rows for var in TLS_VARIABLES),
        "README: environment table includes generic and per-signal client certificate, client key, and TLS server name variables",
        f"missing {[var for var in TLS_VARIABLES if var not in readme_rows]!r}",
    )

    generic_protocol = readme_rows.get("OTEL_EXPORTER_OTLP_PROTOCOL", "")
    traces_protocol = readme_rows.get("OTEL_EXPORTER_OTLP_TRACES_PROTOCOL", "")
    report(
        all(token in generic_protocol for token in ("`http/json`", "`http/protobuf`", "`grpc`"))
        and "are supported" in generic_protocol
        and "supported: grpc, http/json, http/protobuf" in generic_protocol,
        "README: OTEL_EXPORTER_OTLP_PROTOCOL row supports http/json, http/protobuf, and grpc and warns naming all three",
        f"row={generic_protocol!r}",
    )
    report(
        all(token in traces_protocol for token in ("`http/json`", "`http/protobuf`", "`grpc`")),
        "README: signal-specific protocol row names all three supported protocols",
        f"row={traces_protocol!r}",
    )

    packages_env_section = section_by_heading(
        packages, "## Environment and protocol/TLS behavior"
    ) or ""
    packages_protocol_section = section_by_heading(packages, "### Protocol selection") or ""
    packages_tls_section = section_by_heading(
        packages, "### TLS fields and what each transport honors"
    ) or ""

    report(
        "reads exactly **50** recognized environment variables" in norm(packages_env_section),
        "docs/packages.md: states fromEnvironment reads exactly 50 recognized variables",
        f"section={norm(packages_env_section)[:200]!r}",
    )
    report(
        all(var in packages_env_section for var in TLS_VARIABLES),
        "docs/packages.md: lists generic and per-signal client certificate, client key, and TLS server name variables",
        f"missing {[var for var in TLS_VARIABLES if var not in packages_env_section]!r}",
    )
    report(
        all(
            token in packages_protocol_section
            for token in ("`http/json`", "`http/protobuf`", "`grpc`", "supported: grpc, http/json, http/protobuf")
        ),
        "docs/packages.md: protocol selection supports all three protocols and warns naming all three",
        f"section={norm(packages_protocol_section)[:240]!r}",
    )

    for label, text in (("README.md", readme), ("docs/packages.md", packages)):
        report(
            missing_terms(
                text,
                (
                    "http://localhost:4317",
                    "/v1/traces",
                    "/v1/logs",
                    "/v1/metrics",
                    "application/json",
                    "application/x-protobuf",
                    "exactly as written",
                ),
            )
            == [],
            f"{label}: states gRPC default endpoint, HTTP signal paths, exact signal-specific endpoints, and default Content-Types",
            f"missing {missing_terms(text, ('http://localhost:4317', '/v1/traces', '/v1/logs', '/v1/metrics', 'application/json', 'application/x-protobuf', 'exactly as written'))!r}",
        )
        report(
            window_contains(text, "/v1/traces", ["appended"], before=120, after=500),
            f"{label}: generic HTTP endpoint appends /v1/{'{traces,logs,metrics}'} paths",
        )
        report(
            any(
                phrase in norm(text)
                for phrase in (
                    "no path appended",
                    "no signal path appended",
                    "no signal path is appended",
                )
            ),
            f"{label}: generic gRPC endpoint does not append a signal path",
        )
        report(
            window_contains(
                text,
                "signal-specific endpoint",
                ["exactly as written"],
                before=120,
                after=260,
                case_insensitive=True,
            ),
            f"{label}: signal-specific endpoints are used exactly as written",
        )

    options_rows = options_table_rows(readme)
    report(
        any(
            re.match(
                r"^\|\s*`otlpBackends`\s*\|\s*`List OtlpBackend`\s*\|\s*`\[\]`\s*\|",
                row,
            )
            for row in options_rows
        ),
        "README: Options table has otlpBackends : List OtlpBackend defaulting to []",
        f"rows={options_rows!r}",
    )
    report(
        not any(re.match(r"^\|\s*`transport`\s*\|", row) for row in options_rows),
        "README: Options table has no transport field row",
    )
    report(
        re.search(r"`Options\.transport`", norm(readme)) is None,
        "README: does not document an Options.transport field",
    )

    cert_row = readme_rows.get("OTEL_EXPORTER_OTLP_CERTIFICATE", "")
    client_cert_row = readme_rows.get("OTEL_EXPORTER_OTLP_CLIENT_CERTIFICATE", "")
    client_key_row = readme_rows.get("OTEL_EXPORTER_OTLP_CLIENT_KEY", "")
    server_name_row = readme_rows.get("OTEL_EXPORTER_OTLP_TLS_SERVER_NAME", "")
    report(
        "PEM CA bundle" in cert_row
        and "both the HTTP default transport and the gRPC TLS transport" in cert_row,
        "README: CERTIFICATE (CA) is honored by both HTTP default transport and gRPC TLS transport",
        f"row={cert_row!r}",
    )
    report(
        "Honored by the gRPC transport together with `OTEL_EXPORTER_OTLP_CLIENT_KEY`"
        in client_cert_row
        and "both must be set" in client_cert_row
        and "configure refuses" in client_cert_row
        and "ignored by the HTTP default transport" in client_cert_row,
        "README: CLIENT_CERTIFICATE is gRPC-only, paired with CLIENT_KEY, and refused when unpaired",
        f"row={client_cert_row!r}",
    )
    report(
        "Honored by the gRPC TLS transport only when the client certificate is also set"
        in client_key_row
        and "ignored by the HTTP default transport" in client_key_row,
        "README: CLIENT_KEY is gRPC-only and requires the paired client certificate",
        f"row={client_key_row!r}",
    )
    report(
        "Honored by the gRPC TLS transport" in server_name_row
        and "validates the name" in server_name_row
        and "refuses an invalid server name" in server_name_row
        and "does not honor this override" in server_name_row,
        "README: TLS_SERVER_NAME is validated and honored for gRPC only, not HTTP",
        f"row={server_name_row!r}",
    )
    report(
        "Client certificate/key variables and the TLS server name override are not honored by this HTTP default transport"
        in norm(readme)
        and "HTTP default transport does not honor client certificate/key variables or the TLS server name override"
        in norm(readme),
        "README: HTTP default transport honors CA only and does not honor client cert/key or server name",
    )

    tls_rows = {
        line.strip().split("|")[1].strip(): line.strip()
        for line in packages_tls_section.splitlines()
        if line.strip().startswith("| `") and line.strip().count("|") >= 4
    }
    docs_cert_row = next(
        (row for key, row in tls_rows.items() if key.startswith("`CERTIFICATE`")), ""
    )
    docs_client_row = next(
        (row for key, row in tls_rows.items() if key.startswith("`CLIENT_CERTIFICATE`")), ""
    )
    docs_server_name_row = next(
        (row for key, row in tls_rows.items() if key.startswith("`TLS_SERVER_NAME`")), ""
    )
    report(
        "HttpRequest.tlsCaFile" in docs_cert_row
        and "Http.Client.TlsConfig.verification" in docs_cert_row,
        "docs/packages.md: CA certificate is honored by HTTP default transport and gRPC",
        f"row={docs_cert_row!r}",
    )
    report(
        "**Not honored** by the default HTTP transport" in docs_client_row
        and "Http.Client.TlsConfig.clientIdentity" in docs_client_row
        and "Both fields must be set together" in docs_client_row
        and "configure refusal" in docs_client_row,
        "docs/packages.md: client certificate/key pair is gRPC-only and paired/refused when unpaired",
        f"row={docs_client_row!r}",
    )
    report(
        "**Not honored** by the default HTTP transport" in docs_server_name_row
        and "Http.Client.TlsConfig.serverName" in docs_server_name_row
        and "validServerName" in docs_server_name_row
        and "construction refuses" in docs_server_name_row,
        "docs/packages.md: server-name override is gRPC-only, validated, and refused when invalid",
        f"row={docs_server_name_row!r}",
    )

    sidecar = section_by_heading(readme, "## Collector sidecar wiring") or ""
    report(
        missing_terms(
            sidecar,
            ("http/json", "http/protobuf", "grpc", "Otel.Otlp.backends", "Options.otlpBackends", "Otel.Config"),
        )
        == [],
        "README: Collector sidecar section covers all three protocols/backends over shared config",
        f"missing {missing_terms(sidecar, ('http/json', 'http/protobuf', 'grpc', 'Otel.Otlp.backends', 'Options.otlpBackends', 'Otel.Config'))!r}",
    )
    report(
        stale_findings(sidecar) == [],
        "README: Collector sidecar section contains no stale pre-split claims",
        f"findings={[(g, n) for g, n, _ in stale_findings(sidecar)]!r}",
    )
    limits = section_by_heading(readme, "## Limits") or ""
    report(
        missing_terms(
            limits,
            (
                "http/json",
                "http/protobuf",
                "grpc",
                "packages/otlp",
                "Otel.Otlp.backends",
                "Options.otlpBackends",
                "http://localhost:4317",
            ),
        )
        == [],
        "README: Limits section covers all three protocols/backends over shared configuration",
        f"missing {missing_terms(limits, ('http/json', 'http/protobuf', 'grpc', 'packages/otlp', 'Otel.Otlp.backends', 'Options.otlpBackends', 'http://localhost:4317'))!r}",
    )
    report(
        stale_findings(limits) == [],
        "README: Limits section contains no stale pre-split claims",
        f"findings={[(g, n) for g, n, _ in stale_findings(limits)]!r}",
    )


def check_stale_absence(docs: dict[str, str]) -> None:
    for label in OWNED_DOCS:
        text = docs[label]
        for group in STALE_PATTERNS:
            names = stale_group_names(text, group)
            report(
                not names,
                f"{label}: stale {group} claims absent",
                f"found {names!r}",
            )


def check_obs7(docs: dict[str, str], observer_text: str | None) -> None:
    readme = docs["README.md"]
    report(
        observer_text is not None and len(observer_text) > 0,
        "OBS7: read-only test/OtelTest/Observer.lean is readable",
    )
    extracted = extract_obs7_phrases(observer_text or "")
    total_phrases = sum(len(phrases) for phrases in extracted.values())
    report(
        total_phrases > 0,
        "detector control: OBS7 phrase extractor finds obs7Contains literals in Observer.lean",
        f"extracted {total_phrases}",
    )
    report(
        all(len(extracted[key]) > 0 for key in ("mainNorm", "wiringNorm", "noTelNorm")),
        "detector control: OBS7 extractor finds main, wiring, and no-telemetry phrase groups",
        f"counts={ {key: len(value) for key, value in extracted.items()} }",
    )

    missing_heading_section = section_by_heading(
        readme, "## OBS7 missing heading detector control"
    )
    report(
        missing_heading_section is None,
        "detector control: OBS7 missing heading detector returns none",
    )
    main = section_by_heading(readme, OBS7_HEADINGS["main"])
    wiring = section_by_heading(readme, OBS7_HEADINGS["wiring"])
    no_tel = section_by_heading(readme, OBS7_HEADINGS["no-telemetry"])
    report(
        main is not None and len(norm(main)) > 0,
        "detector control: OBS7 existing main heading extracts nonempty section",
    )
    report(
        wiring is not None and len(norm(wiring)) > 0,
        "detector control: OBS7 existing wiring subsection extracts nonempty section",
    )
    report(
        no_tel is not None and len(norm(no_tel)) > 0,
        "detector control: OBS7 existing no-telemetry subsection extracts nonempty section",
    )

    report(
        all(heading in readme for heading in OBS7_HEADINGS.values())
        and OBS7_NEXT_BOUNDARY in readme,
        "OBS7: README retains exact observer headings and next level-2 boundary",
    )
    main_norm = norm(main or "")
    wiring_norm = norm(wiring or "")
    no_tel_norm = norm(no_tel or "")
    preamble_norm = norm(readme_preamble(readme))
    report(
        main is not None
        and OBS7_NEXT_BOUNDARY not in main_norm
        and OBS7_HEADINGS["wiring"] in main_norm
        and OBS7_HEADINGS["no-telemetry"] in main_norm,
        "OBS7: main section stops at next level-2 heading and contains both subsections",
    )
    report(
        wiring is not None
        and OBS7_HEADINGS["no-telemetry"] not in wiring_norm
        and OBS7_NEXT_BOUNDARY not in wiring_norm,
        "OBS7: wiring subsection stops before no-telemetry subsection and level-2 boundary",
    )
    report(
        no_tel is not None and OBS7_NEXT_BOUNDARY not in no_tel_norm,
        "OBS7: no-telemetry subsection stops before level-2 boundary",
    )

    missing_main = [
        phrase for phrase in extracted["mainNorm"] if phrase not in main_norm
    ]
    report(
        main is not None and not missing_main,
        "OBS7: main section contains every phrase literal from Observer.lean obs7Contains",
        f"missing {missing_main!r}",
    )
    missing_wiring = [
        phrase for phrase in extracted["wiringNorm"] if phrase not in wiring_norm
    ]
    report(
        wiring is not None and not missing_wiring,
        "OBS7: wiring subsection contains every phrase literal from Observer.lean obs7Contains",
        f"missing {missing_wiring!r}",
    )
    missing_no_tel = [
        phrase for phrase in extracted["noTelNorm"] if phrase not in no_tel_norm
    ]
    report(
        no_tel is not None and not missing_no_tel,
        "OBS7: no-telemetry subsection contains every phrase literal from Observer.lean obs7Contains",
        f"missing {missing_no_tel!r}",
    )
    preamble_required = list(extracted["preambleNorm"]) + list(OBS7_OVERVIEW_PHRASES)
    missing_preamble = [
        phrase for phrase in preamble_required if phrase not in preamble_norm
    ]
    report(
        not missing_preamble,
        "OBS7: README preamble contains extracted observer phrases and overview API observer bullet",
        f"missing {missing_preamble!r}",
    )


def check_detector_controls() -> None:
    control_paths = (
        "README.md",
        "AGENTS.md",
        "test/api-consumer/lakefile.toml",
        "packages/otlp/lakefile.lean",
        "test/OtelTest/Observer.lean",
    )
    missing_controls = [rel for rel in control_paths if not path_found(rel)]
    report(
        not missing_controls,
        "detector control: path detector positively finds existing control files",
        f"missing {missing_controls!r}",
    )
    sentinel = "tests/apps/scenarios/__doc1_absent_sentinel__"
    report(
        not path_found(sentinel),
        "detector control: path detector reports synthetic absent sentinel path absent",
        f"unexpectedly found {sentinel}",
    )

    required_sample_terms = (
        "leanin-otel-api",
        "packages/api",
        "leanin-otel-otlp",
        "packages/otlp",
        "50",
        "http/json",
        "http/protobuf",
        "grpc",
        "application/json",
        "application/x-protobuf",
        "TLS_SERVER_NAME",
        "unlinkedProtocol",
    )
    complete_sample = " ".join(required_sample_terms)
    incomplete_sample = complete_sample.replace("unlinkedProtocol", "")
    report(
        missing_terms(complete_sample, required_sample_terms) == [],
        "detector control: required-claim detector finds all terms in synthetic complete sample",
    )
    report(
        missing_terms(incomplete_sample, required_sample_terms) == ["unlinkedProtocol"],
        "detector control: required-claim detector flags synthetic sample missing required term",
    )

    stale_sample = (
        "Config.fromEnvironment reads exactly the 38 variables. "
        "See [packages/grpc/README.md](packages/grpc/README.md). "
        "Tracked files include packages/grpc/lakefile.lean and packages/grpc/lake-manifest.json. "
        "Run nix develop -c python3 packages/grpc/tests/check_pins.py and cd packages/grpc && nix develop ../.. -c lake build. "
        "The optional gRPC package `leanin-otel-grpc` under `packages/grpc` has package-local OTLP/gRPC environment configuration. "
        "OTLP/gRPC uses the package-local configuration and exporters. "
        "The root package additionally requires the released `sc-http-lean` v0.34.3 `http` package. "
        "`test/lake-manifest.json` carries the inherited `http`, `«transport-std»` and `sc_tls` entries. "
        "The test manifest also contains the inherited `leanin-otel-api`, `http`, `«transport-std»` and `sc_tls` packages, "
        "and the test executable links OpenSSL (`-lssl`, `-lcrypto`). "
        "`http/json` and `http/protobuf` are supported. Any other nonempty value (for example `grpc`) warns "
        "with a message naming both supported protocols (`supported: http/json, http/protobuf`). "
        "The unsupported-protocol warning names both supported protocols. "
        "OTLP/gRPC is not part of the root SDK. Root `Otel.Config` and `Otel.Install` remain OTLP-over-HTTP only. "
        "Root `Otel.Config` and `Otel.Install` support only those HTTP protocols. "
        "| `transport` | `Export.Transport.Transport` | `Export.Transport.defaultTransport` | "
        "`Options.transport` defaults to `Export.Transport.defaultTransport`. "
        "Supply a custom transport through `Options.transport`, and `Options.transport` and the `OtlpHttp` constructors remain the seam."
    )
    expected_pattern_names = {
        name for patterns in STALE_PATTERNS.values() for name, _ in patterns
    }
    found_stale_names = {
        name for group, name, _ in stale_findings(stale_sample)
    }
    report(
        expected_pattern_names <= found_stale_names,
        "detector control: stale-claim detector flags synthetic stale sample for every base stale claim",
        f"missing {sorted(expected_pattern_names - found_stale_names)!r}",
    )
    clean_sample = (
        "The standalone `packages/grpc` package and its duplicate package-local `Otel.Grpc.Config` parser are removed. "
        "The repository provides four Lean 4 Lake packages: `leanin-otel-api` under `packages/api`, the network-free core SDK "
        "`leanin-otel` at the repository root, `leanin-otel-otlp` under `packages/otlp`, and `leanin-otel-journald` under `packages/journald`. "
        "`Otel.Config.fromEnvironment` reads exactly the 50 variables; `http/json`, `http/protobuf` and `grpc` are supported, "
        "and any other value warns naming all three supported protocols. "
        "`Options.otlpBackends` defaults to `[]`; `Otel.Install.Options` has no `transport` field. "
        "The `packages/otlp` package depends on `sc-http-lean` v0.34.3 and `leanin-grpc` v0.2.1; "
        "the root package requires only `packages/api` and pinned LeanIn. "
        "`test/lake-manifest.json` contains only `leanin-otel`, inherited `leanin-otel-api`, `leanin` and `leanin-core`, "
        "and `test/lakefile.toml` links no OpenSSL libraries. "
        "`nix develop -c python3 packages/otlp/tests/check_pins.py` checks the OTLP pins and the absence of `packages/grpc` and `Otel.Grpc.Config`."
    )
    clean_findings = stale_findings(clean_sample)
    report(
        not clean_findings,
        "detector control: stale-claim detector accepts synthetic clean sample with legitimate removal sentences",
        f"found {[(g, n) for g, n, _ in clean_findings]!r}",
    )


def main() -> int:
    docs: dict[str, str] = {}
    for label in OWNED_DOCS:
        path = rel_path(label)
        text = read_text(label)
        exists_nonempty = bool(path.is_file() and text is not None and text.strip())
        report(
            exists_nonempty,
            f"required file {label} exists and is nonempty",
            f"missing or empty at {label}",
        )
        docs[label] = text or ""

    readme = docs["README.md"]
    report(
        re.search(r"\]\(docs/packages\.md(?:#[^)]*)?\)", readme) is not None,
        "README.md: links to docs/packages.md",
    )
    report(
        missing_terms(
            readme,
            (
                "nix develop -c lake build",
                "nix develop -c lake test",
                "cd packages/otlp && nix develop ../.. -c lake build",
                "cd packages/otlp && nix develop ../.. -c lake test",
                "packages/otlp/tests/check_pins.py",
                "cd test/api-consumer && nix develop ../.. -c lake build",
                "tests/apps/scenarios/check_console_file.py",
                "tests/apps/scenarios/check_all_otlp.py",
            ),
        )
        == [],
        "README.md: updated build/test/pin and fixture gate descriptions",
        f"missing {missing_terms(readme, ('nix develop -c lake build', 'nix develop -c lake test', 'cd packages/otlp && nix develop ../.. -c lake build', 'cd packages/otlp && nix develop ../.. -c lake test', 'packages/otlp/tests/check_pins.py', 'cd test/api-consumer && nix develop ../.. -c lake build', 'tests/apps/scenarios/check_console_file.py', 'tests/apps/scenarios/check_all_otlp.py'))!r}",
    )

    packages = docs["docs/packages.md"]
    packages_sections = {
        "## Final package layout": ("leanin-otel-api", "packages/api", "leanin-otel-otlp", "packages/otlp"),
        "## Library-versus-application dependency rules": (
            "leanin-otel-api",
            "leanin-otel-otlp",
            "Otel.Otlp.backends",
            "unlinkedProtocol",
        ),
        "## Application wiring": (
            "### API-only consumer",
            "### Console/file-only final applications",
            "### All-OTLP final applications",
            "test/api-consumer",
            "tests/apps/console-file",
            "tests/apps/all-otlp",
        ),
        "## Environment and protocol/TLS behavior": (
            "50",
            "OTEL_EXPORTER_OTLP_PROTOCOL",
            "http/json",
            "http/protobuf",
            "grpc",
            "CERTIFICATE",
            "TLS_SERVER_NAME",
        ),
        "## Build, test and pin gates": (
            "packages/otlp/tests/check_pins.py",
            "test/api-consumer",
            "tests/apps/scenarios/check_console_file.py",
            "tests/apps/scenarios/check_all_otlp.py",
            "nix develop -c lake test",
        ),
    }
    for heading, terms in packages_sections.items():
        section = section_by_heading(packages, heading) or ""
        missing = missing_terms(section, terms)
        report(
            bool(norm(section)) and not missing,
            f"docs/packages.md: section {heading[3:]} covers its required content",
            f"missing {missing!r}",
        )

    check_required_layout_claims(docs)
    check_dependency_rules(docs)
    check_protocol_tls_claims(docs)
    check_stale_absence(docs)
    check_obs7(docs, read_text(OBSERVER_TEST))
    check_detector_controls()

    if failures:
        print(
            f"FAIL DOC1: {len(failures)} relation(s) failed: "
            + "; ".join(failures)
        )
        return 1
    print("PASS DOC1")
    return 0


if __name__ == "__main__":
    sys.exit(main())
