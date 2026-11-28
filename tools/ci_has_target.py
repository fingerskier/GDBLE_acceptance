"""Exit 0 when the installed addon's BUILD_INFO.json lists a build for TARGET, 1 otherwise.

Usage: python3 tools/ci_has_target.py --target TRIPLE [--build-info godot/addons/gdble/BUILD_INFO.json]

CI uses it to skip jobs the pinned addon cannot serve (no Linux arm64 library, no iOS slices).
A missing or unreadable BUILD_INFO.json also exits 1, so a job that cannot tell skips rather
than runs against an addon it cannot vouch for.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
DEFAULT_BUILD_INFO = REPO_ROOT / "godot" / "addons" / "gdble" / "BUILD_INFO.json"


def has_target(info: object, target: str) -> bool:
    """Whether any artifact in the BUILD_INFO document has a build for `target`."""
    artifacts = info.get("artifacts") if isinstance(info, dict) else None
    if not isinstance(artifacts, dict):
        return False
    for artifact in artifacts.values():
        builds = artifact.get("builds") if isinstance(artifact, dict) else None
        if isinstance(builds, dict) and target in builds:
            return True
    return False


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--target", required=True, help="Rust target triple, e.g. aarch64-unknown-linux-gnu")
    parser.add_argument("--build-info", type=Path, default=DEFAULT_BUILD_INFO)
    args = parser.parse_args(argv)
    try:
        info = json.loads(args.build_info.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        print(f"ci_has_target: cannot read {args.build_info}: {exc}", file=sys.stderr)
        return 1
    return 0 if has_target(info, args.target) else 1


if __name__ == "__main__":
    sys.exit(main())
