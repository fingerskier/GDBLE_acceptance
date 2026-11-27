"""Check profile/profile.toml's btleplug part against btleplug's gatt_uuids.rs.

Usage: verify_btleplug_profile.py --fetch | --source PATH
"""

from __future__ import annotations

import argparse
import re
import sys
import urllib.request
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

from tools.profile import Profile, load_profile  # noqa: E402

PROFILE_PATH = REPO_ROOT / "profile" / "profile.toml"
URL = "https://raw.githubusercontent.com/deviceplug/btleplug/{commit}/tests/common/gatt_uuids.rs"

# pub const NAME: Uuid = Uuid::from_u128(0x00000001_b5a3_f393_e0a9_e50e24dcca9e);
_UUID_CONST_RE = re.compile(
    r"pub\s+const\s+\w+\s*:\s*Uuid\s*=\s*Uuid::from_u128\(\s*0x([0-9a-fA-F_]+)\s*\)\s*;"
)


def parse_btleplug_uuids(rust_source: str) -> set[str]:
    uuids = set()
    for match in _UUID_CONST_RE.finditer(rust_source):
        digits = match.group(1).replace("_", "").lower()
        if len(digits) != 32:
            raise ValueError(f"UUID literal is not 128-bit: 0x{match.group(1)}")
        uuids.add(f"{digits[:8]}-{digits[8:12]}-{digits[12:16]}-{digits[16:20]}-{digits[20:]}")
    return uuids


def _profile_uuids(profile: Profile) -> set[str]:
    uuids: set[str] = set()
    for service in profile.services:
        if service.origin != "btleplug":
            continue
        uuids.add(service.uuid)
        for char in service.characteristics:
            uuids.add(char.uuid)
            uuids.update(desc.uuid for desc in char.descriptors)
    return uuids


def compare(profile: Profile, uuids: set[str]) -> list[str]:
    ours = _profile_uuids(profile)
    problems = [f"in btleplug but not in profile: {u}" for u in sorted(uuids - ours)]
    problems += [f"in profile but not in btleplug: {u}" for u in sorted(ours - uuids)]
    return problems


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--source", type=Path, help="local copy of gatt_uuids.rs")
    group.add_argument("--fetch", action="store_true", help="download from the pinned commit")
    args = parser.parse_args(argv)

    profile = load_profile(PROFILE_PATH)
    if args.fetch:
        url = URL.format(commit=profile.btleplug_commit)
        with urllib.request.urlopen(url, timeout=30) as response:
            source = response.read().decode("utf-8")
    else:
        source = args.source.read_text(encoding="utf-8")

    problems = compare(profile, parse_btleplug_uuids(source))
    if problems:
        print(f"btleplug profile drift against {profile.btleplug_commit[:7]}:", file=sys.stderr)
        for line in problems:
            print(f"  {line}", file=sys.stderr)
        return 1
    print(f"btleplug profile matches {profile.btleplug_commit[:7]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
