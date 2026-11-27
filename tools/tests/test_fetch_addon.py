import contextlib
import hashlib
import io
import json
import os
import tempfile
from unittest import mock
import unittest
from pathlib import Path

from tools.addon_lock import AddonLock, LockError, load_lock
from tools.fetch_addon import AddonError, fetch, main, verify_addon

COMMIT = "a" * 40
SHA = "b" * 64


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def build_addon(root: Path, source_sha256: str = SHA, release_ready: bool = True) -> Path:
    """Write a fixture addon in the upstream scripts/artifact_provenance.py format."""
    root.mkdir(parents=True, exist_ok=True)
    (root / "gdble.gdextension").write_text("[configuration]\n", encoding="utf-8")
    (root / "android").mkdir(exist_ok=True)
    (root / "android" / "gdble.aar").write_bytes(b"aar")
    info = {
        "schema": 1,
        "version": "0.1.0",
        "source_sha256": source_sha256,
        "release_ready": release_ready,
        "incomplete": [] if release_ready else ["libgdble.linux.x86_64.so: missing"],
        "artifacts": {},
    }
    (root / "BUILD_INFO.json").write_text(
        json.dumps(info, indent=2, sort_keys=True) + "\n", encoding="utf-8", newline="\n"
    )
    write_sums(root)
    return root


def write_sums(root: Path) -> None:
    lines = [
        f"{sha(p.read_bytes())}  {p.relative_to(root).as_posix()}\n"
        for p in sorted(root.rglob("*"))
        if p.is_file() and p.name != "SHA256SUMS"
    ]
    (root / "SHA256SUMS").write_text("".join(lines), encoding="utf-8", newline="\n")


def quiet_main(argv):
    with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
        return main(argv)


class LockTests(unittest.TestCase):
    def load(self, text: str) -> AddonLock:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "addon.lock"
            path.write_text(text, encoding="utf-8")
            return load_lock(path)

    def test_lock_modes_and_errors(self):
        commit = self.load(
            f'source = "commit"\nrepo = "https://github.com/o/r"\ncommit = "{COMMIT}"\nsource_sha256 = "{SHA}"\n'
        )
        self.assertEqual(commit.source, "commit")
        self.assertEqual(commit.commit, COMMIT)
        self.assertIsNone(commit.run_id)
        art = self.load(
            f'source = "artifact"\nrepo = "https://github.com/o/r"\nrun_id = 42\nartifact = "addon"\nsource_sha256 = "{SHA}"\n'
        )
        self.assertEqual((art.run_id, art.artifact), (42, "addon"))
        self.assertIsNone(art.commit)
        repo = 'repo = "https://github.com/o/r"\n'
        for bad in (
            f'source = "commit"\n{repo}commit = "abc"\nsource_sha256 = "{SHA}"\n',
            f'source = "commit"\n{repo}source_sha256 = "{SHA}"\n',
            f'source = "artifact"\n{repo}artifact = "a"\nsource_sha256 = "{SHA}"\n',
            f'source = "artifact"\n{repo}run_id = 1\nsource_sha256 = "{SHA}"\n',
            f'source = "commit"\n{repo}commit = "{COMMIT}"\nsource_sha256 = "zz"\n',
            f'source = "commit"\nrepo = "--upload-pack=x"\ncommit = "{COMMIT}"\nsource_sha256 = "{SHA}"\n',
            f'source = "commit"\nrepo = "http://github.com/o/r"\ncommit = "{COMMIT}"\nsource_sha256 = "{SHA}"\n',
            f'source = "artifact"\n{repo}run_id = 1\nartifact = "--evil"\nsource_sha256 = "{SHA}"\n',
            f'source = "artifact"\n{repo}run_id = 1\nartifact = "a b"\nsource_sha256 = "{SHA}"\n',
            f'source = "bogus"\n{repo}source_sha256 = "{SHA}"\n',
        ):
            with self.subTest(bad=bad), self.assertRaises(LockError):
                self.load(bad)


class VerifyTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = Path(self._tmp.name)

    def test_verify_clean(self):
        addon = build_addon(self.tmp / "a")
        info = verify_addon(addon, SHA)
        self.assertEqual(info["source_sha256"], SHA)
        self.assertEqual(verify_addon(addon, None)["version"], "0.1.0")

    def test_tampered_file_fails(self):
        addon = build_addon(self.tmp / "a")
        (addon / "gdble.gdextension").write_text("tampered", encoding="utf-8")
        with self.assertRaisesRegex(AddonError, "mismatch"):
            verify_addon(addon, SHA)

    def test_unlisted_file_fails(self):
        addon = build_addon(self.tmp / "a")
        (addon / "extra.bin").write_bytes(b"x")
        with self.assertRaisesRegex(AddonError, "extra.bin"):
            verify_addon(addon, SHA)

    def test_missing_listed_file_fails(self):
        addon = build_addon(self.tmp / "a")
        (addon / "android" / "gdble.aar").unlink()
        with self.assertRaises(AddonError) as ctx:
            verify_addon(addon, SHA)
        self.assertIn("android/gdble.aar", str(ctx.exception))

    def test_wrong_source_sha_fails(self):
        addon = build_addon(self.tmp / "a")
        with self.assertRaisesRegex(AddonError, "source_sha256"):
            verify_addon(addon, "c" * 64)

    def test_not_release_ready_fails(self):
        addon = build_addon(self.tmp / "a", release_ready=False)
        with self.assertRaisesRegex(AddonError, "release_ready"):
            verify_addon(addon, SHA)


class HardeningTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = Path(self._tmp.name)

    def test_directory_symlink_fails(self):
        addon = build_addon(self.tmp / "a")
        outside = self.tmp / "outside"
        outside.mkdir()
        (outside / "x.txt").write_text("x", encoding="utf-8")
        os.symlink(outside, addon / "link")
        with self.assertRaisesRegex(AddonError, "symlink"):
            verify_addon(addon, SHA)

    def test_file_symlink_fails_even_if_listed(self):
        addon = build_addon(self.tmp / "a")
        outside = self.tmp / "secret.txt"
        outside.write_text("s", encoding="utf-8")
        os.symlink(outside, addon / "leak.txt")
        write_sums(addon)  # lists the link by its target's hash
        with self.assertRaisesRegex(AddonError, "symlink"):
            verify_addon(addon, SHA)

    def test_nested_sha256sums_is_unlisted(self):
        addon = build_addon(self.tmp / "a")
        (addon / "android" / "SHA256SUMS").write_text("x", encoding="utf-8")
        with self.assertRaisesRegex(AddonError, "android/SHA256SUMS"):
            verify_addon(addon, SHA)

    def _with_entry(self, name: str) -> Path:
        addon = build_addon(self.tmp / "a")
        sums = addon / "SHA256SUMS"
        sums.write_text(sums.read_text(encoding="utf-8") + f"{sha(b'')}  {name}\n", encoding="utf-8")
        return addon

    def test_traversal_entry_fails(self):
        with self.assertRaisesRegex(AddonError, "unsafe"):
            verify_addon(self._with_entry("../outside.txt"), SHA)

    def test_absolute_entry_fails(self):
        with self.assertRaisesRegex(AddonError, "unsafe"):
            verify_addon(self._with_entry("/etc/passwd"), SHA)

    def test_build_info_not_object_fails(self):
        addon = build_addon(self.tmp / "a")
        (addon / "BUILD_INFO.json").write_text("[]", encoding="utf-8")
        write_sums(addon)
        with self.assertRaisesRegex(AddonError, "object"):
            verify_addon(addon, SHA)

    def test_unsafe_dest_refused(self):
        src = build_addon(self.tmp / "src")
        for dest in (Path("/"), Path.home(), Path(__file__).resolve().parents[2], Path(__file__).resolve().parents[3]):
            with self.subTest(dest=dest):
                self.assertEqual(quiet_main(["--path", str(src), "--dest", str(dest)]), 1)

    def test_symlinked_and_shallow_dest_refused(self):
        src = build_addon(self.tmp / "src")
        real = self.tmp / "real"
        real.mkdir()
        link = self.tmp / "godot" / "addons" / "gdble"
        link.parent.mkdir(parents=True)
        os.symlink(real, link)
        self.assertEqual(quiet_main(["--path", str(src), "--dest", str(link)]), 1)
        self.assertEqual(os.listdir(real), [])
        self.assertEqual(quiet_main(["--path", str(src), "--dest", "/gdble"]), 1)

    def test_copy_failure_preserves_old_dest(self):
        src = build_addon(self.tmp / "src")
        dest = self.tmp / "godot" / "addons" / "gdble"
        dest.mkdir(parents=True)
        (dest / "keep.txt").write_text("k", encoding="utf-8")
        with mock.patch("tools.fetch_addon.shutil.copytree", side_effect=OSError("disk full")):
            self.assertEqual(quiet_main(["--path", str(src), "--dest", str(dest)]), 1)
        self.assertEqual((dest / "keep.txt").read_text(encoding="utf-8"), "k")
        self.assertEqual(sorted(os.listdir(dest.parent)), ["gdble"])

    def test_artifact_nested_layouts(self):
        for sub in ("addons/gdble", "gdble"):
            with self.subTest(sub=sub):
                def runner(cmd, **kw):
                    build_addon(Path(cmd[cmd.index("-D") + 1]) / sub)

                lock = AddonLock("artifact", "https://github.com/o/r", None, 1, "addon", SHA)
                dest = self.tmp / sub.replace("/", "_") / "godot" / "addons" / "gdble"
                fetch(lock, dest, runner=runner)
                self.assertTrue((dest / "gdble.gdextension").is_file())


class FetchTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = Path(self._tmp.name)

    def test_path_override_writes_unpinned(self):
        src = build_addon(self.tmp / "src", source_sha256="d" * 64)  # differs from lock
        lock = self.tmp / "addon.lock"
        lock.write_text(
            f'source = "commit"\nrepo = "https://github.com/o/r"\ncommit = "{COMMIT}"\nsource_sha256 = "{SHA}"\n',
            encoding="utf-8",
        )
        dest = self.tmp / "godot" / "addons" / "gdble"
        dest.mkdir(parents=True)
        (dest / "stale.txt").write_text("old", encoding="utf-8")
        rc = quiet_main(["--lock", str(lock), "--path", str(src), "--dest", str(dest)])
        self.assertEqual(rc, 0)
        self.assertTrue((dest / "gdble.gdextension").is_file())
        self.assertFalse((dest / "stale.txt").exists())
        pin = json.loads((self.tmp / "godot" / "app" / "pin.json").read_text(encoding="utf-8"))
        self.assertIs(pin["pinned"], False)
        self.assertEqual(pin["source_sha256"], "d" * 64)

    def test_path_override_still_verifies_hashes(self):
        src = build_addon(self.tmp / "src")
        (src / "gdble.gdextension").write_text("tampered", encoding="utf-8")
        lock = self.tmp / "addon.lock"
        lock.write_text(
            f'source = "commit"\nrepo = "https://github.com/o/r"\ncommit = "{COMMIT}"\nsource_sha256 = "{SHA}"\n',
            encoding="utf-8",
        )
        dest = self.tmp / "godot" / "addons" / "gdble"
        self.assertEqual(quiet_main(["--lock", str(lock), "--path", str(src), "--dest", str(dest)]), 1)
        self.assertFalse(dest.exists())

    def test_commit_mode_commands_and_pin(self):
        calls = []

        def runner(cmd, **kw):
            calls.append(list(cmd))
            if cmd[:2] == ["git", "clone"]:
                tmp = Path(cmd[-1])
                tmp.mkdir(parents=True, exist_ok=True)
            if "checkout" in cmd:
                build_addon(Path(cmd[2]) / "addons" / "gdble")
            return None

        lock = AddonLock("commit", "https://github.com/o/r", COMMIT, None, None, SHA)
        dest = self.tmp / "godot" / "addons" / "gdble"
        self.assertEqual(fetch(lock, dest, runner=runner), dest.resolve())
        self.assertEqual(calls[0][:4], ["git", "clone", "--filter=blob:none", "--no-checkout"])
        self.assertEqual(calls[0][4:6], ["--", "https://github.com/o/r"])
        self.assertEqual(calls[1][3:], ["sparse-checkout", "set", "addons/gdble"])
        self.assertEqual(calls[2][3:], ["checkout", COMMIT])
        pin = json.loads((self.tmp / "godot" / "app" / "pin.json").read_text(encoding="utf-8"))
        self.assertEqual(
            pin,
            {"pinned": True, "source": "commit", "repo": "https://github.com/o/r", "commit": COMMIT,
             "run_id": None, "artifact": None, "source_sha256": SHA},
        )

    def test_artifact_mode_command(self):
        calls = []

        def runner(cmd, **kw):
            calls.append(list(cmd))
            build_addon(Path(cmd[cmd.index("-D") + 1]))

        lock = AddonLock("artifact", "https://github.com/o/r", None, 42, "addon", SHA)
        dest = self.tmp / "godot" / "addons" / "gdble"
        fetch(lock, dest, runner=runner)
        self.assertEqual(calls[0][:3], ["gh", "run", "download"])
        self.assertEqual(calls[0][3], "42")
        self.assertEqual(calls[0][calls[0].index("-R") + 1], "o/r")
        self.assertEqual(calls[0][calls[0].index("-n") + 1], "addon")
        pin = json.loads((self.tmp / "godot" / "app" / "pin.json").read_text(encoding="utf-8"))
        self.assertEqual((pin["pinned"], pin["run_id"], pin["artifact"]), (True, 42, "addon"))

    def test_failed_verify_leaves_dest_untouched(self):
        def runner(cmd, **kw):
            if cmd[:2] == ["git", "clone"]:
                Path(cmd[-1]).mkdir(parents=True, exist_ok=True)
            if "checkout" in cmd:
                build_addon(Path(cmd[2]) / "addons" / "gdble", source_sha256="e" * 64)

        lock = AddonLock("commit", "https://github.com/o/r", COMMIT, None, None, SHA)
        dest = self.tmp / "godot" / "addons" / "gdble"
        dest.mkdir(parents=True)
        (dest / "keep.txt").write_text("k", encoding="utf-8")
        with self.assertRaises(AddonError):
            fetch(lock, dest, runner=runner)
        self.assertTrue((dest / "keep.txt").exists())


if __name__ == "__main__":
    unittest.main()
