#!/usr/bin/env python3
"""Check the HTTP transport structure, adapter seam, and API import closure."""

from __future__ import annotations

import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]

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


IMPORT_RE = re.compile(
    r"^\s*(?:(?:public|private|meta)\s+)*import\s+([A-Za-z_][A-Za-z0-9_.']*)"
)

LEGACY_IMPORT_ROOTS = ("Std.Async.TCP", "Std.Async.Select", "Std.Async.Timer")
ADAPTER_IMPORT_ROOTS = ("TransportStd", "Http", "Tls")
TRANSPORT_IMPORT_ROOTS = (
    "Otel.Export.Http",
    "Otel.Export.Transport",
    "Otel.Export.OtlpHttp",
    "Otel.Export.OtlpHttpBackend",
    "TransportStd",
    "Http",
    "Tls",
)

LEGACY_SYMBOLS = (
    "sendDefault",
    "requestBytes",
    "parseResponseHead",
    "decodeChunked",
    "decodeChunkedAux",
    "findHeaderEnd",
    "findHeaderEndAux",
    "parseUrl",
    "parseHost",
    "parsePort",
    "splitAuthorityPath",
    "readResponse",
    "runAsyncDeadline",
    "recvDeadline",
    "hasChunkedEncoding",
    "parseHexNat",
    "findCrlf",
)

CROSS_FILE_LEGACY_SYMBOLS = tuple(
    symbol for symbol in LEGACY_SYMBOLS if symbol != "sendDefault"
)

EXPECTED_ALIASES = {
    "HttpRequest": "Otel.Export.Http.HttpRequest",
    "HttpResponse": "Otel.Export.Http.HttpResponse",
    "Transport": "Otel.Export.Http.Transport",
    "defaultTransport": "Otel.Export.Http.defaultTransport",
}

MOVED_MODULE_PATHS = (
    "packages/otlp/Otel/Export/Transport.lean",
    "packages/otlp/Otel/Export/Http/Types.lean",
    "packages/otlp/Otel/Export/Http/TransportStd.lean",
    "packages/otlp/Otel/Export/Http.lean",
    "packages/otlp/Otel/Export/OtlpHttp.lean",
    "packages/otlp/Otel/Export/OtlpHttpBackend.lean",
    "packages/otlp/Otel/Otlp/Protobuf.lean",
)

ABSENT_ROOT_PATHS = (
    "Otel/Export/Transport.lean",
    "Otel/Export/Http.lean",
    "Otel/Export/Http",
    "Otel/Export/OtlpHttp.lean",
    "Otel/Export/OtlpHttpBackend.lean",
    "Otel/Otlp/Protobuf.lean",
)

OWNED_TRANSPORT_SOURCES = (
    "packages/otlp/Otel/Export/Transport.lean",
    "packages/otlp/Otel/Export/Http/Types.lean",
    "packages/otlp/Otel/Export/Http/TransportStd.lean",
    "packages/otlp/Otel/Export/Http.lean",
    "packages/otlp/Otel/Export/OtlpHttp.lean",
    "Otel/Install.lean",
    "Otel/Log/Provider.lean",
)

ROOT_TRANSPORT_FREE_SOURCES = (
    "Otel/Install.lean",
    "Otel/Log/Provider.lean",
)

DECL_RE = re.compile(
    r"^(?P<prefix>(?:(?:private|protected|public|noncomputable|partial|unsafe)\s+)*)"
    r"(?P<kind>abbrev|def|structure|inductive)\s+"
    r"(?P<name>[A-Za-z_][A-Za-z0-9_'.]*)",
    re.MULTILINE,
)

ABBREV_RE = re.compile(
    r"^[ \t]*abbrev\s+([A-Za-z_][A-Za-z0-9_']*)\s*"
    r"(?::\s*([^:=\n]+?))?\s*:=\s*(.+?)\s*$",
    re.MULTILINE,
)

STRUCTURE_RE = re.compile(
    r"^(?:(?:private|protected|public)\s+)*structure\s+"
    r"([A-Za-z_][A-Za-z0-9_'.]*)\b[^\n]*\bwhere\b",
    re.MULTILINE,
)


def parse_imports(text: str) -> list[str]:
    modules: list[str] = []
    for line in strip_lean_comments(text).splitlines():
        match = IMPORT_RE.match(line)
        if match:
            modules.append(match.group(1))
    return modules


def forbidden_modules(modules: list[str], roots: tuple[str, ...]) -> list[str]:
    hits: list[str] = []
    for module in modules:
        for root in roots:
            if module == root or module.startswith(root + "."):
                hits.append(module)
                break
    return hits


def legacy_symbols_in(
    text: str, symbols: tuple[str, ...] = LEGACY_SYMBOLS
) -> list[str]:
    found: list[str] = []
    for symbol in symbols:
        pattern = r"(?<![A-Za-z0-9_'])" + re.escape(symbol) + r"(?![A-Za-z0-9_'])"
        if re.search(pattern, text):
            found.append(symbol)
    return found


def wire_markers_in(text: str) -> list[str]:
    found: list[str] = []
    lowered = text.lower()
    if "chunked" in lowered:
        found.append("chunked")
    if "transfer-encoding" in lowered:
        found.append("Transfer-Encoding")
    if "\\r\\n\\r\\n" in text:
        found.append("\\r\\n\\r\\n")
    return found


def parse_declarations(cleaned: str) -> list[tuple[str, str]]:
    declarations: list[tuple[str, str]] = []
    for match in DECL_RE.finditer(cleaned):
        kind = match.group("kind")
        if kind == "def" and re.search(r"\bpartial\b", match.group("prefix")):
            kind = "partial def"
        declarations.append((kind, match.group("name")))
    return declarations


def parse_abbrev_aliases(cleaned: str) -> dict[str, str]:
    aliases: dict[str, str] = {}
    for match in ABBREV_RE.finditer(cleaned):
        aliases[match.group(1)] = match.group(3).strip()
    return aliases


def parse_structures(cleaned: str) -> dict[str, dict[str, str]]:
    lines = cleaned.splitlines()
    structures: dict[str, dict[str, str]] = {}
    i = 0
    while i < len(lines):
        match = STRUCTURE_RE.match(lines[i])
        if not match:
            i += 1
            continue
        name = match.group(1)
        fields: dict[str, str] = {}
        j = i + 1
        while j < len(lines):
            line = lines[j]
            if line.strip() == "":
                j += 1
                continue
            if not (line.startswith(" ") or line.startswith("\t")):
                break
            field_match = re.match(
                r"^\s+([A-Za-z_][A-Za-z0-9_']*)\s*:\s*(.+\S)\s*$", line
            )
            if field_match and field_match.group(1) != "deriving":
                fields.setdefault(field_match.group(1), field_match.group(2).strip())
            j += 1
        structures[name] = fields
        i = j
    return structures


def parse_def_signature_params(cleaned: str, name: str) -> list[str] | None:
    pattern = re.compile(
        r"^(?:(?:private|protected|public|noncomputable|partial|unsafe)\s+)*"
        r"def\s+" + re.escape(name) + r"\b",
        re.MULTILINE,
    )
    match = pattern.search(cleaned)
    if not match:
        return None
    n = len(cleaned)
    i = match.end()
    params: list[str] = []
    while i < n:
        while i < n and cleaned[i] in " \t\r\n":
            i += 1
        if i >= n or cleaned[i] not in "({[":
            break
        open_ch = cleaned[i]
        close_ch = {"(": ")", "{": "}", "[": "]"}[open_ch]
        depth = 0
        start = i + 1
        j = i
        in_string = False
        closed = False
        while j < n:
            ch = cleaned[j]
            if in_string:
                if ch == "\\":
                    j += 2
                    continue
                if ch == '"':
                    in_string = False
            else:
                if ch == '"':
                    in_string = True
                elif ch == open_ch:
                    depth += 1
                elif ch == close_ch:
                    depth -= 1
                    if depth == 0:
                        params.append(cleaned[start:j])
                        j += 1
                        closed = True
                        break
            j += 1
        if not closed:
            break
        i = j
    return params


def find_transport_default(params: list[str] | None) -> str | None:
    if params is None:
        return None
    for param in params:
        match = re.match(
            r"^\s*transport\s*:\s*[^:=]+?\s*:=\s*(.+?)\s*$", param, re.DOTALL
        )
        if match:
            return match.group(1).strip()
    return None


def find_def_type(cleaned: str, name: str) -> str | None:
    match = re.search(
        r"^(?:(?:private|protected|public|noncomputable|partial|unsafe)\s+)*"
        r"def\s+" + re.escape(name) + r"\b\s*(?::\s*([^:=\n]+?))?\s*:=",
        cleaned,
        re.MULTILINE,
    )
    if not match:
        return None
    return (match.group(1) or "").strip()


def load_text(rel: str) -> tuple[str | None, str]:
    path = REPO_ROOT / rel
    try:
        return path.read_text(encoding="utf-8"), ""
    except FileNotFoundError:
        return None, "file is absent"
    except Exception as exc:  # noqa: BLE001 - report unreadable input as a failed check
        return None, error_detail(exc)


def check_detector_controls() -> None:
    legacy_probe = ["Std.Async.TCP", "Std.Async.Select", "Std.Async.Timer"]
    legacy_hits = forbidden_modules(legacy_probe, LEGACY_IMPORT_ROOTS)
    report(
        set(legacy_hits) == set(legacy_probe),
        "forbidden-import detector reports probe Std.Async.TCP, Std.Async.Select and Std.Async.Timer",
        f"observed {legacy_hits}",
    )

    adapter_probe = ["TransportStd", "Http.Value", "Tls.Config", "Otel.Export"]
    adapter_hits = forbidden_modules(adapter_probe, ADAPTER_IMPORT_ROOTS)
    report(
        set(adapter_hits) == {"TransportStd", "Http.Value", "Tls.Config"},
        "forbidden-module detector reports probe TransportStd, Http and Tls imports",
        f"observed {adapter_hits}",
    )

    transport_probe = [
        "Otel.Export.Http.Types",
        "Otel.Export.Transport",
        "Otel.Export.OtlpHttp",
        "Otel.Export.OtlpHttpBackend",
        "TransportStd",
        "Http.Value",
        "Tls.Config",
        "Otel.Export",
        "Otel.Install",
    ]
    transport_hits = forbidden_modules(transport_probe, TRANSPORT_IMPORT_ROOTS)
    report(
        set(transport_hits)
        == {
            "Otel.Export.Http.Types",
            "Otel.Export.Transport",
            "Otel.Export.OtlpHttp",
            "Otel.Export.OtlpHttpBackend",
            "TransportStd",
            "Http.Value",
            "Tls.Config",
        },
        "root transport-import detector flags probe HTTP/TLS modules and accepts Otel.Export and Otel.Install",
        f"observed {transport_hits}",
    )

    symbol_probe = " ".join(LEGACY_SYMBOLS) + " chunked Transfer-Encoding \\r\\n\\r\\n"
    found_symbols = legacy_symbols_in(symbol_probe)
    found_markers = wire_markers_in(symbol_probe)
    report(
        set(found_symbols) == set(LEGACY_SYMBOLS)
        and set(found_markers) == {"chunked", "Transfer-Encoding", "\\r\\n\\r\\n"},
        "legacy symbol and wire marker detectors report every probe symbol and marker",
        f"symbols={found_symbols} markers={found_markers}",
    )


def check_module_locations() -> None:
    for rel in MOVED_MODULE_PATHS:
        report(
            (REPO_ROOT / rel).exists(),
            f"{rel} exists in the optional package",
            "file is absent",
        )
    for rel in ABSENT_ROOT_PATHS:
        report(
            not (REPO_ROOT / rel).exists(),
            f"{rel} is absent from the root package",
            "path exists",
        )
    report(
        (REPO_ROOT / "lakefile.lean").is_file()
        and (REPO_ROOT / "packages/otlp/Otel/Export").is_dir(),
        "path detector positively finds existing lakefile.lean and packages/otlp/Otel/Export",
        "control path missing",
    )
    report(
        not (REPO_ROOT / "packages/__transport_structure_sentinel__").exists(),
        "path detector reports synthetic packages/__transport_structure_sentinel__ absent",
        "sentinel exists",
    )


def check_transport_seam() -> None:
    rel = "packages/otlp/Otel/Export/Transport.lean"
    text, err = load_text(rel)
    if text is None:
        report(False, f"{rel} exists and is readable", err)
        report(False, f"{rel} imports Otel.Export and Otel.Export.Http", err)
        report(False, f"{rel} imports none of Std.Async.TCP/Select/Timer", err)
        report(False, f"{rel} contains no legacy wire-client identifiers", err)
        report(False, f"{rel} contains no chunked/header parser markers", err)
        report(False, f"{rel} alias parser finds all four seam abbreviations", err)
        for name, target in EXPECTED_ALIASES.items():
            report(False, f"{rel} alias {name} -> {target}", err)
        report(False, f"{rel} defines no def/structure/inductive declarations", err)
        return

    report(True, f"{rel} exists and is readable")
    imports = parse_imports(text)
    report(
        "Otel.Export" in imports and "Otel.Export.Http" in imports,
        f"{rel} imports Otel.Export and Otel.Export.Http",
        f"observed imports={imports}",
    )
    legacy_imports = forbidden_modules(imports, LEGACY_IMPORT_ROOTS)
    report(
        not legacy_imports,
        f"{rel} imports none of Std.Async.TCP/Select/Timer",
        f"observed {legacy_imports}",
    )

    cleaned = strip_lean_comments(text)
    symbols = legacy_symbols_in(cleaned)
    report(
        not symbols,
        f"{rel} contains no legacy wire-client identifiers",
        f"observed {symbols}",
    )
    markers = wire_markers_in(cleaned)
    report(
        not markers,
        f"{rel} contains no chunked/header parser markers",
        f"observed {markers}",
    )

    aliases = parse_abbrev_aliases(cleaned)
    missing_aliases = [name for name in EXPECTED_ALIASES if name not in aliases]
    report(
        not missing_aliases,
        f"{rel} alias parser finds all four seam abbreviations",
        f"missing {missing_aliases}",
    )
    for name, target in EXPECTED_ALIASES.items():
        actual = aliases.get(name)
        if actual is None:
            report(False, f"{rel} alias {name} -> {target}", f"abbrev {name} absent")
        else:
            report(
                actual == target,
                f"{rel} alias {name} -> {target}",
                f"observed {actual!r}",
            )

    declarations = parse_declarations(cleaned)
    forbidden_declarations = [
        f"{kind} {name}" for kind, name in declarations if kind != "abbrev"
    ]
    report(
        not forbidden_declarations,
        f"{rel} defines no def/structure/inductive declarations",
        f"observed {forbidden_declarations}",
    )


def check_owned_sources_legacy_symbols() -> None:
    for rel in OWNED_TRANSPORT_SOURCES:
        text, err = load_text(rel)
        if text is None:
            report(False, f"{rel} is readable for the legacy wire-parser/client scan", err)
            continue
        cleaned = strip_lean_comments(text)
        symbols = legacy_symbols_in(cleaned, CROSS_FILE_LEGACY_SYMBOLS)
        markers = wire_markers_in(cleaned)
        observed = symbols + markers
        report(
            not observed,
            f"{rel} contains no legacy wire-parser/client identifiers or markers",
            f"observed {observed}",
        )


def check_seam_types() -> None:
    rel = "packages/otlp/Otel/Export/Http/Types.lean"
    text, err = load_text(rel)
    if text is None:
        report(False, f"{rel} exists and is readable", err)
        report(False, f"{rel} imports only Otel.Export", err)
        report(False, f"{rel} imports Otel.Export", err)
        report(False, f"{rel} imports none of TransportStd/Http/Tls or sc-http-lean", err)
        report(False, f"{rel} structure parser finds HttpRequest, HttpResponse and Transport", err)
        report(False, f"{rel} HttpRequest declares tlsCaFile : Option String := none", err)
        return

    report(True, f"{rel} exists and is readable")
    imports = parse_imports(text)
    report(
        imports == ["Otel.Export"],
        f"{rel} imports only Otel.Export",
        f"observed imports={imports}",
    )
    report(
        "Otel.Export" in imports,
        f"{rel} imports Otel.Export",
        f"observed imports={imports}",
    )
    forbidden = forbidden_modules(imports, ADAPTER_IMPORT_ROOTS)
    leanin_mentions = [module for module in imports if "sc-http-lean" in module]
    report(
        not forbidden and not leanin_mentions,
        f"{rel} imports none of TransportStd/Http/Tls or sc-http-lean",
        f"forbidden={forbidden} sc-http-lean={leanin_mentions}",
    )

    cleaned = strip_lean_comments(text)
    structures = parse_structures(cleaned)
    expected_structures = ["HttpRequest", "HttpResponse", "Transport"]
    missing_structures = [name for name in expected_structures if name not in structures]
    report(
        not missing_structures,
        f"{rel} structure parser finds HttpRequest, HttpResponse and Transport",
        f"missing {missing_structures} observed {sorted(structures)}",
    )
    tls_field = structures.get("HttpRequest", {}).get("tlsCaFile")
    normalized = re.sub(r"\s+", " ", tls_field).strip() if tls_field else None
    report(
        normalized == "Option String := none",
        f"{rel} HttpRequest declares tlsCaFile : Option String := none",
        f"observed {tls_field!r}",
    )


def check_transport_std_adapter() -> None:
    rel = "packages/otlp/Otel/Export/Http/TransportStd.lean"
    text, err = load_text(rel)
    if text is None:
        report(False, f"{rel} exists and is readable", err)
        report(False, f"{rel} imports the upstream adapter module TransportStd", err)
        report(False, f"{rel} defines defaultTransport : Transport", err)
        report(False, f"{rel} drives TransportStd.exchange", err)
        report(False, f"{rel} declaration scanner finds import TransportStd and sendDefault", err)
    else:
        report(True, f"{rel} exists and is readable")
        imports = parse_imports(text)
        rooted = [
            module
            for module in imports
            if module == "TransportStd" or module.startswith("TransportStd.")
        ]
        report(
            rooted == ["TransportStd"],
            f"{rel} imports the upstream adapter module TransportStd",
            f"observed {imports}",
        )
        cleaned = strip_lean_comments(text)
        declared_type = find_def_type(cleaned, "defaultTransport")
        report(
            declared_type == "Transport",
            f"{rel} defines defaultTransport : Transport",
            f"observed type={declared_type!r}",
        )
        report(
            "TransportStd.exchange" in cleaned,
            f"{rel} drives TransportStd.exchange",
            "call not found in comment-stripped source",
        )
        send_default_declared = bool(
            re.search(
                r"^(?:(?:private|protected|public|noncomputable|partial|unsafe)\s+)*"
                r"def\s+sendDefault\b",
                cleaned,
                re.MULTILINE,
            )
        )
        report(
            "TransportStd" in imports and send_default_declared,
            f"{rel} declaration scanner finds import TransportStd and sendDefault",
            f"import={ 'TransportStd' in imports } sendDefault={send_default_declared }",
        )

    rel_http = "packages/otlp/Otel/Export/Http.lean"
    text_http, err_http = load_text(rel_http)
    if text_http is None:
        report(False, f"{rel_http} exists and is readable", err_http)
        report(False, f"{rel_http} imports Otel.Export.Http.Types", err_http)
        report(False, f"{rel_http} imports Otel.Export.Http.TransportStd", err_http)
    else:
        report(True, f"{rel_http} exists and is readable")
        imports_http = parse_imports(text_http)
        report(
            "Otel.Export.Http.Types" in imports_http,
            f"{rel_http} imports Otel.Export.Http.Types",
            f"observed imports={imports_http}",
        )
        report(
            "Otel.Export.Http.TransportStd" in imports_http,
            f"{rel_http} imports Otel.Export.Http.TransportStd",
            f"observed imports={imports_http}",
        )


def check_exporter_defaults() -> None:
    rel = "packages/otlp/Otel/Export/OtlpHttp.lean"
    text, err = load_text(rel)
    if text is None:
        report(False, f"{rel} exists and is readable", err)
        report(False, f"{rel} imports Otel.Export.Transport", err)
        report(False, f"{rel} exporter declarations expose transport parameter defaults", err)
        for name in ("tracesExporter", "logsExporter", "metricsExporter"):
            report(False, f"{rel} {name} transport default is the seam defaultTransport", err)
    else:
        report(True, f"{rel} exists and is readable")
        imports = parse_imports(text)
        report(
            "Otel.Export.Transport" in imports,
            f"{rel} imports Otel.Export.Transport",
            f"observed imports={imports}",
        )
        report(
            "Otel.Otlp" in imports and "Otel.Otlp.Protobuf" in imports,
            f"{rel} imports Otel.Otlp JSON encoders and package Otel.Otlp.Protobuf",
            f"observed imports={imports}",
        )
        cleaned = strip_lean_comments(text)
        defaults: dict[str, str | None] = {}
        for name in ("tracesExporter", "logsExporter", "metricsExporter"):
            params = parse_def_signature_params(cleaned, name)
            defaults[name] = find_transport_default(params)
        missing_defaults = [name for name in defaults if defaults[name] is None]
        report(
            not missing_defaults,
            f"{rel} exporter declarations expose transport parameter defaults",
            f"missing {missing_defaults} observed {defaults}",
        )
        allowed = {"defaultTransport", "Otel.Export.Transport.defaultTransport"}
        for name in ("tracesExporter", "logsExporter", "metricsExporter"):
            value = defaults[name]
            report(
                value in allowed,
                f"{rel} {name} transport default is the seam defaultTransport",
                f"observed {value!r}",
            )


def check_root_install_and_log() -> None:
    synthetic = parse_structures(
        strip_lean_comments(
            "structure Options where\n  transport : Transport := defaultTransport\n"
        )
    )
    report(
        "transport" in synthetic.get("Options", {}),
        "structure parser positively detects a synthetic Options.transport field",
        f"observed structures={synthetic}",
    )

    rel_install = "Otel/Install.lean"
    text_install, err_install = load_text(rel_install)
    if text_install is None:
        report(False, f"{rel_install} exists and is readable", err_install)
        report(False, f"{rel_install} imports no transport/HTTP/TLS module", err_install)
        report(False, f"{rel_install} structure parser finds Options without a transport field", err_install)
    else:
        report(True, f"{rel_install} exists and is readable")
        imports_install = parse_imports(text_install)
        forbidden_install = forbidden_modules(imports_install, TRANSPORT_IMPORT_ROOTS)
        report(
            not forbidden_install,
            f"{rel_install} imports no transport/HTTP/TLS module",
            f"observed forbidden={forbidden_install} imports={imports_install}",
        )
        cleaned_install = strip_lean_comments(text_install)
        structures = parse_structures(cleaned_install)
        options = structures.get("Options")
        has_transport = options is not None and "transport" in options
        report(
            options is not None and not has_transport,
            f"{rel_install} structure parser finds Options without a transport field",
            f"structures={sorted(structures)} fields={sorted(options) if options else None}",
        )

    for rel in ROOT_TRANSPORT_FREE_SOURCES:
        if rel == rel_install:
            continue
        text, err = load_text(rel)
        if text is None:
            report(False, f"{rel} exists and is readable", err)
            report(False, f"{rel} imports no transport/HTTP/TLS module", err)
            continue
        report(True, f"{rel} exists and is readable")
        imports = parse_imports(text)
        forbidden = forbidden_modules(imports, TRANSPORT_IMPORT_ROOTS)
        report(
            not forbidden,
            f"{rel} imports no transport/HTTP/TLS module",
            f"observed forbidden={forbidden} imports={imports}",
        )


def check_api_import_closure() -> None:
    api_root = REPO_ROOT / "packages" / "api"
    files: list[Path] = []
    read_errors: list[tuple[str, str]] = []
    file_imports: list[tuple[str, list[str]]] = []
    try:
        for path in sorted(api_root.rglob("*.lean")):
            rel_parts = path.relative_to(api_root).parts
            if ".lake" in rel_parts:
                continue
            files.append(path)
    except OSError as exc:  # noqa: BLE001 - report unreadable tree as a failed check
        report(False, "packages/api source tree is readable", error_detail(exc))
        return

    all_imports: set[str] = set()
    for path in files:
        rel = path.relative_to(REPO_ROOT).as_posix()
        text, err = load_text(rel)
        if text is None:
            read_errors.append((rel, err))
            continue
        modules = parse_imports(text)
        file_imports.append((rel, modules))
        all_imports.update(modules)

    report(
        not read_errors,
        "packages/api Lean files are readable",
        f"errors={read_errors}",
    )
    scanned = len(files)
    report(
        scanned >= 10
        and "LeanIn.Runtime.Net" in all_imports
        and "Otel.Value" in all_imports,
        "packages/api scan reaches at least 10 Lean files with known imports LeanIn.Runtime.Net and Otel.Value",
        f"scanned={scanned} LeanIn.Runtime.Net={'LeanIn.Runtime.Net' in all_imports} "
        f"Otel.Value={'Otel.Value' in all_imports}",
    )
    forbidden: list[str] = []
    for rel, modules in file_imports:
        for module in forbidden_modules(modules, ADAPTER_IMPORT_ROOTS):
            forbidden.append(f"{rel}: {module}")
    report(
        not forbidden,
        f"packages/api imports contain no TransportStd/Http/Tls modules (scanned {scanned} files, forbidden {len(forbidden)})",
        f"observed {forbidden}",
    )


def main() -> int:
    check_detector_controls()
    check_module_locations()
    check_transport_seam()
    check_owned_sources_legacy_symbols()
    check_seam_types()
    check_transport_std_adapter()
    check_exporter_defaults()
    check_root_install_and_log()
    check_api_import_closure()
    return 0 if not failures else 1


if __name__ == "__main__":
    sys.exit(main())
