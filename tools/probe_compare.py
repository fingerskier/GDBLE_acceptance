"""Pure comparison of what a peripheral exposes against profile/profile.toml.

Stdlib only, so it is unit-tested without bleak. probe_peripheral.py feeds it
the values bleak reports.
"""

from __future__ import annotations

from dataclasses import dataclass

from tools.profile import Profile

IGNORED_SERVICES = frozenset({
    "00001800-0000-1000-8000-00805f9b34fb",  # GAP
    "00001801-0000-1000-8000-00805f9b34fb",  # GATT
})

_BLEAK_PROPERTIES = {
    "read": "read",
    "write": "write",
    "write-without-response": "write_without_response",
    "notify": "notify",
    "indicate": "indicate",
}


@dataclass(frozen=True)
class DiscoveredChar:
    uuid: str
    properties: frozenset[str]


@dataclass(frozen=True)
class DiscoveredService:
    uuid: str
    characteristics: tuple[DiscoveredChar, ...]


def normalize_properties(bleak_props: list[str]) -> frozenset[str]:
    """Map bleak property names to the profile's; unrelated ones are dropped."""
    return frozenset(_BLEAK_PROPERTIES[p] for p in bleak_props if p in _BLEAK_PROPERTIES)


def _fmt(props: frozenset[str]) -> str:
    return "{" + ", ".join(sorted(props)) + "}"


def compare_gatt(profile: Profile, services: list[DiscoveredService]) -> list[str]:
    """Return one message per difference; an empty list means the GATT table matches."""
    problems: list[str] = []
    found = {s.uuid.lower(): s for s in services if s.uuid.lower() not in IGNORED_SERVICES}
    expected = {s.uuid for s in profile.services}

    for svc in profile.services:
        got = found.get(svc.uuid)
        if got is None:
            # CoreBluetooth lists secondary services only under their parent.
            if svc.primary:
                problems.append(f"service {svc.key} ({svc.uuid}) missing")
            continue
        got_chars = {c.uuid.lower(): c for c in got.characteristics}
        for char in svc.characteristics:
            seen = got_chars.get(char.uuid)
            if seen is None:
                problems.append(f"{svc.key}/{char.key} ({char.uuid}) missing")
            elif seen.properties != char.properties:
                problems.append(
                    f"{svc.key}/{char.key} ({char.uuid}) properties "
                    f"expected {_fmt(char.properties)}, got {_fmt(seen.properties)}"
                )
        if svc.origin == "standard":
            continue  # the vendor's DIS file serves more characteristics than the profile lists
        listed = {c.uuid for c in svc.characteristics}
        for uuid in got_chars:
            if uuid not in listed:
                problems.append(f"unexpected characteristic {uuid} in service {svc.key}")

    for uuid in found:
        if uuid not in expected:
            problems.append(f"unexpected service {uuid}")
    return problems


def compare_advert(
    profile: Profile,
    name: str,
    service_uuids: list[str],
    manufacturer_data: dict[int, bytes],
) -> list[str]:
    """Check the name, the scan-response service UUID and the manufacturer data."""
    problems: list[str] = []
    if name not in (profile.name, profile.second_name):
        problems.append(f"name expected {profile.name!r} or {profile.second_name!r}, got {name!r}")

    adv = profile.advertising
    want_uuid = profile.service(adv.scan_response_service).uuid
    if want_uuid not in {u.lower() for u in service_uuids}:
        problems.append(f"advertised service UUIDs lack {want_uuid}")

    got = manufacturer_data.get(adv.manufacturer_id)
    if got is None:
        problems.append(f"manufacturer data for company 0x{adv.manufacturer_id:04X} missing")
    elif bytes(got) != adv.manufacturer_data:
        problems.append(
            f"manufacturer data 0x{adv.manufacturer_id:04X} expected "
            f"{adv.manufacturer_data.hex()}, got {bytes(got).hex()}"
        )
    return problems
