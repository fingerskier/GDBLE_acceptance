"""Parse addon.lock, which pins exactly which GDBLE addon the acceptance rig tests."""

from __future__ import annotations

import re
import tomllib
from dataclasses import dataclass
from pathlib import Path
from typing import Literal

_COMMIT_RE = re.compile(r"[0-9a-f]{40}")
_SHA256_RE = re.compile(r"[0-9a-f]{64}")
_ARTIFACT_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
_REPO_RE = re.compile(r"https://[A-Za-z0-9][^\s]*")


class LockError(ValueError):
    """addon.lock is malformed."""


@dataclass(frozen=True)
class AddonLock:
    source: Literal["commit", "artifact"]
    repo: str
    commit: str | None
    run_id: int | None
    artifact: str | None
    source_sha256: str


def load_lock(path: Path) -> AddonLock:
    data = tomllib.loads(Path(path).read_text(encoding="utf-8"))
    source = data.get("source")
    if source not in ("commit", "artifact"):
        raise LockError(f"source must be 'commit' or 'artifact', got {source!r}")
    repo = data.get("repo")
    if not isinstance(repo, str) or not _REPO_RE.fullmatch(repo):
        raise LockError("repo must be an https:// URL")
    commit = data.get("commit")
    run_id = data.get("run_id")
    artifact = data.get("artifact")
    if source == "commit":
        if not isinstance(commit, str) or not _COMMIT_RE.fullmatch(commit):
            raise LockError("commit mode requires a 40-hex commit")
    else:
        if not isinstance(run_id, int) or isinstance(run_id, bool) or not isinstance(artifact, str) or not artifact:
            raise LockError("artifact mode requires run_id and artifact")
        if not _ARTIFACT_RE.fullmatch(artifact):
            raise LockError(f"unsafe artifact name: {artifact!r}")
    sha = data.get("source_sha256")
    if not isinstance(sha, str) or not _SHA256_RE.fullmatch(sha):
        raise LockError("source_sha256 must be 64 hex characters")
    return AddonLock(source, repo, commit, run_id, artifact, sha)
