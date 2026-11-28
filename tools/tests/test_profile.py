import unittest
from pathlib import Path

from tools.profile import ProfileError, load_profile, loads_profile

PROFILE_PATH = Path(__file__).resolve().parents[2] / "profile" / "profile.toml"

BTLEPLUG_SVC = "00000001-b5a3-f393-e0a9-e50e24dcca9e"
BTLEPLUG_CHR = "00000101-b5a3-f393-e0a9-e50e24dcca9e"
BTLEPLUG_CHR2 = "00000102-b5a3-f393-e0a9-e50e24dcca9e"
ABSENT_CHR = "00000299-b5a3-f393-e0a9-e50e24dcca9e"
PROBES = f'[probes]\nabsent_characteristic = "{ABSENT_CHR}"'


def minimal(chars: str, extra_service: str = "", includes: str = "", probes: str = PROBES) -> str:
    return f"""
schema = 1
name = "x"
second_name = "y"
btleplug_commit = "abc"

[advertising]
appearance = 1
tx_power = 0
manufacturer_id = 1
manufacturer_data = "01"
scan_response_service = "control"
alt_service_data = "01"

[opcodes.btleplug]
a = 1

[limits]
b = 1

{probes}

[[services]]
key = "control"
uuid = "{BTLEPLUG_SVC}"
origin = "btleplug"
primary = true
{includes}
{chars}
{extra_service}
"""


def char(key: str, uuid: str, props: str = '["read"]') -> str:
    return f"""
[[services.characteristics]]
key = "{key}"
uuid = "{uuid}"
properties = {props}
"""


GDBLE_SNEAKY = minimal(
    char("cp", BTLEPLUG_CHR),
    extra_service=f"""
[[services]]
key = "extras"
uuid = "0000a000-0dec-44ff-961e-d89fc4df3745"
origin = "gdble"
primary = true
{char("sneaky", "00000999-b5a3-f393-e0a9-e50e24dcca9e")}
""",
)


class ProfileTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.p = load_profile(PROFILE_PATH)

    def test_btleplug_part(self):
        p = self.p
        self.assertEqual(p.schema, 1)
        self.assertEqual(p.name, "btleplug-test")
        self.assertEqual(p.second_name, "btleplug-test-2")
        self.assertEqual(p.btleplug_commit, "1af8299c291f24fca68dfb6b7ef1b5c0475892e1")
        self.assertEqual(p.characteristic("rw", "static_read").value, bytes([1, 2, 3, 4]))
        self.assertEqual(p.characteristic("notify", "refused_notify").properties, {"notify"})
        self.assertIs(p.service("included").primary, False)
        self.assertEqual(p.service("descriptor").includes, ("included",))
        dt = p.characteristic("descriptor", "descriptor_test")
        descs = {d.key: d for d in dt.descriptors}
        self.assertEqual(descs["rw_descriptor"].permissions, {"read", "write"})
        self.assertEqual(descs["read_only_descriptor"].value, bytes.fromhex("deadbeef"))
        self.assertEqual(
            [s.key for s in p.services],
            ["control", "rw", "notify", "included", "descriptor", "gdble_extras", "dis"],
        )
        self.assertEqual(p.service("dis").origin, "standard")
        self.assertEqual(
            p.characteristic("dis", "model_number").uuid,
            "00002a24-0000-1000-8000-00805f9b34fb",
        )

    def test_extras(self):
        p = self.p
        self.assertEqual(p.service("gdble_extras").uuid, "0000a000-0dec-44ff-961e-d89fc4df3745")
        self.assertEqual(p.service("gdble_extras").origin, "gdble")
        dup = p.characteristic("gdble_extras", "dup_notify").uuid
        self.assertEqual(dup, "00000301-b5a3-f393-e0a9-e50e24dcca9e")
        self.assertEqual(dup, p.characteristic("notify", "notify").uuid)

    def test_advertising_opcodes_limits(self):
        p = self.p
        a = p.advertising
        self.assertEqual(a.appearance, 0x0340)
        self.assertEqual(a.tx_power, 0)
        self.assertEqual(a.manufacturer_id, 0xFFFF)
        self.assertEqual(a.manufacturer_data, bytes.fromhex("bbcc01"))
        self.assertEqual(a.scan_response_service, "control")
        self.assertEqual(a.alt_service_data, bytes([1]))
        self.assertEqual(
            p.opcodes["btleplug"],
            {
                "start_notifications": 1,
                "stop_notifications": 2,
                "trigger_disconnect": 3,
                "change_advertisements": 4,
                "reset_state": 5,
                "set_notification_payload": 6,
            },
        )
        self.assertEqual(p.opcodes["gdble"], {"stream_start": 1, "stream_stop": 2, "go_silent": 3})
        self.assertEqual(
            p.limits,
            {
                "rw_value_size": 256,
                "long_value_size": 512,
                "notify_payload_max": 244,
                "stream_len_min": 4,
                "stream_len_max": 180,
                "notification_interval_ms": 1000,
                "disconnect_delay_ms": 500,
                "error_att_code": 0x80,
                "refused_ccc_att_code": 0xFC,
            },
        )

    def test_probes(self):
        # T15 reads absent_characteristic in the rw service and expects CHARACTERISTIC_NOT_FOUND.
        self.assertEqual(self.p.probes, {"absent_characteristic": ABSENT_CHR})
        served = {s.uuid for s in self.p.services}
        served |= {c.uuid for s in self.p.services for c in s.characteristics}
        self.assertNotIn(ABSENT_CHR, served)

    def test_rejects_bad_probes(self):
        bad = {
            "no probes table": "",
            "no absent_characteristic": "[probes]",
            "uppercase probe": PROBES.replace(ABSENT_CHR, ABSENT_CHR.upper()),
            "probe not a string": "[probes]\nabsent_characteristic = 299",
            "probe the profile serves": PROBES.replace(ABSENT_CHR, BTLEPLUG_CHR),
            "probe naming a served service": PROBES.replace(ABSENT_CHR, BTLEPLUG_SVC),
        }
        for label, probes in bad.items():
            with self.subTest(label), self.assertRaises(ProfileError):
                loads_profile(minimal(char("cp", BTLEPLUG_CHR), probes=probes))

    def test_minimal_is_valid(self):
        loads_profile(minimal(char("cp", BTLEPLUG_CHR)))

    def test_rejects_bad_profiles(self):
        bad = {
            "unknown property": minimal(char("cp", BTLEPLUG_CHR, '["broadcast"]')),
            "uppercase uuid": minimal(char("cp", BTLEPLUG_CHR.upper())),
            "duplicate char key": minimal(char("cp", BTLEPLUG_CHR) + char("cp", BTLEPLUG_CHR2)),
            "gdble char on btleplug base": GDBLE_SNEAKY,
            "unknown include": minimal(char("cp", BTLEPLUG_CHR), includes='includes = ["nope"]'),
        }
        for label, text in bad.items():
            with self.subTest(label), self.assertRaises(ProfileError):
                loads_profile(text)

    def test_rejects_duplicate_service_key_and_bad_descriptor_permission(self):
        dup_svc = minimal(
            char("cp", BTLEPLUG_CHR),
            extra_service=f"""
[[services]]
key = "control"
uuid = "00000002-b5a3-f393-e0a9-e50e24dcca9e"
origin = "btleplug"
primary = true
""",
        )
        with self.assertRaises(ProfileError):
            loads_profile(dup_svc)
        bad_perm = minimal(
            char("cp", BTLEPLUG_CHR)
            + """
[[services.characteristics.descriptors]]
key = "d"
uuid = "000004a1-b5a3-f393-e0a9-e50e24dcca9e"
permissions = ["notify"]
"""
        )
        with self.assertRaises(ProfileError):
            loads_profile(bad_perm)


if __name__ == "__main__":
    unittest.main()
