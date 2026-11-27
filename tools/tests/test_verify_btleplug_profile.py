import unittest

from tools import verify_btleplug_profile as v
from tools.profile import load_profile
from tools.gen_profile import PROFILE_PATH

SUFFIX = "b5a3-f393-e0a9-e50e24dcca9e"
RUST = """\
// synthetic fixture
pub const FIRST_SERVICE: Uuid = Uuid::from_u128(0x00000001_b5a3_f393_e0a9_e50e24dcca9e);
pub const SECOND_CHAR: Uuid = Uuid::from_u128(0x000004A1_B5A3_F393_E0A9_E50E24DCCA9E);
pub const OPCODE: u8 = 0x01;
pub const VALUE: &[u8] = &[0x01, 0x02];
pub const NAME: &str = "x";
pub const SHORT: u16 = 0x1801;
"""


def profile_uuids(profile):
    out = set()
    for s in profile.services:
        if s.origin != "btleplug":
            continue
        out.add(s.uuid)
        for c in s.characteristics:
            out.add(c.uuid)
            out.update(d.uuid for d in c.descriptors)
    return out


class VerifyBtleplugTest(unittest.TestCase):
    def setUp(self):
        self.profile = load_profile(PROFILE_PATH)

    def test_parse_formats(self):
        self.assertEqual(
            v.parse_btleplug_uuids(RUST),
            {f"00000001-{SUFFIX}", f"000004a1-{SUFFIX}"},
        )

    def test_compare_reports_missing_and_extra(self):
        uuids = profile_uuids(self.profile)
        missing = sorted(uuids)[0]
        extra = f"0000ffff-{SUFFIX}"
        problems = v.compare(self.profile, (uuids - {missing}) | {extra})
        self.assertEqual(len(problems), 2)
        self.assertTrue(any(missing in p for p in problems))
        self.assertTrue(any(extra in p for p in problems))

    def test_compare_clean(self):
        src = "".join(
            f"pub const C{i}: Uuid = Uuid::from_u128(0x{u[:8]}_{u[9:13]}_{u[14:18]}_{u[19:23]}_{u[24:]});\n"
            for i, u in enumerate(sorted(profile_uuids(self.profile)))
        )
        self.assertEqual(v.compare(self.profile, v.parse_btleplug_uuids(src)), [])


if __name__ == "__main__":
    unittest.main()
