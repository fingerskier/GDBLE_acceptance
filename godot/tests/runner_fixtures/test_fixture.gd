extends "res://tests/test_case.gd"
## Tests that misbehave on purpose. Only tests/test_runner.gd runs them, in a child process
## (`run_tests.gd -- --tests-dir=res://tests/runner_fixtures`); a normal run never looks here.

signal never

func timeout_s(method: String) -> float:
	return 0.3 if method == "test_never_returns" else super.timeout_s(method)

func test_never_returns() -> bool:
	await never
	return true

func test_runs_after_a_timeout() -> bool:
	return true

func test_hits_a_script_error() -> bool:
	var missing = null
	missing.call("nothing")
	return true
