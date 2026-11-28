import json
import socket
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path
from unittest import mock

from tools import collect
from tools.collect import Handler, main, make_server

COMMIT = "0123456789abcdef"


def result_line(check="T05", run=1, passed=True, commit=COMMIT):
    return json.dumps({"check": check, "run": run, "pass": passed, "addon": {"source_commit": commit}})


class CollectorTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.out = Path(self.temp.name)
        self.server = make_server(0, self.out, host="127.0.0.1")
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self.thread.join)
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.base = f"http://127.0.0.1:{self.server.server_address[1]}"

    def post(self, body, label="macos-arm64"):
        headers = {} if label is None else {"X-Platform-Label": label}
        request = urllib.request.Request(self.base + "/results", data=body.encode("utf-8"), headers=headers, method="POST")
        try:
            with urllib.request.urlopen(request) as reply:
                return reply.status, json.loads(reply.read())
        except urllib.error.HTTPError as error:
            return error.code, json.loads(error.read())

    def written(self):
        return sorted(path for path in self.out.rglob("*") if path.is_file())

    def raw(self, head: bytes, body: bytes, close_write: bool = True, wait_s: float = 5.0) -> bytes:
        """Sends a POST /results as raw bytes, `head` holding its headers, and returns what the
        collector answered before it closed the connection. Without close_write the client keeps
        the connection open, as a stalled upload would."""
        request = b"POST /results HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Platform-Label: macos-arm64\r\n" + head + b"\r\n" + body
        with socket.create_connection(("127.0.0.1", self.server.server_address[1]), timeout=wait_s) as sock:
            sock.sendall(request)
            if close_write:
                sock.shutdown(socket.SHUT_WR)
            reply = b""
            while chunk := sock.recv(65536):
                reply += chunk
            return reply

    def test_post_writes_file(self):
        body = result_line("T05", 1) + "\n" + result_line("T05", 2, False) + "\n"
        status, payload = self.post(body)
        self.assertEqual((201, {"lines": 2, "added": 2}), (status, payload))
        files = self.written()
        self.assertEqual(1, len(files))
        self.assertEqual("macos-arm64", files[0].parent.name)
        self.assertRegex(files[0].name, r"^\d{4}-\d{2}-\d{2}-0123456\.jsonl$")
        self.assertEqual(body, files[0].read_text(encoding="utf-8"))

    def test_resend_adds_only_new_lines(self):
        """R-P3-40: sending a file again must not double-count it."""
        first = result_line("T05", 1) + "\n" + result_line("T05", 2) + "\n"
        self.assertEqual((201, {"lines": 2, "added": 2}), self.post(first))
        extended = first + result_line("M01", 1) + "\n"
        self.assertEqual((201, {"lines": 3, "added": 1}), self.post(extended))
        self.assertEqual((201, {"lines": 3, "added": 0}), self.post(extended))
        files = self.written()
        self.assertEqual(1, len(files))
        self.assertEqual(extended, files[0].read_text(encoding="utf-8"))

    def test_two_invocations_lines_are_both_kept(self):
        """FW-4 (Codex CX10, R-P3-47): two quick invocations can write lines alike in every field,
        ts to the second included, but detail.session. The dedupe keeps both, and a re-send of
        either still adds nothing."""
        lines = [json.dumps({"check": "T00", "run": 1, "pass": True, "ms": 0, "detail": {"session": session},
                             "addon": {"source_commit": COMMIT}, "ts": "2026-11-28T10:00:00Z"})
                 for session in ("20261128T100000Z-0000000a", "20261128T100000Z-0000000b")]
        self.assertEqual((201, {"lines": 1, "added": 1}), self.post(lines[0] + "\n"))
        self.assertEqual((201, {"lines": 1, "added": 1}), self.post(lines[1] + "\n"))
        both = lines[0] + "\n" + lines[1] + "\n"
        self.assertEqual((201, {"lines": 2, "added": 0}), self.post(both))
        self.assertEqual(both, self.written()[0].read_text(encoding="utf-8"))

    def test_duplicate_lines_within_one_post_are_added_once(self):
        line = result_line("T05", 1)
        self.assertEqual((201, {"lines": 2, "added": 1}), self.post(line + "\n" + line + "\n"))

    def test_repeated_posts_append_to_the_same_file(self):
        self.post(result_line("T05", 1))
        self.post(result_line("T06", 1) + "\n\n")
        files = self.written()
        self.assertEqual(1, len(files))
        self.assertEqual(["T05", "T06"], [json.loads(text)["check"] for text in files[0].read_text().splitlines()])

    def test_malformed_line_rejected_nothing_written(self):
        for body in (result_line() + "\nnot json\n", result_line() + '\n{"check": "T05", "run": 1}\n', result_line() + "\n[1]\n", "\n"):
            with self.subTest(body=body):
                status, payload = self.post(body)
                self.assertEqual(400, status)
                self.assertIn("error", payload)
                self.assertEqual([], self.written())

    def test_bad_label_rejected(self):
        for label in ("../x", "A", ".hidden", "a/b", "", "x" * 65, None):
            with self.subTest(label=label):
                status, _ = self.post(result_line(), label)
                self.assertEqual(400, status)
                self.assertEqual([], self.written())

    def test_short_body_is_rejected(self):
        """FW-12 (Codex CX9): an upload that ends before its Content-Length writes nothing."""
        body = (result_line("T05", 1) + "\n" + result_line("T05", 2) + "\n").encode("utf-8")
        reply = self.raw(b"Content-Length: %d\r\n" % (len(body) + 100), body)
        self.assertTrue(reply.startswith(b"HTTP/1.0 400 "), reply)
        self.assertIn(b"the body ended after", reply)
        self.assertEqual([], self.written())

    def test_content_length_must_be_ascii_digits(self):
        """FW-12 (M7-5): "²" passes str.isdigit() but not int(); it is a 400, and the collector
        goes on serving."""
        for length in ("²".encode("latin-1"), b"12a", b"-5"):
            with self.subTest(length=length):
                reply = self.raw(b"Content-Length: " + length + b"\r\n", result_line().encode("utf-8"))
                self.assertTrue(reply.startswith(b"HTTP/1.0 400 "), reply)
                self.assertIn(b"ASCII digits", reply)
                self.assertEqual([], self.written())
        reply = self.raw(b"", result_line().encode("utf-8"))
        self.assertTrue(reply.startswith(b"HTTP/1.0 411 "), reply)
        self.assertEqual((201, {"lines": 1, "added": 1}), self.post(result_line()))

    def test_stalled_upload_is_dropped(self):
        """FW-12 (Codex CX7): every connection has a read timeout, Handler.timeout, so one that
        stops sending is dropped, without a reply and without writing what came. (The test shortens
        the timeout to see it happen.)"""
        self.assertEqual(collect.READ_TIMEOUT_S, Handler.timeout)
        self.assertTrue(0 < Handler.timeout <= 60, Handler.timeout)
        body = (result_line() + "\n").encode("utf-8")
        with mock.patch.object(Handler, "timeout", 0.5):
            started = time.monotonic()
            try:
                reply = self.raw(b"Content-Length: %d\r\n" % (len(body) + 100), body, close_write=False, wait_s=3.0)
            except TimeoutError:
                self.fail("the collector kept the stalled connection open for 3 s")
            elapsed = time.monotonic() - started
        self.assertEqual(b"", reply)
        self.assertLess(elapsed, 2.5)
        self.assertEqual([], self.written())

    def test_target_over_the_cap_is_refused(self):
        """FW-12 (Codex CX8): the dedupe reads the target whole, so a target over MAX_TARGET_BYTES
        gets 507 and nothing is added; a smaller one is still collected."""
        first = result_line("T05", 1) + "\n"
        with mock.patch.object(collect, "MAX_TARGET_BYTES", len(first.encode("utf-8")) + 10):
            self.assertEqual((201, {"lines": 1, "added": 1}), self.post(first))
            self.assertEqual((201, {"lines": 1, "added": 1}), self.post(result_line("T05", 2) + "\n"))
            before = self.written()[0].read_bytes()
            status, payload = self.post(result_line("T05", 3) + "\n")
            self.assertEqual(507, status)
            self.assertIn("move it aside", payload["error"])
            self.assertEqual(before, self.written()[0].read_bytes())

    def test_a_stored_bare_cr_still_dedupes(self):
        """FW-12 (M7-9): a bare CR is JSON whitespace, so a line may hold one. Read back with
        universal newlines it split in two, and every re-send added it again."""
        line = '{"check": "T05",\r"run": 1, "pass": true, "addon": {"source_commit": "%s"}}' % COMMIT
        self.assertEqual((201, {"lines": 1, "added": 1}), self.post(line + "\n"))
        self.assertEqual((201, {"lines": 1, "added": 0}), self.post(line + "\n"))
        self.assertEqual((line + "\n").encode("utf-8"), self.written()[0].read_bytes())

    def test_get_health(self):
        with urllib.request.urlopen(self.base + "/") as reply:
            self.assertEqual((200, b"ok"), (reply.status, reply.read()))

    def test_unknown_or_unsafe_commit_names_the_file_unknown(self):
        for commit in (None, "", "../../etc", "ab"):
            with self.subTest(commit=commit):
                self.post(result_line(commit=commit))
        names = {path.name[11:] for path in self.written()}
        self.assertEqual({"unknown.jsonl", "ab.jsonl"}, names)

    def test_other_paths_are_not_found(self):
        request = urllib.request.Request(self.base + "/elsewhere", data=b"x", method="POST")
        with self.assertRaises(urllib.error.HTTPError) as caught:
            urllib.request.urlopen(request)
        self.assertEqual(404, caught.exception.code)


class MainTests(unittest.TestCase):
    def test_port_in_use_is_reported(self):
        with tempfile.TemporaryDirectory() as temp:
            server = make_server(0, Path(temp), host="127.0.0.1")
            self.addCleanup(server.server_close)
            self.assertEqual(1, main(["--port", str(server.server_address[1]), "--out", temp, "--host", "127.0.0.1"]))


if __name__ == "__main__":
    unittest.main()
