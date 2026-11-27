extends SceneTree
## Runs every test_* method of every res://tests/test_*.gd:
##   godot --headless --path godot --script res://tests/run_tests.gd
## Prints ACCEPTANCE TESTS PASSED and exits 0, or prints the failures and exits 1. A script that
## fails to load, or has no tests, is a failure rather than a skip, and so is a test the runner
## could not run. Each test runs on a fresh instance, and the nodes it leaves under root are
## freed before the next test, so no test depends on another's state or on the order they run
## in. The whole run is limited to 60 s.

const TestCase = preload("res://tests/test_case.gd")
const TESTS_DIR := "res://tests"
const TIMEOUT_S := 60.0

var _failures := PackedStringArray()
var _discovered := 0
var _passed := 0
var _failed := 0
var _current := "loading tests"
var _reported := false

func _initialize() -> void:
	# Armed first, so a runner bug that stops _run still ends the process.
	create_timer(TIMEOUT_S).timeout.connect(_on_timeout)
	_run.call_deferred()

func _run() -> void:
	var paths := _test_scripts()
	if paths.is_empty():
		_failures.append("no test scripts in %s" % TESTS_DIR)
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
	var started := Time.get_ticks_msec()
	var finished = await test_case.call(method)
	var problems: PackedStringArray = test_case.failures.duplicate()
	if finished != true:
		problems.append("did not finish: it hit a script error, or it does not end with `return true`")
	return {"problems": problems, "ms": Time.get_ticks_msec() - started}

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
	for file in DirAccess.get_files_at(TESTS_DIR):
		if file.begins_with("test_") and file.ends_with(".gd") and file != "test_case.gd":
			paths.append(TESTS_DIR.path_join(file))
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
	_failures.append("%s: timed out; the whole run is limited to %d s" % [_current, TIMEOUT_S])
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
