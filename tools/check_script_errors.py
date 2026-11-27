"""Fail a Godot log that holds a SCRIPT ERROR, except the error locations allowed by name.

Usage: python3 tools/check_script_errors.py LOG [--allow "at: func (res://path.gd:LINE)"]...

A failed `assert`, or any other script error, inside an awaited GDScript call only ends that
call, so a test script can still print its pass line and exit 0. CI therefore checks the log as
well. An error is allowed only when the line right after it is exactly an allowed `at:` line, as
Godot prints it; an error without an `at:` line after it is never allowed.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
if __package__ in (None, ""):
    # Run as a script: Python put tools/ first on sys.path, where tools/profile.py would
    # shadow the stdlib `profile` module. Replace it with the repo root, so `tools.*`
    # imports work and `profile` is the stdlib's. (Under -P there is no tools/ entry.)
    if Path(sys.path[0]).resolve() == REPO_ROOT / "tools":
        sys.path[0] = str(REPO_ROOT)
    else:
        sys.path.insert(0, str(REPO_ROOT))

# Godot colors its output on a terminal; CI logs are plain.
_COLOR = re.compile(r"\x1b\[[0-9;]*m")


def unexpected_errors(log_text: str, allowed: list[str]) -> tuple[list[str], int]:
    """Return the SCRIPT ERRORs that are not allowed, each with the line after it, and the
    number of allowed ones."""
    lines = [_COLOR.sub("", line).strip() for line in log_text.splitlines()]
    problems, allowed_count = [], 0
    for index, line in enumerate(lines):
        if "SCRIPT ERROR" not in line:
            continue
        location = lines[index + 1] if index + 1 < len(lines) else ""
        if location.startswith("at: ") and location in allowed:
            allowed_count += 1
        else:
            problems.append(f"{line} / {location if location.startswith('at: ') else '(no at: line)'}")
    return problems, allowed_count


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("log", type=Path)
    parser.add_argument(
        "--allow", action="append", default=[], metavar="LOCATION",
        help='an allowed error location, exactly as Godot prints it: "at: func (res://file.gd:LINE)"',
    )
    args = parser.parse_args(argv)
    try:
        text = args.log.read_text(encoding="utf-8", errors="replace")
    except OSError as error:
        print(f"error: cannot read {args.log}: {error}", file=sys.stderr)
        return 1
    problems, allowed_count = unexpected_errors(text, [location.strip() for location in args.allow])
    for problem in problems:
        print(f"unexpected {problem}", file=sys.stderr)
    if problems:
        print(f"{len(problems)} unexpected SCRIPT ERROR(s) in {args.log}", file=sys.stderr)
        return 1
    print(f"no unexpected SCRIPT ERROR in {args.log} ({allowed_count} allowed)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
