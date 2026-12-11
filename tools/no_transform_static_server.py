#!/usr/bin/env python3
"""Serve one generated public pack without CDN content transformation."""

from __future__ import annotations

import argparse
import functools
import http.server
from pathlib import Path


class NoTransformHandler(http.server.SimpleHTTPRequestHandler):
    def end_headers(self) -> None:
        self.send_header("Cache-Control", "no-transform, public, max-age=300")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        super().end_headers()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--directory", required=True, type=Path)
    parser.add_argument("--port", required=True, type=int)
    args = parser.parse_args()
    if args.directory.is_symlink() or not args.directory.is_dir() or args.port not in range(1, 65536):
        return 64
    handler = functools.partial(NoTransformHandler, directory=str(args.directory.resolve()))
    http.server.ThreadingHTTPServer(("127.0.0.1", args.port), handler).serve_forever()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
