import contextlib
import io
import json
import tempfile
import unittest
from pathlib import Path

from tools.ci_has_target import has_target, main

INFO = {
    "artifacts": {
        "libgdble.linux.x86_64.so": {"builds": {"x86_64-unknown-linux-gnu": {"target": "x86_64-unknown-linux-gnu"}}},
        "LICENSE": {"builds": {}},
        "libgdble.ios.xcframework/ios-arm64/libgdble.framework/libgdble": {
            "builds": {"aarch64-apple-ios": {"target": "aarch64-apple-ios"}}
        },
    }
}


def write_info(root: Path, info) -> Path:
    path = root / "BUILD_INFO.json"
    path.write_text(json.dumps(info), encoding="utf-8")
    return path


class HasTargetTests(unittest.TestCase):
    def test_present_and_absent_targets(self):
        self.assertTrue(has_target(INFO, "x86_64-unknown-linux-gnu"))
        self.assertTrue(has_target(INFO, "aarch64-apple-ios"))
        self.assertFalse(has_target(INFO, "aarch64-unknown-linux-gnu"))

    def test_malformed_info_has_no_targets(self):
        for info in ({}, {"artifacts": []}, {"artifacts": {"a": {"builds": None}}}, {"artifacts": {"a": 3}}, []):
            self.assertFalse(has_target(info, "x86_64-unknown-linux-gnu"), info)


class MainTests(unittest.TestCase):
    def run_main(self, path, target):
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            return main(["--target", target, "--build-info", str(path)]), err.getvalue()

    def test_exit_codes(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = write_info(Path(tmp), INFO)
            self.assertEqual(self.run_main(path, "aarch64-apple-ios")[0], 0)
            self.assertEqual(self.run_main(path, "aarch64-unknown-linux-gnu")[0], 1)

    def test_missing_file_is_exit_1(self):
        with tempfile.TemporaryDirectory() as tmp:
            code, err = self.run_main(Path(tmp) / "absent.json", "aarch64-apple-ios")
        self.assertEqual(code, 1)
        self.assertIn("absent.json", err)

    def test_unparsable_file_is_exit_1(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "BUILD_INFO.json"
            path.write_text("{not json", encoding="utf-8")
            self.assertEqual(self.run_main(path, "aarch64-apple-ios")[0], 1)


if __name__ == "__main__":
    unittest.main()
