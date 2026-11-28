#!/usr/bin/env python3
"""Summarize acceptance results files as a Markdown table (spec 7.7, 7.8).

    python3 tools/summarize.py FILE.jsonl... [--known-failing PATH]

One row per check: `check | passes/runs | skipped | bar met`. The counting mirrors the harness
(CheckRunner, R-P3-15):
- a line with `pass: null` is an observation (M04), not a run, and is ignored;
- a SKIPPED_REQUIREMENT skip is counted in `skipped` and is not a run;
- every other skip is a run that did not pass;
- the bar is passes * 10 >= runs * 9, so 9/10, and 3/3 for T19;
- T21 is one run of 50 cycles: its passes are detail.cycles_passed and its runs are 50 per T21
  line. The check applies its own 48/50 bar, so T21's bar is met when every T21 run passed.
`passes/runs` and `skipped` add up the files' lines, but the bar is judged per invocation, as the
harness judges it (R-P3-15, R-P3-47): a line's session is its detail.session, and the lines without
one, from before sessions, are one session per file. `bar met` is yes only when every session that
ran the check met its bar, so one invocation's 2/3 of T19 is not hidden by others' 3/3.
Checks listed in godot/checks/known_failing.json (or --known-failing PATH) show `known-failing`
instead (spec 7.8).
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

SKIPPED_REQUIREMENT = "SKIPPED_REQUIREMENT"
SOAK_CHECK = "T21"
SOAK_CYCLES = 50
KNOWN_FAILING_PATH = Path(__file__).resolve().parent.parent / "godot" / "checks" / "known_failing.json"
KNOWN_FAILING_MARK = "known-failing"


def session_of(line: dict, file: str) -> str:
    """The session a line's bar is judged in: its detail.session, or its file's for a line from
    before sessions."""
    detail = line.get("detail")
    session = detail.get("session") if isinstance(detail, dict) else None
    return f"session {session}" if isinstance(session, str) and session else f"file {file}"


def session_met(check: str, tally: dict) -> bool:
    """Whether one session's {passes, runs, all_passed} of `check` met the bar."""
    if check == SOAK_CHECK:
        return tally["all_passed"]
    return tally["passes"] * 10 >= tally["runs"] * 9


def summarize(lines: list[dict], files: list[str] | None = None) -> dict[str, dict]:
    """Per check, {passes, runs, skipped, bar_met}; bar_met is None when no session ran the check.

    `files` names each line's file, in order, for the lines without a session; without it they are
    one session.
    """
    counts: dict[str, dict] = {}
    sessions: dict[str, dict[str, dict]] = {}
    for index, line in enumerate(lines):
        check = line.get("check")
        if not isinstance(check, str) or "pass" not in line or line["pass"] is None:
            continue
        entry = counts.setdefault(check, {"passes": 0, "runs": 0, "skipped": 0})
        skipped = line.get("skipped") is True
        if skipped:
            entry["skipped"] += 1
            if line.get("error_code") == SKIPPED_REQUIREMENT:
                continue
        session = session_of(line, files[index] if files is not None else "")
        tally = sessions.setdefault(check, {}).setdefault(session, {"passes": 0, "runs": 0, "all_passed": True})
        if check == SOAK_CHECK:
            detail = line.get("detail")
            cycles = detail.get("cycles_passed", 0) if isinstance(detail, dict) else 0
            passes = cycles if isinstance(cycles, int) and not isinstance(cycles, bool) else 0
            runs = SOAK_CYCLES
        else:
            passes = 1 if line["pass"] is True and not skipped else 0
            runs = 1
        entry["passes"] += passes
        entry["runs"] += runs
        tally["passes"] += passes
        tally["runs"] += runs
        tally["all_passed"] = tally["all_passed"] and line["pass"] is True and not skipped
    for check, entry in counts.items():
        judged = list(sessions.get(check, {}).values())
        entry["bar_met"] = all(session_met(check, tally) for tally in judged) if judged else None
    return counts


def read_known_failing(path: Path) -> dict[str, str]:
    """The ids of the known-failing list (check id -> reason), {} when the file is missing."""
    if not path.exists():
        return {}
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"{path} is not a JSON object of check id to reason")
    return {str(key): str(value) for key, value in data.items()}


def read_lines(paths: list[Path]) -> tuple[list[dict], list[str]]:
    """The JSON object lines of `paths`, and the file of each, for summarize()."""
    lines: list[dict] = []
    files: list[str] = []
    for path in paths:
        for number, text in enumerate(path.read_text(encoding="utf-8").split("\n"), start=1):
            if not text.strip():
                continue
            try:
                parsed = json.loads(text)
            except ValueError as error:
                raise ValueError(f"{path}:{number} is not JSON: {error}") from error
            if isinstance(parsed, dict):
                lines.append(parsed)
                files.append(str(path))
    return lines, files


def bar_text(check: str, entry: dict, known_failing: dict[str, str]) -> str:
    if check in known_failing:
        return KNOWN_FAILING_MARK
    if entry["bar_met"] is None:
        return "skipped"
    return "yes" if entry["bar_met"] else "no"


def render(summary: dict[str, dict], known_failing: dict[str, str]) -> str:
    rows = ["| check | passes/runs | skipped | bar met |", "|---|---|---|---|"]
    for check in sorted(summary):
        entry = summary[check]
        rows.append(f"| {check} | {entry['passes']}/{entry['runs']} | {entry['skipped']} | {bar_text(check, entry, known_failing)} |")
    return "\n".join(rows)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Summarize acceptance results files as a Markdown table.")
    parser.add_argument("files", nargs="+", type=Path, metavar="FILE.jsonl")
    parser.add_argument("--known-failing", type=Path, default=KNOWN_FAILING_PATH, metavar="PATH")
    args = parser.parse_args(argv)
    try:
        known_failing = read_known_failing(args.known_failing)
        summary = summarize(*read_lines(args.files))
    except (OSError, ValueError) as error:
        print(f"summarize: {error}", file=sys.stderr)
        return 2
    print(render(summary, known_failing))
    return 0


if __name__ == "__main__":
    sys.exit(main())
