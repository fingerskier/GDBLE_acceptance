"""Fetch the pinned GDBLE addon, verify its hashes and provenance, and install it.

Usage: python3 tools/fetch_addon.py [--lock addon.lock] [--path DIR] [--dest godot/addons/gdble]

The addon is copied into private staging beside --dest and verified there, so the installed
tree is exactly the verified one. The new addon and godot/app/pin.json then replace the old
ones together: the old ones are kept until both replacements succeed, and any failure puts
both back.

pin.json records where the installed addon came from: pinned (false for --path), source
(commit, artifact or path), repo, commit, run_id, artifact, and source_sha256 (read from the
installed BUILD_INFO.json). commit is the locked commit in commit mode and the workflow run's
headSha in artifact mode (null for --path). P3's results report it as addon.source_commit.
"""

from __future__ import annotations

import argparse
import errno
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path, PurePosixPath
from urllib.parse import urlparse

REPO_ROOT = Path(__file__).resolve().parents[1]
if __package__ in (None, ""):
    # Run as a script: Python put tools/ first on sys.path, where tools/profile.py would
    # shadow the stdlib `profile` module. Replace it with the repo root, so `tools.*`
    # imports work and `profile` is the stdlib's. (Under -P there is no tools/ entry.)
    if Path(sys.path[0]).resolve() == REPO_ROOT / "tools":
        sys.path[0] = str(REPO_ROOT)
    else:
        sys.path.insert(0, str(REPO_ROOT))

from tools.addon_lock import AddonLock, load_lock  # noqa: E402

DEFAULT_LOCK = REPO_ROOT / "addon.lock"
DEFAULT_DEST = REPO_ROOT / "godot" / "addons" / "gdble"
ADDON_SUBPATH = "addons/gdble"
# Either file marks a directory as a GDBLE addon, which --dest may replace.
ADDON_MARKERS = ("BUILD_INFO.json", "gdble.gdextension")
_SHA256_RE = re.compile(r"[0-9a-f]{64}")
_COMMIT_RE = re.compile(r"[0-9a-f]{40}")
# Never follow a symlink, and don't block on a FIFO swapped in for a file.
_OPEN_FLAGS = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_BINARY", 0)


class AddonError(ValueError):
    """The addon failed verification or could not be fetched."""


class RollbackError(AddonError):
    """An install failed and could not put every old file back. The old ones are kept on disk."""


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _walk_files(addon_dir: Path) -> set[str]:
    """Relative posix paths of every file. Any symlink anywhere is rejected."""
    if addon_dir.is_symlink():
        raise AddonError(f"addon directory is a symlink: {addon_dir}")
    files: set[str] = set()
    for root, dirs, names in os.walk(addon_dir, followlinks=False):
        for entry in dirs + names:
            full = Path(root) / entry
            if full.is_symlink():
                raise AddonError(f"symlink in addon: {full.relative_to(addon_dir).as_posix()}")
        files.update((Path(root) / n).relative_to(addon_dir).as_posix() for n in names)
    return files


def _check_listed_name(name: str) -> None:
    posix = PurePosixPath(name)
    if posix.is_absolute() or "\\" in name or ".." in posix.parts or name.startswith("/"):
        raise AddonError(f"unsafe path in SHA256SUMS: {name!r}")


def verify_addon(addon_dir: Path, expected_source_sha256: str | None) -> dict:
    """Check SHA256SUMS and BUILD_INFO.json. Returns the parsed BUILD_INFO."""
    addon_dir = Path(addon_dir)
    sums_path = addon_dir / "SHA256SUMS"
    info_path = addon_dir / "BUILD_INFO.json"
    if not sums_path.is_file():
        raise AddonError("SHA256SUMS is missing")
    if not info_path.is_file():
        raise AddonError("BUILD_INFO.json is missing")

    on_disk = _walk_files(addon_dir)

    listed: dict[str, str] = {}
    for line in sums_path.read_text(encoding="utf-8").splitlines():
        value, sep, name = line.partition("  ")
        if not sep or not _SHA256_RE.fullmatch(value) or not name or name in listed:
            raise AddonError(f"invalid SHA256SUMS line: {line!r}")
        _check_listed_name(name)
        listed[name] = value

    for name, expected in listed.items():
        target = addon_dir / name
        if not target.is_file():
            raise AddonError(f"file listed in SHA256SUMS is missing: {name}")
        if _sha256(target) != expected:
            raise AddonError(f"hash mismatch: {name}")

    unlisted = sorted(on_disk - set(listed) - {"SHA256SUMS"})
    if unlisted:
        raise AddonError("file not listed in SHA256SUMS: " + ", ".join(unlisted))

    info = json.loads(info_path.read_text(encoding="utf-8"))
    if not isinstance(info, dict):
        raise AddonError("BUILD_INFO.json is not a JSON object")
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


def _check_dest(dest: Path) -> Path:
    """Return dest made absolute. Refuses symlinks and dangerous locations, and an existing dest
    that is not an addon: a file, or a non-empty directory without any of ADDON_MARKERS."""
    if dest.is_symlink():
        raise AddonError(f"refusing symlinked dest: {dest}")
    resolved = dest.resolve()
    home = Path.home().resolve()
    if (
        resolved == Path(resolved.anchor)
        or resolved == home
        or resolved == REPO_ROOT
        or REPO_ROOT.is_relative_to(resolved)
    ):
        raise AddonError(f"refusing unsafe dest: {resolved}")
    if len(resolved.parts) < 4:
        raise AddonError(f"dest too shallow to derive godot/app/pin.json: {resolved}")
    if resolved.exists():
        if not resolved.is_dir():
            raise AddonError(f"refusing to replace a file: {resolved}")
        if any(resolved.iterdir()) and not any((resolved / name).is_file() for name in ADDON_MARKERS):
            raise AddonError(
                f"refusing to replace {resolved}: not an addon (it has neither "
                f"{' nor '.join(ADDON_MARKERS)})"
            )
    return resolved


def _default_pin_path(dest: Path) -> Path:
    return dest.parents[1] / "app" / "pin.json"


def _copy_file(src: Path, dst: Path, rel: str) -> None:
    try:
        fd = os.open(src, _OPEN_FLAGS)
    except OSError as error:
        if error.errno == errno.ELOOP or src.is_symlink():
            raise AddonError(f"symlink in addon: {rel}") from error
        raise
    with os.fdopen(fd, "rb") as source:
        mode = os.fstat(source.fileno()).st_mode
        if not stat.S_ISREG(mode):
            raise AddonError(f"not a regular file in addon: {rel}")
        with open(dst, "xb") as target:
            shutil.copyfileobj(source, target)
    os.chmod(dst, stat.S_IMODE(mode))


def _copy_tree(src: Path, dst: Path) -> None:
    """Copy src's directories and regular files into the new directory dst. A symlink anywhere in
    src, or any other special file, is refused, never followed or copied."""
    if src.is_symlink() or not src.is_dir():
        raise AddonError(f"addon source is not a directory: {src}")
    os.mkdir(dst)
    for root, dirs, names in os.walk(src):
        here = Path(root)
        for name in dirs:
            rel = (here / name).relative_to(src).as_posix()
            if not stat.S_ISDIR(os.lstat(here / name).st_mode):
                raise AddonError(f"symlink in addon: {rel}")
            os.mkdir(dst / rel)
        for name in names:
            rel = (here / name).relative_to(src).as_posix()
            _copy_file(here / name, dst / rel, rel)


def _private_dir(parent: Path, prefix: str) -> Path:
    """A new directory only this user can enter, beside the files it will replace."""
    parent.mkdir(parents=True, exist_ok=True)
    return Path(tempfile.mkdtemp(prefix=prefix, dir=parent))


def _replace_together(moves: list[tuple[Path, Path, Path]]) -> None:
    """For each (new, target, backup), move an existing target to backup, then new to target.

    Either every target is replaced or none is: on any failure, even an interrupt, the moves made
    so far are undone in reverse. The caller deletes the backups once this returns.

    Each move is recorded before it is made, because an interrupt can arrive right after a rename
    returns and before the next statement. The undo therefore asks the filesystem what moved: a
    recorded move is undone only if its source is gone from where it started and present where it
    went. Anything else is reported as stuck, so the caller keeps the directories that hold it.
    """
    undo: list[tuple[Path, Path]] = []  # (where the move put it, where it was before)
    try:
        for new, target, backup in moves:
            if os.path.lexists(target):
                undo.append((backup, target))
                os.rename(target, backup)
            undo.append((target, new))
            os.rename(new, target)
    except BaseException as error:
        stuck = []
        for moved, original in reversed(undo):
            try:
                if not os.path.lexists(moved):
                    continue  # this move never happened
                if os.path.lexists(original):
                    stuck.append(f"{original} is occupied, so {moved} stays where it is")
                    continue
                os.rename(moved, original)
            except OSError as undo_error:
                stuck.append(f"{original} is at {moved} ({undo_error})")
        if stuck:
            raise RollbackError("install failed and could not put back: " + "; ".join(stuck)) from error
        raise


def _install(src: Path, dest: Path, pin_path: Path, expected_source_sha256: str | None, pin: dict) -> dict:
    """Install the addon at src as dest and write pin.json: both, or neither.

    src is copied into private staging beside dest and verified there, so the installed tree is
    exactly the verified one, and pin.json's source_sha256 comes from that tree's BUILD_INFO.json.
    Returns the installed BUILD_INFO.
    """
    staging = _private_dir(dest.parent, ".gdble-new-")
    pin_staging = None
    keep = False
    try:
        staged = staging / "new"
        _copy_tree(src, staged)
        info = verify_addon(staged, expected_source_sha256)
        pin_staging = _private_dir(pin_path.parent, ".pin-new-")
        staged_pin = pin_staging / "new"
        staged_pin.write_text(
            json.dumps({**pin, "source_sha256": info.get("source_sha256")}, indent=2) + "\n",
            encoding="utf-8",
            newline="\n",
        )
        _replace_together([(staged, dest, staging / "old"), (staged_pin, pin_path, pin_staging / "old")])
    except RollbackError:
        keep = True  # the staging directories hold old files that could not be put back
        raise
    finally:
        if not keep:
            shutil.rmtree(staging, ignore_errors=True)
            if pin_staging is not None:
                shutil.rmtree(pin_staging, ignore_errors=True)
    return info


def _find_addon_root(tmp: Path) -> Path:
    """Locate the addon inside a downloaded artifact, which may or may not nest it."""
    for candidate in (tmp, tmp / ADDON_SUBPATH, tmp / "gdble"):
        if (candidate / "BUILD_INFO.json").is_file():
            return candidate
    raise AddonError("downloaded artifact contains no BUILD_INFO.json")


def _run_head_sha(lock: AddonLock, runner) -> str:
    """The commit the artifact's workflow run was triggered for: its headSha."""
    cmd = ["gh", "run", "view", str(lock.run_id), "-R", _repo_slug(lock.repo), "--json", "headSha"]
    result = runner(cmd, check=True, capture_output=True, text=True)
    try:
        head_sha = json.loads(result.stdout).get("headSha")
    except (AttributeError, TypeError, ValueError) as error:
        raise AddonError(f"`gh run view {lock.run_id}` reported no headSha") from error
    if not isinstance(head_sha, str) or not _COMMIT_RE.fullmatch(head_sha):
        raise AddonError(f"run {lock.run_id} has no valid headSha: {head_sha!r}")
    return head_sha


def fetch(lock: AddonLock, dest: Path, *, runner=subprocess.run, pin_path: Path | None = None) -> Path:
    """Fetch the locked addon, verify it, and install it at dest with its pin.json.

    pin.json goes to <dest>/../../app/pin.json (godot/app/pin.json) unless pin_path is given.
    """
    dest = _check_dest(Path(dest))
    pin_path = Path(pin_path) if pin_path else _default_pin_path(dest)
    with tempfile.TemporaryDirectory(prefix="gdble-fetch-") as tmp_name:
        tmp = Path(tmp_name).resolve()
        if lock.source == "commit":
            clone = tmp / "clone"
            runner(["git", "clone", "--filter=blob:none", "--no-checkout", "--", lock.repo, str(clone)], check=True)
            runner(["git", "-C", str(clone), "sparse-checkout", "set", ADDON_SUBPATH], check=True)
            runner(["git", "-C", str(clone), "checkout", lock.commit], check=True)
            addon, commit = clone / ADDON_SUBPATH, lock.commit
        else:
            commit = _run_head_sha(lock, runner)
            out = tmp / "artifact"
            out.mkdir()
            runner(
                ["gh", "run", "download", str(lock.run_id), "-R", _repo_slug(lock.repo),
                 "-n", lock.artifact, "-D", str(out)],
                check=True,
            )
            addon = _find_addon_root(out)
        if not addon.resolve().is_relative_to(tmp):
            raise AddonError(f"fetched addon resolves outside the download: {addon.resolve()}")
        _install(addon, dest, pin_path, lock.source_sha256, {
            "pinned": True,
            "source": lock.source,
            "repo": lock.repo,
            "commit": commit,
            "run_id": lock.run_id,
            "artifact": lock.artifact,
        })
    return dest


def install_local(src: Path, dest: Path, pin_path: Path | None = None) -> Path:
    """Install a local addon for development. Hashes are verified, the lock's source_sha256 is not."""
    dest = _check_dest(Path(dest))
    pin_path = Path(pin_path) if pin_path else _default_pin_path(dest)
    _install(Path(src), dest, pin_path, None, {
        "pinned": False,
        "source": "path",
        "repo": None,
        "commit": None,
        "run_id": None,
        "artifact": None,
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
