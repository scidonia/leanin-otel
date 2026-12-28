#!/usr/bin/env python3
"""Loopback-only TLS OTLP/HTTP collector fixture.

Binds an ephemeral port on 127.0.0.1, serves the committed server certificate (SAN
DNS:localhost), prints one JSON ready line ``{"addr":"127.0.0.1:<port>"}`` on stdout
after listening, and appends one JSON line per captured HTTP request to the file passed
with ``--out``. Modes: ``ok`` answers 200 ``{}`` for POST ``/v1/{traces,logs,metrics}``
(and 503 ``busy`` for ``/status/503``), ``status503`` answers 503 ``busy`` for every
request, and ``stall`` completes the TLS handshake, records the request, and never sends
an HTTP response. Terminates cleanly on SIGTERM/SIGINT or, with ``--watch-stdin``, on
stdin EOF.
"""

from __future__ import annotations

import argparse
import json
import os
import signal
import socket
import ssl
import sys
import threading


def parse_args() -> argparse.Namespace:
    here = os.path.dirname(os.path.abspath(__file__))
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cert", default=os.path.join(here, "certs", "server.crt"))
    parser.add_argument("--key", default=os.path.join(here, "certs", "server.key"))
    parser.add_argument("--mode", choices=("ok", "status503", "stall"), default="ok")
    parser.add_argument("--out", required=True)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--watch-stdin", action="store_true")
    return parser.parse_args()


def read_http_request(conn: ssl.SSLSocket, timeout: float) -> dict | None:
    conn.settimeout(timeout)
    data = bytearray()
    while b"\r\n\r\n" not in data:
        chunk = conn.recv(65536)
        if not chunk:
            return None
        data.extend(chunk)
        if len(data) > 4 * 1024 * 1024:
            return None
    head_end = data.index(b"\r\n\r\n") + 4
    lines = bytes(data[:head_end]).split(b"\r\n")
    request_line = lines[0].decode("latin-1")
    parts = request_line.split(" ")
    if len(parts) != 3:
        return None
    method, path, _version = parts
    headers: list[list[str]] = []
    content_length = 0
    for line in lines[1:]:
        if not line or b":" not in line:
            continue
        name_b, value_b = line.split(b":", 1)
        name = name_b.decode("latin-1").strip()
        value = value_b.decode("latin-1").strip()
        headers.append([name, value])
        if name.lower() == "content-length":
            try:
                content_length = int(value)
            except ValueError:
                content_length = 0
    body = bytearray(data[head_end:])
    while len(body) < content_length:
        chunk = conn.recv(65536)
        if not chunk:
            break
        body.extend(chunk)
    body_bytes = bytes(body[:content_length])
    return {
        "method": method,
        "path": path,
        "headers": headers,
        "bodyBytes": len(body_bytes),
        "body": body_bytes.decode("utf-8", errors="replace"),
    }


def decide_response(mode: str, path: str) -> tuple[int, str, bytes]:
    if mode == "status503":
        return (503, "Service Unavailable", b"busy")
    if path == "/status/503" or path.startswith("/status/503?"):
        return (503, "Service Unavailable", b"busy")
    if path in ("/v1/traces", "/v1/logs", "/v1/metrics"):
        return (200, "OK", b"{}")
    return (404, "Not Found", b"not found")


class Recorder:
    def __init__(self, path: str) -> None:
        self._lock = threading.Lock()
        self._handle = open(path, "w", encoding="utf-8")

    def write(self, record: dict) -> None:
        line = json.dumps(record, separators=(",", ":"), ensure_ascii=False)
        with self._lock:
            try:
                self._handle.write(line + "\n")
                self._handle.flush()
            except (OSError, ValueError):
                pass

    def close(self) -> None:
        with self._lock:
            try:
                self._handle.flush()
                self._handle.close()
            except (OSError, ValueError):
                pass


def handle_connection(
    raw_conn: socket.socket,
    context: ssl.SSLContext,
    args: argparse.Namespace,
    stop_event: threading.Event,
    recorder: Recorder,
) -> None:
    conn: ssl.SSLSocket | None = None
    try:
        raw_conn.settimeout(5.0)
        conn = context.wrap_socket(raw_conn, server_side=True)
        request = read_http_request(conn, 5.0)
        if request is None:
            return
        recorder.write(request)
        if args.mode == "stall":
            while not stop_event.is_set():
                try:
                    conn.settimeout(0.1)
                    chunk = conn.recv(4096)
                    if chunk == b"":
                        break
                except socket.timeout:
                    continue
                except OSError:
                    break
            return
        status, reason, body = decide_response(args.mode, request["path"])
        head = (
            f"HTTP/1.1 {status} {reason}\r\n"
            "Content-Type: application/json\r\n"
            f"Content-Length: {len(body)}\r\n"
            "Connection: close\r\n\r\n"
        ).encode("ascii")
        conn.sendall(head + body)
    except (ssl.SSLError, OSError, ValueError):
        pass
    finally:
        try:
            if conn is not None:
                conn.close()
        except OSError:
            pass
        try:
            raw_conn.close()
        except OSError:
            pass


def main() -> int:
    args = parse_args()
    stop_event = threading.Event()
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(certfile=args.cert, keyfile=args.key)
    out_dir = os.path.dirname(os.path.abspath(args.out))
    if out_dir:
        os.makedirs(out_dir, exist_ok=True)
    recorder = Recorder(args.out)
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind((args.host, 0))
    server.listen(16)
    server.settimeout(0.2)
    port = server.getsockname()[1]

    def request_stop(*_unused: object) -> None:
        stop_event.set()
        try:
            server.close()
        except OSError:
            pass

    signal.signal(signal.SIGTERM, request_stop)
    signal.signal(signal.SIGINT, request_stop)

    if args.watch_stdin:
        def watch_stdin() -> None:
            try:
                os.read(0, 1)
            except OSError:
                pass
            request_stop()

        threading.Thread(target=watch_stdin, daemon=True).start()

    print(json.dumps({"addr": f"127.0.0.1:{port}"}), flush=True)
    try:
        while not stop_event.is_set():
            try:
                raw_conn, _ = server.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            threading.Thread(
                target=handle_connection,
                args=(raw_conn, context, args, stop_event, recorder),
                daemon=True,
            ).start()
    finally:
        stop_event.set()
        try:
            server.close()
        except OSError:
            pass
        recorder.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
