import contextlib
import io
import os
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

from tools.check_script_errors import main, unexpected_errors

REPO_ROOT = Path(__file__).resolve().parents[2]
CI = REPO_ROOT / ".github" / "workflows" / "ci.yml"
ALLOWED = "at: _layouts (res://debugger/tests/debugger_test.gd:285)"
PASS = "GDBLE debugger test passed."
# Godot 4.7.2's output for upstream's known _layouts assertion, as CI logged it.
KNOWN = f"""SCRIPT ERROR: Assertion failed.
          {ALLOWED}
          GDScript backtrace (most recent call first):
              [0] _layouts (res://debugger/tests/debugger_test.gd:285)
              [1] tick (res://debugger/tests/debugger_test.gd:22)
"""
OTHER = """SCRIPT ERROR: Assertion failed.
          at: _english_check (res://debugger/tests/debugger_test.gd:338)
"""
HEADER = "Godot Engine v4.7.2.stable.official.ed1daf0bf - https://godotengine.org\n\n"


class UnexpectedErrorsTests(unittest.TestCase):
    def test_clean_log(self):
        self.assertEqual(([], 0), unexpected_errors(HEADER + PASS + "\n", [ALLOWED]))

    def test_allowed_error_is_counted_not_reported(self):
        self.assertEqual(([], 1), unexpected_errors(HEADER + KNOWN + PASS + "\n", [ALLOWED]))

    def test_any_other_error_is_reported(self):
        problems, allowed = unexpected_errors(HEADER + KNOWN + OTHER + PASS + "\n", [ALLOWED])
        self.assertEqual(1, allowed)
        self.assertEqual(1, len(problems))
        self.assertIn("_english_check", problems[0])

    def test_allowed_location_is_allowed_only_when_listed(self):
        problems, allowed = unexpected_errors(HEADER + KNOWN + PASS + "\n", [])
        self.assertEqual((1, 0), (len(problems), allowed))

    def test_error_without_its_at_line_is_reported(self):
        # The allowed location further down does not excuse an error that has no `at:` line itself.
        log = HEADER + "SCRIPT ERROR: Assertion failed.\nGDBLE debugger test passed.\n" + KNOWN
        problems, allowed = unexpected_errors(log, [ALLOWED])
        self.assertEqual((1, 1), (len(problems), allowed))
        self.assertIn("no at: line", problems[0])
        self.assertEqual(1, len(unexpected_errors("SCRIPT ERROR: Parse Error: x", [ALLOWED])[0]))

    def test_location_must_match_exactly(self):
        for near in (ALLOWED.replace(":285", ":2850"), ALLOWED.replace("_layouts", "_layouts2"), ALLOWED + " extra"):
            with self.subTest(near=near):
                log = f"SCRIPT ERROR: Assertion failed.\n   {near}\n"
                self.assertEqual(1, len(unexpected_errors(log, [ALLOWED])[0]))

    def test_terminal_colors_are_ignored(self):
        # Godot colors its output on a terminal; CI logs are plain.
        colored = f"\x1b[1;35mSCRIPT ERROR:\x1b[0;95m Assertion failed.\n\x1b[0;90m          {ALLOWED}\x1b[0m\n"
        self.assertEqual(([], 1), unexpected_errors(colored, [ALLOWED]))

    def test_main_exit_codes(self):
        with tempfile.TemporaryDirectory() as tmp:
            log = Path(tmp) / "godot.log"
            log.write_text(HEADER + KNOWN + PASS + "\n", encoding="utf-8")
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()) as err:
                self.assertEqual(0, main([str(log), "--allow", ALLOWED]))
                self.assertEqual(1, main([str(log)]))
                self.assertEqual(1, main([str(Path(tmp) / "missing.log")]))
            self.assertIn("_layouts", err.getvalue())


def step_script(name: str) -> str:
    """The `run: |` script of the ci.yml step with this name, dedented."""
    lines = CI.read_text(encoding="utf-8").splitlines()
    start = lines.index(f"      - name: {name}")
    run = next(i for i in range(start + 1, len(lines)) if lines[i].strip() == "run: |")
    indent = len(lines[run]) - len(lines[run].lstrip())
    body = []
    for line in lines[run + 1:]:
        if line.strip() and len(line) - len(line.lstrip()) <= indent:
            break
        body.append(line)
    return textwrap.dedent("\n".join(body)) + "\n"


class CiStepTests(unittest.TestCase):
    """Runs the godot-tests steps' own scripts from ci.yml, with a fake `godot` that prints a log."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = Path(self._tmp.name)
        fake = self.tmp / "bin" / "godot"
        fake.parent.mkdir()
        fake.write_text('#!/bin/sh\ncat "$FAKE_GODOT_LOG"\n', encoding="utf-8")
        fake.chmod(0o755)

    def run_step(self, name: str, log: str, godot_version: str) -> subprocess.CompletedProcess:
        (self.tmp / "fake.log").write_text(log, encoding="utf-8")
        env = {
            **os.environ,
            "PATH": f"{self.tmp / 'bin'}{os.pathsep}{os.environ.get('PATH', '')}",
            "RUNNER_TEMP": str(self.tmp),
            "GODOT_VERSION": godot_version,
            "FAKE_GODOT_LOG": str(self.tmp / "fake.log"),
        }
        # GitHub runs `shell: bash` steps as `bash --noprofile --norc -eo pipefail {0}`.
        return subprocess.run(
            ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", step_script(name)],
            cwd=REPO_ROOT, env=env, capture_output=True, text=True, check=False,
        )

    def test_steps_get_the_engine_version(self):
        text = CI.read_text(encoding="utf-8")
        self.assertIn("GODOT_VERSION: ${{ matrix.godot }}", text)
        self.assertNotIn("${{", step_script("Vendored debugger test"))

    def test_debugger_step(self):
        cases = [
            ("only the known error, on 4.7.2", HEADER + KNOWN + PASS + "\n", "4.7.2", 0),
            ("the known error, on 4.2.2", HEADER + KNOWN + PASS + "\n", "4.2.2", 1),
            ("another error, on 4.7.2", HEADER + KNOWN + OTHER + PASS + "\n", "4.7.2", 1),
            ("an error with no at: line, on 4.7.2", HEADER + "SCRIPT ERROR: Assertion failed.\n" + PASS + "\n", "4.7.2", 1),
            ("clean, on 4.2.2", HEADER + PASS + "\n", "4.2.2", 0),
            ("no pass line", HEADER + "GDBLE debugger test passed\n", "4.2.2", 1),
        ]
        for label, log, version, expected in cases:
            with self.subTest(label):
                result = self.run_step("Vendored debugger test", log, version)
                self.assertEqual(expected, 0 if result.returncode == 0 else 1, result.stdout + result.stderr)

    def test_acceptance_step(self):
        passed = "11 tests passed\nACCEPTANCE TESTS PASSED\n"
        cases = [
            ("clean", HEADER + passed, "4.7.2", 0),
            ("any error, even the debugger's known one", HEADER + KNOWN + passed, "4.7.2", 1),
            ("no pass line", HEADER + "ACCEPTANCE TESTS FAILED (1):\n", "4.2.2", 1),
        ]
        for label, log, version, expected in cases:
            with self.subTest(label):
                result = self.run_step("Acceptance tests", log, version)
                self.assertEqual(expected, 0 if result.returncode == 0 else 1, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
