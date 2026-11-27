import hashlib
import subprocess
import tempfile
import unittest
from pathlib import Path

from tools import sync_explorer


def _git(repo, *args):
    subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True)


class SyncExplorerTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        tmp = Path(self._tmp.name)
        self.src = tmp / "src"
        self.dest = tmp / "dest"
        self.dest.mkdir()
        (self.src / "demo" / "debugger" / "tests").mkdir(parents=True)
        (self.src / ".gitattributes").write_text("/** export-ignore\n")
        (self.src / "demo" / "debugger" / "a.gd").write_bytes(b"extends Node\r\n# a\n")
        (self.src / "demo" / "debugger" / "tests" / "t.gd").write_bytes(b"# t\n")
        (self.src / "demo" / "node_2d.tscn").write_bytes(b"[gd_scene]\n")
        _git(self.src, "init", "-q")
        _git(self.src, "-c", "user.name=t", "-c", "user.email=t@t", "add", "-A")
        _git(self.src, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "init")
        self.commit = subprocess.run(
            ["git", "-C", str(self.src), "rev-parse", "HEAD"],
            check=True, capture_output=True, text=True,
        ).stdout.strip()

    def test_sync_copies_committed_bytes(self):
        (self.src / "demo" / "debugger" / "a.gd").write_bytes(b"UNCOMMITTED\n")
        written = sync_explorer.sync(self.src, self.commit, self.dest)
        self.assertEqual((self.dest / "godot/debugger/a.gd").read_bytes(), b"extends Node\r\n# a\n")
        self.assertEqual((self.dest / "godot/debugger/tests/t.gd").read_bytes(), b"# t\n")
        self.assertEqual((self.dest / "godot/node_2d.tscn").read_bytes(), b"[gd_scene]\n")
        self.assertIn("godot/debugger/a.gd", written)
        self.assertIn("godot/node_2d.tscn", written)

    def test_manifest_lists_hashes(self):
        sync_explorer.sync(self.src, self.commit, self.dest)
        text = (self.dest / "VENDORED.md").read_text()
        self.assertIn(self.commit, text)
        self.assertIn("Fantety/GDBLE", text)
        self.assertIn("MIT License", text)
        digest = hashlib.sha256(b"# t\n").hexdigest()
        self.assertIn(f"| godot/debugger/tests/t.gd | {digest} |", text)

    def test_check_clean(self):
        sync_explorer.sync(self.src, self.commit, self.dest)
        self.assertEqual(sync_explorer.check(self.dest), [])

    def test_check_detects_local_edit(self):
        sync_explorer.sync(self.src, self.commit, self.dest)
        (self.dest / "godot/debugger/a.gd").write_text("edited\n")
        problems = sync_explorer.check(self.dest)
        self.assertEqual(len(problems), 1)
        self.assertIn("godot/debugger/a.gd", problems[0])
        self.assertIn("edited", problems[0])

    def test_check_detects_extra_and_missing(self):
        sync_explorer.sync(self.src, self.commit, self.dest)
        (self.dest / "godot/debugger/extra.gd").write_text("x\n")
        (self.dest / "godot/debugger/tests/t.gd").unlink()
        problems = "\n".join(sync_explorer.check(self.dest))
        self.assertIn("extra: godot/debugger/extra.gd", problems)
        self.assertIn("missing: godot/debugger/tests/t.gd", problems)

    def test_check_ignores_godot_generated_sidecars(self):
        sync_explorer.sync(self.src, self.commit, self.dest)
        (self.dest / "godot/debugger/a.gd.uid").write_text("uid://abc\n")
        (self.dest / "godot/debugger/tests/t.gd.uid").write_text("uid://def\n")
        (self.dest / "godot/debugger/icon.svg.import").write_text("[remap]\n")
        self.assertEqual(sync_explorer.check(self.dest), [])

    def test_check_still_reports_non_sidecar_extras(self):
        sync_explorer.sync(self.src, self.commit, self.dest)
        (self.dest / "godot/debugger/a.gd.uid").write_text("uid://abc\n")
        (self.dest / "godot/debugger/stray.gd").write_text("x\n")
        self.assertEqual(sync_explorer.check(self.dest), ["extra: godot/debugger/stray.gd"])


if __name__ == "__main__":
    unittest.main()
