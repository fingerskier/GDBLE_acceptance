import contextlib
import io
import re
import tempfile
import unittest
from pathlib import Path

from tools.macos_export import (
    KEY,
    REPO_ROOT,
    ExportError,
    Result,
    export_macos,
    main,
    read_usage_string,
)

COMMIT = "abc1234"

USAGE = "GDBLE Acceptance connects to the BLE reference peripheral."
PRESETS = f"""[preset.0]

name="Linux"
platform="Linux/X11"

[preset.0.options]

application/additional_plist_content="<key>{KEY}</key><string>WRONG PRESET</string>"

[preset.1]

name="macOS"
platform="macOS"

[preset.1.options]

application/bundle_identifier="io.example"
application/additional_plist_content="<key>{KEY}</key><string>{USAGE}</string>"
"""


class FakeRunner:
    """Records commands; plutil -extract succeeds once the key is present (or inserted), and
    git rev-parse reports `commit`."""

    def __init__(self, has_key, fail=None, commit=COMMIT):
        self.has_key = has_key
        self.fail = fail
        self.commit = commit
        self.calls = []

    def __call__(self, cmd):
        self.calls.append(list(cmd))
        if cmd[0] == "git":
            return Result(0, self.commit)
        if cmd[:2] == ["plutil", "-insert"]:
            self.has_key = True
        if cmd[0] == "plutil" and cmd[1] == "-extract":
            return Result(0, USAGE) if self.has_key else Result(1, "No value at that key path")
        if self.fail and cmd[0] == self.fail:
            return Result(1, "boom")
        return Result(0, "")


class UsageStringTests(unittest.TestCase):
    def test_reads_the_named_presets_string(self):
        self.assertEqual(read_usage_string(PRESETS, "macOS"), USAGE)

    def test_missing_preset_is_an_error(self):
        with self.assertRaises(ExportError):
            read_usage_string(PRESETS, "Windows")

    def test_preset_without_the_key_is_an_error(self):
        text = '[preset.0]\n\nname="macOS"\n\n[preset.0.options]\n\napplication/additional_plist_content=""\n'
        with self.assertRaises(ExportError):
            read_usage_string(text, "macOS")


def make_project(root: Path, pin: bool = True) -> Path:
    """A project directory as tools/fetch_addon.py leaves it: app/pin.json exists."""
    project = root / "godot"
    (project / "app").mkdir(parents=True)
    if pin:
        (project / "app" / "pin.json").write_text('{"pinned": true}\n', encoding="utf-8")
    return project


class ExportTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = Path(self._tmp.name)
        self.project = make_project(self.tmp)

    def run_export(self, runner):
        app = self.tmp / "out" / "My App.app"
        inserted = export_macos("/engine/Godot", self.project, "macOS", app, USAGE, runner)
        self.assertTrue(app.parent.is_dir())
        return app, inserted

    def test_inserts_the_key_when_the_engine_dropped_it(self):
        runner = FakeRunner(has_key=False)
        app, inserted = self.run_export(runner)
        plist = str(app / "Contents" / "Info.plist")
        self.assertTrue(inserted)
        self.assertEqual(
            runner.calls,
            [
                ["git", "-C", str(self.project), "rev-parse", "--short", "HEAD"],
                ["/engine/Godot", "--headless", "--path", str(self.project), "--export-release", "macOS", str(app)],
                ["plutil", "-extract", KEY, "raw", plist],
                ["plutil", "-insert", KEY, "-string", USAGE, plist],
                ["codesign", "--force", "--deep", "--sign", "-", str(app)],
                ["codesign", "--verify", "--deep", "--strict", str(app)],
                ["plutil", "-extract", KEY, "raw", plist],
            ],
        )

    def test_does_not_insert_a_second_copy_when_the_engine_kept_it(self):
        runner = FakeRunner(has_key=True)
        app, inserted = self.run_export(runner)
        self.assertFalse(inserted)
        self.assertFalse([c for c in runner.calls if c[:2] == ["plutil", "-insert"]])
        self.assertEqual(runner.calls[-2][0:2], ["codesign", "--verify"])
        self.assertEqual(runner.calls[-3][0:2], ["codesign", "--force"])

    def test_failures_stop_the_pipeline(self):
        runner = FakeRunner(has_key=False, fail="/engine/Godot")
        with self.assertRaises(ExportError):
            self.run_export(runner)
        self.assertEqual(len(runner.calls), 2)
        runner = FakeRunner(has_key=False, fail="codesign")
        with self.assertRaises(ExportError):
            self.run_export(runner)
        self.assertEqual(runner.calls[-1][:2], ["codesign", "--force"])

    def test_log_gets_the_godot_export_output(self):
        """FW-10: CI checks the export's Godot output for SCRIPT ERRORs, which an export of a
        project with a broken editor plugin prints and still exits 0 after."""
        class Talking(FakeRunner):
            def __call__(self, cmd):
                result = super().__call__(cmd)
                if cmd[0] == "/engine/Godot":
                    return Result(result.returncode, "SCRIPT ERROR: Parse Error: x\n   at: GDScript::reload (res://a.gd:1)")
                return result
        log = self.tmp / "export.log"
        app = self.tmp / "out" / "My App.app"
        export_macos("/engine/Godot", self.project, "macOS", app, USAGE, Talking(has_key=True), log=log)
        self.assertEqual("SCRIPT ERROR: Parse Error: x\n   at: GDScript::reload (res://a.gd:1)\n", log.read_text(encoding="utf-8"))
        failed = self.tmp / "failed.log"
        with self.assertRaises(ExportError):
            export_macos("/engine/Godot", self.project, "macOS", app, USAGE, Talking(has_key=True, fail="/engine/Godot"), log=failed)
        self.assertIn("SCRIPT ERROR", failed.read_text(encoding="utf-8"), "a failed export's output is written too")

    def test_final_check_failure_is_an_error(self):
        class Lost(FakeRunner):
            def __call__(self, cmd):
                super().__call__(cmd)
                if cmd[:2] == ["plutil", "-extract"]:
                    return Result(1, "missing")
                return Result(0, "")

        with self.assertRaises(ExportError):
            self.run_export(Lost(has_key=False))

    def test_stamps_the_build_commit_before_exporting(self):
        stamp = self.project / "app" / "build_commit.txt"
        seen = []

        class Watching(FakeRunner):
            def __call__(self, cmd):
                if cmd[0] == "/engine/Godot":
                    seen.append(stamp.read_text(encoding="utf-8") if stamp.is_file() else None)
                return super().__call__(cmd)

        self.run_export(Watching(has_key=True))
        self.assertEqual(seen, [COMMIT + "\n"], "build_commit.txt must be written before the Godot export")

    def test_missing_pin_fails_before_anything_runs(self):
        project = make_project(self.tmp / "unfetched", pin=False)
        runner = FakeRunner(has_key=True)
        with self.assertRaisesRegex(ExportError, r"pin\.json.*fetch_addon\.py"):
            export_macos("/engine/Godot", project, "macOS", self.tmp / "out" / "A.app", USAGE, runner)
        self.assertEqual(runner.calls, [])
        self.assertFalse((project / "app" / "build_commit.txt").exists())

    def test_unusable_rev_parse_output_is_an_error(self):
        for output in ("", "fatal: not a git repository", "ABC1234"):
            with self.subTest(output=output):
                runner = FakeRunner(has_key=True, commit=output)
                with self.assertRaisesRegex(ExportError, "commit"):
                    self.run_export(runner)
                self.assertEqual([c[0] for c in runner.calls], ["git"])


class CommittedPresetsTests(unittest.TestCase):
    """Pins the real godot/export_presets.cfg, to which P3 Task 8 adds presets."""

    PRESETS = REPO_ROOT / "godot" / "export_presets.cfg"
    PROVENANCE = {"app/pin.json", "app/build_commit.txt", "addons/gdble/BUILD_INFO.json", "checks/known_failing.json"}

    def test_macos_preset_yields_the_usage_string(self):
        text = self.PRESETS.read_text(encoding="utf-8")
        self.assertEqual(read_usage_string(text, "macOS"), "GDBLE Acceptance connects to the BLE reference peripheral.")

    def test_every_preset_exports_the_provenance_files(self):
        parts = re.split(r"(?m)^\[(preset\.\d+(?:\.options)?)\]\s*$", self.PRESETS.read_text(encoding="utf-8"))
        presets = {header: body for header, body in zip(parts[1::2], parts[2::2]) if not header.endswith(".options")}
        self.assertTrue(presets, "export_presets.cfg has no presets")
        for header, body in presets.items():
            with self.subTest(preset=header):
                found = re.search(r'(?m)^include_filter="([^"]*)"\s*$', body)
                self.assertIsNotNone(found, f"{header} has no include_filter")
                included = {name.strip() for name in found.group(1).split(",")}
                self.assertEqual(set(), self.PROVENANCE - included, f"{header} include_filter: {found.group(1)!r}")

    def test_ios_preset_leaves_the_plist_field_empty_for_c01(self):
        text = self.PRESETS.read_text(encoding="utf-8")
        sections = re.split(r"(?m)^\[(preset\.\d+(?:\.options)?)\]\s*$", text)
        bodies = dict(zip(sections[1::2], sections[2::2]))
        header = next(h for h, b in bodies.items() if re.search(r'(?m)^name="iOS"\s*$', b))
        options = bodies[header + ".options"]
        self.assertRegex(options, r'(?m)^application/additional_plist_content=""\s*$')
        self.assertRegex(options, r'(?m)^application/export_project_only=true\s*$')
        self.assertRegex(options, r'(?m)^application/bundle_identifier="io\.github\.fingerskier\.gdble-acceptance"\s*$')

    def test_the_four_other_presets_exist(self):
        names = set(re.findall(r'(?m)^name="([^"]+)"', self.PRESETS.read_text(encoding="utf-8")))
        self.assertEqual({"macOS", "iOS", "Linux x86_64", "Linux arm64", "Windows x86_64"}, names)


class MainTests(unittest.TestCase):
    def test_missing_presets_file_is_an_error_exit(self):
        with tempfile.TemporaryDirectory() as tmp:
            err = io.StringIO()
            with contextlib.redirect_stderr(err):
                code = main(["--godot", "/engine/Godot", "--project", tmp])
        self.assertEqual(code, 1)
        self.assertIn("export_presets.cfg", err.getvalue())


if __name__ == "__main__":
    unittest.main()
