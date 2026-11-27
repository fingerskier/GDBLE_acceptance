"""Running a tool as a script (`python3 tools/<script>.py`) must not let tools/profile.py
shadow the stdlib `profile` module."""

import subprocess
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
TOOLS = REPO_ROOT / "tools"
SCRIPTS = (
    "gen_profile.py", "verify_btleplug_profile.py", "probe_peripheral.py",
    "fetch_addon.py", "sync_explorer.py", "macos_export.py", "check_script_errors.py",
)

# Runs a script as `python3 tools/<script> --help` would, then reports what its start-up code
# left on sys.path. The run stops at --help or, for the probe without bleak, at `import bleak`;
# either way the start-up code has run. SCRIPT_MODE puts tools/ first, as Python does for a
# script; under -P (SAFE_PATH) Python adds no script directory at all.
RUNNER = """
import contextlib, io, runpy, sys
{setup}
sys.argv = [{script!r}, "--help"]
with contextlib.redirect_stdout(io.StringIO()):
    try:
        runpy.run_path({script!r}, run_name="__main__")
    except (SystemExit, ImportError):
        pass
import profile
print(profile.__file__)
print(sys.path[0])
print(any(p and __import__("pathlib").Path(p).resolve() == __import__("pathlib").Path({tools!r}) for p in sys.path))
"""
SCRIPT_MODE = "sys.path[0] = {tools!r}"
SAFE_PATH = "pass"


class ScriptModeTest(unittest.TestCase):
    def run_script(self, name: str, setup: str, *flags: str) -> list[str]:
        code = RUNNER.format(setup=setup.format(tools=str(TOOLS)), script=str(TOOLS / name), tools=str(TOOLS))
        result = subprocess.run(
            [sys.executable, *flags, "-c", code], capture_output=True, text=True, cwd=REPO_ROOT, check=False
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.splitlines()

    def test_repo_root_replaces_tools_dir(self):
        for name in SCRIPTS:
            with self.subTest(script=name):
                profile_file, first, tools_on_path = self.run_script(name, SCRIPT_MODE)
                self.assertNotEqual(Path(profile_file).resolve(), TOOLS / "profile.py")
                self.assertEqual(Path(first).resolve(), REPO_ROOT)
                self.assertEqual(tools_on_path, "False")

    def test_repo_root_is_added_under_safe_path(self):
        for name in SCRIPTS:
            with self.subTest(script=name):
                profile_file, first, tools_on_path = self.run_script(name, SAFE_PATH, "-P")
                self.assertNotEqual(Path(profile_file).resolve(), TOOLS / "profile.py")
                self.assertEqual(Path(first).resolve(), REPO_ROOT)
                self.assertEqual(tools_on_path, "False")


if __name__ == "__main__":
    unittest.main()
