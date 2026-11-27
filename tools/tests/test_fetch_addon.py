import contextlib
import hashlib
import io
import json
import os
import subprocess
import tempfile
from unittest import mock
import unittest
from pathlib import Path

from tools.addon_lock import AddonLock, LockError, load_lock
from tools import fetch_addon
from tools.fetch_addon import AddonError, fetch, install_local, main, verify_addon

COMMIT = "a" * 40
SHA = "b" * 64
HEAD_SHA = "c" * 40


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


def old_install(tmp: Path) -> tuple[Path, Path]:
    """An installed addon and its pin.json, as an earlier fetch left them."""
    dest = tmp / "godot" / "addons" / "gdble"
    dest.mkdir(parents=True)
    (dest / "gdble.gdextension").write_text("old\n", encoding="utf-8")
    pin = tmp / "godot" / "app" / "pin.json"
    pin.parent.mkdir(parents=True)
    pin.write_text('{"pinned": true, "commit": "old"}\n', encoding="utf-8")
    return dest, pin


def artifact_runner(calls: list, layout: str = "", head_sha: str = HEAD_SHA):
    """Fake `gh`: `run view` reports head_sha; `run download` writes an addon under layout."""

    def runner(cmd, **kw):
        calls.append(list(cmd))
        if cmd[:3] == ["gh", "run", "view"]:
            return subprocess.CompletedProcess(cmd, 0, stdout=json.dumps({"headSha": head_sha}) + "\n", stderr="")
        build_addon(Path(cmd[cmd.index("-D") + 1]) / layout)
        return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")

    return runner


def tree_bytes(root: Path) -> dict[str, bytes]:
    return {p.relative_to(root).as_posix(): p.read_bytes() for p in sorted(root.rglob("*")) if p.is_file()}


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
        dest, _ = old_install(self.tmp)
        with mock.patch("tools.fetch_addon.shutil.copyfileobj", side_effect=OSError("disk full")):
            self.assertEqual(quiet_main(["--path", str(src), "--dest", str(dest)]), 1)
        self.assertEqual((dest / "gdble.gdextension").read_text(encoding="utf-8"), "old\n")
        self.assertEqual(sorted(os.listdir(dest.parent)), ["gdble"])

    def test_artifact_nested_layouts(self):
        for sub in ("addons/gdble", "gdble"):
            with self.subTest(sub=sub):
                lock = AddonLock("artifact", "https://github.com/o/r", None, 1, "addon", SHA)
                dest = self.tmp / sub.replace("/", "_") / "godot" / "addons" / "gdble"
                fetch(lock, dest, runner=artifact_runner([], sub))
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
        dest, _ = old_install(self.tmp)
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

    def test_artifact_mode_commands_and_pin(self):
        calls = []
        lock = AddonLock("artifact", "https://github.com/o/r", None, 42, "addon", SHA)
        dest = self.tmp / "godot" / "addons" / "gdble"
        fetch(lock, dest, runner=artifact_runner(calls))
        self.assertEqual(calls[0], ["gh", "run", "view", "42", "-R", "o/r", "--json", "headSha"])
        self.assertEqual(calls[1][:4], ["gh", "run", "download", "42"])
        self.assertEqual(calls[1][calls[1].index("-R") + 1], "o/r")
        self.assertEqual(calls[1][calls[1].index("-n") + 1], "addon")
        pin = json.loads((self.tmp / "godot" / "app" / "pin.json").read_text(encoding="utf-8"))
        # P3's results take addon.source_commit from pin.json's commit: here, the run's headSha.
        self.assertEqual(
            pin,
            {"pinned": True, "source": "artifact", "repo": "https://github.com/o/r", "commit": HEAD_SHA,
             "run_id": 42, "artifact": "addon", "source_sha256": SHA},
        )

    def test_artifact_mode_refuses_a_bad_head_sha(self):
        for head_sha in ("", "abc", "C" * 40, None):
            with self.subTest(head_sha=head_sha):
                lock = AddonLock("artifact", "https://github.com/o/r", None, 42, "addon", SHA)
                dest, pin = old_install(self.tmp / f"bad-{head_sha}")
                with self.assertRaisesRegex(AddonError, "headSha"):
                    fetch(lock, dest, runner=artifact_runner([], head_sha=head_sha))
                self.assertEqual((dest / "gdble.gdextension").read_text(encoding="utf-8"), "old\n")
                self.assertEqual(json.loads(pin.read_text(encoding="utf-8"))["commit"], "old")

    def test_failed_verify_leaves_dest_untouched(self):
        def runner(cmd, **kw):
            if cmd[:2] == ["git", "clone"]:
                Path(cmd[-1]).mkdir(parents=True, exist_ok=True)
            if "checkout" in cmd:
                build_addon(Path(cmd[2]) / "addons" / "gdble", source_sha256="e" * 64)

        lock = AddonLock("commit", "https://github.com/o/r", COMMIT, None, None, SHA)
        dest, pin = old_install(self.tmp)
        with self.assertRaisesRegex(AddonError, "source_sha256"):
            fetch(lock, dest, runner=runner)
        self.assertEqual((dest / "gdble.gdextension").read_text(encoding="utf-8"), "old\n")
        self.assertEqual(json.loads(pin.read_text(encoding="utf-8"))["commit"], "old")


class StagingTests(unittest.TestCase):
    """F3: what gets installed is the staged copy that was verified, never the live source."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = Path(self._tmp.name)

    def test_source_changed_after_verification_is_not_installed(self):
        src = build_addon(self.tmp / "src")
        original = tree_bytes(src)
        dest = self.tmp / "godot" / "addons" / "gdble"
        verified = []
        real_verify = fetch_addon.verify_addon

        def verify_then_rebuild_source(addon_dir, expected):
            info = real_verify(addon_dir, expected)
            verified.append(Path(addon_dir))
            # A concurrent rebuild replaces the source right after verification passed.
            (src / "gdble.gdextension").write_text("rebuilt\n", encoding="utf-8")
            (src / "extra.bin").write_bytes(b"new")
            return info

        with mock.patch("tools.fetch_addon.verify_addon", side_effect=verify_then_rebuild_source):
            install_local(src, dest)
        self.assertEqual(len(verified), 1)
        self.assertNotEqual(verified[0].resolve(), src.resolve(), "verification must read the staged copy")
        self.assertTrue(verified[0].resolve().is_relative_to(dest.parent.resolve()), verified[0])
        self.assertEqual(tree_bytes(dest), original)
        verify_addon(dest, SHA)
        self.assertEqual(sorted(os.listdir(dest.parent)), ["gdble"])

    def test_provenance_comes_from_the_staged_build_info(self):
        src = build_addon(self.tmp / "src", source_sha256="d" * 64)
        dest = self.tmp / "godot" / "addons" / "gdble"
        real_verify = fetch_addon.verify_addon

        def verify_then_change_source(addon_dir, expected):
            info = real_verify(addon_dir, expected)
            build_addon(src, source_sha256="e" * 64)
            return info

        with mock.patch("tools.fetch_addon.verify_addon", side_effect=verify_then_change_source):
            install_local(src, dest)
        pin = json.loads((self.tmp / "godot" / "app" / "pin.json").read_text(encoding="utf-8"))
        self.assertEqual(pin["source_sha256"], "d" * 64)
        self.assertEqual(json.loads((dest / "BUILD_INFO.json").read_text(encoding="utf-8"))["source_sha256"], "d" * 64)

    def test_symlink_in_source_is_refused_while_copying(self):
        src = build_addon(self.tmp / "src")
        outside = self.tmp / "secret.txt"
        outside.write_text("s", encoding="utf-8")
        os.symlink(outside, src / "android" / "leak.txt")
        write_sums(src)
        dest, pin = old_install(self.tmp)
        with mock.patch("tools.fetch_addon.verify_addon", side_effect=AssertionError("verified a tree with a symlink")):
            with self.assertRaisesRegex(AddonError, "symlink.*android/leak.txt"):
                install_local(src, dest)
        self.assertEqual(tree_bytes(dest), {"gdble.gdextension": b"old\n"})
        self.assertEqual(sorted(os.listdir(dest.parent)), ["gdble"])

    def test_fetched_addon_outside_the_download_is_refused(self):
        outside = build_addon(self.tmp / "elsewhere" / "gdble")

        def runner(cmd, **kw):
            if cmd[:2] == ["git", "clone"]:
                Path(cmd[-1]).mkdir(parents=True)
            if "checkout" in cmd:
                os.symlink(outside.parent, Path(cmd[2]) / "addons")

        lock = AddonLock("commit", "https://github.com/o/r", COMMIT, None, None, SHA)
        dest, _ = old_install(self.tmp)
        with self.assertRaisesRegex(AddonError, "outside"):
            fetch(lock, dest, runner=runner)
        self.assertEqual(tree_bytes(dest), {"gdble.gdextension": b"old\n"})


class PinRollbackTests(unittest.TestCase):
    """F4: the addon and pin.json are replaced together, or neither is."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        # Resolved, as fetch_addon resolves dest: the mocks below compare paths it passes to os.rename.
        self.tmp = Path(self._tmp.name).resolve()

    def _assert_old_state(self, dest: Path, pin: Path) -> None:
        self.assertEqual(tree_bytes(dest), {"gdble.gdextension": b"old\n"})
        self.assertEqual(pin.read_text(encoding="utf-8"), '{"pinned": true, "commit": "old"}\n')
        self.assertEqual(sorted(os.listdir(dest.parent)), ["gdble"], "no staging or backup left behind")
        self.assertEqual(sorted(os.listdir(pin.parent)), ["pin.json"], "no staging or backup left behind")

    def test_failed_pin_write_rolls_back_the_addon(self):
        src = build_addon(self.tmp / "src")
        dest, pin = old_install(self.tmp)
        real_rename = os.rename
        failed = []

        def fail_new_pin_once(source, target, *args, **kwargs):
            if Path(target) == pin and not failed:
                failed.append(source)
                raise OSError("read-only metadata")
            return real_rename(source, target, *args, **kwargs)

        with mock.patch("tools.fetch_addon.os.rename", side_effect=fail_new_pin_once):
            self.assertEqual(quiet_main(["--path", str(src), "--dest", str(dest)]), 1)
        self.assertTrue(failed, "the new pin.json was never moved into place")
        self._assert_old_state(dest, pin)

    def test_backup_is_kept_when_it_cannot_be_put_back(self):
        src = build_addon(self.tmp / "src")
        dest, pin = old_install(self.tmp)
        real_rename = os.rename

        def pin_path_unwritable(source, target, *args, **kwargs):
            if Path(target) == pin:
                raise OSError("read-only metadata")
            return real_rename(source, target, *args, **kwargs)

        with mock.patch("tools.fetch_addon.os.rename", side_effect=pin_path_unwritable):
            with self.assertRaisesRegex(fetch_addon.RollbackError, "could not put back") as ctx:
                install_local(src, dest)
        self.assertEqual(tree_bytes(dest), {"gdble.gdextension": b"old\n"}, "the old addon is back")
        kept = [p for p in pin.parent.iterdir() if p.name.startswith(".pin-new-")]
        self.assertEqual(len(kept), 1, "the old pin.json's backup must survive a failed restore")
        self.assertEqual((kept[0] / "old").read_text(encoding="utf-8"), '{"pinned": true, "commit": "old"}\n')
        self.assertIn(str(kept[0] / "old"), str(ctx.exception))

    def test_failed_pin_staging_leaves_both_untouched(self):
        src = build_addon(self.tmp / "src")
        dest, pin = old_install(self.tmp)
        with mock.patch("tools.fetch_addon.Path.write_text", side_effect=OSError("disk full")):
            self.assertEqual(quiet_main(["--path", str(src), "--dest", str(dest)]), 1)
        self._assert_old_state(dest, pin)

    def test_interrupt_between_replacements_rolls_back(self):
        src = build_addon(self.tmp / "src")
        dest, pin = old_install(self.tmp)
        real_rename = os.rename

        def interrupt_on_pin_backup(source, target, *args, **kwargs):
            if Path(source) == pin:
                raise KeyboardInterrupt
            return real_rename(source, target, *args, **kwargs)

        with mock.patch("tools.fetch_addon.os.rename", side_effect=interrupt_on_pin_backup):
            with self.assertRaises(KeyboardInterrupt):
                install_local(src, dest)
        self._assert_old_state(dest, pin)

    def test_interrupt_just_after_any_rename_restores_the_old_install(self):
        """R-P2-29: SIGINT lands right after a rename returns, before the code that follows it."""
        moves = ["addon to backup", "new addon to dest", "pin to backup", "new pin to pin.json"]
        for number, move in enumerate(moves, 1):
            with self.subTest(move), tempfile.TemporaryDirectory() as tmp_name:
                tmp = Path(tmp_name).resolve()
                src = build_addon(tmp / "src")
                dest, pin = old_install(tmp)
                real_rename = os.rename
                calls = []

                def rename_then_interrupt(source, target, *args, **kwargs):
                    real_rename(source, target, *args, **kwargs)
                    if len(calls) < number:
                        calls.append(source)
                        if len(calls) == number:
                            raise KeyboardInterrupt

                with mock.patch("tools.fetch_addon.os.rename", side_effect=rename_then_interrupt):
                    with self.assertRaises(KeyboardInterrupt):
                        install_local(src, dest)
                self.assertEqual(len(calls), number, "the interrupt fired on the wrong rename")
                self.assertEqual(tree_bytes(dest), {"gdble.gdextension": b"old\n"})
                self.assertEqual(pin.read_text(encoding="utf-8"), '{"pinned": true, "commit": "old"}\n')
                self.assertEqual(sorted(os.listdir(dest.parent)), ["gdble"])
                self.assertEqual(sorted(os.listdir(pin.parent)), ["pin.json"])

    def test_interrupted_rename_that_cannot_be_undone_keeps_the_old_install(self):
        src = build_addon(self.tmp / "src")
        dest, pin = old_install(self.tmp)
        real_rename = os.rename
        calls = []

        def interrupt_then_block_undo(source, target, *args, **kwargs):
            calls.append(source)
            if len(calls) > 1 and Path(target) == dest:
                raise OSError("dest is locked")
            real_rename(source, target, *args, **kwargs)
            if len(calls) == 1:
                raise KeyboardInterrupt

        with mock.patch("tools.fetch_addon.os.rename", side_effect=interrupt_then_block_undo):
            with self.assertRaisesRegex(fetch_addon.RollbackError, "could not put back") as ctx:
                install_local(src, dest)
        kept = [p for p in dest.parent.iterdir() if p.name.startswith(".gdble-new-")]
        self.assertEqual(len(kept), 1, "the old addon's backup must not be deleted")
        self.assertEqual((kept[0] / "old" / "gdble.gdextension").read_bytes(), b"old\n")
        self.assertIn(str(kept[0] / "old"), str(ctx.exception))

    def test_success_replaces_both_and_keeps_no_backup(self):
        src = build_addon(self.tmp / "src")
        dest, pin = old_install(self.tmp)
        self.assertEqual(quiet_main(["--path", str(src), "--dest", str(dest)]), 0)
        self.assertEqual(tree_bytes(dest), tree_bytes(src))
        self.assertIs(json.loads(pin.read_text(encoding="utf-8"))["pinned"], False)
        self.assertEqual(sorted(os.listdir(dest.parent)), ["gdble"])
        self.assertEqual(sorted(os.listdir(pin.parent)), ["pin.json"])


class DestGuardTests(unittest.TestCase):
    """F9: --dest may replace an addon or an empty directory, never any other directory."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = Path(self._tmp.name)

    def test_non_addon_directory_is_refused(self):
        src = build_addon(self.tmp / "src")
        dest = self.tmp / "projects" / "notes" / "keep"
        dest.mkdir(parents=True)
        (dest / "thesis.txt").write_text("precious", encoding="utf-8")
        err = io.StringIO()
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(err):
            self.assertEqual(main(["--path", str(src), "--dest", str(dest)]), 1)
        self.assertIn("not an addon", err.getvalue())
        self.assertEqual(tree_bytes(dest), {"thesis.txt": b"precious"})
        self.assertEqual(sorted(os.listdir(dest.parent)), ["keep"])
        self.assertFalse((self.tmp / "projects" / "app" / "pin.json").exists())

    def test_file_dest_is_refused(self):
        src = build_addon(self.tmp / "src")
        dest = self.tmp / "godot" / "addons" / "gdble"
        dest.parent.mkdir(parents=True)
        dest.write_text("a file", encoding="utf-8")
        self.assertEqual(quiet_main(["--path", str(src), "--dest", str(dest)]), 1)
        self.assertEqual(dest.read_text(encoding="utf-8"), "a file")

    def test_addon_and_empty_directories_are_replaced(self):
        for marker in ("BUILD_INFO.json", "gdble.gdextension", None):
            with self.subTest(marker=marker):
                src = build_addon(self.tmp / "src")
                dest = self.tmp / str(marker) / "godot" / "addons" / "gdble"
                dest.mkdir(parents=True)
                if marker:
                    (dest / marker).write_text("old", encoding="utf-8")
                    (dest / "stale.bin").write_bytes(b"x")
                self.assertEqual(quiet_main(["--path", str(src), "--dest", str(dest)]), 0)
                self.assertEqual(tree_bytes(dest), tree_bytes(src))


if __name__ == "__main__":
    unittest.main()
