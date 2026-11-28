class_name CheckCli
extends RefCounted
## The headless command line (Global Constraints):
##   godot --headless --path godot -- --checks=<all|T0*|T05,T09> [--repeat=N] [--out=PATH]
##       [--label=NAME] [--name=NAME] [--name2=NAME]
##   godot --headless --path godot -- --suite=ci [--out=PATH] [--label=NAME]
## The shell calls run_headless() for either, before it builds any UI. Without --checks or
## --suite the app opens its UI, and other arguments are left alone.
##
## The process exits 0 only when every check that ran met the pass bar (CheckRunner.exit_code(),
## R-P3-15), and 1 otherwise: a check below the bar, an unregistered check, a selection that names
## no check (--checks=, for one), a bad command line, or results that couldn't be written.
## --suite=ci runs T00, then the C02 rule: initialize() succeeds, or fails cleanly with one of
## CI_INITIALIZE_CODES (spec 7.5, C02). Both must hold for exit 0.
##
## Results go to --out, or to ResultsWriter.default_path() for --label (by default <os>-<arch>).
## --name and --name2 replace ProfileGen.NAME and SECOND_NAME for discovery.

const CheckContext = preload("res://checks/check_context.gd")
const CheckRegistry = preload("res://checks/check_registry.gd")
const CheckResult = preload("res://checks/check_result.gd")
const CheckRunner = preload("res://checks/check_runner.gd")
const GdbleLoader = preload("res://checks/gdble_loader.gd")
const KnownFailing = preload("res://checks/known_failing.gd")
const ResultsWriter = preload("res://checks/results_writer.gd")
const VirtualClock = preload("res://checks/virtual_clock.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")

const USAGE := "usage: godot --headless --path godot -- --checks=<all|T0*|T05,T09> [--repeat=N] [--out=PATH] [--label=NAME] [--name=NAME] [--name2=NAME]\n       godot --headless --path godot -- --suite=ci [--out=PATH] [--label=NAME]"
## The initialize() failures C02 accepts as clean on a machine without Bluetooth.
const CI_INITIALIZE_CODES: Array[String] = ["ADAPTER_NOT_FOUND", "ADAPTER_UNAVAILABLE", "INITIALIZATION_FAILED"]
## The results line of the C02 rule.
const CI_CHECK := "C02"
## The collector's label rule (tools/collect.py, plan Task 7); a label also names a results file.
const LABEL_PATTERN := "^[a-z0-9][a-z0-9._-]{0,63}$"
const VALUED := ["--checks", "--suite", "--repeat", "--out", "--label", "--name", "--name2"]

## The command line's user arguments as {mode: "ui"|"checks"|"ci", checks, repeat, out, label,
## name, name2, error}. repeat is 0 without --repeat (each check's own count); out and label are ""
## for their defaults. error is "" or the first problem, for --checks and --suite only: with
## neither, the mode is "ui" and other arguments are ignored.
static func parse(args: PackedStringArray) -> Dictionary:
	var opts := {"mode": "ui", "checks": "", "repeat": 0, "out": "", "label": "", "name": ProfileGen.NAME,
		"name2": ProfileGen.SECOND_NAME, "error": ""}
	var problems := PackedStringArray()
	var seen := {}
	for argument in args:
		var key := argument.get_slice("=", 0)
		if not VALUED.has(key):
			problems.append("unknown argument %s" % argument)
			continue
		var value := argument.substr(key.length() + 1)
		if seen.has(key):
			problems.append("%s is given twice" % key)
		seen[key] = true
		if value.is_empty():
			problems.append("%s needs a value" % key)
		match key:
			"--checks", "--suite":
				var mode := "checks" if key == "--checks" else "ci"
				if opts.mode != "ui" and opts.mode != mode:
					problems.append("give --checks or --suite, not both")
				opts.mode = mode
				if key == "--checks":
					opts.checks = value
				elif value != "ci" and not value.is_empty():
					problems.append("unknown suite %s; the one suite is ci" % value)
			"--repeat":
				if value.is_valid_int() and value.to_int() >= 1:
					opts.repeat = value.to_int()
				elif not value.is_empty():
					problems.append("--repeat must be a whole number of at least 1, not %s" % value)
			"--label":
				if RegEx.create_from_string(LABEL_PATTERN).search(value) == null and not value.is_empty():
					problems.append("--label must match %s, not %s" % [LABEL_PATTERN, value])
				opts.label = value
			_:
				opts[key.trim_prefix("--")] = value
	if opts.mode != "ui" and not problems.is_empty():
		opts.error = problems[0]
	return opts

## Runs what `opts` (from parse()) asks for, with its nodes under `host`, and returns the exit
## code. Seams for tests, all optional: registry (the checks to select from, CheckRegistry.all()
## by default), manager_factory, clock, known_failing (ids left out of the exit code; by default
## KnownFailing.ids(), godot/checks/known_failing.json) and log
## (func(line: String), instead of printing).
static func execute(opts: Dictionary, host: Node) -> int:
	if opts.get("error", "") != "":
		_say(opts, "checks: %s\n%s" % [opts.error, USAGE], true)
		return 1
	var registry: Array = opts.registry if opts.has("registry") else CheckRegistry.all()
	var selected: Array
	if opts.mode == "ci":
		selected = CheckRegistry.select("T00", registry)
		if selected.is_empty():
			_say(opts, "checks: T00 not registered, so --suite=ci cannot run", true)
			return 1
	else:
		var gaps := CheckRegistry.missing(opts.checks, registry)
		if not gaps.is_empty():
			_say(opts, "checks: %s not registered" % ", ".join(gaps), true)
			return 1
		selected = CheckRegistry.select(opts.checks, registry)
		if selected.is_empty():
			# A spec of only commas and spaces has no terms, so none is missing and none is picked.
			_say(opts, "checks: --checks=%s selects no check\n%s" % [opts.checks, USAGE], true)
			return 1
	var ctx := CheckContext.new()
	ctx.clock = opts.clock if opts.has("clock") else VirtualClock.new()
	ctx.manager_factory = opts.manager_factory if opts.has("manager_factory") else _native_manager_factory()
	ctx.name = opts.name
	ctx.name2 = opts.name2
	ctx.host = host
	var meta := ResultsWriter.build_meta({"name": ctx.name})
	var label: String = opts.label if not opts.label.is_empty() else ResultsWriter.default_label()
	var out: String = opts.out if not opts.out.is_empty() else ResultsWriter.default_path(meta, label)
	var writer := ResultsWriter.new(out, meta)
	_say(opts, "checks: %s, results to %s" % [", ".join(selected.map(func(check) -> String: return check.id)), writer.path])
	var runner := CheckRunner.new()
	host.add_child(runner)
	runner.progress.connect(func(check_id: String, run: int, result: CheckResult):
		_say(opts, "%s run %d: %s" % [check_id, run, _verdict(result)]))
	var summary: Dictionary = await runner.run(selected, opts.repeat, ctx, writer)
	var known_failing: PackedStringArray = opts.known_failing if opts.has("known_failing") else KnownFailing.ids()
	var code := CheckRunner.exit_code(summary, known_failing)
	if opts.mode == "ci":
		var init: Dictionary = await ctx.ensure_client()
		var clean: bool = init.ok or CI_INITIALIZE_CODES.has(init.error.code)
		var detail := {"initialize": {"ok": init.ok, "code": init.error.code, "message": init.error.message},
			"allowed_codes": CI_INITIALIZE_CODES}
		var rule := CheckResult.ok(detail) if clean else CheckResult.fail(init.error.code, detail)
		writer.write(CI_CHECK, 1, rule)
		_say(opts, "%s: initialize %s" % [CI_CHECK, "succeeded" if init.ok else "failed with %s (%s)" % [init.error.code, "allowed" if clean else "not allowed"]])
		if not clean:
			code = 1
	await ctx.free_client(ctx.client)
	runner.queue_free()
	for check_id in summary:
		var entry: Dictionary = summary[check_id]
		_say(opts, "%s: %d/%d passed, %d skipped%s, %s%s" % [check_id, entry.passes, entry.runs, entry.skipped,
			"" if entry.last_error.is_empty() else ", last error " + entry.last_error,
			"bar met" if CheckRunner.meets_bar(entry) else "bar not met",
			" (known-failing, left out of the exit code)" if known_failing.has(check_id) else ""])
	if writer.failed > 0:
		_say(opts, "checks: %d results lines were not written: %s" % [writer.failed, writer.last_error], true)
		code = 1
	_say(opts, "checks: exit %d" % code)
	return code

## The entry point the shell calls instead of building its UI: runs `opts`, then quits `tree` with
## the exit code.
static func run_headless(tree: SceneTree, opts: Dictionary) -> void:
	# The shell calls this from its _ready(), while the root is still adding the main scene.
	await tree.process_frame
	var host := Node.new()
	host.name = "HeadlessChecks"
	tree.root.add_child(host)
	var code: int = await execute(opts, host)
	host.queue_free()
	tree.quit(code)

## A factory of GDBLE BluetoothManagers, or of nothing when the extension can't be loaded. It goes
## through GdbleLoader, which the shell has called at startup, so there this is a no-op (R-P3-24).
## `manager_class` is a test seam: a test checks the path with a harmless class in its place.
static func _native_manager_factory(manager_class := &"BluetoothManager") -> Callable:
	return func() -> Node:
		if not GdbleLoader.ensure_loaded():
			return null
		return ClassDB.instantiate(manager_class)

static func _verdict(result: CheckResult) -> String:
	if result.skipped:
		return "SKIP %s" % result.error_code
	if result.passed == true:
		return "PASS (%d ms)" % result.ms
	return "FAIL %s (%d ms)" % [result.error_code, result.ms]

static func _say(opts: Dictionary, line: String, is_error := false) -> void:
	var log_line: Callable = opts.get("log", Callable())
	if log_line.is_valid():
		log_line.call(line)
	elif is_error:
		printerr(line)
	else:
		print(line)
