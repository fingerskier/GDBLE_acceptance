import contextlib
import io
import json
import tempfile
import unittest
from pathlib import Path

from tools.summarize import main, summarize


def line(check, passed, skipped=False, error_code="", detail=None):
    return {"check": check, "run": 1, "pass": passed, "skipped": skipped, "error_code": error_code, "detail": detail or {}}


class SummarizeTests(unittest.TestCase):
    def test_counts_and_bar(self):
        lines = [line("T05", index < 8) for index in range(10)]
        lines += [line("T21", True, detail={"cycles_passed": 48})]
        lines += [line("T06", index < 9) for index in range(10)]
        lines += [line("T19", index < 2) for index in range(3)]
        summary = summarize(lines)
        self.assertEqual({"passes": 8, "runs": 10, "skipped": 0, "bar_met": False}, summary["T05"])
        self.assertEqual({"passes": 48, "runs": 50, "skipped": 0, "bar_met": True}, summary["T21"])
        self.assertTrue(summary["T06"]["bar_met"])
        self.assertFalse(summary["T19"]["bar_met"])

    def test_a_failed_soak_misses_the_bar(self):
        summary = summarize([line("T21", True, detail={"cycles_passed": 50}), line("T21", False, detail={"cycles_passed": 47})])
        self.assertEqual((97, 100, False), (summary["T21"]["passes"], summary["T21"]["runs"], summary["T21"]["bar_met"]))

    def test_observation_lines_ignored(self):
        summary = summarize([line("M04", None), line("M01", True), line("M01", False)])
        self.assertNotIn("M04", summary)
        self.assertEqual((1, 2), (summary["M01"]["passes"], summary["M01"]["runs"]))

    def test_skips(self):
        summary = summarize([
            line("T22", False, skipped=True, error_code="SKIPPED_REQUIREMENT"),
            line("T05", False, skipped=True, error_code="PERIPHERAL_NOT_FOUND"),
            line("T05", True),
        ])
        self.assertEqual({"passes": 0, "runs": 0, "skipped": 1, "bar_met": None}, summary["T22"])
        self.assertEqual({"passes": 1, "runs": 2, "skipped": 1, "bar_met": False}, summary["T05"])


class MainTests(unittest.TestCase):
    def run_main(self, args):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = main(args)
        return code, out.getvalue(), err.getvalue()

    def test_table_with_known_failing(self):
        with tempfile.TemporaryDirectory() as temp:
            results = Path(temp) / "a.jsonl"
            results.write_text("\n".join(json.dumps(each) for each in [line("T05", True), line("T09", False), line("T06", False)]) + "\n")
            failing = Path(temp) / "known.json"
            failing.write_text(json.dumps({"T09": "https://example.invalid/issue/1"}))
            code, out, _ = self.run_main([str(results), "--known-failing", str(failing)])
        self.assertEqual(0, code)
        self.assertEqual([
            "| check | passes/runs | skipped | bar met |",
            "|---|---|---|---|",
            "| T05 | 1/1 | 0 | yes |",
            "| T06 | 0/1 | 0 | no |",
            "| T09 | 0/1 | 0 | known-failing |",
        ], out.splitlines())

    def test_default_known_failing_list_is_empty(self):
        with tempfile.TemporaryDirectory() as temp:
            results = Path(temp) / "a.jsonl"
            results.write_text(json.dumps(line("T05", True)) + "\n")
            code, out, _ = self.run_main([str(results)])
        self.assertEqual(0, code)
        self.assertIn("| T05 | 1/1 | 0 | yes |", out)

    def test_bad_file_is_reported(self):
        with tempfile.TemporaryDirectory() as temp:
            bad = Path(temp) / "bad.jsonl"
            bad.write_text("not json\n")
            code, _, err = self.run_main([str(bad)])
            self.assertEqual(2, code)
            self.assertIn("not JSON", err)
            code, _, err = self.run_main([str(Path(temp) / "missing.jsonl")])
            self.assertEqual(2, code)


if __name__ == "__main__":
    unittest.main()
