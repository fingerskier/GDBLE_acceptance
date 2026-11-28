"""Loader and validator for profile/profile.toml, the GATT profile source of truth."""

from __future__ import annotations

import re
import tomllib
from dataclasses import dataclass
from pathlib import Path

PROPERTIES = frozenset({"read", "write", "write_without_response", "notify", "indicate"})
DESCRIPTOR_PERMISSIONS = frozenset({"read", "write"})
ORIGINS = frozenset({"btleplug", "gdble", "standard"})
BTLEPLUG_BASE_SUFFIX = "-b5a3-f393-e0a9-e50e24dcca9e"
BTLEPLUG_EXCEPTION = ("gdble_extras", "dup_notify")
# The [probes] the acceptance checks need: T15 reads absent_characteristic in the rw service and
# expects CHARACTERISTIC_NOT_FOUND.
REQUIRED_PROBES = ("absent_characteristic",)
_UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")


class ProfileError(ValueError):
    """Raised when the profile is malformed or violates a profile rule."""


@dataclass(frozen=True)
class Descriptor:
    key: str
    uuid: str
    permissions: frozenset[str]
    value: bytes | None


@dataclass(frozen=True)
class Characteristic:
    key: str
    uuid: str
    properties: frozenset[str]
    value: bytes | None
    descriptors: tuple[Descriptor, ...]


@dataclass(frozen=True)
class Service:
    key: str
    uuid: str
    origin: str
    primary: bool
    includes: tuple[str, ...]
    characteristics: tuple[Characteristic, ...]


@dataclass(frozen=True)
class Advertising:
    appearance: int
    tx_power: int
    manufacturer_id: int
    manufacturer_data: bytes
    scan_response_service: str
    alt_service_data: bytes


@dataclass(frozen=True)
class Profile:
    schema: int
    name: str
    second_name: str
    btleplug_commit: str
    advertising: Advertising
    services: tuple[Service, ...]
    opcodes: dict[str, dict[str, int]]
    limits: dict[str, int]
    # UUIDs the profile does not serve, for the checks' error paths.
    probes: dict[str, str]

    def service(self, key: str) -> Service:
        for svc in self.services:
            if svc.key == key:
                return svc
        raise KeyError(f"unknown service {key!r}")

    def characteristic(self, service_key: str, char_key: str) -> Characteristic:
        for char in self.service(service_key).characteristics:
            if char.key == char_key:
                return char
        raise KeyError(f"unknown characteristic {service_key}/{char_key}")


def _uuid(value: object, where: str) -> str:
    if not isinstance(value, str) or not _UUID_RE.match(value):
        raise ProfileError(f"{where}: uuid must be lowercase 36-char hyphenated, got {value!r}")
    return value


def _hex(value: object, where: str) -> bytes | None:
    if value is None:
        return None
    if not isinstance(value, str):
        raise ProfileError(f"{where}: value must be a hex string")
    try:
        return bytes.fromhex(value)
    except ValueError as exc:
        raise ProfileError(f"{where}: invalid hex {value!r}") from exc


def _flags(values: object, allowed: frozenset[str], where: str, what: str) -> frozenset[str]:
    if not isinstance(values, list):
        raise ProfileError(f"{where}: {what} must be a list")
    bad = [v for v in values if v not in allowed]
    if bad:
        raise ProfileError(f"{where}: unknown {what} {bad!r}")
    return frozenset(values)


def _unique(keys: list[str], where: str) -> None:
    seen: set[str] = set()
    for key in keys:
        if key in seen:
            raise ProfileError(f"{where}: duplicate key {key!r}")
        seen.add(key)


def _required(table: dict, name: str, where: str):
    if name not in table:
        raise ProfileError(f"{where}: missing {name!r}")
    return table[name]


def _descriptor(raw: dict, where: str) -> Descriptor:
    key = _required(raw, "key", where)
    where = f"{where}/{key}"
    return Descriptor(
        key=key,
        uuid=_uuid(_required(raw, "uuid", where), where),
        permissions=_flags(_required(raw, "permissions", where), DESCRIPTOR_PERMISSIONS, where, "permission"),
        value=_hex(raw.get("value"), where),
    )


def _characteristic(raw: dict, where: str) -> Characteristic:
    key = _required(raw, "key", where)
    where = f"{where}/{key}"
    descs = tuple(_descriptor(d, where) for d in raw.get("descriptors", []))
    _unique([d.key for d in descs], f"{where} descriptors")
    return Characteristic(
        key=key,
        uuid=_uuid(_required(raw, "uuid", where), where),
        properties=_flags(_required(raw, "properties", where), PROPERTIES, where, "property"),
        value=_hex(raw.get("value"), where),
        descriptors=descs,
    )


def _service(raw: dict) -> Service:
    key = _required(raw, "key", "service")
    where = f"service {key}"
    origin = _required(raw, "origin", where)
    if origin not in ORIGINS:
        raise ProfileError(f"{where}: unknown origin {origin!r}")
    chars = tuple(_characteristic(c, where) for c in raw.get("characteristics", []))
    _unique([c.key for c in chars], f"{where} characteristics")
    svc = Service(
        key=key,
        uuid=_uuid(_required(raw, "uuid", where), where),
        origin=origin,
        primary=bool(_required(raw, "primary", where)),
        includes=tuple(raw.get("includes", [])),
        characteristics=chars,
    )
    if origin != "btleplug":
        for char in chars:
            if char.uuid.endswith(BTLEPLUG_BASE_SUFFIX) and (key, char.key) != BTLEPLUG_EXCEPTION:
                raise ProfileError(
                    f"{where}/{char.key}: non-btleplug attribute on btleplug base UUID"
                )
    return svc


def _int_table(raw: object, where: str) -> dict[str, int]:
    if not isinstance(raw, dict) or not all(isinstance(v, int) for v in raw.values()):
        raise ProfileError(f"{where}: must be a table of integers")
    return dict(raw)


def _probes(raw: object, services: tuple[Service, ...]) -> dict[str, str]:
    """[probes]: UUIDs the checks probe GDBLE's lookups with. Each must be one the profile serves
    nowhere, as a service, characteristic or descriptor, or the lookup would find it."""
    if not isinstance(raw, dict):
        raise ProfileError("probes: must be a table of UUIDs")
    probes = {key: _uuid(value, f"probes.{key}") for key, value in raw.items()}
    for key in REQUIRED_PROBES:
        if key not in probes:
            raise ProfileError(f"probes: missing {key!r}")
    served = {svc.uuid for svc in services}
    for svc in services:
        for char in svc.characteristics:
            served.add(char.uuid)
            served.update(desc.uuid for desc in char.descriptors)
    for key, uuid in probes.items():
        if uuid in served:
            raise ProfileError(f"probes.{key}: the profile serves {uuid}; a probe names what it lacks")
    return probes


def _advertising(raw: dict) -> Advertising:
    where = "advertising"
    return Advertising(
        appearance=_required(raw, "appearance", where),
        tx_power=_required(raw, "tx_power", where),
        manufacturer_id=_required(raw, "manufacturer_id", where),
        manufacturer_data=_hex(_required(raw, "manufacturer_data", where), where) or b"",
        scan_response_service=_required(raw, "scan_response_service", where),
        alt_service_data=_hex(_required(raw, "alt_service_data", where), where) or b"",
    )


def loads_profile(text: str) -> Profile:
    try:
        raw = tomllib.loads(text)
    except tomllib.TOMLDecodeError as exc:
        raise ProfileError(f"invalid TOML: {exc}") from exc

    services = tuple(_service(s) for s in raw.get("services", []))
    _unique([s.key for s in services], "services")
    known = {s.key for s in services}
    for svc in services:
        for inc in svc.includes:
            if inc not in known:
                raise ProfileError(f"service {svc.key}: includes unknown service {inc!r}")

    adv = _advertising(_required(raw, "advertising", "profile"))
    if adv.scan_response_service not in known:
        raise ProfileError(f"advertising: unknown scan_response_service {adv.scan_response_service!r}")

    opcodes_raw = _required(raw, "opcodes", "profile")
    return Profile(
        schema=_required(raw, "schema", "profile"),
        name=_required(raw, "name", "profile"),
        second_name=_required(raw, "second_name", "profile"),
        btleplug_commit=_required(raw, "btleplug_commit", "profile"),
        advertising=adv,
        services=services,
        opcodes={k: _int_table(v, f"opcodes.{k}") for k, v in opcodes_raw.items()},
        limits=_int_table(_required(raw, "limits", "profile"), "limits"),
        probes=_probes(_required(raw, "probes", "profile"), services),
    )


def load_profile(path: Path) -> Profile:
    return loads_profile(Path(path).read_text(encoding="utf-8"))
