#!/usr/bin/env python3
"""Loopback AF_UNIX/SOCK_DGRAM peer for the optional journald sink smoke checks.

The peer is stdlib-only and binds an explicit temporary Unix-domain datagram socket. Once bound,
the socket path is the readiness signal for the harness. It receives exactly <count> datagrams
within a finite timeout, rejects any unexpected extra datagram during a short drain window, and
records each datagram as a little-endian u64 length followed by the exact datagram bytes in the
temporary output file. It exits 0 only for the configured outcome and nonzero on timeout, extra
datagram or I/O failure. It never touches /run/systemd/journal/socket or any external network.
"""

import os
import socket
import struct
import sys


def fail(message):
    print(f"journald_peer: {message}", file=sys.stderr, flush=True)
    return 1


def main(argv):
    if len(argv) != 5:
        return fail("usage: journald_peer.py <socket_path> <output_path> <count> <timeout>")
    socket_path, output_path, count_text, timeout_text = argv[1:]
    try:
        count = int(count_text)
        timeout = float(timeout_text)
    except ValueError:
        return fail("count and timeout must be numeric")
    if count < 0 or timeout <= 0:
        return fail("count must be nonnegative and timeout positive")
    if socket_path == "/run/systemd/journal/socket":
        return fail("refusing to bind the system journald socket path")
    if os.path.exists(socket_path):
        return fail(f"socket path already exists: {socket_path}")
    if len(socket_path.encode("utf-8")) >= 108:
        return fail(f"socket path too long for sockaddr_un: {len(socket_path)} bytes")

    sock = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
    try:
        sock.bind(socket_path)
        # The socket path now exists as the readiness signal; receive the expected datagrams.
        with open(output_path, "wb") as out:
            if count > 0:
                sock.settimeout(timeout)
                for index in range(count):
                    try:
                        data, _ = sock.recvfrom(1 << 20)
                    except socket.timeout:
                        return fail(f"timed out waiting for datagram {index + 1}/{count}")
                    out.write(struct.pack("<Q", len(data)))
                    out.write(data)
                    out.flush()

            drain_timeout = timeout if count == 0 else min(0.25, timeout)
            sock.settimeout(drain_timeout)
            try:
                extra, _ = sock.recvfrom(1 << 20)
            except socket.timeout:
                extra = None
            if extra is not None:
                return fail(f"unexpected extra datagram of {len(extra)} bytes")
        return 0
    except OSError as error:
        return fail(f"socket/io failure: {error}")
    finally:
        try:
            sock.close()
        except OSError:
            pass
        try:
            os.unlink(socket_path)
        except OSError:
            pass


if __name__ == "__main__":
    sys.exit(main(sys.argv))
