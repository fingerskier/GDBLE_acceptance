extends "res://tests/test_case.gd"
## The check framework against FakeBle at time_scale 50, with fake checks: CheckRunner,
## CheckContext, CheckRegistry, ResultsWriter and CheckCli. Each test builds its rig under its own
## host node and frees it, checking that no FakeBle manager outlives the test and that at most one
## was ever alive (R-P3-7). (tests/test_runner.gd is the test harness's own test.)

const AcceptanceCheck = preload("res://checks/acceptance_check.gd")
const BleClient = preload("res://checks/ble_client.gd")
const CheckCli = preload("res://checks/check_cli.gd")
const CheckContext = preload("res://checks/check_context.gd")
const CheckRegistry = preload("res://checks/check_registry.gd")
const CheckResult = preload("res://checks/check_result.gd")
const CheckRunner = preload("res://checks/check_runner.gd")
const ResultsWriter = preload("res://checks/results_writer.gd")
const VirtualClock = preload("res://checks/virtual_clock.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")
const FakeBle = preload("res://tests/fakes/fake_ble.gd")

const ADDRESS := "AA:BB:CC:DD:EE:01"
const TIME_SCALE := 50.0
## LateTerminalCheck's scale: a frame of 34 ms, a slow machine's, is then 340 virtual ms, as a
## frame of about 7 ms is at TIME_SCALE.
const LATE_TERMINAL_TIME_SCALE := 10.0
## The discovery window test's scale, for the same reason: it bounds a 15 s window to within a few
## frames, and a 32 ms frame is 1.6 virtual s at TIME_SCALE but 320 ms here (R-P3-27).
const DISCOVERY_TIME_SCALE := 10.0
const RESULTS_DIR := "user://test_check_runner"
const KEYS := ["check", "run", "pass", "skipped", "ms", "error_code", "detail", "addon", "godot", "os",
	"arch", "device", "peripheral", "app_commit", "ts"]


## Returns the results its codes give, one per run in order: "" passes, "skip:<code>" skips and
## any other code fails. First it notes how the runner prepared it: whether the device is
## connected, the virtual time, and the peripheral's counter, which btleplug reset_state zeroes.
class ScriptedCheck extends "res://checks/acceptance_check.gd":
	var codes: Array = [""]
	## Per run: {connected, t_ms, counter}; counter is -1 without a connected device.
	var seen: Array = []
	## Each run then disconnects and reconnects without discovering, so the next repeat's
	## preparation has to discover on the new link (R-P3-12).
	var leave_undiscovered := false

	func _init(check_id: String, needs: Array = [], run_codes: Array = [""]) -> void:
		id = check_id
		requires = PackedStringArray(needs)
		codes = run_codes

	func run(ctx: CheckContext) -> CheckResult:
		var note := {"connected": ctx.device != null and ctx.device.is_connected(), "t_ms": ctx.clock.now_ms(), "counter": -1}
		if note.connected:
			var pair := ctx.uuids("rw/counter_read")
			var read: Dictionary = await ctx.client.read(ctx.device, pair[0], pair[1])
			if read.ok:
				note.counter = read.value.decode_u32(0)
			if leave_undiscovered:
				await ctx.client.disconnect_device(ctx.device)
				await ctx.client.reconnect_device(ctx.device.get_address())
		seen.append(note)
		var code: String = codes[(seen.size() - 1) % codes.size()]
		if code.is_empty():
			return CheckResult.ok({"run": seen.size()})
		if code.begins_with("skip:"):
			return CheckResult.skip(code.trim_prefix("skip:"))
		return CheckResult.fail(code)


## Sleeps on its context's clock past its timeout, then would act.
class SleepingCheck extends "res://checks/acceptance_check.gd":
	var sleep_s := 0.0
	var started := false
	var acted := false

	func _init(check_id: String, limit_s: float, sleep_for_s: float) -> void:
		id = check_id
		requires = PackedStringArray(["peripheral"])
		repeat = 1
		timeout_s = limit_s
		sleep_s = sleep_for_s

	func run(ctx: CheckContext) -> CheckResult:
		started = true
		await ctx.clock.sleep(sleep_s)
		acted = true
		await ctx.btleplug(&"reset_state")
		return CheckResult.ok()


## Waits on a raw SceneTree timer, outside its context, so it resumes after the runner has
## abandoned it. Then it notes what its stale context offers and tries a helper. The timer is
## re-armed until the runner has abandoned it (R-P3-27): in a long frame the runner's deadline
## timer can fire early and re-arm behind this one, which would wake the check while it lasts.
class RawTimerCheck extends "res://checks/acceptance_check.gd":
	var wait_real_s := 0.0
	var woke := false
	var stale_view := {}
	var after_helper := false

	func _init(check_id: String, limit_s: float, real_wait_s: float) -> void:
		id = check_id
		requires = PackedStringArray(["peripheral"])
		repeat = 1
		timeout_s = limit_s
		wait_real_s = real_wait_s

	func run(ctx: CheckContext) -> CheckResult:
		var main_loop := Engine.get_main_loop() as SceneTree
		await main_loop.create_timer(wait_real_s).timeout
		while not ctx.is_stale():
			await main_loop.create_timer(wait_real_s).timeout
		woke = true
		stale_view = {"client": ctx.client == null, "device": ctx.device == null, "factory": not ctx.manager_factory.is_valid()}
		await ctx.btleplug(&"reset_state")
		after_helper = true
		return CheckResult.ok()


## Run 1 reads with a terminal event the fake holds back 5 s, past the client's 1 s timeout, and
## fails with the client's HARNESS_TIMEOUT. Run 2 reads the counter twice, 6 s apart, so the late
## terminal arrives in between. Each call takes a frame, and run 2 starts about five frames after
## run 1's timeout, so the test runs at LATE_TERMINAL_TIME_SCALE, where a frame stays short in
## virtual time even on a slow machine (R-P3-27).
class LateTerminalCheck extends "res://checks/acceptance_check.gd":
	var faults: Dictionary
	var late_id := 0
	var values: Array = []
	## Run 2's virtual start and end.
	var window: Array = []

	func _init(check_id: String, shared_faults: Dictionary) -> void:
		id = check_id
		requires = PackedStringArray(["peripheral"])
		repeat = 2
		faults = shared_faults

	func run(ctx: CheckContext) -> CheckResult:
		if late_id == 0:
			faults["delay_terminal"] = &"read"
			faults["delay_terminal_ms"] = 5000
			var static_read := ctx.uuids("rw/static_read")
			var late: Dictionary = await ctx.client.read(ctx.device, static_read[0], static_read[1], 1.0)
			faults.erase("delay_terminal")
			faults.erase("delay_terminal_ms")
			late_id = late.id
			return CheckResult.fail(late.error.code, {"id": late.id})
		window.append(ctx.clock.now_ms())
		var counter := ctx.uuids("rw/counter_read")
		var first: Dictionary = await ctx.client.read(ctx.device, counter[0], counter[1])
		await ctx.clock.sleep(6.0)
		var second: Dictionary = await ctx.client.read(ctx.device, counter[0], counter[1])
		window.append(ctx.clock.now_ms())
		values = [first.value, second.value]
		if first.ok and second.ok:
			return CheckResult.ok()
		return CheckResult.fail("READ_FAILED")


## Frees the session's client and manager as T01 and T02 do (free_client()), and is abandoned
## while that free is still in flight: its deadline fires in the same timer pass, as a re-armed
## deadline timer later in the timer list would. White-box: it calls the runner's deadline handler.
class FreeAtDeadlineCheck extends "res://checks/acceptance_check.gd":
	var runner: Node
	var freed_in_flight := false

	func _init(check_runner: Node) -> void:
		id = "T02"
		requires = PackedStringArray(["peripheral"])
		start_state = &"disconnected"
		repeat = 1
		timeout_s = 60.0
		runner = check_runner

	func run(ctx: CheckContext) -> CheckResult:
		await ctx.clock.sleep(1.0) # Resumes inside the timer pass.
		ctx.free_client(ctx.client) # Runs until its first frame wait, after queue_free().
		freed_in_flight = true
		runner._step.deadline_ms = 0
		runner._on_deadline(runner._generation)
		await ctx.clock.sleep(100.0)
		return CheckResult.ok()


## Keeps ctx.client and ctx.device, then waits on ctx.clock.create_timer(); if it resumes, it reads
## through the client it kept.
class TimerCheck extends "res://checks/acceptance_check.gd":
	var wait_s := 0.0
	var resumed := false
	var elapsed_ms := -1

	func _init(check_id: String, limit_s: float, wait_for_s: float) -> void:
		id = check_id
		requires = PackedStringArray(["peripheral"])
		repeat = 1
		timeout_s = limit_s
		wait_s = wait_for_s

	func run(ctx: CheckContext) -> CheckResult:
		var kept: BleClient = ctx.client
		var kept_device = ctx.device
		var started := ctx.clock.now_ms()
		await ctx.clock.create_timer(wait_s).timeout
		resumed = true
		elapsed_ms = ctx.clock.now_ms() - started
		if is_instance_valid(kept) and kept_device != null:
			var static_read := ctx.uuids("rw/static_read")
			await kept.read(kept_device, static_read[0], static_read[1])
		return CheckResult.ok()


## Abandons its own run (white-box: its deadline, as if it fired in this timer pass), then tries
## what a stale run might: a call through the client it kept, writes to its context's data and to
## references it kept from before, and a wait on ctx.clock.create_timer().
class StaleReachCheck extends "res://checks/acceptance_check.gd":
	var runner: Node
	## Requests the kept client submitted after the abandonment.
	var submitted := -1
	var write_returned := false
	var timer_resumed := false

	func _init(check_runner: Node) -> void:
		id = "T05"
		requires = PackedStringArray(["peripheral"])
		repeat = 1
		timeout_s = 60.0
		runner = check_runner

	func run(ctx: CheckContext) -> CheckResult:
		var kept: BleClient = ctx.client
		var kept_device = ctx.device
		var kept_peripheral: Dictionary = ctx.peripheral
		var kept_info: Dictionary = ctx.peripheral_info
		var kept_ledgers: Array = ctx.retired_ledgers
		var kept_abandoned: Array = ctx.abandoned_ledgers
		runner._step.deadline_ms = 0
		runner._on_deadline(runner._generation)
		# FakeBle's request IDs, which the manager and its devices share: one per request made.
		var requests = kept_device._ids
		var before: int = requests._last
		var control := ctx.uuids("control/control_point")
		var write_call = kept.call(&"write", kept_device, control[0], control[1],
			PackedByteArray([ProfileGen.OPCODES.btleplug.reset_state]), true)
		submitted = requests._last - before
		_note_return(write_call)
		ctx.peripheral["address"] = "stale"
		ctx.second["name"] = "stale"
		ctx.peripheral_info["fw"] = "stale"
		ctx.retired_ledgers.append(null)
		ctx.abandoned_ledgers.append(null)
		kept_peripheral["name"] = "stale"
		kept_info["board"] = "stale"
		kept_ledgers.append(null)
		kept_abandoned.append(null)
		await ctx.clock.create_timer(0.5).timeout
		timer_resumed = true
		return CheckResult.ok()

	func _note_return(call_state) -> void:
		if call_state is Object and call_state.has_signal(&"completed"):
			await call_state.completed
		write_returned = true


## Subscribes to notify/notify and fails without unsubscribing, as a check that fails part-way
## would. It notes each subscribe's value, or its error code.
class LeftSubscribedCheck extends "res://checks/acceptance_check.gd":
	var values: Array = []

	func _init(check_id: String, repeats: int) -> void:
		id = check_id
		requires = PackedStringArray(["peripheral"])
		repeat = repeats

	func run(ctx: CheckContext) -> CheckResult:
		var notify := ctx.uuids("notify/notify")
		var subscribed: Dictionary = await ctx.client.subscribe(ctx.device, notify[0], notify[1])
		values.append(subscribed.value if subscribed.ok else subscribed.error.code)
		return CheckResult.fail("LEFT_SUBSCRIBED")


## Swaps in a fresh client and manager, as T02 does, scans with it and frees it.
class FreshClientCheck extends "res://checks/acceptance_check.gd":
	var kinds: Array = []
	var live_after_fresh: Array = []

	func _init(check_id: String) -> void:
		id = check_id
		requires = PackedStringArray(["peripheral"])
		start_state = &"disconnected"
		repeat = 2

	func run(ctx: CheckContext) -> CheckResult:
		var fresh: BleClient = await ctx.fresh_client()
		live_after_fresh.append(FakeBle.Manager.live_count)
		var wanted := ctx.name
		var found: Dictionary = await fresh.scan_until(func(info: Dictionary) -> bool: return info.get("name") == wanted)
		kinds.append(found.value.get("kind") if found.ok else &"")
		await ctx.free_client(fresh)
		if found.ok:
			return CheckResult.ok()
		return CheckResult.fail(found.error.code)


var clock: VirtualClock
## The faults of every manager the rig makes: one dictionary, so a change applies to all.
var faults := {}
## free_delay_ms of every manager the rig makes.
var free_delay_ms := 0
var peripherals: Array = []
## Every manager the rig made, in order.
var managers: Array = []
## FakeBle.Manager.live_count as each manager was made: 0 means the old one was already gone.
var live_at_creation: Array = []
## FakeBle.Manager.live_count on every frame and whenever a node entered the tree.
var live_samples: Array = []
## [operation ID, virtual ms] of every terminal read event any manager emitted.
var read_terminals: Array = []
## Virtual ms of every device_disconnected any manager emitted.
var disconnect_times: Array = []
## Virtual ms of every scan_started any manager emitted.
var scan_starts: Array = []
## [operation, phase, characteristic UUID] of every terminal subscribe, unsubscribe and write
## event any manager emitted, in order.
var gatt_terminals: Array = []
var host: Node
var ctx: CheckContext
var runner: CheckRunner
var writer: ResultsWriter
var _on_frame: Callable
var _on_node: Callable

func timeout_s(method: String) -> float:
	return 40.0 if method == "test_headless_entry_exits_with_the_cli_code" else super.timeout_s(method)

func test_repeat_counts_and_summary() -> bool:
	_start("repeat_counts")
	var load_check := ScriptedCheck.new("T00")
	var reads := ScriptedCheck.new("T05", ["peripheral"], ["", "", "READ_FAILED", ""])
	var relinked := ScriptedCheck.new("T19", ["peripheral"])
	relinked.repeat = 3
	relinked.leave_undiscovered = true
	var unlinked := ScriptedCheck.new("T02", ["peripheral"])
	unlinked.start_state = &"disconnected"
	unlinked.repeat = 2
	var pair := ScriptedCheck.new("T22", ["peripheral", "second_peripheral"])
	var odd_skip := ScriptedCheck.new("T07", ["peripheral"], ["skip:NOT_SUPPORTED"])
	odd_skip.repeat = 1
	var reported := []
	runner.progress.connect(func(check_id: String, run: int, result: CheckResult):
		reported.append([check_id, run, result.passed, result.skipped, result.error_code]))
	var done := []
	runner.finished.connect(func(finished_summary: Dictionary): done.append(finished_summary))
	var summary: Dictionary = await runner.run([load_check, reads, relinked, unlinked, pair, odd_skip], 4, ctx, writer)
	check(summary == {
		"T00": _entry(4, 4, 0, ""),
		"T05": _entry(3, 4, 0, "READ_FAILED"),
		"T19": _entry(3, 3, 0, ""),
		"T02": _entry(2, 2, 0, ""),
		"T22": _entry(0, 0, 1, "SKIPPED_REQUIREMENT"),
		"T07": _entry(0, 1, 1, "NOT_SUPPORTED"),
	}, "the summary counts passes, runs and skips per check: %s" % [summary])
	check(done == [summary], "finished reported the summary once: %s" % [done])
	var expected := []
	for row in [["T00", 4], ["T05", 4], ["T19", 3], ["T02", 2], ["T22", 1], ["T07", 1]]:
		for run in range(1, row[1] + 1):
			expected.append([row[0], run])
	check(reported.map(func(entry: Array) -> Array: return [entry[0], entry[1]]) == expected,
		"progress reported each run in order; the override replaced only the default repeat count: %s" % [reported])
	check(reported[6] == ["T05", 3, false, false, "READ_FAILED"] and reported[14] == ["T07", 1, false, true, "NOT_SUPPORTED"]
		and reported[13] == ["T22", 1, false, true, "SKIPPED_REQUIREMENT"], "progress carries each result: %s" % [reported])
	var lines := _lines()
	check(lines.map(func(line: Dictionary) -> Array: return [line.check, int(line.run), line.pass, line.skipped, line.error_code]) == reported,
		"the results file has one line per reported run: %s" % [lines.map(func(line: Dictionary): return [line.check, line.run])])
	check(_counters(load_check) == [0, 1, 2, 3], "T00 gets no reset, so the counter it reads keeps counting: %s" % [_counters(load_check)])
	check(_counters(reads) == [0, 0, 0, 0], "every repeat of a peripheral check starts after reset_state: %s" % [_counters(reads)])
	check(_counters(relinked) == [0, 0, 0], "a repeat after a reconnect without discovery is discovered first: %s" % [_counters(relinked)])
	check(unlinked.seen.size() == 2 and unlinked.seen.all(func(note: Dictionary) -> bool: return not note.connected),
		"a check that starts disconnected finds the device disconnected: %s" % [unlinked.seen])
	for note in unlinked.seen:
		var before: Array = disconnect_times.filter(func(t_ms: int) -> bool: return t_ms <= note.t_ms)
		check(not before.is_empty() and note.t_ms - before.max() >= 1000,
			"it starts at least 1 s after the disconnect, so advertising resumes: run at %d, disconnects %s" % [note.t_ms, disconnect_times])
	check(pair.seen.is_empty(), "a check missing its second peripheral never runs")
	check(CheckRunner.exit_code(summary) == 1, "T05 (3/4) and T07 (a skip that isn't a requirement) miss the bar")
	await _finish()
	return true

func test_pass_bar_and_exit_code() -> bool:
	check(_bar(9, 10) and not _bar(8, 10), "9/10 meets the bar and 8/10 doesn't")
	check(_bar(1, 1) and _bar(3, 3) and not _bar(2, 3), "one run must pass, and T19's three runs must all pass")
	check(_bar(18, 20) and not _bar(17, 20), "the bar is 90% of the runs at any repeat count")
	check(not _bar(0, 0), "a check without runs doesn't meet it")
	check(CheckRunner.exit_code({"T05": _entry(9, 10, 0, "READ_FAILED"), "T19": _entry(3, 3, 0, "")}) == 0, "every check met the bar")
	check(CheckRunner.exit_code({"T05": _entry(8, 10, 0, "READ_FAILED")}) == 1, "one check below the bar fails the run")
	check(CheckRunner.exit_code({"T05": _entry(9, 10, 0, ""), "T22": _entry(0, 0, 1, "SKIPPED_REQUIREMENT")}) == 0,
		"a check skipped for a requirement is not counted (R-P3-15)")
	check(CheckRunner.exit_code({"T05": _entry(0, 1, 1, "PERIPHERAL_NOT_FOUND")}) == 1, "any other skip is a non-pass")
	check(CheckRunner.exit_code({"T05": _entry(8, 10, 0, ""), "T12": _entry(0, 10, 0, "")}, PackedStringArray(["T05", "T12"])) == 0,
		"known-failing checks are not counted")
	check(CheckRunner.exit_code({"T05": _entry(0, 0, 0, "")}) == 1, "a check that never ran (a cancelled run) fails")
	return true

func test_timeout_records_and_replaces_manager() -> bool:
	_start("timeout")
	free_delay_ms = 150 # Frees block like a native BluetoothManager's worker join.
	var stuck := SleepingCheck.new("T05", 2.0, 10.0)
	var after := ScriptedCheck.new("T06", ["peripheral"])
	after.repeat = 1
	var summary: Dictionary = await runner.run([stuck, after], 0, ctx, writer)
	check(summary.get("T05") == _entry(0, 1, 0, "HARNESS_TIMEOUT"), "the timeout is the run's result: %s" % [summary])
	check(summary.get("T06") == _entry(1, 1, 0, ""), "the next check runs on the replacement: %s" % [summary])
	var lines := _lines()
	check(lines.size() == 2 and lines[0].check == "T05" and lines[0].pass == false and lines[0].skipped == false
		and lines[0].error_code == "HARNESS_TIMEOUT" and lines[0].detail.get("timeout_s") == 2.0,
		"the results file records fail(HARNESS_TIMEOUT): %s" % [lines])
	if lines.size() == 2:
		# Its limit, a frame late at most (R-P3-27), and short of the 10 s the check would have slept.
		check(lines[0].ms >= 2000 and lines[0].ms < stuck.sleep_s * 1000.0, "the timed-out run took its 2 s limit: %s ms" % lines[0].ms)
	check(managers.size() == 2, "the timeout replaced the manager once: %d managers" % managers.size())
	if managers.size() == 2:
		check(not is_instance_valid(managers[0]), "the timed-out run's manager was freed")
		check(is_instance_valid(managers[1]) and ctx.manager == managers[1] and ctx.client.manager == managers[1]
			and managers[1].is_initialized(), "the replacement serves the session, initialized")
	check(live_at_creation == [0, 0], "each manager was made only once the old one was gone: live counts %s" % [live_at_creation])
	check(stuck.started and not stuck.acted, "the abandoned run never resumed")
	await _finish()
	return true

## R-P3-17: a check abandoned at its timeout records nothing and touches nothing. One sleeps
## through its timeout on its context's clock, which never wakes it; the other resumes on a raw
## timer and finds its context stale.
func test_abandoned_check_records_and_touches_nothing() -> bool:
	_start("abandoned")
	var sleeper := SleepingCheck.new("T05", 1.0, 4.0)
	var waker := RawTimerCheck.new("T06", 1.0, 3.0 / TIME_SCALE)
	var summary: Dictionary = await runner.run([sleeper, waker], 0, ctx, writer)
	var current: Node = ctx.manager
	var events := []
	current.ble_event.connect(func(event: Dictionary): events.append(event))
	await clock.sleep(6.0) # Past both checks' wake-ups: 4 s and 3 s after they began.
	check(summary == {"T05": _entry(0, 1, 0, "HARNESS_TIMEOUT"), "T06": _entry(0, 1, 0, "HARNESS_TIMEOUT")},
		"both runs are timeouts: %s" % [summary])
	check(sleeper.started and not sleeper.acted, "the check sleeping on its context's clock never resumed")
	check(waker.woke, "the check on a raw timer resumed after the runner abandoned it")
	check(waker.stale_view == {"client": true, "device": true, "factory": true},
		"its stale context offers no client, device or manager factory: %s" % [waker.stale_view])
	check(not waker.after_helper, "its helper call never returned")
	check(events.is_empty(), "nothing reached the replacement manager: %s" % [events])
	check(_lines().size() == 2, "only the two HARNESS_TIMEOUT lines were recorded: %s" % [_lines()])
	check(managers.size() == 3 and live_at_creation == [0, 0, 0],
		"each timeout replaced the manager after freeing the old one: live counts %s" % [live_at_creation])
	await _finish()
	return true

## R-P3-17: cancel() returns at once and run() soon after, with nothing recorded for the cancelled
## repeat. The client goes and the manager stays for its owner's teardown; a later run replaces it.
func test_cancel_returns_promptly() -> bool:
	_start("cancel")
	var sleeper := SleepingCheck.new("T05", 90.0, 30.0)
	var outcome := {}
	var drive := func(): outcome["summary"] = await runner.run([sleeper], 0, ctx, writer)
	drive.call()
	for _frame in 300:
		if sleeper.started:
			break
		await tree.process_frame
	check(sleeper.started, "the check started")
	var finished_at := []
	runner.finished.connect(func(_summary: Dictionary): finished_at.append(Time.get_ticks_msec()))
	var cancelled_at := Time.get_ticks_msec()
	runner.cancel()
	var cancel_ms := Time.get_ticks_msec() - cancelled_at
	for _frame in 10:
		if outcome.has("summary"):
			break
		await tree.process_frame
	check(cancel_ms < 50, "cancel() returned in %d ms" % cancel_ms)
	check(outcome.has("summary") and finished_at.size() == 1 and finished_at[0] - cancelled_at < 500,
		"run() returned and finished was emitted within a few frames: %s, %s" % [outcome, finished_at])
	if outcome.has("summary"):
		check(outcome.summary == {"T05": _entry(0, 0, 0, "")}, "the cancelled repeat recorded nothing: %s" % [outcome.summary])
	check(_lines().is_empty(), "no line was written: %s" % [_lines()])
	check(ctx.client == null and is_instance_valid(ctx.manager) and FakeBle.Manager.live_count == 1,
		"the client was freed and the manager left for its owner (live: %d)" % FakeBle.Manager.live_count)
	await clock.sleep(31.0)
	check(not sleeper.acted, "the cancelled check never resumed")
	var again := ScriptedCheck.new("T05", ["peripheral"])
	again.repeat = 1
	var summary: Dictionary = await runner.run([again], 0, ctx, writer)
	check(summary == {"T05": _entry(1, 1, 0, "")}, "a run after cancel() works: %s" % [summary])
	check(live_at_creation == [0, 0], "it freed the old manager before making its own: live counts %s" % [live_at_creation])
	await _finish()
	return true

## M5: a GDBLE terminal event that arrives after the client gave up on it (HARNESS_TIMEOUT)
## corrupts neither the ledger, nor the summary, nor the next repeat.
func test_late_terminal_after_harness_timeout_is_contained() -> bool:
	_start("late_terminal", LATE_TERMINAL_TIME_SCALE)
	var late := LateTerminalCheck.new("T07", faults)
	var summary: Dictionary = await runner.run([late], 0, ctx, writer)
	check(summary == {"T07": _entry(1, 2, 0, "HARNESS_TIMEOUT")}, "run 1 timed out and run 2 passed: %s" % [summary])
	var arrival: Array = read_terminals.filter(func(terminal: Array) -> bool: return terminal[0] == late.late_id)
	check(late.late_id > 0 and arrival.size() == 1, "the held-back terminal arrived once: %s" % [read_terminals])
	if arrival.size() == 1 and late.window.size() == 2:
		check(arrival[0][1] > late.window[0] and arrival[0][1] < late.window[1],
			"it arrived during the next repeat: at %d, repeat %s" % [arrival[0][1], late.window])
	check(late.values == [PackedByteArray([0, 0, 0, 0]), PackedByteArray([1, 0, 0, 0])],
		"the next repeat's reads got their own values: %s" % [late.values])
	check(ctx.client.ledger.violations().is_empty(), "every ID has one terminal, the late one included: %s" % [ctx.client.ledger.violations()])
	check(_lines().size() == 2, "the late terminal added no result")
	check(managers.size() == 1, "a timeout inside the check (the client's own) doesn't replace the manager")
	await _finish()
	return true

## R-P3-7: fresh_client() frees the session's client and manager, and waits until they are gone,
## before it makes new ones; so does every later replacement.
func test_fresh_client_keeps_one_manager() -> bool:
	_start("fresh_client")
	free_delay_ms = 150
	var fresh := FreshClientCheck.new("T02")
	var after := ScriptedCheck.new("T05", ["peripheral"])
	after.repeat = 1
	var summary: Dictionary = await runner.run([fresh, after], 0, ctx, writer)
	check(summary == {"T02": _entry(2, 2, 0, ""), "T05": _entry(1, 1, 0, "")}, "both checks passed: %s" % [summary])
	check(fresh.kinds == [&"discovered", &"discovered"], "each fresh manager reported a first discovery: %s" % [fresh.kinds])
	check(fresh.live_after_fresh == [1, 1], "a fresh client leaves one manager alive: %s" % [fresh.live_after_fresh])
	check(live_at_creation.size() == 5 and live_at_creation.all(func(count: int) -> bool: return count == 0),
		"every manager was made after the old one was gone: live counts %s" % [live_at_creation])
	check(ctx.retired_ledgers.size() == 4 and ctx.retired_ledgers.all(func(ledger) -> bool: return ledger.violations().is_empty()),
		"the four clients freed in good order keep their complete ledgers: %s" % [ctx.retired_ledgers.map(func(ledger): return ledger.violations())])
	await _finish()
	return true

## R-P3-7 (fix round 1, F1): a run abandoned while its free_client() waits for the old manager to
## go leaves that manager as the session's orphan, so the replacement waits for it too. On 4.2.2 a
## node queued from a timer callback outlives the deferred call that starts the replacement.
func test_timeout_during_free_client_keeps_one_manager() -> bool:
	_start("timeout_during_free")
	var freeing := FreeAtDeadlineCheck.new(runner)
	var summary: Dictionary = await runner.run([freeing], 0, ctx, writer)
	check(freeing.freed_in_flight, "the check started its free_client()")
	check(summary == {"T02": _entry(0, 1, 0, "HARNESS_TIMEOUT")}, "the run timed out: %s" % [summary])
	check(managers.size() == 2 and live_at_creation == [0, 0],
		"the replacement was made only once the old manager was gone: live counts %s" % [live_at_creation])
	await _finish()
	return true

## R-P3-17 (fix round 1, F2): ctx.clock.create_timer() ends with its run. A run abandoned while it
## waits on one never resumes, though it kept ctx.client; while the run lasts the timer fires.
func test_abandoned_check_never_resumes_from_create_timer() -> bool:
	_start("create_timer")
	var abandoned := TimerCheck.new("T05", 1.0, 5.0)
	var lasting := TimerCheck.new("T06", 5.0, 1.0)
	var instant := TimerCheck.new("T07", 5.0, 0.0)
	var summary: Dictionary = await runner.run([abandoned, lasting, instant], 0, ctx, writer)
	await clock.sleep(6.0) # Past the abandoned check's 5 s timer.
	check(summary == {"T05": _entry(0, 1, 0, "HARNESS_TIMEOUT"), "T06": _entry(1, 1, 0, ""), "T07": _entry(1, 1, 0, "")},
		"the summary: %s" % [summary])
	check(not abandoned.resumed, "a run abandoned while it waited on ctx.clock.create_timer() never resumed")
	check(lasting.resumed and lasting.elapsed_ms >= 1000,
		"ctx.clock.create_timer() fires after its time while the run lasts: resumed %s after %d ms" % [lasting.resumed, lasting.elapsed_ms])
	check(instant.resumed, "a timer of no time fires too, once its caller waits on it")
	check(_lines().size() == 3, "only the three runs' lines were written: %s" % [_lines()])
	await _finish()
	return true

## R-P3-17 (fix round 1, F2): an abandoned run that resumes outside its context can't reach the
## hardware through the client it kept, nor the session's data through its stale context or the
## references it kept, and its ctx.clock.create_timer() never fires.
func test_stale_check_cannot_reach_the_session() -> bool:
	_start("stale_reach")
	var stale := StaleReachCheck.new(runner)
	var summary: Dictionary = await runner.run([stale], 0, ctx, writer)
	await clock.sleep(2.0) # Past the stale check's 0.5 s timer.
	check(summary == {"T05": _entry(0, 1, 0, "HARNESS_TIMEOUT")}, "the run was abandoned: %s" % [summary])
	check(stale.submitted == 0, "the kept client submitted %d requests after the abandonment" % stale.submitted)
	check(not stale.write_returned, "its call never returned")
	check(not stale.timer_resumed, "its ctx.clock.create_timer() never fired")
	check(ctx.peripheral.get("address") == ADDRESS and ctx.peripheral.get("name") == ProfileGen.NAME,
		"the session's peripheral is untouched: %s" % [ctx.peripheral])
	check(ctx.second.is_empty(), "the session's second peripheral is untouched: %s" % [ctx.second])
	check(ctx.peripheral_info == {"name": ProfileGen.NAME, "fw": "gdble-ref fake", "board": "fake_ble"},
		"the session's peripheral_info is untouched: %s" % [ctx.peripheral_info])
	check(ctx.retired_ledgers.is_empty(), "the session's retired_ledgers are untouched: %s" % [ctx.retired_ledgers])
	check(ctx.abandoned_ledgers.size() == 1 and ctx.abandoned_ledgers[0] != null,
		"the session kept the abandoned client's ledger, and only it (R-P3-50): %s" % [ctx.abandoned_ledgers])
	await _finish()
	return true

## R-P3-20: a repeat that fails while subscribed leaves its subscription active, and btleplug's
## reset_state keeps the link's CCCs. The next preparation unsubscribes it before the reset, so
## the next repeat's subscribe is a clean one, not "already_subscribed".
func test_leftover_subscription_ends_before_the_reset() -> bool:
	_start("leftover")
	var left := LeftSubscribedCheck.new("T09", 3)
	var summary: Dictionary = await runner.run([left], 0, ctx, writer)
	check(summary == {"T09": _entry(0, 3, 0, "LEFT_SUBSCRIBED")}, "every repeat ran, and failed as scripted: %s" % [summary])
	check(left.values == [null, null, null], "every repeat's subscribe was a clean one: %s" % [left.values])
	var notify: String = ProfileGen.CHARS["notify/notify"].uuid
	var control: String = ProfileGen.CHARS["control/control_point"].uuid
	var order := []
	for terminal: Array in gatt_terminals:
		if terminal[1] == &"succeeded" and (terminal[2] == notify or (terminal[0] == &"write" and terminal[2] == control)):
			order.append(terminal[0])
	check(order == [&"write", &"subscribe", &"unsubscribe", &"write", &"subscribe", &"unsubscribe", &"write", &"subscribe"],
		"each later preparation unsubscribed notify/notify before the reset's write: %s" % [order])
	check(disconnect_times.is_empty(), "no link was dropped for it: %s" % [disconnect_times])
	check(ctx.client.ledger.violations().is_empty(), "ledger: %s" % [ctx.client.ledger.violations()])
	check(_lines().all(func(line: Dictionary) -> bool: return not line.detail.has("cleanup")), "a clean unsubscribe leaves no cleanup note")
	await _finish()
	return true

## R-P3-20: a leftover the preparation can't unsubscribe (here its terminal event never comes, so
## the client's wait ends with HARNESS_TIMEOUT) costs the link instead: the device is disconnected,
## which ends every subscription with it, and connected again before the reset. The next repeat
## still runs, and its subscribe is a clean one.
func test_leftover_that_wont_unsubscribe_drops_the_link() -> bool:
	_start("leftover_stuck")
	faults["drop_terminal"] = &"unsubscribe"
	var left := LeftSubscribedCheck.new("T09", 2)
	var summary: Dictionary = await runner.run([left], 0, ctx, writer)
	check(summary == {"T09": _entry(0, 2, 0, "LEFT_SUBSCRIBED")}, "both repeats ran, so the preparation recovered: %s" % [summary])
	check(left.values == [null, null], "the second repeat's subscribe was a clean one: %s" % [left.values])
	check(disconnect_times.size() == 1, "the preparation dropped the link once: %s" % [disconnect_times])
	check(managers.size() == 1, "it reconnected on the same manager: %d managers" % managers.size())
	var violations := ctx.client.ledger.violations()
	check(violations.size() == 1 and violations[0].contains("(unsubscribe, ") and violations[0].ends_with(": 0 terminal events"),
		"only the unsubscribe that never ended lacks its terminal event: %s" % [violations])
	# FW-7: the fallback leaves a trace, on the line of the repeat whose preparation fell back.
	var lines := _lines()
	var notify: Array = ctx.uuids("notify/notify")
	check(lines.size() == 2 and not lines[0].detail.has("cleanup") and lines[1].detail.get("cleanup") == [{
		"address": ADDRESS.to_lower(), "service": notify[0], "characteristic": notify[1],
		"unsubscribe_failed": CheckResult.HARNESS_TIMEOUT, "disconnected": true}],
		"the second repeat's line says its preparation dropped the link: %s" % [lines.map(func(line: Dictionary): return line.detail)])
	await _finish()
	return true

## FW-7: when the fallback's disconnect fails too, the preparation fails with it, and the line says
## what the cleanup tried. (Its unsubscribe never gets a terminal event, and its disconnect's comes
## too late: both end with the client's HARNESS_TIMEOUT.)
func test_leftover_whose_disconnect_fails_fails_the_preparation() -> bool:
	_start("leftover_stuck_link")
	faults["drop_terminal"] = &"unsubscribe"
	faults["delay_terminal"] = &"disconnect"
	faults["delay_terminal_ms"] = 100000
	var left := LeftSubscribedCheck.new("T09", 2)
	var summary: Dictionary = await runner.run([left], 0, ctx, writer)
	check(summary == {"T09": _entry(0, 2, 0, CheckResult.HARNESS_TIMEOUT)}, "the second repeat's preparation failed: %s" % [summary])
	check(left.values == [null], "so only the first repeat ran: %s" % [left.values])
	var lines := _lines()
	var prepared: Dictionary = lines[1].detail if lines.size() == 2 else {}
	check(prepared.get("stage") == "prepare" and prepared.get("error", {}).get("code") == CheckResult.HARNESS_TIMEOUT
		and prepared.get("cleanup", [{}])[0].get("unsubscribe_failed") == CheckResult.HARNESS_TIMEOUT
		and prepared.get("cleanup", [{}])[0].get("disconnected") == false,
		"its line names the failed disconnect and the cleanup it was for: %s" % [prepared])
	await _finish()
	return true

func test_t20_runs_last() -> bool:
	_start("t20_last")
	var contract := ScriptedCheck.new("T20", ["peripheral"])
	contract.repeat = 1
	var load_check := ScriptedCheck.new("T00")
	load_check.repeat = 1
	var reads := ScriptedCheck.new("T05", ["peripheral"])
	reads.repeat = 1
	var order := []
	runner.progress.connect(func(check_id: String, _run: int, _result: CheckResult): order.append(check_id))
	await runner.run([contract, load_check, reads], 0, ctx, writer)
	check(order == ["T00", "T05", "T20"], "T20 ran after every other check: %s" % [order])
	check(_counters(contract) == [1], "T20 gets no reset: it reads the counter T05 advanced, %s" % [_counters(contract)])
	await _finish()
	return true

func test_peripheral_not_found_skips_and_fails() -> bool:
	_start("not_found", DISCOVERY_TIME_SCALE)
	faults["absent"] = true
	var load_check := ScriptedCheck.new("T00")
	var needs_it: Array = [ScriptedCheck.new("T05", ["peripheral"]), ScriptedCheck.new("T09", ["peripheral"]),
		ScriptedCheck.new("T22", ["peripheral", "second_peripheral"])]
	var first_result_ms := []
	runner.progress.connect(func(_check_id: String, _run: int, _result: CheckResult):
		if first_result_ms.is_empty():
			first_result_ms.append(clock.now_ms()))
	var summary: Dictionary = await runner.run([load_check] + needs_it, 3, ctx, writer)
	check(scan_starts.size() == 1, "discovery scanned once for the session: %s" % [scan_starts])
	check(not first_result_ms.is_empty(), "the run recorded results")
	if scan_starts.size() == 1 and not first_result_ms.is_empty():
		# Every step lands on a frame, about 70 virtual ms here: scan_started is seen a frame after
		# the window opens, the window closes on a frame, and the scan takes one to stop. Over 14 s
		# shows the window is DISCOVERY_TIMEOUT_S, not scan_until's 10 s default.
		var discovery_ms: int = first_result_ms[0] - scan_starts[0]
		check(discovery_ms >= 14000 and discovery_ms < 16500,
			"discovery gave up at its 15 s window, give or take frames: %d virtual ms" % discovery_ms)
	check(summary.get("T00") == _entry(3, 3, 0, ""), "a check that needs no peripheral still runs: %s" % [summary])
	for check_id in ["T05", "T09", "T22"]:
		check(summary.get(check_id) == _entry(0, 1, 1, "PERIPHERAL_NOT_FOUND"), "%s is skipped with PERIPHERAL_NOT_FOUND: %s" % [check_id, summary])
	check(needs_it.all(func(each) -> bool: return each.seen.is_empty()), "no peripheral check ran")
	var skipped: Array = _lines().filter(func(line: Dictionary) -> bool: return line.check != "T00")
	check(skipped.size() == 3 and skipped.all(func(line: Dictionary) -> bool:
		return line.pass == false and line.skipped == true and line.error_code == "PERIPHERAL_NOT_FOUND"),
		"one skipped line per peripheral check: %s" % [skipped])
	check(CheckRunner.exit_code(summary) == 1, "the computed exit code is 1")
	await _finish()
	return true

## Review focus 5: with no adapter, --suite=ci exits 0 (T00 passes and initialize fails cleanly),
## and --checks=all exits 1.
func test_no_adapter_ci_suite_vs_full_run() -> bool:
	_start("no_adapter")
	faults["no_adapter"] = true
	var registry := [ScriptedCheck.new("T00"), ScriptedCheck.new("T05", ["peripheral"])]
	registry[0].repeat = 1
	var ci_out := "%s/no_adapter_ci.jsonl" % RESULTS_DIR
	var all_out := "%s/no_adapter_all.jsonl" % RESULTS_DIR
	var said := []
	var ci_code: int = await CheckCli.execute(_cli(["--suite=ci", "--out=" + ci_out], registry, said), host)
	check(ci_code == 0, "--suite=ci exits 0 when initialize fails with ADAPTER_NOT_FOUND: %d\n%s" % [ci_code, "\n".join(said)])
	var ci_lines := _lines(ci_out)
	check(ci_lines.size() == 2 and ci_lines[0].check == "T00" and ci_lines[0].pass == true and ci_lines[1].check == "C02"
		and ci_lines[1].pass == true and ci_lines[1].detail.get("initialize", {}).get("code") == "ADAPTER_NOT_FOUND",
		"the ci results hold T00 and the C02 initialize rule: %s" % [ci_lines])
	check(ci_lines.size() == 2 and ci_lines[0].detail.get("session", "") != "" and ci_lines[0].detail.get("session") == ci_lines[1].detail.get("session"),
		"T00 and the C02 line are one invocation's, one session (R-P3-47): %s" % [ci_lines])
	check(FakeBle.Manager.live_count == 0, "the ci run freed its manager (live: %d)" % FakeBle.Manager.live_count)
	said.clear()
	var all_code: int = await CheckCli.execute(_cli(["--checks=all", "--out=" + all_out], registry, said), host)
	check(all_code == 1, "--checks=all exits 1 without an adapter: %d\n%s" % [all_code, "\n".join(said)])
	var all_lines := _lines(all_out)
	check(all_lines.size() == 2 and all_lines[1].check == "T05" and all_lines[1].error_code == "PERIPHERAL_NOT_FOUND",
		"T05 is skipped with PERIPHERAL_NOT_FOUND: %s" % [all_lines])
	check(FakeBle.Manager.live_count == 0, "the full run freed its manager (live: %d)" % FakeBle.Manager.live_count)
	_remove(ci_out)
	_remove(all_out)
	await _finish()
	return true

## FW-14 (Codex CX13 = M3-1): a selection that names no check, such as `--checks=,` (a CI
## `--checks=$VAR` with an empty variable list), exits 1 before the runner starts: nothing is
## discovered or written. It is no bad command line, so parse() lets it through.
func test_empty_selection_fails_before_the_run() -> bool:
	_start("empty_selection")
	var registry := [ScriptedCheck.new("T00"), ScriptedCheck.new("T05", ["peripheral"])]
	for spec in [",", " , ", ",,"]:
		var out := "%s/empty_selection.jsonl" % RESULTS_DIR
		var said := []
		var opts := _cli(["--checks=" + spec, "--out=" + out], registry, said)
		check(opts.error == "", "--checks=%s parses: %s" % [spec, opts])
		var code: int = await CheckCli.execute(opts, host)
		check(code == 1, "--checks=%s exits 1: %d\n%s" % [spec, code, "\n".join(said)])
		check(said.any(func(line: String) -> bool: return line.contains("selects no check")), "--checks=%s says why: %s" % [spec, said])
		check(managers.is_empty() and not FileAccess.file_exists(out), "--checks=%s made no manager and wrote no results" % spec)
	await _finish()
	return true

## R-P3-14: until T00 is registered, --suite=ci fails clearly.
func test_ci_suite_needs_t00() -> bool:
	_start("needs_t00")
	var out := "%s/needs_t00.jsonl" % RESULTS_DIR
	var said := []
	var code: int = await CheckCli.execute(_cli(["--suite=ci", "--out=" + out], [ScriptedCheck.new("T05", ["peripheral"])], said), host)
	check(code == 1, "--suite=ci without T00 exits 1: %d" % code)
	check(said.any(func(line: String) -> bool: return line.contains("T00 not registered")), "it says T00 is not registered: %s" % [said])
	check(managers.is_empty() and not FileAccess.file_exists(out), "it made no manager and wrote no results")
	await _finish()
	return true

func test_results_line_has_exact_keys() -> bool:
	_start("keys")
	var meta := ResultsWriter.build_meta({"name": ProfileGen.NAME, "fw": "gdble-ref 1.0", "board": "pico_w"})
	var line_writer := ResultsWriter.new(writer.path, meta)
	var detail := {"bytes": PackedByteArray([1, 2, 3, 4]), "ratio": NAN, "op": &"read", "nested": {65535: [INF, 2]}}
	line_writer.write("T05", 3, CheckResult.fail("READ_FAILED", detail))
	var lines := _lines()
	check(lines.size() == 1, "one line per write: %s" % [lines])
	if lines.size() == 1:
		var line: Dictionary = lines[0]
		var keys := line.keys()
		keys.sort()
		var wanted := KEYS.duplicate()
		wanted.sort()
		check(keys == wanted, "the line has exactly the results keys: %s" % [line.keys()])
		var addon_keys: Array = line.addon.keys()
		addon_keys.sort()
		check(addon_keys == ["pinned", "source", "source_commit", "source_sha256", "version"], "addon keys: %s" % [line.addon])
		check(line.peripheral == {"name": ProfileGen.NAME, "fw": "gdble-ref 1.0", "board": "pico_w"}, "peripheral: %s" % [line.peripheral])
		check(line.check == "T05" and line.run == 3 and line.pass == false and line.skipped == false
			and line.error_code == "READ_FAILED" and line.ms == 0, "the result's fields: %s" % [line])
		# JSON numbers parse as floats.
		check(line.detail == {"bytes": "01020304", "ratio": null, "op": "read", "nested": {"65535": [null, 2.0]},
			"session": line_writer.session}, "detail becomes plain JSON on every engine, with the writer's session: %s" % [line.detail])
		check(RegEx.create_from_string("^\\d{8}T\\d{6}Z-[0-9a-f]{8}$").search(line_writer.session) != null,
			"a session is the UTC time and 32 random bits (R-P3-47): %s" % line_writer.session)
		check(line.os == OS.get_name() and line.arch == Engine.get_architecture_name() and line.device == OS.get_model_name()
			and line.godot == Engine.get_version_info().string, "the host fields: %s" % [line])
		check(RegEx.create_from_string("^\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\dZ$").search(line.ts) != null, "ts is ISO 8601 UTC: %s" % line.ts)
	# The installed addon's pin, as fetch_addon.py writes it in commit mode.
	var pin: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://app/pin.json"))
	var build_info: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://addons/gdble/BUILD_INFO.json"))
	check(meta.addon == {"version": build_info.version, "source_commit": pin.commit, "source_sha256": build_info.source_sha256,
		"pinned": pin.pinned, "source": pin.source}, "addon comes from BUILD_INFO.json and pin.json: %s" % [meta.addon])
	var day := Time.get_date_string_from_system()
	check(ResultsWriter.default_path(meta, "macos-arm64") == "user://results/macos-arm64-%s-%s.jsonl" % [day, pin.commit.substr(0, 7)],
		"the default path: %s" % ResultsWriter.default_path(meta, "macos-arm64"))
	check(ResultsWriter.default_label() == ("%s-%s" % [OS.get_name(), Engine.get_architecture_name()]).to_lower(),
		"the default label is <os>-<arch>: %s" % ResultsWriter.default_label())
	# A --path install: unpinned and without a commit. Without build_commit.txt the app is "dev".
	var path_pin := "%s/pin.json" % RESULTS_DIR
	var stamp := "%s/build_commit.txt" % RESULTS_DIR
	_write_file(path_pin, JSON.stringify({"pinned": false, "source": "path", "repo": null, "commit": null, "run_id": null,
		"artifact": null, "source_sha256": null}))
	var unpinned := ResultsWriter.build_meta({}, path_pin, ResultsWriter.BUILD_INFO_PATH, "%s/missing.txt" % RESULTS_DIR)
	check(unpinned.addon.pinned == false and unpinned.addon.source == "path" and unpinned.addon.source_commit == null
		and unpinned.app_commit == "dev", "a --path install is accepted, unpinned: %s" % [unpinned])
	check(unpinned.peripheral == {"name": ProfileGen.NAME, "fw": null, "board": null}, "an unread peripheral: %s" % [unpinned.peripheral])
	check(ResultsWriter.default_path(unpinned, "linux-arm64") == "user://results/linux-arm64-%s-%s.jsonl" % [day, ResultsWriter.NO_COMMIT],
		"without a commit the file name says %s: %s" % [ResultsWriter.NO_COMMIT, ResultsWriter.default_path(unpinned, "linux-arm64")])
	_write_file(stamp, "abc1234\n")
	check(ResultsWriter.build_meta({}, path_pin, ResultsWriter.BUILD_INFO_PATH, stamp).app_commit == "abc1234",
		"app_commit is the build stamp")
	# A stale generation's write is refused (R-P3-17).
	line_writer.generation = 5
	line_writer.write("T05", 4, CheckResult.ok(), 4)
	line_writer.write("T05", 4, CheckResult.ok(), 5)
	line_writer.write("M01", 1, CheckResult.ok())
	check(line_writer.refused == 1 and _lines().size() == 3, "the stale write was refused and the others written: %d refused, %d lines" % [line_writer.refused, _lines().size()])
	check(_lines().all(func(each: Dictionary) -> bool: return each.keys().size() == KEYS.size()), "every line keeps the key set")
	_remove(path_pin)
	_remove(stamp)
	await _finish()
	return true

## FW-4 (Codex CX10, R-P3-47): two quick invocations of a check that takes no time write lines that
## match in every field, ts to the second at most apart, but detail.session. Every line of one
## run() shares its session, and the next run() gets another, though the writer is the same. (At
## this time scale a frame is far under a virtual millisecond, so every run takes 0 ms, as a real
## T00 does.)
func test_each_run_is_a_session_of_its_own() -> bool:
	_start("sessions", 0.001)
	for _invocation in 2:
		var load_check := ScriptedCheck.new("T00")
		load_check.repeat = 2
		await runner.run([load_check], 0, ctx, writer)
	var lines := _lines()
	check(lines.size() == 4, "two runs of two repeats: %d lines" % lines.size())
	if lines.size() == 4:
		var sessions := lines.map(func(line: Dictionary): return line.detail.get("session"))
		check(sessions.all(func(session) -> bool: return session is String and not session.is_empty()), "every line names its session: %s" % [sessions])
		check(sessions[0] == sessions[1] and sessions[2] == sessions[3] and sessions[0] != sessions[2],
			"each run is one session, and the runs differ: %s" % [sessions])
		var alike: Array = [lines[0].duplicate(true), lines[2].duplicate(true)]
		for line: Dictionary in alike:
			line.detail.erase("session")
			line.erase("ts")
		check(alike[0] == alike[1], "the runs' first lines are otherwise alike: %s" % [alike])
		var texts := FileAccess.get_file_as_string(writer.path).split("\n", false)
		check(texts[0] != texts[2], "so their texts differ, and the collector keeps both:\n%s\n%s" % [texts[0], texts[2]])
	await _finish()
	return true

func test_select_glob_and_list() -> bool:
	var fakes: Array = []
	for check_id in ["T00", "T01", "T05", "T09", "T10", "T20"]:
		fakes.append(ScriptedCheck.new(check_id))
	check(_ids(CheckRegistry.select("all", fakes)) == ["T00", "T01", "T05", "T09", "T10", "T20"], "all")
	check(_ids(CheckRegistry.select("T0*", fakes)) == ["T00", "T01", "T05", "T09"], "a glob")
	check(_ids(CheckRegistry.select("T05,T09", fakes)) == ["T05", "T09"], "a comma list")
	check(_ids(CheckRegistry.select("T09, T05", fakes)) == ["T05", "T09"], "a list keeps the registry's order")
	check(_ids(CheckRegistry.select("t1?", fakes)) == ["T10"], "ids match without regard to case")
	check(_ids(CheckRegistry.select("T05,T0*", fakes)) == ["T00", "T01", "T05", "T09"], "a check selected twice runs once")
	check(CheckRegistry.missing("T05,T99,T3*", fakes) == PackedStringArray(["T99", "T3*"]), "missing() names the terms that match nothing")
	check(CheckRegistry.missing("all", []) == PackedStringArray(["all"]), "all matches nothing in an empty registry")
	var registered := CheckRegistry.all()
	check(_ids(registered) == CheckRegistry.TABLE.map(func(row: Array) -> String: return row[0]), "all() instantiates the table, in order")
	check(registered.all(func(each) -> bool: return each is AcceptanceCheck), "every registered check is an AcceptanceCheck")
	check(_ids(CheckRegistry.select("all")) == _ids(registered), "select() picks from all() by default")
	return true

func test_cli_parse() -> bool:
	var ui := CheckCli.parse(PackedStringArray())
	check(ui.mode == "ui" and ui.error == "", "no arguments: the UI: %s" % [ui])
	var foreign := CheckCli.parse(PackedStringArray(["--timeout=10", "--tests-dir=res://tests"]))
	check(foreign.mode == "ui" and foreign.error == "", "other tools' arguments leave the UI alone: %s" % [foreign])
	var defaults := CheckCli.parse(PackedStringArray(["--checks=all"]))
	check(defaults == {"mode": "checks", "checks": "all", "repeat": 0, "out": "", "label": "", "name": ProfileGen.NAME,
		"name2": ProfileGen.SECOND_NAME, "error": ""}, "--checks with its defaults: %s" % [defaults])
	var full := CheckCli.parse(PackedStringArray(["--checks=T0*", "--repeat=3", "--out=/tmp/run.jsonl", "--label=macos-arm64",
		"--name=probe-a", "--name2=probe-b"]))
	check(full == {"mode": "checks", "checks": "T0*", "repeat": 3, "out": "/tmp/run.jsonl", "label": "macos-arm64",
		"name": "probe-a", "name2": "probe-b", "error": ""}, "every option: %s" % [full])
	var ci := CheckCli.parse(PackedStringArray(["--suite=ci", "--out=../build/c02.jsonl"]))
	check(ci.mode == "ci" and ci.out == "../build/c02.jsonl" and ci.error == "", "--suite=ci with --out: %s" % [ci])
	for bad in [["--suite=nightly"], ["--checks=all", "--suite=ci"], ["--checks="], ["--checks=all", "--repeat=0"],
			["--checks=all", "--repeat=many"], ["--checks=all", "--label=../x"], ["--checks=all", "--name="],
			["--checks=all", "--bogus=1"], ["--checks=T05", "--checks=T09"], ["--suite=ci", "--out"]]:
		var parsed := CheckCli.parse(PackedStringArray(bad))
		check(parsed.mode != "ui" and parsed.error != "", "%s is refused: %s" % [bad, parsed])
	return true

## The real entry point: main.tscn's shell hands --checks to the CLI before any UI exists, and the
## process exits with the CLI's code. T99 is never registered, so this touches no Bluetooth.
func test_headless_entry_exits_with_the_cli_code() -> bool:
	var output := []
	var args := PackedStringArray(["--headless", "--path", ProjectSettings.globalize_path("res://"), "--quit-after", "600",
		"--", "--checks=T99"])
	var exit := OS.execute(OS.get_executable_path(), args, output, true)
	var text := "\n".join(output)
	check(exit == 1, "the headless run exited %d; an unregistered check must exit 1. It printed:\n%s" % [exit, text])
	check(text.contains("T99 not registered"), "it says why: %s" % text)
	return true

## Builds a rig: a clock at TIME_SCALE, one peripheral, a host node, a context whose manager
## factory makes FakeBle managers, a runner and a results writer.
func _start(label: String, time_scale := TIME_SCALE) -> void:
	check(FakeBle.Manager.live_count == 0, "a FakeBle manager from an earlier test is still alive (live: %d)" % FakeBle.Manager.live_count)
	clock = VirtualClock.new()
	clock.time_scale = time_scale
	peripherals = [FakeBle.Peripheral.new(ProfileGen.NAME, ADDRESS, clock)]
	host = Node.new()
	host.name = "CheckRunnerTest"
	tree.root.add_child(host)
	ctx = CheckContext.new()
	ctx.clock = clock
	ctx.host = host
	ctx.manager_factory = _make_manager
	runner = CheckRunner.new()
	host.add_child(runner)
	DirAccess.make_dir_recursive_absolute(RESULTS_DIR)
	writer = ResultsWriter.new("%s/%s.jsonl" % [RESULTS_DIR, label], ResultsWriter.build_meta({}))
	_remove(writer.path)
	_on_frame = func(): live_samples.append(FakeBle.Manager.live_count)
	_on_node = func(_node: Node): live_samples.append(FakeBle.Manager.live_count)
	tree.process_frame.connect(_on_frame)
	tree.node_added.connect(_on_node)

## The rig's manager_factory.
func _make_manager() -> Node:
	live_at_creation.append(FakeBle.Manager.live_count)
	var made := FakeBle.Manager.new(clock, peripherals)
	made.faults = faults
	made.free_delay_ms = free_delay_ms
	made.ble_event.connect(func(event: Dictionary):
		if event.terminal and event.operation == &"read":
			read_terminals.append([event.operation_id, clock.now_ms()])
		if event.terminal and event.operation in [&"subscribe", &"unsubscribe", &"write"]:
			gatt_terminals.append([event.operation, event.phase, event.characteristic_uuid]))
	made.device_disconnected.connect(func(_address: String): disconnect_times.append(clock.now_ms()))
	made.scan_started.connect(func(): scan_starts.append(clock.now_ms()))
	managers.append(made)
	return made

## Frees the rig and checks that no manager survives it, and that at most one was alive at once.
func _finish() -> void:
	host.queue_free()
	for _frame in 60:
		if FakeBle.Manager.live_count == 0 and not is_instance_valid(host):
			break
		await tree.process_frame
	tree.process_frame.disconnect(_on_frame)
	tree.node_added.disconnect(_on_node)
	# The samplers capture this test case: drop them, or it would hold itself until exit.
	_on_frame = Callable()
	_on_node = Callable()
	check(not live_samples.is_empty() and live_samples.max() <= 1, "managers alive at once, at most: %s" % [live_samples.max()])
	check(FakeBle.Manager.live_count == 0, "a FakeBle manager outlived the test (live: %d)" % FakeBle.Manager.live_count)
	_remove(writer.path)

## Options for CheckCli.execute(): `args` parsed, with the rig's seams.
func _cli(args: Array, registry: Array, said: Array) -> Dictionary:
	var opts := CheckCli.parse(PackedStringArray(args))
	opts["registry"] = registry
	opts["manager_factory"] = _make_manager
	opts["clock"] = clock
	opts["log"] = func(line: String): said.append(line)
	return opts

## The lines of a results file, parsed; the rig's writer's by default.
func _lines(path := "") -> Array:
	var file_path := writer.path if path.is_empty() else path
	var lines := []
	if not FileAccess.file_exists(file_path):
		return lines
	for text in FileAccess.get_file_as_string(file_path).split("\n", false):
		lines.append(JSON.parse_string(text))
	return lines

func _entry(passes: int, runs: int, skipped: int, last_error: String) -> Dictionary:
	return {"passes": passes, "runs": runs, "skipped": skipped, "last_error": last_error}

func _bar(passes: int, runs: int) -> bool:
	return CheckRunner.meets_bar(_entry(passes, runs, 0, ""))

func _counters(scripted: ScriptedCheck) -> Array:
	return scripted.seen.map(func(note: Dictionary) -> int: return note.counter)

func _ids(checks: Array) -> Array:
	return checks.map(func(each) -> String: return each.id)

func _write_file(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()

func _remove(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)
