#!/usr/bin/env python3
"""A small LAN collector for acceptance results (spec 7.7).

Phones can't write into the repo, so the app's Results screen POSTs a results file here:

    python3 tools/collect.py [--port 8787] [--out results] [--host 0.0.0.0]

    POST /results   body: JSON Lines, header X-Platform-Label: <label>
        Every non-blank line must be a JSON object with `check`, `run` and `pass` keys, and the label
        must match ^[a-z0-9][a-z0-9._-]{0,63}$. All lines are appended to
        <out>/<label>/<YYYY-MM-DD>-<commit7>.jsonl and the answer is 201 {"lines": n, "added": m}.
        Re-sends are idempotent (R-P3-40): only lines whose exact text is not already in the file,
        or earlier in the same POST, are appended; `lines` counts those received, `added` those written.
        Two invocations' lines always differ in detail.session (R-P3-47), so both are kept.
        Otherwise the answer is 400 and nothing is written.
        The date is the UTC date of the POST; commit7 is the first line's addon.source_commit[:7],
        or "unknown" when that is missing, null or not alphanumeric (it names a file).
        Repeated POSTs append to the same file, by the rule above.
        The body must come whole: Content-Length is required (411), must be ASCII digits (400) and
        at most MAX_BODY_BYTES (413), and a body that ends before it is a 400 with nothing written.
        A connection that sends nothing for READ_TIMEOUT_S seconds is dropped, without a reply.
        The dedupe reads the target file whole, so a target over MAX_TARGET_BYTES (64 MiB) is
        refused with 507, nothing written: move it aside, and the next POST starts a new one.
    GET /           200 ok

The collector has no authentication: run it on a trusted LAN only.
"""

from __future__ import annotations

import argparse
import datetime
import http.server
import json
import re
import socketserver
import sys
import threading
from pathlib import Path

LABEL_PATTERN = re.compile(r"^[a-z0-9][a-z0-9._-]{0,63}$")
REQUIRED_KEYS = ("check", "run", "pass")
LABEL_HEADER = "X-Platform-Label"
UNKNOWN_COMMIT = "unknown"
COMMIT_LENGTH = 7
# A full run is a few hundred lines of about 1 KiB; this is far above that.
MAX_BODY_BYTES = 16 * 1024 * 1024
# The largest target file a POST still reads for its dedupe, which holds it in memory under the
# lock: some thousands of runs, so far above what a bench session collects.
MAX_TARGET_BYTES = 64 * 1024 * 1024
# How long a connection may send nothing (each read of the request, its body included) before it
# is dropped, so stalled uploads don't hold handler threads.
READ_TIMEOUT_S = 30.0


class RejectedUpload(Exception):
    """An upload the collector refuses: the HTTP status and the reason."""

    def __init__(self, status: int, reason: str):
        super().__init__(reason)
        self.status = status
        self.reason = reason


def parse_lines(body: bytes) -> list[tuple[str, dict]]:
    """The body's lines as (text, object) pairs, or RejectedUpload(400) naming the first invalid line."""
    try:
        text = body.decode("utf-8")
    except UnicodeDecodeError as error:
        raise RejectedUpload(400, f"the body is not UTF-8: {error}") from error
    lines = []
    for number, raw in enumerate(text.split("\n"), start=1):
        if not raw.strip():
            continue
        try:
            parsed = json.loads(raw)
        except ValueError as error:
            raise RejectedUpload(400, f"line {number} is not JSON: {error}") from error
        if not isinstance(parsed, dict):
            raise RejectedUpload(400, f"line {number} is not a JSON object")
        missing = [key for key in REQUIRED_KEYS if key not in parsed]
        if missing:
            raise RejectedUpload(400, f"line {number} lacks {', '.join(missing)}")
        lines.append((raw.strip(), parsed))
    if not lines:
        raise RejectedUpload(400, "the body has no results lines")
    return lines


def commit_of(first_line: dict) -> str:
    """addon.source_commit[:7] of a results line, or UNKNOWN_COMMIT."""
    addon = first_line.get("addon")
    commit = addon.get("source_commit") if isinstance(addon, dict) else None
    if isinstance(commit, str):
        short = commit[:COMMIT_LENGTH]
        if short.isascii() and short.isalnum():
            return short
    return UNKNOWN_COMMIT


def target_path(out_root: Path, label: str, first_line: dict, today: datetime.date) -> Path:
    return out_root / label / f"{today.isoformat()}-{commit_of(first_line)}.jsonl"


def stored_lines(path: Path) -> set[str]:
    """The lines of a target file, for the dedupe: split on "\\n" only, as they were written, so a
    stored line with a bare CR inside still matches its re-send."""
    if not path.exists():
        return set()
    with path.open("r", encoding="utf-8", newline="") as handle:
        return set(handle.read().split("\n"))


class CollectorServer(http.server.ThreadingHTTPServer):
    """Holds the output folder, and a lock so concurrent POSTs append whole uploads."""

    daemon_threads = True

    def __init__(self, address, handler, out_root: Path, verbose: bool):
        super().__init__(address, handler)
        self.out_root = out_root
        self.verbose = verbose
        self.write_lock = threading.Lock()

    def server_bind(self) -> None:
        # HTTPServer.server_bind() asks DNS for the host's name (getfqdn), which can take half a
        # minute on a machine whose resolver is slow, and the collector has no use for the name.
        socketserver.TCPServer.server_bind(self)
        host, port = self.server_address[:2]
        self.server_name = str(host)
        self.server_port = port


class Handler(http.server.BaseHTTPRequestHandler):
    server: CollectorServer
    # StreamRequestHandler applies it to the connection: a read that waits longer raises
    # TimeoutError, and BaseHTTPRequestHandler drops the connection.
    timeout = READ_TIMEOUT_S

    def do_GET(self) -> None:
        if self.path == "/":
            self._reply(200, b"ok", "text/plain; charset=utf-8")
        else:
            self._reply_json(404, {"error": "not found"})

    def do_POST(self) -> None:
        if self.path != "/results":
            self._reply_json(404, {"error": "not found"})
            return
        try:
            label = self.headers.get(LABEL_HEADER, "")
            if not LABEL_PATTERN.fullmatch(label):
                raise RejectedUpload(400, f"{LABEL_HEADER} must match {LABEL_PATTERN.pattern}")
            lines = parse_lines(self._read_body())
            path = target_path(self.server.out_root, label, lines[0][1], datetime.datetime.now(datetime.timezone.utc).date())
            with self.server.write_lock:
                path.parent.mkdir(parents=True, exist_ok=True)
                if path.exists() and path.stat().st_size > MAX_TARGET_BYTES:
                    raise RejectedUpload(507, f"{path.name} is over {MAX_TARGET_BYTES} bytes; move it aside to collect into a new file")
                known = stored_lines(path)
                fresh = []
                for text, _parsed in lines:
                    if text not in known:
                        known.add(text)
                        fresh.append(text)
                with path.open("a", encoding="utf-8", newline="\n") as handle:
                    for text in fresh:
                        handle.write(text + "\n")
            self._reply_json(201, {"lines": len(lines), "added": len(fresh)})
        except RejectedUpload as rejected:
            self._reply_json(rejected.status, {"error": rejected.reason})

    def _read_body(self) -> bytes:
        length = self.headers.get("Content-Length", "").strip()
        if not length:
            raise RejectedUpload(411, "Content-Length is required")
        # str.isdigit() also takes digits such as "²", which int() refuses.
        if not (length.isascii() and length.isdigit()):
            raise RejectedUpload(400, "Content-Length must be ASCII digits")
        size = int(length)
        if size > MAX_BODY_BYTES:
            raise RejectedUpload(413, f"the body is over {MAX_BODY_BYTES} bytes")
        body = self.rfile.read(size)
        if len(body) < size:
            raise RejectedUpload(400, f"the body ended after {len(body)} of its {size} bytes")
        return body

    def _reply_json(self, status: int, payload: dict) -> None:
        self._reply(status, json.dumps(payload).encode("utf-8"), "application/json")

    def _reply(self, status: int, body: bytes, content_type: str) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format: str, *args) -> None:  # noqa: A002 (the base class's name)
        if self.server.verbose:
            super().log_message(format, *args)


def make_server(port: int, out_root: Path, host: str = "0.0.0.0", verbose: bool = False) -> http.server.ThreadingHTTPServer:
    """A collector on host:port (port 0 picks one) that writes under out_root. Not started."""
    return CollectorServer((host, port), Handler, Path(out_root), verbose)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Collect acceptance results from the app over the LAN.")
    parser.add_argument("--port", type=int, default=8787)
    parser.add_argument("--out", type=Path, default=Path("results"))
    parser.add_argument("--host", default="0.0.0.0", help="the address to listen on (default: all interfaces)")
    args = parser.parse_args(argv)
    try:
        server = make_server(args.port, args.out, args.host, verbose=True)
    except OSError as error:
        print(f"collect: cannot listen on {args.host}:{args.port}: {error}", file=sys.stderr)
        return 1
    print(f"collect: listening on {args.host}:{server.server_address[1]}, writing under {args.out}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("collect: stopped")
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
