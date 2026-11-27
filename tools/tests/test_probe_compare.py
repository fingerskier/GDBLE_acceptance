import unittest

from tools import probe_compare as pc
from tools.gen_profile import PROFILE_PATH
from tools.profile import load_profile

PROFILE = load_profile(PROFILE_PATH)


def discovered(profile, skip_chars=(), props_override=None, extra=()):
    """Build the service list a perfect peripheral would show for the profile."""
    props_override = props_override or {}
    out = []
    for svc in profile.services:
        chars = tuple(
            pc.DiscoveredChar(c.uuid, props_override.get((svc.key, c.key), c.properties))
            for c in svc.characteristics
            if (svc.key, c.key) not in skip_chars
        )
        out.append(pc.DiscoveredService(svc.uuid, chars))
    return out + list(extra)


class NormalizePropertiesTest(unittest.TestCase):
    def test_maps_bleak_names(self):
        got = pc.normalize_properties(
            ["read", "write", "write-without-response", "notify", "indicate"]
        )
        self.assertEqual(
            got, frozenset({"read", "write", "write_without_response", "notify", "indicate"})
        )

    def test_drops_unrelated_properties(self):
        self.assertEqual(pc.normalize_properties(["read", "broadcast", "extended-properties"]),
                         frozenset({"read"}))


class CompareGattTest(unittest.TestCase):
    def test_gatt_clean(self):
        self.assertEqual(pc.compare_gatt(PROFILE, discovered(PROFILE)), [])

    def test_gatt_missing_char_and_wrong_props(self):
        services = discovered(
            PROFILE,
            skip_chars={("rw", "static_read")},
            props_override={("notify", "indicate"): frozenset({"notify"})},
        )
        problems = pc.compare_gatt(PROFILE, services)
        self.assertEqual(len(problems), 2, problems)
        self.assertTrue(any("00000201-" in p and "missing" in p for p in problems), problems)
        self.assertTrue(any("00000302-" in p and "indicate" in p for p in problems), problems)

    def test_unexpected_char_and_service(self):
        extra_char = pc.DiscoveredChar("00000209-b5a3-f393-e0a9-e50e24dcca9e", frozenset({"read"}))
        services = discovered(PROFILE)
        services = [
            pc.DiscoveredService(s.uuid, s.characteristics + (extra_char,))
            if s.uuid.startswith("00000002-") else s
            for s in services
        ]
        services.append(pc.DiscoveredService("0000beef-0000-1000-8000-00805f9b34fb", ()))
        problems = pc.compare_gatt(PROFILE, services)
        self.assertTrue(any("00000209-" in p and "unexpected" in p for p in problems), problems)
        self.assertTrue(any("0000beef-" in p and "unexpected" in p for p in problems), problems)

    def test_missing_service(self):
        services = [s for s in discovered(PROFILE) if not s.uuid.startswith("00000003-")]
        problems = pc.compare_gatt(PROFILE, services)
        self.assertTrue(any("00000003-" in p and "missing" in p for p in problems), problems)

    def test_gap_gatt_ignored(self):
        gap = pc.DiscoveredService(
            "00001800-0000-1000-8000-00805f9b34fb",
            (pc.DiscoveredChar("00002a00-0000-1000-8000-00805f9b34fb", frozenset({"read"})),),
        )
        gatt = pc.DiscoveredService("00001801-0000-1000-8000-00805f9b34fb", ())
        self.assertEqual(pc.compare_gatt(PROFILE, discovered(PROFILE, extra=[gap, gatt])), [])

    def test_standard_service_allows_extra_chars(self):
        extra = pc.DiscoveredChar("00002a29-0000-1000-8000-00805f9b34fb", frozenset({"read"}))
        services = [
            pc.DiscoveredService(s.uuid, s.characteristics + (extra,))
            if s.uuid.startswith("0000180a-") else s
            for s in discovered(PROFILE)
        ]
        self.assertEqual(pc.compare_gatt(PROFILE, services), [])

    def test_standard_service_missing_listed_char(self):
        problems = pc.compare_gatt(
            PROFILE, discovered(PROFILE, skip_chars={("dis", "model_number")})
        )
        self.assertTrue(any("00002a24-" in p and "missing" in p for p in problems), problems)

    def test_absent_secondary_service_not_reported(self):
        services = [s for s in discovered(PROFILE) if not s.uuid.startswith("00000005-")]
        self.assertEqual(pc.compare_gatt(PROFILE, services), [])

    def test_present_secondary_service_is_compared(self):
        services = discovered(
            PROFILE, props_override={("included", "included_char"): frozenset({"read", "write"})}
        )
        problems = pc.compare_gatt(PROFILE, services)
        self.assertTrue(any("00000501-" in p for p in problems), problems)

    def test_same_char_uuid_in_two_services(self):
        # dup_notify reuses 0301 in the gdble service: dropping it must be caught there.
        problems = pc.compare_gatt(PROFILE, discovered(PROFILE, skip_chars={("gdble_extras", "dup_notify")}))
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("gdble_extras/dup_notify", problems[0])


class CompareAdvertTest(unittest.TestCase):
    CONTROL = "00000001-b5a3-f393-e0a9-e50e24dcca9e"

    def test_advert_clean(self):
        self.assertEqual(
            pc.compare_advert(PROFILE, "btleplug-test", [self.CONTROL],
                              {0xFFFF: bytes.fromhex("bbcc01")}), [])

    def test_second_unit_name_accepted(self):
        self.assertEqual(
            pc.compare_advert(PROFILE, "btleplug-test-2", [self.CONTROL],
                              {0xFFFF: bytes.fromhex("bbcc01")}), [])

    def test_advert_mismatch(self):
        problems = pc.compare_advert(PROFILE, "btleplug-test", [],
                                     {0xFFFF: bytes.fromhex("bbcc02")})
        self.assertEqual(len(problems), 2, problems)
        self.assertTrue(any("manufacturer" in p for p in problems), problems)
        self.assertTrue(any(self.CONTROL in p for p in problems), problems)

    def test_advert_wrong_name_and_missing_manufacturer(self):
        problems = pc.compare_advert(PROFILE, "other", [self.CONTROL], {})
        self.assertEqual(len(problems), 2, problems)

    def test_service_uuid_case_insensitive(self):
        self.assertEqual(
            pc.compare_advert(PROFILE, "btleplug-test", [self.CONTROL.upper()],
                              {0xFFFF: bytes.fromhex("bbcc01")}), [])


if __name__ == "__main__":
    unittest.main()
