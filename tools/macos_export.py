"""Export the macOS acceptance app with a given Godot engine and guarantee its Bluetooth usage string.

Usage: macos_export.py --godot PATH_TO_GODOT_BINARY [--preset macOS] [--app PATH] [--log PATH]

Run `python3 tools/fetch_addon.py` first: the export refuses to start without
godot/app/pin.json. It first stamps godot/app/build_commit.txt with `git rev-parse --short HEAD`;
the presets' include_filter puts both files into the export.

Godot 4.2.2 has no `application/additional_plist_content` export option, so its macOS export
silently drops NSBluetoothAlwaysUsageDescription from Info.plist, and macOS (TCC) kills an app
that touches Bluetooth without it. Godot 4.3 and later have the option (it is in the 4.3
binary), and the 4.7.2 export keeps the key end to end. This tool exports, inserts the key
(taken from the preset) only when it is missing, re-signs ad-hoc (which also drops the
hardened runtime, whose library validation refuses the addon's ad-hoc dylib), verifies the
signature, and re-checks the key. --log writes the Godot export's output to PATH, even when the
export fails, so CI can check it for SCRIPT ERRORs (tools/check_script_errors.py): an export loads
the project's editor plugins, the iOS export plugin among them.
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from pathlib import Path
from typing import Callable, NamedTuple

REPO_ROOT = Path(__file__).resolve().parents[1]
if __package__ in (None, ""):
    # Run as a script: Python put tools/ first on sys.path, where tools/profile.py would
    # shadow the stdlib `profile` module. Replace it with the repo root, so `tools.*`
    # imports work and `profile` is the stdlib's. (Under -P there is no tools/ entry.)
    if Path(sys.path[0]).resolve() == REPO_ROOT / "tools":
        sys.path[0] = str(REPO_ROOT)
    else:
        sys.path.insert(0, str(REPO_ROOT))
KEY = "NSBluetoothAlwaysUsageDescription"
DEFAULT_PROJECT = REPO_ROOT / "godot"
DEFAULT_APP = REPO_ROOT / "build" / "macos" / "GDBLE Acceptance.app"


class ExportError(Exception):
    pass


class Result(NamedTuple):
    returncode: int
    output: str


Runner = Callable[[list[str]], Result]


def run_command(cmd: list[str]) -> Result:
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    return Result(proc.returncode, (proc.stdout + proc.stderr).strip())


def read_usage_string(presets_text: str, preset_name: str) -> str:
    """The NSBluetoothAlwaysUsageDescription string in the named preset's additional plist content."""
    sections = re.split(r"(?m)^\[(preset\.\d+(?:\.options)?)\]\s*$", presets_text)
    # sections = [preamble, header, body, header, body, ...]
    bodies = dict(zip(sections[1::2], sections[2::2]))
    for header, body in bodies.items():
        if header.endswith(".options"):
            continue
        name = re.search(r'(?m)^name="([^"]*)"', body)
        if not name or name.group(1) != preset_name:
            continue
        content = re.search(
            r'(?m)^application/additional_plist_content="(.*)"\s*$', bodies.get(f"{header}.options", "")
        )
        found = re.search(rf"<key>{KEY}</key>\s*<string>(.*?)</string>", content.group(1) if content else "")
        if not found:
            raise ExportError(f'preset "{preset_name}" has no {KEY} in application/additional_plist_content')
        return found.group(1)
    raise ExportError(f'no preset named "{preset_name}"')


def _must(runner: Runner, cmd: list[str], what: str) -> Result:
    result = runner(cmd)
    if result.returncode != 0:
        raise ExportError(f"{what} failed (exit {result.returncode}): {result.output}")
    return result


def stamp_build(project: Path, runner: Runner = run_command) -> str:
    """Write <project>/app/build_commit.txt from `git rev-parse --short HEAD` and return the commit.

    Refuses to stamp a project without app/pin.json: an export must carry the addon's provenance too.
    """
    pin = project / "app" / "pin.json"
    if not pin.is_file():
        raise ExportError(f"{pin} is missing: run `python3 tools/fetch_addon.py` first")
    commit = _must(runner, ["git", "-C", str(project), "rev-parse", "--short", "HEAD"], "git rev-parse").output
    if not re.fullmatch(r"[0-9a-f]{4,40}", commit):
        raise ExportError(f"git rev-parse --short HEAD gave no commit: {commit!r}")
    (project / "app" / "build_commit.txt").write_text(commit + "\n", encoding="utf-8")
    return commit


def export_macos(
    godot: str, project: Path, preset: str, app: Path, usage: str, runner: Runner = run_command, log: Path | None = None
) -> bool:
    """Stamp the build, export, make sure Info.plist has the usage string, re-sign ad-hoc and verify.

    Returns True when this tool had to insert the key (the engine dropped it). `log`, when given,
    gets the Godot export's output, whether or not the export succeeds.
    """
    stamp_build(project, runner)
    app.parent.mkdir(parents=True, exist_ok=True)
    exported = runner([godot, "--headless", "--path", str(project), "--export-release", preset, str(app)])
    if log is not None:
        log.write_text(exported.output + "\n", encoding="utf-8")
    if exported.returncode != 0:
        raise ExportError(f"Godot export failed (exit {exported.returncode}): {exported.output}")
    plist = str(app / "Contents" / "Info.plist")
    inserted = runner(["plutil", "-extract", KEY, "raw", plist]).returncode != 0
    if inserted:
        _must(runner, ["plutil", "-insert", KEY, "-string", usage, plist], f"inserting {KEY}")
    _must(runner, ["codesign", "--force", "--deep", "--sign", "-", str(app)], "ad-hoc codesign")
    _must(runner, ["codesign", "--verify", "--deep", "--strict", str(app)], "codesign verification")
    _must(runner, ["plutil", "-extract", KEY, "raw", plist], f"final {KEY} check")
    return inserted


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--godot", required=True, help="path to the Godot binary to export with")
    parser.add_argument("--project", type=Path, default=DEFAULT_PROJECT)
    parser.add_argument("--preset", default="macOS")
    parser.add_argument("--app", type=Path, default=DEFAULT_APP)
    parser.add_argument("--log", type=Path, help="write the Godot export's output here")
    args = parser.parse_args(argv)
    try:
        presets = args.project / "export_presets.cfg"
        if not presets.is_file():
            raise ExportError(f"missing {presets}")
        usage = read_usage_string(presets.read_text(encoding="utf-8"), args.preset)
        inserted = export_macos(args.godot, args.project, args.preset, args.app.resolve(), usage, log=args.log)
    except ExportError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    note = f"engine dropped it; inserted {KEY}" if inserted else f"engine kept {KEY}"
    print(f"exported {args.app} ({note}); ad-hoc signed and verified")
    return 0


if __name__ == "__main__":
    sys.exit(main())
