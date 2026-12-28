#!/usr/bin/env python3
"""Loopback plain-HTTP OTLP peer fixture.

Binds an ephemeral port on 127.0.0.1, prints one JSON ready line ``{"addr":"127.0.0.1:<port>"}``
on stdout, records every received HTTP request as one JSON line in the file passed with ``--out``
with ``method``, ``path``, ``headers`` pairs, ``bodyHex`` and ``bodyLength``, and answers ``200
{}`` for ``POST /v1/traces``. Terminates cleanly on SIGTERM/SIGINT or when stdin reaches EOF.
"""

from __future__ import annotations

import argparse
import json
import os
import signal
import socket
import sys
import threading


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True)
    parser.add_argument("--host", default="127.0.0.1")
    return parser.parse_args()


def read_http_request(conn: socket.socket) -> dict | None:
    conn.settimeout(5.0)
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
        "bodyHex": body_bytes.hex(),
        "bodyLength": len(body_bytes),
    }


class Recorder:
    def __init__(self, path: str) -> None:
        self._lock = threading.Lock()
        self._handle = open(path, "w", encoding="utf-8")

    def write(self, record: dict) -> None:
        line = json.dumps(record, separators=(",", ":"), ensure_ascii=False)
        with self._lock:
            self._handle.write(line + "\n")
            self._handle.flush()

    def close(self) -> None:
        with self._lock:
            try:
                self._handle.flush()
                self._handle.close()
            except (OSError, ValueError):
                pass


def main() -> int:
    args = parse_args()
    stop = threading.Event()

    def request_stop(*_args: object) -> None:
        stop.set()

    signal.signal(signal.SIGTERM, request_stop)
    signal.signal(signal.SIGINT, request_stop)

    def watch_stdin() -> None:
        try:
            sys.stdin.buffer.read()
        except OSError:
            pass
        stop.set()

    threading.Thread(target=watch_stdin, daemon=True).start()

    recorder = Recorder(args.out)
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind((args.host, 0))
    server.listen(16)
    server.settimeout(0.2)
    host, port = server.getsockname()[:2]
    print(json.dumps({"addr": f"{host}:{port}"}, separators=(",", ":")), flush=True)

    try:
        while not stop.is_set():
            try:
                conn, _peer = server.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            with conn:
                try:
                    record = read_http_request(conn)
                    if record is None:
                        continue
                    recorder.write(record)
                    if record["method"] == "POST" and record["path"] == "/v1/traces":
                        status = "200 OK"
                        body = b"{}"
                    else:
                        status = "404 Not Found"
                        body = b"not found"
                    response = (
                        f"HTTP/1.1 {status}\r\n"
                        f"Content-Length: {len(body)}\r\n"
                        "Content-Type: application/json\r\n"
                        "Connection: close\r\n"
                        "\r\n"
                    ).encode("latin-1") + body
                    conn.sendall(response)
                except (OSError, ValueError):
                    continue
    finally:
        try:
            server.close()
        except OSError:
            pass
        recorder.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
