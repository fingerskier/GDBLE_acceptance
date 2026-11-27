"""Vendor the fork's demo debugger into the acceptance project as Explore mode.

Files are copied byte for byte from an exact commit (git ls-tree + git show,
never `git archive`: upstream's .gitattributes export-ignores everything outside
addons/). VENDORED.md records a sha256 per file; --check detects any local edit.

Usage:
  python3 tools/sync_explorer.py --from /path/to/GDBLE --commit SHA
  python3 tools/sync_explorer.py --check
"""

from __future__ import annotations

import argparse
import hashlib
import re
import shutil
import subprocess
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

SOURCE_URL = "https://github.com/fingerskier/GDBLE"
UPSTREAM = "Fantety/GDBLE"
SRC_PATHS = ("demo/debugger", "demo/node_2d.tscn")
DEBUGGER_DEST = "godot/debugger"
MANIFEST = "VENDORED.md"

MIT_NOTICE = """MIT License

Copyright (c) 2025 Fantety

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE."""

_ROW_RE = re.compile(r"^\| (godot/\S+) \| ([0-9a-f]{64}) \|$")
_COMMIT_RE = re.compile(r"[0-9a-f]{40}")


def _git(src_repo: Path, *args: str) -> bytes:
    return subprocess.run(
        ["git", "-C", str(src_repo), *args], check=True, capture_output=True
    ).stdout


def _dest_path(src_path: str) -> str:
    """demo/debugger/x -> godot/debugger/x ; demo/node_2d.tscn -> godot/node_2d.tscn"""
    return "godot/" + src_path[len("demo/"):]


def _render_manifest(commit: str, hashes: dict[str, str]) -> str:
    rows = "\n".join(f"| {p} | {h} |" for p, h in sorted(hashes.items()))
    return (
        "# Vendored explorer\n\n"
        f"The files below are byte-for-byte copies of the demo debugger (Explore mode). "
        f"Do not edit them here: change the fork's `demo-i18n` branch and re-run "
        f"`python3 tools/sync_explorer.py --from <GDBLE checkout> --commit <SHA>`. "
        f"`python3 tools/sync_explorer.py --check` detects any local edit.\n\n"
        f"- Source repo: {SOURCE_URL}\n"
        f"- Commit: {commit}\n"
        f"- Origin: the debugger is upstream {UPSTREAM}'s demo, with an English "
        f"translation added on the fork's `demo-i18n` branch.\n\n"
        "## Upstream license\n\n"
        f"{MIT_NOTICE}\n\n"
        "## Files\n\n"
        "| path | sha256 |\n"
        "| --- | --- |\n"
        f"{rows}\n"
    )


def sync(src_repo: Path, commit: str, dest_root: Path) -> list[str]:
    """Copy committed bytes of demo/debugger/** and demo/node_2d.tscn. Returns written paths."""
    src_repo, dest_root = Path(src_repo), Path(dest_root)
    if not _COMMIT_RE.fullmatch(commit):
        commit = _git(src_repo, "rev-parse", "--verify", f"{commit}^{{commit}}").decode().strip()
    listing = _git(src_repo, "ls-tree", "-r", "--name-only", "-z", commit, "--", *SRC_PATHS)
    names = sorted(n for n in listing.decode().split("\0") if n)
    if not names:
        raise ValueError(f"no explorer files at {commit}")
    # Start from a clean debugger dir so removed upstream files do not linger.
    shutil.rmtree(dest_root / DEBUGGER_DEST, ignore_errors=True)
    hashes: dict[str, str] = {}
    for name in names:
        data = _git(src_repo, "show", f"{commit}:{name}")
        rel = _dest_path(name)
        out = dest_root / rel
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_bytes(data)
        hashes[rel] = hashlib.sha256(data).hexdigest()
    (dest_root / MANIFEST).write_text(_render_manifest(commit, hashes), encoding="utf-8")
    return sorted(hashes)


# Godot 4.4+ writes these next to scripts and resources on import; they are not vendored content.
GENERATED_SUFFIXES = {".uid", ".import"}


def check(dest_root: Path) -> list[str]:
    """Problems found comparing disk to VENDORED.md; empty means clean."""
    dest_root = Path(dest_root)
    manifest = dest_root / MANIFEST
    if not manifest.is_file():
        return [f"missing manifest: {MANIFEST}"]
    expected = {}
    for line in manifest.read_text(encoding="utf-8").splitlines():
        m = _ROW_RE.match(line)
        if m:
            expected[m.group(1)] = m.group(2)
    if not expected:
        return [f"manifest lists no files: {MANIFEST}"]
    problems: list[str] = []
    for rel, digest in sorted(expected.items()):
        path = dest_root / rel
        if not path.is_file():
            problems.append(f"missing: {rel}")
        elif hashlib.sha256(path.read_bytes()).hexdigest() != digest:
            problems.append(f"edited: {rel}")
    root = dest_root / DEBUGGER_DEST
    if root.is_dir():
        for path in sorted(p for p in root.rglob("*") if p.is_file() or p.is_symlink()):
            rel = path.relative_to(dest_root).as_posix()
            if rel not in expected and path.suffix not in GENERATED_SUFFIXES:
                problems.append(f"extra: {rel}")
    return problems


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--from", dest="src", type=Path, help="GDBLE fork checkout")
    ap.add_argument("--commit", help="exact fork commit to vendor")
    ap.add_argument("--check", action="store_true", help="verify vendored files are unedited")
    ap.add_argument("--dest", type=Path, default=REPO_ROOT, help=argparse.SUPPRESS)
    args = ap.parse_args(argv)
    if args.check:
        problems = check(args.dest)
        for p in problems:
            print(p, file=sys.stderr)
        if problems:
            return 1
        print("vendored explorer is clean")
        return 0
    if not (args.src and args.commit):
        ap.error("--from and --commit are required unless --check")
    try:
        written = sync(args.src, args.commit, args.dest)
    except (subprocess.CalledProcessError, ValueError) as exc:
        print(f"sync failed: {exc}", file=sys.stderr)
        return 1
    for rel in written:
        print(rel)
    print(f"synced {len(written)} files; wrote {MANIFEST}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
