extends SceneTree
## Runs every test_* method of every res://tests/test_*.gd:
##   godot --headless --path godot --script res://tests/run_tests.gd [-- --timeout=<s>]
##       [--tests-dir=<res://dir>] [--frame-delay-ms=<ms>]
## Prints ACCEPTANCE TESTS PASSED and exits 0, or prints the failures and exits 1. A script that
## fails to load, or has no tests, is a failure rather than a skip, and so is a test the runner
## could not run. Each test runs on a fresh instance, and the nodes it leaves under root are
## freed before the next test, so no test depends on another's state or on the order they run
## in.
##
## Each test may run for its TestCase.timeout_s() (20 s unless the test file overrides it); a
## test that runs longer fails by name and the run goes on. GDScript can't cancel the call, so
## a timed-out test is abandoned: its nodes are freed like any test's. The whole run is limited
## to RUN_TIMEOUT_S, or to `--timeout=<s>`. `--tests-dir=<res://dir>` runs another directory's
## tests instead, as tests/test_runner.gd does with tests/runner_fixtures. `--frame-delay-ms=<ms>`
## adds that much to every frame, as a slower machine would, so a test whose outcome depends on how
## long a frame takes shows it (R-P3-27); CI never passes it.

const TestCase = preload("res://tests/test_case.gd")
const TESTS_DIR := "res://tests"
## The whole run's default limit, in seconds. Raise it as the suite grows, or pass --timeout. With
## T17–T23's tests (P3 Task 6) a full run took 50–53 s on an Apple-silicon Mac, and 110 s with
## --frame-delay-ms=25, about what a runner whose frames take 32 ms would need without the flag.
## Most check tests are frame-bound (FakeBle answers a request a frame), so a slow runner's run
## grows with its frame time. CI's job limit is 15 minutes.
const RUN_TIMEOUT_S := 240.0

var _tests_dir := TESTS_DIR
var _run_limit_s := RUN_TIMEOUT_S
## Milliseconds added to every frame, from --frame-delay-ms; 0 adds none.
var _frame_delay_ms := 0
var _failures := PackedStringArray()
var _discovered := 0
var _passed := 0
var _failed := 0
var _current := "loading tests"
var _reported := false

func _initialize() -> void:
	var problem := _read_arguments()
	if not problem.is_empty():
		_failures.append(problem)
		_report.call_deferred()
		return
	if _frame_delay_ms > 0:
		print("frame delay: %d ms on every frame" % _frame_delay_ms)
		process_frame.connect(_delay_frame)
	# Armed first, so a runner bug that stops _run still ends the process.
	create_timer(_run_limit_s).timeout.connect(_on_timeout)
	_run.call_deferred()

## Applies `--timeout=<s>`, `--tests-dir=<res://dir>` and `--frame-delay-ms=<ms>` from the user
## arguments. Returns a problem to report, or "".
func _read_arguments() -> String:
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--timeout="):
			var value := argument.trim_prefix("--timeout=")
			if not value.is_valid_float() or value.to_float() <= 0.0:
				return "invalid %s: the whole run's limit must be a positive number of seconds" % argument
			_run_limit_s = value.to_float()
		elif argument.begins_with("--tests-dir="):
			_tests_dir = argument.trim_prefix("--tests-dir=")
		elif argument.begins_with("--frame-delay-ms="):
			var delay := argument.trim_prefix("--frame-delay-ms=")
			if not delay.is_valid_int() or delay.to_int() < 0:
				return "invalid %s: a frame's added delay must be a whole number of milliseconds" % argument
			_frame_delay_ms = delay.to_int()
	return ""

func _delay_frame() -> void:
	OS.delay_msec(_frame_delay_ms)

func _run() -> void:
	var paths := _test_scripts()
	if paths.is_empty():
		_failures.append("no test scripts in %s" % _tests_dir)
	for path in paths:
		var file := path.get_file()
		var script = load(path)
		if script == null or not script.can_instantiate():
			_fail(file, PackedStringArray(["the script failed to load or parse"]))
			continue
		if not _extends_test_case(script):
			_fail(file, PackedStringArray(["the script does not extend res://tests/test_case.gd"]))
			continue
		var methods := _test_methods(script)
		if methods.is_empty():
			_fail(file, PackedStringArray(["no test_* methods"]))
		_discovered += methods.size()
		for method in methods:
			_current = "%s::%s" % [file, method]
			var before := _root_children()
			var outcome = await _run_test(script, method)
			# A test may silence an expected engine error; never let that outlive the test.
			Engine.print_error_messages = true
			await _free_leftovers(before)
			if _reported:
				return
			if not (outcome is Dictionary):
				outcome = {"problems": PackedStringArray(["the runner could not run it; see the error above"]), "ms": 0}
			_record(outcome)
	_report()

## Runs one test on a fresh instance and returns {problems, ms}. A script error in here makes it
## return null instead, which _run reports as a failure of that test.
func _run_test(script: Script, method: String):
	var test_case = script.new()
	if test_case == null:
		return {"problems": PackedStringArray(["the test script could not be instantiated"]), "ms": 0}
	var limit = test_case.timeout_s(method)
	if not (limit is float or limit is int) or limit <= 0:
		return {"problems": PackedStringArray(["timeout_s() returned %s, not a positive number of seconds" % [limit]]), "ms": 0}
	var started := Time.get_ticks_msec()
	var outcome := Outcome.new()
	create_timer(limit).timeout.connect(outcome.expire)
	_call_test(test_case, method, outcome)
	if not outcome.done:
		await outcome.finished
	var problems: PackedStringArray = test_case.failures.duplicate()
	if outcome.expired:
		problems.append("timed out after %s s, this test's limit" % limit)
	elif outcome.value != true:
		problems.append("did not finish: it hit a script error, or it does not end with `return true`")
	return {"problems": problems, "ms": Time.get_ticks_msec() - started}

## Calls the test and hands its result to `outcome`. Not awaited by the runner, so a test that
## never returns only leaves this call suspended.
func _call_test(test_case, method: String, outcome: Outcome) -> void:
	outcome.arrive(await test_case.call(method))

func _record(outcome: Dictionary) -> void:
	if outcome.problems.is_empty():
		_passed += 1
		print("PASS %s (%d ms)" % [_current, outcome.ms])
	else:
		_failed += 1
		_fail(_current, outcome.problems)

## Files named test_*.gd, except the TestCase base class itself.
func _test_scripts() -> PackedStringArray:
	var paths := PackedStringArray()
	for file in DirAccess.get_files_at(_tests_dir):
		if file.begins_with("test_") and file.ends_with(".gd") and file != "test_case.gd":
			paths.append(_tests_dir.path_join(file))
	paths.sort()
	return paths

func _extends_test_case(script: Script) -> bool:
	var base := script
	while base != null:
		if base == TestCase:
			return true
		base = base.get_base_script()
	return false

## Argument-free test_* methods, in declaration order.
func _test_methods(script: Script) -> PackedStringArray:
	var methods := PackedStringArray()
	for method in script.get_script_method_list():
		var method_name: String = method.name
		if method_name.begins_with("test_") and method.args.is_empty() and not methods.has(method_name):
			methods.append(method_name)
	return methods

func _root_children() -> Dictionary:
	var nodes := {}
	for node in root.get_children():
		nodes[node] = true
	return nodes

func _free_leftovers(before: Dictionary) -> void:
	var leftovers := root.get_children().filter(func(node): return not before.has(node))
	for node in leftovers:
		node.queue_free()
	for _frame in 120:
		if not leftovers.any(func(node): return is_instance_valid(node)):
			return
		await process_frame

func _fail(where: String, problems: PackedStringArray) -> void:
	print("FAIL %s" % where)
	for problem in problems:
		print("    " + problem)
		_failures.append("%s: %s" % [where, problem])

func _on_timeout() -> void:
	if _reported:
		return
	Engine.print_error_messages = true
	_failures.append("%s: timed out; the whole run is limited to %s s" % [_current, _run_limit_s])
	_report()

func _report() -> void:
	_reported = true
	# Backstop: every discovered test must have passed or failed.
	var unreported := _discovered - _passed - _failed
	if unreported > 0:
		_failures.append("%d of %d tests reported no result" % [unreported, _discovered])
	if _failures.is_empty():
		print("%d tests passed" % _passed)
		print("ACCEPTANCE TESTS PASSED")
		quit(0)
		return
	print("ACCEPTANCE TESTS FAILED (%d):" % _failures.size())
	for failure in _failures:
		print("  " + failure)
	quit(1)


## The result of one test call, or its expiry, whichever comes first.
class Outcome extends RefCounted:
	signal finished

	var done := false
	## True when expire() came first.
	var expired := false
	## What the test returned, if it returned first.
	var value = null

	func arrive(result) -> void:
		if not done:
			value = result
			_finish(false)

	func expire() -> void:
		_finish(true)

	func _finish(by_expiry: bool) -> void:
		if done:
			return
		done = true
		expired = by_expiry
		finished.emit()
