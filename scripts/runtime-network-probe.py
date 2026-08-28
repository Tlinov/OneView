#!/usr/bin/env python3
"""Serves one CORS-readable loopback response for the packaged SVG court."""

from __future__ import annotations

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import sys


PROBE_PATH = "/oneview-runtime-network-probe"
PROBE_BODY = b"oneview-network-probe"


class ProbeHandler(BaseHTTPRequestHandler):
    def do_GET(self) -> None:
        if self.path != PROBE_PATH:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(PROBE_BODY)))
        self.end_headers()
        self.wfile.write(PROBE_BODY)

    def log_message(self, _format: str, *args: object) -> None:
        del args


def write_port(path: Path, port: int) -> None:
    temporary = path.with_name(f".{path.name}.{os.getpid()}")
    temporary.write_text(f"{port}\n", encoding="utf-8")
    os.replace(temporary, path)


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: runtime-network-probe.py PORT_FILE")
    port_file = Path(sys.argv[1])
    with ThreadingHTTPServer(("127.0.0.1", 0), ProbeHandler) as server:
        write_port(port_file, server.server_address[1])
        server.serve_forever(poll_interval=0.05)


if __name__ == "__main__":
    main()
