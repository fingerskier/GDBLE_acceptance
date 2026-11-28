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
Checks listed in godot/checks/known_failing.json (or --known-failing PATH) show `known-failing`
instead (spec 7.8). The files' lines are added together.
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


def summarize(lines: list[dict]) -> dict[str, dict]:
    """Per check, {passes, runs, skipped, bar_met}; bar_met is None when the check had no runs."""
    counts: dict[str, dict] = {}
    soak_all_passed: dict[str, bool] = {}
    for line in lines:
        check = line.get("check")
        if not isinstance(check, str) or "pass" not in line or line["pass"] is None:
            continue
        entry = counts.setdefault(check, {"passes": 0, "runs": 0, "skipped": 0})
        skipped = line.get("skipped") is True
        if skipped:
            entry["skipped"] += 1
            if line.get("error_code") == SKIPPED_REQUIREMENT:
                continue
        if check == SOAK_CHECK:
            detail = line.get("detail")
            cycles = detail.get("cycles_passed", 0) if isinstance(detail, dict) else 0
            entry["passes"] += cycles if isinstance(cycles, int) and not isinstance(cycles, bool) else 0
            entry["runs"] += SOAK_CYCLES
            soak_all_passed[check] = soak_all_passed.get(check, True) and line["pass"] is True and not skipped
        else:
            entry["runs"] += 1
            if line["pass"] is True and not skipped:
                entry["passes"] += 1
    for check, entry in counts.items():
        if entry["runs"] == 0:
            entry["bar_met"] = None
        elif check == SOAK_CHECK:
            entry["bar_met"] = soak_all_passed.get(check, False)
        else:
            entry["bar_met"] = entry["passes"] * 10 >= entry["runs"] * 9
    return counts


def read_known_failing(path: Path) -> dict[str, str]:
    """The ids of the known-failing list (check id -> reason), {} when the file is missing."""
    if not path.exists():
        return {}
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"{path} is not a JSON object of check id to reason")
    return {str(key): str(value) for key, value in data.items()}


def read_lines(paths: list[Path]) -> list[dict]:
    lines = []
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
    return lines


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
        summary = summarize(read_lines(args.files))
    except (OSError, ValueError) as error:
        print(f"summarize: {error}", file=sys.stderr)
        return 2
    print(render(summary, known_failing))
    return 0


if __name__ == "__main__":
    sys.exit(main())
