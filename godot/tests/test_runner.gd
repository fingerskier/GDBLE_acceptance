extends "res://tests/test_case.gd"
## The runner's own failure paths: it runs itself on tests/runner_fixtures in a child Godot
## process. The child's output, stderr included, is captured, and printed only by a failed check.

const FIXTURES := "--tests-dir=res://tests/runner_fixtures"

func timeout_s(_method: String) -> float:
	return 30.0 # Each test starts a child Godot and blocks until it exits.

func test_timed_out_test_fails_by_name_and_the_run_goes_on() -> bool:
	# --timeout keeps the child short even if per-test timeouts break.
	var run := _run_child([FIXTURES, "--timeout=10"])
	check(run.exit == 1, "the child run exited %d; failing tests must exit 1" % run.exit)
	_expect(run, "FAIL test_fixture.gd::test_never_returns\n    timed out after 0.3 s, this test's limit")
	_expect(run, "PASS test_fixture.gd::test_runs_after_a_timeout")
	_expect(run, "FAIL test_fixture.gd::test_hits_a_script_error\n    did not finish")
	_expect(run, "ACCEPTANCE TESTS FAILED (2):")
	return true

func test_run_limit_comes_from_the_timeout_argument() -> bool:
	var run := _run_child([FIXTURES, "--timeout=0.2"])
	check(run.exit == 1, "the child run exited %d; a timed-out run must exit 1" % run.exit)
	_expect(run, "test_fixture.gd::test_never_returns: timed out; the whole run is limited to 0.2 s")
	return true

func test_bad_timeout_argument_fails_the_run() -> bool:
	var run := _run_child([FIXTURES, "--timeout=soon"])
	check(run.exit == 1, "the child run exited %d; a bad argument must exit 1" % run.exit)
	_expect(run, "invalid --timeout=soon")
	check(not run.output.contains("PASS "), "no test may run with a bad argument")
	return true

func _run_child(user_args: Array) -> Dictionary:
	var output := []
	var args := PackedStringArray(["--headless", "--path", ProjectSettings.globalize_path("res://"),
		"--script", "res://tests/run_tests.gd", "--"] + user_args)
	var exit := OS.execute(OS.get_executable_path(), args, output, true)
	return {"exit": exit, "output": "\n".join(output)}

func _expect(run: Dictionary, text: String) -> void:
	check(run.output.contains(text), "the child run printed no %s; it printed:\n%s" % [text.c_escape(), run.output])
