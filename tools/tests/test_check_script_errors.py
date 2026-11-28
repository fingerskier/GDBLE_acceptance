import contextlib
import io
import os
import re
import shutil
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
# What CheckCli prints for --suite=ci, and for the T00 rerun (as CI logged them).
C02_OK = HEADER + """checks: T00, results to /runner/work/build/c02.jsonl
T00 run 1: PASS (1 ms)
C02: initialize failed with ADAPTER_UNAVAILABLE (allowed)
T00: 10/10 passed, 0 skipped, bar met
checks: exit 0
"""
T00_OK = HEADER + """checks: T00, results to /runner/work/build/c02-t00.jsonl
T00 run 1: PASS (0 ms)
T00: 10/10 passed, 0 skipped, bar met
checks: exit 0
"""
# What macOS prints before it kills a process that touches Bluetooth without a usage description.
PRIVACY_KILL = HEADER + (
    "This app has crashed because it attempted to access privacy-sensitive data without a usage description.  "
    "The app's Info.plist must contain an NSBluetoothAlwaysUsageDescription key with a string value explaining "
    "to the user how the app uses this data.\n")
PLUGIN_PARSE_ERROR = """SCRIPT ERROR: Parse Error: Expected parameter name.
          at: GDScript::reload (res://addons/acceptance_export/plugin.gd:17)
"""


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


def step_shell(name: str) -> str | None:
    """The `shell:` the ci.yml step with this name runs under: its own, else its job's
    `defaults: run: shell:`, else None (GitHub's default). The workflow sets no top-level default."""
    lines = CI.read_text(encoding="utf-8").splitlines()
    start = lines.index(f"      - name: {name}")
    for line in lines[start + 1:]:
        if line.startswith("      - ") or (line.strip() and len(line) - len(line.lstrip()) < 8):
            break
        if line.startswith("        shell: "):
            return line.split(":", 1)[1].strip()
    job = max(i for i in range(start) if re.fullmatch(r"  [A-Za-z0-9_-]+:", lines[i]))
    steps = lines.index("    steps:", job)
    defaults = [line for line in lines[job:steps] if line.startswith("        shell: ")]
    return defaults[0].split(":", 1)[1].strip() if defaults else None


class CiStepTests(unittest.TestCase):
    """Runs the godot-tests steps' own scripts from ci.yml, with a fake `godot` that prints a log."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = Path(self._tmp.name)
        # Prints FAKE_GODOT_LOG and exits FAKE_GODOT_EXIT; a --checks=T00 run prints FAKE_T00_LOG and
        # exits FAKE_T00_EXIT instead. An --editor run with FAKE_GODOT_SCAN set writes the class
        # cache, as the editor's first scan does. (export_app() makes the exported app's stand-in.)
        fake = self.tmp / "bin" / "godot"
        fake.parent.mkdir()
        fake.write_text("""#!/bin/sh
case "$*" in
  *--checks=T00*) cat "$FAKE_T00_LOG"; exit "${FAKE_T00_EXIT:-0}" ;;
  *--editor*) if [ -n "$FAKE_GODOT_SCAN" ]; then mkdir -p godot/.godot && : > godot/.godot/global_script_class_cache.cfg; fi ;;
esac
cat "$FAKE_GODOT_LOG"
exit "${FAKE_GODOT_EXIT:-0}"
""", encoding="utf-8")
        fake.chmod(0o755)

    def run_step(self, name: str, log: str, godot_version: str, cwd: Path = REPO_ROOT, **extra: str) -> subprocess.CompletedProcess:
        (self.tmp / "fake.log").write_text(log, encoding="utf-8")
        env = {
            **os.environ,
            "PATH": f"{self.tmp / 'bin'}{os.pathsep}{os.environ.get('PATH', '')}",
            "RUNNER_TEMP": str(self.tmp),
            "GODOT_VERSION": godot_version,
            "FAKE_GODOT_LOG": str(self.tmp / "fake.log"),
            **extra,
        }
        # GitHub runs a `shell: bash` step (its own shell or its job's default) as
        # `bash --noprofile --norc -eo pipefail {0}`, and a step with no shell as `bash -e {0}`,
        # without pipefail, as its logs show.
        shell = step_shell(name)
        if shell == "bash":
            command = ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c"]
        elif shell is None:
            command = ["bash", "-e", "-c"]
        else:
            self.fail(f"{name}: shell {shell} has no stand-in here")
        return subprocess.run(
            [*command, step_script(name)], cwd=cwd, env=env, capture_output=True, text=True, check=False,
        )

    def checkout(self) -> Path:
        """A stand-in checkout for a step that reads the project, a fresh one per call:
        godot/project.godot, and tools/."""
        repo = Path(tempfile.mkdtemp(prefix="repo-", dir=self.tmp))
        (repo / "godot").mkdir()
        shutil.copy(REPO_ROOT / "godot" / "project.godot", repo / "godot" / "project.godot")
        (repo / "tools").symlink_to(REPO_ROOT / "tools", target_is_directory=True)
        return repo

    def export_app(self, repo: Path) -> None:
        """The exported macOS app's stand-in in `repo`: it prints FAKE_GODOT_LOG, writes
        FAKE_APP_LINES (10 by default) T00 results lines to its --out file, and exits FAKE_GODOT_EXIT."""
        app = repo / "build" / "macos" / "GDBLE Acceptance.app" / "Contents" / "MacOS" / "GDBLE Acceptance"
        app.parent.mkdir(parents=True)
        app.write_text("""#!/bin/sh
for arg in "$@"; do
  case "$arg" in --out=*) out="${arg#--out=}" ;; esac
done
: > "$out"
i=0
while [ "$i" -lt "${FAKE_APP_LINES:-10}" ]; do
  echo '{"check": "T00", "run": 1, "pass": true}' >> "$out"
  i=$((i + 1))
done
cat "$FAKE_GODOT_LOG"
exit "${FAKE_GODOT_EXIT:-0}"
""", encoding="utf-8")
        app.chmod(0o755)

    def test_steps_get_the_engine_version(self):
        text = CI.read_text(encoding="utf-8")
        self.assertIn("GODOT_VERSION: ${{ matrix.godot }}", text)
        self.assertNotIn("${{", step_script("Vendored debugger test"))
        self.assertNotIn("${{", step_script("C02 suite=ci"), "C02 reads the runner's OS from $RUNNER_OS, so it runs here")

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

    def test_c02_step(self):
        """FW-10, FW-11 (R-P3-48): C02's log needs its completion lines and no SCRIPT ERROR, and only
        a macOS privacy kill (exit 134 with macOS's privacy text) falls back to the BLE-free T00. The
        killed run's log is gated too, before the rerun's replaces it (R1, Codex CX4)."""
        cases = [
            ("initialize failed cleanly", C02_OK, "Linux", "0", T00_OK, "0", 0),
            ("CRLF lines, as on Windows", C02_OK.replace("\n", "\r\n"), "Windows", "0", T00_OK, "0", 0),
            ("a SCRIPT ERROR after the pass line", C02_OK + OTHER, "Linux", "0", T00_OK, "0", 1),
            ("no completion line", C02_OK.replace("checks: exit 0\n", ""), "Linux", "0", T00_OK, "0", 1),
            ("an initialize code C02 does not allow", C02_OK.replace("ADAPTER_UNAVAILABLE (allowed)", "BUSY (not allowed)")
             .replace("checks: exit 0", "checks: exit 1"), "Linux", "1", T00_OK, "0", 1),
            ("a macOS privacy kill reruns T00", PRIVACY_KILL, "macOS", "134", T00_OK, "0", 0),
            ("a macOS abort without the privacy text", HEADER + "abort() called\n", "macOS", "134", T00_OK, "0", 1),
            ("a macOS crash with another signal", PRIVACY_KILL, "macOS", "139", T00_OK, "0", 1),
            ("exit 134 with the text, but not on macOS", PRIVACY_KILL, "Linux", "134", T00_OK, "0", 1),
            ("the T00 rerun fails", PRIVACY_KILL, "macOS", "134", T00_OK.replace("10/10", "9/10")
             .replace("checks: exit 0", "checks: exit 1"), "1", 1),
            ("the T00 rerun logs a SCRIPT ERROR", PRIVACY_KILL, "macOS", "134", T00_OK + OTHER, "0", 1),
            ("a SCRIPT ERROR before a macOS privacy kill", PRIVACY_KILL.replace(HEADER, HEADER + OTHER),
             "macOS", "134", T00_OK, "0", 1),
        ]
        for label, log, runner_os, exit_code, t00_log, t00_exit, expected in cases:
            with self.subTest(label):
                (self.tmp / "t00.log").write_text(t00_log, encoding="utf-8")
                result = self.run_step("C02 suite=ci", log, "4.7.2", cwd=self.checkout(), GODOT="godot",
                                       RUNNER_OS=runner_os, FAKE_GODOT_EXIT=exit_code,
                                       FAKE_T00_LOG=str(self.tmp / "t00.log"), FAKE_T00_EXIT=t00_exit)
                self.assertEqual(expected, 0 if result.returncode == 0 else 1, result.stdout + result.stderr)
                fell_back = "::warning::C02 (macos) load-only" in result.stdout
                self.assertEqual(label.startswith(("a macOS privacy kill", "the T00 rerun")), fell_back, result.stdout)

    def test_exported_t00_step(self):
        """R2 (R-P3-43): the exported app itself must exit 0, which tee no longer hides; pass T00
        10/10; print the CLI's last line, `checks: exit 0`; log no SCRIPT ERROR; and write ten T00
        results lines."""
        name = "Run the exported app's T00"
        cases = [
            ("a clean run", T00_OK, "0", "10", 0),
            ("a non-zero exit", T00_OK, "1", "10", 1),
            ("a crash after the pass line", T00_OK.replace("checks: exit 0\n", "handle_crash: Program crashed with signal 11\n"),
             "139", "10", 1),
            ("no `checks: exit 0` line", T00_OK.replace("checks: exit 0\n", ""), "0", "10", 1),
            ("a SCRIPT ERROR", T00_OK + OTHER, "0", "10", 1),
            ("T00 short of 10/10", T00_OK.replace("10/10", "9/10"), "0", "10", 1),
            ("nine results lines", T00_OK, "0", "9", 1),
        ]
        for label, log, exit_code, lines, expected in cases:
            with self.subTest(label):
                repo = self.checkout()
                self.export_app(repo)
                result = self.run_step(name, log, "4.7.2", cwd=repo, FAKE_GODOT_EXIT=exit_code, FAKE_APP_LINES=lines)
                self.assertEqual(expected, 0 if result.returncode == 0 else 1, result.stdout + result.stderr)
        self.assertEqual("bash", step_shell(name), "the step runs under `shell: bash`, with pipefail, like the other Godot steps")

    def test_editor_load_step(self):
        """FW-10: the 4.2.2 headless editor load that parses the iOS export plugin. It exits 1 even
        when all is well (R-P2-17); a crash, a missed scan, an addon that wouldn't load, a SCRIPT
        ERROR or a project without the plugin enabled fail it."""
        name = "Editor load parses the export plugin"
        cases = [
            ("a clean load, exit 1", HEADER, "1", True, None, 0),
            ("a clean load, exit 0", HEADER, "0", True, None, 0),
            ("a parse error in the plugin", HEADER + PLUGIN_PARSE_ERROR, "1", True, None, 1),
            ("an addon script that would not load", HEADER + "ERROR: Unable to load addon script from path: 'x'.\n", "1", True, None, 1),
            ("a crash", HEADER + "handle_crash: Program crashed with signal 11\n", "139", True, None, 1),
            ("no first scan", HEADER, "1", False, None, 1),
            ("the plugin not enabled", HEADER, "1", True, "res://addons/acceptance_export/plugin.cfg", 1),
        ]
        for label, log, exit_code, scans, removed, expected in cases:
            with self.subTest(label):
                repo = self.checkout()
                if removed:
                    project = repo / "godot" / "project.godot"
                    project.write_text(project.read_text(encoding="utf-8").replace(removed, ""), encoding="utf-8")
                extra = {"FAKE_GODOT_EXIT": exit_code}
                if scans:
                    extra["FAKE_GODOT_SCAN"] = "1"
                result = self.run_step(name, log, "4.2.2", cwd=repo, **extra)
                self.assertEqual(expected, 0 if result.returncode == 0 else 1, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
