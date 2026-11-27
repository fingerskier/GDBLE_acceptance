import contextlib
import io
import tempfile
import unittest
from pathlib import Path

from tools.macos_export import (
    KEY,
    ExportError,
    Result,
    export_macos,
    main,
    read_usage_string,
)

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
    """Records commands; plutil -extract succeeds once the key is present (or inserted)."""

    def __init__(self, has_key, fail=None):
        self.has_key = has_key
        self.fail = fail
        self.calls = []

    def __call__(self, cmd):
        self.calls.append(list(cmd))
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


class ExportTests(unittest.TestCase):
    def run_export(self, runner):
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp) / "out" / "My App.app"
            inserted = export_macos("/engine/Godot", Path("godot"), "macOS", app, USAGE, runner)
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
                ["/engine/Godot", "--headless", "--path", "godot", "--export-release", "macOS", str(app)],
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
        self.assertEqual(len(runner.calls), 1)
        runner = FakeRunner(has_key=False, fail="codesign")
        with self.assertRaises(ExportError):
            self.run_export(runner)
        self.assertEqual(runner.calls[-1][:2], ["codesign", "--force"])

    def test_final_check_failure_is_an_error(self):
        class Lost(FakeRunner):
            def __call__(self, cmd):
                super().__call__(cmd)
                if cmd[:2] == ["plutil", "-extract"]:
                    return Result(1, "missing")
                return Result(0, "")

        with self.assertRaises(ExportError):
            self.run_export(Lost(has_key=False))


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
