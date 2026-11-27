"""Probe a flashed GDBLE reference peripheral over BLE and check it against the profile.

Usage: probe_peripheral.py --name btleplug-test [--timeout 10]

Needs bleak (pip install -r tools/requirements-probe.txt). Prints PASS <step> or
FAIL <step>: <reason> per step and exits 1 if any step failed.
"""

from __future__ import annotations

import argparse
import asyncio
import struct
import sys
import time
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

from bleak import BleakClient, BleakScanner  # noqa: E402
from bleak.exc import BleakError  # noqa: E402

from tools.probe_compare import (  # noqa: E402
    DiscoveredChar,
    DiscoveredService,
    compare_advert,
    compare_gatt,
    normalize_properties,
)
from tools.profile import load_profile  # noqa: E402

PROFILE = load_profile(REPO_ROOT / "profile" / "profile.toml")


def _uuid(service_key: str, char_key: str) -> str:
    return PROFILE.characteristic(service_key, char_key).uuid


CONTROL_POINT = _uuid("control", "control_point")
STATIC_READ = _uuid("rw", "static_read")
COUNTER_READ = _uuid("rw", "counter_read")
READ_WRITE = _uuid("rw", "read_write")
LONG_VALUE = _uuid("rw", "long_value")
WRITE_WITHOUT_RESP = _uuid("rw", "write_without_resp")
ERROR_CHAR = _uuid("rw", "error_char")
WRITE_LOG = _uuid("rw", "write_log")
INDICATE = _uuid("notify", "indicate")
REFUSED_NOTIFY = _uuid("notify", "refused_notify")
GDBLE_CONTROL = _uuid("gdble_extras", "gdble_control")
STREAM = _uuid("gdble_extras", "stream")

BTLEPLUG_START = PROFILE.opcodes["btleplug"]["start_notifications"]
BTLEPLUG_RESET = PROFILE.opcodes["btleplug"]["reset_state"]
STREAM_START = PROFILE.opcodes["gdble"]["stream_start"]
STREAM_STOP = PROFILE.opcodes["gdble"]["stream_stop"]

STREAM_INTERVAL_MS = 50
STREAM_LEN = 20
STREAM_SECONDS = 3.0
RATE_TOLERANCE = 0.20
INDICATION_WAIT_S = 3.0
WRITE_SETTLE_S = 0.5  # for writes without response to land before the log is read

# All of 0206, as little-endian u16 counters 0, 1, 2, ...: no two byte pairs are alike, so a
# segment applied at the wrong offset shows. It is longer than the ATT MTU, so bleak (through
# CoreBluetooth, BlueZ or WinRT) sends it as Prepare Write requests and an Execute Write.
LONG_PAYLOAD = struct.pack(
    f"<{PROFILE.limits['long_value_size'] // 2}H", *range(PROFILE.limits["long_value_size"] // 2)
)


class Report:
    def __init__(self) -> None:
        self.failed = False

    def ok(self, step: str) -> None:
        print(f"PASS {step}", flush=True)

    def fail(self, step: str, reason: str) -> None:
        self.failed = True
        print(f"FAIL {step}: {reason}", flush=True)

    async def run(self, step: str, check) -> None:
        """Run a check coroutine; it returns None on success or a reason string."""
        try:
            reason = await check()
        except Exception as exc:  # a BLE error is a failed step, not a crashed probe
            reason = f"{type(exc).__name__}: {exc}"
        if reason:
            self.fail(step, reason)
        else:
            self.ok(step)


async def find_device(name: str, timeout: float):
    found = await BleakScanner.discover(timeout=timeout, return_adv=True)
    for device, adv in found.values():
        if (adv.local_name or device.name) == name:
            return device, adv
    return None, None


def discovered_services(client: BleakClient) -> list[DiscoveredService]:
    return [
        DiscoveredService(
            svc.uuid.lower(),
            tuple(
                DiscoveredChar(c.uuid.lower(), normalize_properties(c.properties))
                for c in svc.characteristics
            ),
        )
        for svc in client.services
    ]


async def expect_failure(coro_factory, what: str):
    """Return None if the call raised, a reason string if it unexpectedly worked."""
    try:
        await coro_factory()
    except BleakError:
        return None
    return f"{what} succeeded but the peripheral should reject it"


async def probe(args: argparse.Namespace) -> bool:
    report = Report()

    device, adv = await find_device(args.name, args.timeout)
    if device is None:
        report.fail("advert", f"no device named {args.name!r} seen in {args.timeout}s")
        return False

    async def advert():
        problems = compare_advert(
            PROFILE, adv.local_name or device.name, list(adv.service_uuids), dict(adv.manufacturer_data)
        )
        return "; ".join(problems) or None

    await report.run("advert", advert)

    async with BleakClient(device, timeout=args.timeout) as client:
        async def setup_reset():
            # A known starting state: the write log, counters, 0206 and the stream sequence
            # cleared. Reported as a step of its own, so a failure here doesn't pass for a
            # failure to connect, and the other steps still run.
            await client.write_gatt_char(CONTROL_POINT, bytes([BTLEPLUG_RESET]), response=True)

        async def gatt():
            return "; ".join(compare_gatt(PROFILE, discovered_services(client))) or None

        async def static_read():
            got = bytes(await client.read_gatt_char(STATIC_READ))
            return None if got == bytes.fromhex("01020304") else f"read {got.hex()}, expected 01020304"

        async def counter():
            first = struct.unpack("<I", bytes(await client.read_gatt_char(COUNTER_READ)))[0]
            second = struct.unpack("<I", bytes(await client.read_gatt_char(COUNTER_READ)))[0]
            return None if second == first + 1 else f"reads gave {first} then {second}, expected +1"

        async def round_trip():
            payload = bytes.fromhex("deadbeef0102")
            await client.write_gatt_char(READ_WRITE, payload, response=True)
            got = bytes(await client.read_gatt_char(READ_WRITE))
            return None if got == payload else f"wrote {payload.hex()}, read {got.hex()}"

        async def long_write():
            await client.write_gatt_char(LONG_VALUE, LONG_PAYLOAD, response=True)
            got = bytes(await client.read_gatt_char(LONG_VALUE))
            if got == LONG_PAYLOAD:
                return None
            first = next(
                (i for i, (a, b) in enumerate(zip(got, LONG_PAYLOAD)) if a != b),
                min(len(got), len(LONG_PAYLOAD)),
            )
            return f"wrote {len(LONG_PAYLOAD)} bytes, read {len(got)}; they differ from byte {first}"

        async def write_without_response():
            for seq in range(10):
                await client.write_gatt_char(WRITE_WITHOUT_RESP, bytes([seq]), response=False)
            await asyncio.sleep(WRITE_SETTLE_S)
            got = bytes(await client.read_gatt_char(WRITE_LOG))
            return None if got == bytes.fromhex("0a000900") else f"write log {got.hex()}, expected 0a000900"

        async def stream():
            seqs: list[int] = []
            started = 0.0

            def on_stream(_char, data: bytearray) -> None:
                if len(data) >= 4:
                    seqs.append(struct.unpack_from("<I", data)[0])

            await client.start_notify(STREAM, on_stream)
            try:
                started = time.monotonic()
                await client.write_gatt_char(
                    GDBLE_CONTROL,
                    bytes([STREAM_START]) + struct.pack("<HB", STREAM_INTERVAL_MS, STREAM_LEN),
                    response=True,
                )
                await asyncio.sleep(STREAM_SECONDS)
            finally:
                elapsed = time.monotonic() - started
                await client.write_gatt_char(GDBLE_CONTROL, bytes([STREAM_STOP]), response=True)
                await client.stop_notify(STREAM)
            if len(seqs) < 2:
                return f"only {len(seqs)} notifications in {elapsed:.1f}s"
            gaps = [(a, b) for a, b in zip(seqs, seqs[1:]) if b != a + 1]
            if gaps:
                return f"sequence not consecutive, e.g. {gaps[0][0]} then {gaps[0][1]}"
            expected = elapsed * 1000 / STREAM_INTERVAL_MS
            if abs(len(seqs) - expected) > expected * RATE_TOLERANCE:
                return f"{len(seqs)} notifications in {elapsed:.1f}s, expected about {expected:.0f} (+-20%)"
            return None

        async def indication():
            got = asyncio.Event()
            await client.start_notify(INDICATE, lambda _c, _d: got.set())
            try:
                await client.write_gatt_char(CONTROL_POINT, bytes([BTLEPLUG_START]), response=True)
                await asyncio.wait_for(got.wait(), INDICATION_WAIT_S)
            except asyncio.TimeoutError:
                return f"no indication within {INDICATION_WAIT_S:.0f}s"
            finally:
                await client.stop_notify(INDICATE)
            return None

        async def refused_subscribe():
            return await expect_failure(
                lambda: client.start_notify(REFUSED_NOTIFY, lambda _c, _d: None),
                "subscribing to the refused characteristic",
            )

        async def error_read():
            return await expect_failure(
                lambda: client.read_gatt_char(ERROR_CHAR), "reading the error characteristic"
            )

        async def reset():
            await client.write_gatt_char(CONTROL_POINT, bytes([BTLEPLUG_RESET]), response=True)
            got = bytes(await client.read_gatt_char(WRITE_LOG))
            return None if got == bytes(4) else f"write log {got.hex()} after reset, expected 00000000"

        await report.run("setup-reset", setup_reset)
        await report.run("gatt", gatt)
        await report.run("static read", static_read)
        await report.run("counter increments", counter)
        await report.run("write/read round trip", round_trip)
        await report.run("long write", long_write)
        await report.run("write without response", write_without_response)
        await report.run("stream", stream)
        await report.run("indication", indication)
        await report.run("refused subscribe", refused_subscribe)
        await report.run("error read", error_read)
        await report.run("reset", reset)

    return not report.failed


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--name", required=True, help="advertised name, e.g. btleplug-test")
    parser.add_argument("--timeout", type=float, default=10.0, help="scan/connect timeout in seconds")
    args = parser.parse_args()
    try:
        ok = asyncio.run(probe(args))
    except (BleakError, asyncio.TimeoutError, OSError) as exc:
        print(f"FAIL connect: {type(exc).__name__}: {exc}", flush=True)
        return 1
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
