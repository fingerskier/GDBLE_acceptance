import contextlib
import io
import json
import tempfile
import unittest
from pathlib import Path

from tools.summarize import main, read_lines, summarize

# One results file with sessions, lines from before sessions, manual lines and every kind of skip,
# and its summary. godot/tests/test_results_mode.gd summarizes the same file with ResultsMode and
# must get the same summary (FW-4). They live in the Godot project, so its tests read them inside
# res://.
FIXTURES = Path(__file__).resolve().parents[2] / "godot" / "tests" / "fixtures"
MIXED = FIXTURES / "results_mixed.jsonl"
MIXED_SUMMARY = FIXTURES / "results_mixed_summary.json"


def line(check, passed, skipped=False, error_code="", detail=None, session=None):
    detail = dict(detail or {})
    if session is not None:
        detail["session"] = session
    return {"check": check, "run": 1, "pass": passed, "skipped": skipped, "error_code": error_code, "detail": detail}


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

    def test_bar_is_judged_per_session(self):
        """Codex CX6 (FW-4, R-P3-47): one invocation's 2/3 of T19 fails its bar, whatever the others."""
        lines = [line("T19", index < 2, session="s1") for index in range(3)]
        for session in ("s2", "s3", "s4"):
            lines += [line("T19", True, session=session) for _ in range(3)]
        summary = summarize(lines)
        self.assertEqual({"passes": 11, "runs": 12, "skipped": 0, "bar_met": False}, summary["T19"])
        self.assertTrue(summarize(lines[3:])["T19"]["bar_met"], "three sessions of 3/3 meet it")
        nine = [line("T05", index < 9, session="a") for index in range(10)] + [line("T05", True, session="b")]
        self.assertTrue(summarize(nine)["T05"]["bar_met"], "9/10 in one session and 1/1 in another")
        soak = [line("T21", True, detail={"cycles_passed": 50}, session="a"),
                line("T21", False, detail={"cycles_passed": 47}, session="b")]
        self.assertFalse(summarize(soak)["T21"]["bar_met"], "T21 is judged per run, so per session")
        skipped_once = [line("T22", False, skipped=True, error_code="SKIPPED_REQUIREMENT", session="a"),
                        *[line("T22", True, session="b") for _ in range(10)]]
        self.assertEqual({"passes": 10, "runs": 10, "skipped": 1, "bar_met": True}, summarize(skipped_once)["T22"],
                         "a session that only skipped for a requirement did not run the check")

    def test_lines_without_a_session_are_one_session_per_file(self):
        first = [line("T05", True) for _ in range(10)]
        second = [line("T05", index < 8) for index in range(10)]
        lines = first + second
        self.assertFalse(summarize(lines, ["a.jsonl"] * 10 + ["b.jsonl"] * 10)["T05"]["bar_met"], "b.jsonl's 8/10 misses it")
        self.assertTrue(summarize(lines)["T05"]["bar_met"], "without files, the session-less lines are one session: 18/20")
        with tempfile.TemporaryDirectory() as temp:
            paths = [Path(temp) / "a.jsonl", Path(temp) / "b.jsonl"]
            for path, chunk in zip(paths, (first, second)):
                path.write_text("".join(json.dumps(each) + "\n" for each in chunk))
            read, files = read_lines(paths)
            self.assertEqual((20, [str(paths[0])] * 10 + [str(paths[1])] * 10), (len(read), files))
            self.assertEqual({"passes": 18, "runs": 20, "skipped": 0, "bar_met": False}, summarize(read, files)["T05"])

    def test_the_shared_mixed_fixture(self):
        """The summary ResultsMode.summarize() must give too (godot/tests/test_results_mode.gd)."""
        expected = json.loads(MIXED_SUMMARY.read_text(encoding="utf-8"))
        self.assertEqual(expected, summarize(*read_lines([MIXED])))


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

    def test_table_judges_each_session(self):
        with tempfile.TemporaryDirectory() as temp:
            results = Path(temp) / "a.jsonl"
            lines = [line("T19", index < 2, session="s1") for index in range(3)]
            lines += [line("T19", True, session=f"s{number}") for number in (2, 3, 4) for _ in range(3)]
            results.write_text("".join(json.dumps(each) + "\n" for each in lines))
            code, out, _ = self.run_main([str(results)])
        self.assertEqual(0, code)
        self.assertIn("| T19 | 11/12 | 0 | no |", out)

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
