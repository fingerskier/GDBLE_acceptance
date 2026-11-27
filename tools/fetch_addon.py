"""Fetch the pinned GDBLE addon, verify its hashes and provenance, and install it.

Usage: python3 tools/fetch_addon.py [--lock addon.lock] [--path DIR] [--dest godot/addons/gdble]
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from urllib.parse import urlparse

REPO_ROOT = Path(__file__).resolve().parents[1]
if __package__ in (None, ""):
    # Run as a script, put the repo root first so `tools.*` imports resolve.
    sys.path.insert(0, str(REPO_ROOT))

from tools.addon_lock import AddonLock, load_lock  # noqa: E402

DEFAULT_LOCK = REPO_ROOT / "addon.lock"
DEFAULT_DEST = REPO_ROOT / "godot" / "addons" / "gdble"
ADDON_SUBPATH = "addons/gdble"
_SHA256_RE = re.compile(r"[0-9a-f]{64}")


class AddonError(ValueError):
    """The addon failed verification or could not be fetched."""


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def verify_addon(addon_dir: Path, expected_source_sha256: str | None) -> dict:
    """Check SHA256SUMS and BUILD_INFO.json. Returns the parsed BUILD_INFO."""
    addon_dir = Path(addon_dir)
    sums_path = addon_dir / "SHA256SUMS"
    info_path = addon_dir / "BUILD_INFO.json"
    if not sums_path.is_file():
        raise AddonError("SHA256SUMS is missing")
    if not info_path.is_file():
        raise AddonError("BUILD_INFO.json is missing")

    listed: dict[str, str] = {}
    for line in sums_path.read_text(encoding="utf-8").splitlines():
        value, sep, name = line.partition("  ")
        if not sep or not _SHA256_RE.fullmatch(value) or not name or name in listed:
            raise AddonError(f"invalid SHA256SUMS line: {line!r}")
        listed[name] = value

    for name, expected in listed.items():
        target = addon_dir / name
        if not target.is_file():
            raise AddonError(f"file listed in SHA256SUMS is missing: {name}")
        if _sha256(target) != expected:
            raise AddonError(f"hash mismatch: {name}")

    on_disk = {
        p.relative_to(addon_dir).as_posix()
        for p in addon_dir.rglob("*")
        if p.is_file() and p.name != "SHA256SUMS"
    }
    unlisted = sorted(on_disk - set(listed))
    if unlisted:
        raise AddonError("file not listed in SHA256SUMS: " + ", ".join(unlisted))

    info = json.loads(info_path.read_text(encoding="utf-8"))
    if info.get("release_ready") is not True:
        raise AddonError("BUILD_INFO.release_ready is not true")
    if expected_source_sha256 is not None and info.get("source_sha256") != expected_source_sha256:
        raise AddonError(
            f"source_sha256 mismatch: lock has {expected_source_sha256}, "
            f"addon has {info.get('source_sha256')}"
        )
    return info


def _repo_slug(repo: str) -> str:
    """'https://github.com/owner/name(.git)' -> 'owner/name'."""
    path = urlparse(repo).path.strip("/")
    if path.endswith(".git"):
        path = path[:-4]
    return path


def _install(src: Path, dest: Path) -> None:
    dest = Path(dest)
    if dest.exists():
        shutil.rmtree(dest)
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copytree(src, dest)


def _write_pin(pin_path: Path, pin: dict) -> None:
    pin_path.parent.mkdir(parents=True, exist_ok=True)
    pin_path.write_text(json.dumps(pin, indent=2) + "\n", encoding="utf-8", newline="\n")


def _find_addon_root(tmp: Path) -> Path:
    """Locate the addon inside a downloaded artifact, which may or may not nest it."""
    for candidate in (tmp, tmp / ADDON_SUBPATH, tmp / "gdble"):
        if (candidate / "BUILD_INFO.json").is_file():
            return candidate
    raise AddonError("downloaded artifact contains no BUILD_INFO.json")


def fetch(lock: AddonLock, dest: Path, *, runner=subprocess.run, pin_path: Path | None = None) -> Path:
    """Fetch the locked addon, verify it, replace dest, and write pin.json.

    pin.json goes to <dest>/../../app/pin.json (godot/app/pin.json) unless pin_path is given.
    """
    dest = Path(dest)
    pin_path = Path(pin_path) if pin_path else dest.parents[1] / "app" / "pin.json"
    with tempfile.TemporaryDirectory(prefix="gdble-fetch-") as tmp_name:
        tmp = Path(tmp_name)
        if lock.source == "commit":
            clone = tmp / "clone"
            runner(["git", "clone", "--filter=blob:none", "--no-checkout", lock.repo, str(clone)], check=True)
            runner(["git", "-C", str(clone), "sparse-checkout", "set", ADDON_SUBPATH], check=True)
            runner(["git", "-C", str(clone), "checkout", lock.commit], check=True)
            addon = clone / ADDON_SUBPATH
        else:
            out = tmp / "artifact"
            out.mkdir()
            runner(
                ["gh", "run", "download", str(lock.run_id), "-R", _repo_slug(lock.repo),
                 "-n", lock.artifact, "-D", str(out)],
                check=True,
            )
            addon = _find_addon_root(out)
        verify_addon(addon, lock.source_sha256)
        _install(addon, dest)
    _write_pin(pin_path, {
        "pinned": True,
        "source": lock.source,
        "repo": lock.repo,
        "commit": lock.commit,
        "run_id": lock.run_id,
        "artifact": lock.artifact,
        "source_sha256": lock.source_sha256,
    })
    return dest


def install_local(src: Path, dest: Path, pin_path: Path | None = None) -> Path:
    """Install a local addon for development. Hashes are verified, the lock's source_sha256 is not."""
    src, dest = Path(src), Path(dest)
    pin_path = Path(pin_path) if pin_path else dest.parents[1] / "app" / "pin.json"
    info = verify_addon(src, None)
    _install(src, dest)
    _write_pin(pin_path, {
        "pinned": False,
        "source": "path",
        "repo": None,
        "commit": None,
        "run_id": None,
        "artifact": None,
        "source_sha256": info.get("source_sha256"),
    })
    return dest


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--lock", type=Path, default=DEFAULT_LOCK)
    parser.add_argument("--path", type=Path, help="copy a local addon (unpinned) instead of fetching the lock")
    parser.add_argument("--dest", type=Path, default=DEFAULT_DEST)
    args = parser.parse_args(argv)
    try:
        if args.path is not None:
            dest = install_local(args.path, args.dest)
            print(f"installed local addon (UNPINNED) at {dest}")
        else:
            dest = fetch(load_lock(args.lock), args.dest)
            print(f"installed pinned addon at {dest}")
    except (ValueError, subprocess.CalledProcessError, OSError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
