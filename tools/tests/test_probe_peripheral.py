"""probe_peripheral's steps, run against a fake bleak: CI has no bleak and no board."""

import argparse
import asyncio
import contextlib
import importlib
import io
import struct
import sys
import types
import unittest
from unittest import mock

from tools.gen_profile import PROFILE_PATH
from tools.profile import load_profile

PROFILE = load_profile(PROFILE_PATH)
STEPS = [
    "advert",
    "setup-reset",
    "gatt",
    "static read",
    "counter increments",
    "write/read round trip",
    "long write",
    "write without response",
    "stream",
    "indication",
    "refused subscribe",
    "error read",
    "reset",
]
BLEAK_PROPERTIES = {"write_without_response": "write-without-response"}


class FakeBleakError(Exception):
    pass


def uuid(service_key: str, char_key: str) -> str:
    return PROFILE.characteristic(service_key, char_key).uuid


class FakePeripheral:
    """A BleakClient that behaves like a healthy reference peripheral."""

    def __init__(self) -> None:
        self.notify: dict[str, object] = {}
        self.timers: list[asyncio.TimerHandle] = []
        self.fail_next_reset = False
        self.long_value_keep = None  # keep only this many bytes of 0206 writes
        self.services = [
            types.SimpleNamespace(
                uuid=svc.uuid,
                characteristics=[
                    types.SimpleNamespace(uuid=c.uuid, properties=[BLEAK_PROPERTIES.get(p, p) for p in c.properties])
                    for c in svc.characteristics
                ],
            )
            for svc in PROFILE.services
        ]
        self.reset()

    def reset(self) -> None:
        self.counter = 0
        self.rw_value = b""
        self.long_value = bytearray()
        self.wwr = [0, 0, 0]  # count, last sequence number, out of order

    async def __aenter__(self):
        return self

    async def __aexit__(self, *exc) -> bool:
        for timer in self.timers:
            timer.cancel()
        return False

    def _later(self, delay: float, char: str, data: bytes) -> None:
        def fire() -> None:
            if char in self.notify:
                self.notify[char](None, bytearray(data))

        loop = asyncio.get_running_loop()
        self.timers.append(loop.call_at(loop.time() + delay, fire))

    async def write_gatt_char(self, char: str, data: bytes, response: bool) -> None:
        data = bytes(data)
        if char == uuid("control", "control_point"):
            if data[0] == PROFILE.opcodes["btleplug"]["reset_state"]:
                if self.fail_next_reset:
                    self.fail_next_reset = False
                    raise FakeBleakError("write failed")
                self.reset()
            elif data[0] == PROFILE.opcodes["btleplug"]["start_notifications"]:
                self._later(0.01, uuid("notify", "indicate"), b"\x00")
        elif char == uuid("gdble_extras", "gdble_control"):
            if data[0] == PROFILE.opcodes["gdble"]["stream_start"]:
                interval, length = struct.unpack_from("<HB", data, 1)
                for seq in range(200):
                    payload = struct.pack("<I", seq) + b"\xa5" * (length - 4)
                    self._later((seq + 1) * interval / 1000, uuid("gdble_extras", "stream"), payload)
            elif data[0] == PROFILE.opcodes["gdble"]["stream_stop"]:
                for timer in self.timers:
                    timer.cancel()
        elif char == uuid("rw", "write_without_resp"):
            count, last, ooo = self.wwr
            if count and data[0] != (last + 1) & 0xFF:
                ooo += 1
            self.wwr = [count + 1, data[0], ooo]
        elif char == uuid("rw", "read_write"):
            self.rw_value = data
        elif char == uuid("rw", "long_value"):
            if self.long_value_keep is not None:
                data = data[: self.long_value_keep]
            self.long_value[: len(data)] = data  # grow only
        else:
            raise AssertionError(f"unexpected write to {char}")

    async def read_gatt_char(self, char: str) -> bytearray:
        if char == uuid("rw", "static_read"):
            return bytearray(PROFILE.characteristic("rw", "static_read").value)
        if char == uuid("rw", "counter_read"):
            self.counter += 1
            return bytearray(struct.pack("<I", self.counter - 1))
        if char == uuid("rw", "read_write"):
            return bytearray(self.rw_value)
        if char == uuid("rw", "long_value"):
            return bytearray(self.long_value)
        if char == uuid("rw", "write_log"):
            return bytearray(struct.pack("<HBB", *self.wwr))
        if char == uuid("rw", "error_char"):
            raise FakeBleakError("ATT error 0x80")
        raise AssertionError(f"unexpected read of {char}")

    async def start_notify(self, char: str, callback) -> None:
        if char == uuid("notify", "refused_notify"):
            raise FakeBleakError("ATT error 0xFC")
        self.notify[char] = callback

    async def stop_notify(self, char: str) -> None:
        self.notify.pop(char, None)


class FakeScanner:
    @staticmethod
    async def discover(timeout: float, return_adv: bool):
        device = types.SimpleNamespace(name=PROFILE.name)
        adv = types.SimpleNamespace(
            local_name=PROFILE.name,
            service_uuids=[PROFILE.service(PROFILE.advertising.scan_response_service).uuid],
            manufacturer_data={PROFILE.advertising.manufacturer_id: PROFILE.advertising.manufacturer_data},
        )
        return {"00:00:00:00:00:01": (device, adv)}


def import_probe():
    """tools.probe_peripheral, imported against a fake bleak."""
    bleak = types.ModuleType("bleak")
    bleak.BleakClient = FakePeripheral
    bleak.BleakScanner = FakeScanner
    exc = types.ModuleType("bleak.exc")
    exc.BleakError = FakeBleakError
    bleak.exc = exc
    with mock.patch.dict(sys.modules, {"bleak": bleak, "bleak.exc": exc}):
        sys.modules.pop("tools.probe_peripheral", None)
        return importlib.import_module("tools.probe_peripheral")


class ProbeTest(unittest.TestCase):
    probe = import_probe()

    def run_probe(self, peripheral: FakePeripheral) -> tuple[bool, list[str]]:
        out = io.StringIO()
        with (
            mock.patch.object(self.probe, "BleakClient", lambda device, timeout: peripheral),
            mock.patch.object(self.probe, "STREAM_SECONDS", 0.5),
            mock.patch.object(self.probe, "WRITE_SETTLE_S", 0.0),
            contextlib.redirect_stdout(out),
        ):
            ok = asyncio.run(self.probe.probe(argparse.Namespace(name=PROFILE.name, timeout=1.0)))
        return ok, out.getvalue().splitlines()

    def test_every_step_passes_in_order(self):
        ok, lines = self.run_probe(FakePeripheral())
        self.assertEqual(lines, [f"PASS {step}" for step in STEPS])
        self.assertTrue(ok)

    def test_a_failed_setup_reset_is_reported_and_the_steps_still_run(self):
        peripheral = FakePeripheral()
        peripheral.fail_next_reset = True
        ok, lines = self.run_probe(peripheral)
        self.assertFalse(ok)
        self.assertEqual(lines[1], "FAIL setup-reset: FakeBleakError: write failed")
        self.assertEqual([line.split(":")[0].split(" ", 1)[1] for line in lines], STEPS)
        self.assertNotIn("connect", "\n".join(lines))

    def test_long_write_reads_back_identically(self):
        self.assertEqual(len(self.probe.LONG_PAYLOAD), PROFILE.limits["long_value_size"])
        # No two byte pairs alike, so a segment applied at the wrong offset shows.
        pairs = [self.probe.LONG_PAYLOAD[i : i + 2] for i in range(0, len(self.probe.LONG_PAYLOAD), 2)]
        self.assertEqual(len(set(pairs)), len(pairs))
        peripheral = FakePeripheral()
        peripheral.long_value_keep = 510
        ok, lines = self.run_probe(peripheral)
        self.assertFalse(ok)
        self.assertIn("FAIL long write: wrote 512 bytes, read 510; they differ from byte 510", lines)
        self.assertEqual(sum(line.startswith("FAIL") for line in lines), 1, lines)


if __name__ == "__main__":
    unittest.main()
