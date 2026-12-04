"""Accept loopback TCP connections and record the first byte each client sends.

Usage: python3 -I tests/tls-listener.py <port-file> <log-file>

Writes the bound port to <port-file>, then appends one line per connection to
<log-file>: the first byte as two hex digits, or "eof" when the client sent
nothing. A TLS client's first byte is 16 (a handshake record). The listener
never answers, so the client's handshake fails after its ClientHello.
"""

from __future__ import annotations

import socket
import sys
from pathlib import Path


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    port_file, log_file = Path(sys.argv[1]), Path(sys.argv[2])
    with socket.create_server(("127.0.0.1", 0)) as server:
        server.settimeout(120)
        partial = port_file.with_suffix(".partial")
        partial.write_text(f"{server.getsockname()[1]}\n")
        partial.replace(port_file)
        while True:
            try:
                connection, _ = server.accept()
            except TimeoutError:
                return 0
            with connection:
                connection.settimeout(10)
                try:
                    first = connection.recv(1)
                except TimeoutError:
                    first = b""
                with log_file.open("a") as log:
                    log.write(f"{first.hex() or 'eof'}\n")


if __name__ == "__main__":
    raise SystemExit(main())
