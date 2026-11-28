extends "res://tests/test_case.gd"
## The Checks tab and the manual checks (P3 Task 7), against FakeBle at time_scale 50 and small fake
## checks (the 24 real ones are covered by their own tests). Every test counts the BLE managers
## alive: at most one at any time, none once the mode is gone (R-P3-7). No real BluetoothManager is
## ever made: the mode always gets a factory of FakeBle managers (R-P3-5).

const AcceptanceCheck = preload("res://checks/acceptance_check.gd")
const CheckContext = preload("res://checks/check_context.gd")
const CheckRegistry = preload("res://checks/check_registry.gd")
const CheckResult = preload("res://checks/check_result.gd")
const ChecksMode = preload("res://app/checks_mode.gd")
const FakeBle = preload("res://tests/fakes/fake_ble.gd")
const FakeManager = preload("res://tests/fakes/fake_manager.gd")
const SwappingCheck = preload("res://tests/swapping_check.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")
const VirtualClock = preload("res://checks/virtual_clock.gd")

const FOLDER := "user://test_checks_mode"
const RESULTS := FOLDER + "/run.jsonl"
const ADDRESS := "AA:BB:CC:DD:EE:01"
const TIME_SCALE := 50.0


## Passes after a short virtual wait, or fails with `code`.
class FakeCheck extends "res://checks/acceptance_check.gd":
	var code := ""
	var runs := 0
	## func() called when run() starts, to observe the UI mid-run.
	var probe := Callable()

	func _init(check_id: String, fail_code := "", needs := true) -> void:
		id = check_id
		title = "Check " + check_id
		code = fail_code
		requires = PackedStringArray(["peripheral"] if needs else [])

	func run(ctx: CheckContext) -> CheckResult:
		runs += 1
		if probe.is_valid():
			probe.call()
		await ctx.clock.sleep(0.1)
		if code.is_empty():
			return CheckResult.ok({"cycles_passed": 7, "slowest_cycle_ms": 1234})
		return CheckResult.fail(code)


## Sleeps for a very long virtual time, so a run can be stopped in the middle of it.
class HangingCheck extends "res://checks/acceptance_check.gd":
	var started := false

	func _init(check_id: String) -> void:
		id = check_id
		title = "Hangs"
		requires = PackedStringArray(["peripheral"])
		repeat = 1
		timeout_s = 100000.0

	func run(ctx: CheckContext) -> CheckResult:
		started = true
		await ctx.clock.sleep(50000.0)
		return CheckResult.ok()


var clock: VirtualClock
var peripherals: Array = []
var live_samples: Array = []
var made := 0
## Milliseconds that freeing a FakeBle manager blocks the main thread, as a native free does.
var free_delay_ms := 0
var mode: ChecksMode
var _on_frame: Callable
var _on_node: Callable

func test_one_row_per_check_and_no_manager_until_a_run() -> bool:
	_start(CheckRegistry.all())
	check(mode.check_list.item_count == 24, "24 rows (%d)" % mode.check_list.item_count)
	check(mode.check_list.get_item_text(0).begins_with("T00 · "), "row 0: %s" % mode.check_list.get_item_text(0))
	check(mode.check_list.get_item_text(20).begins_with("T20 · "), "row 20: %s" % mode.check_list.get_item_text(20))
	check(mode.check_list.get_item_text(5).ends_with("0/0 · -"), "a row shows passes/runs and the last error: %s" % mode.check_list.get_item_text(5))
	check(mode.repeat_box.min_value == 1 and mode.repeat_box.max_value == 50 and mode.repeat_box.value == 10, "the repeat box is 1-50, default 10")
	check(mode.stop_button.text == "Stop" and mode.run_all_button.text == "Run all" and mode.run_selected_button.text == "Run selected", "the three buttons")
	check(mode.status_text() == "Peripheral: %s · - · firmware -" % ProfileGen.NAME, "no peripheral yet: %s" % mode.status_text())
	check(made == 0 and FakeBle.Manager.live_count == 0, "no manager before a run (made %d)" % made)
	check(mode.manager == null, "the mode's manager is empty")
	check(mode.manual.get_child_count() == 4, "four manual rows")
	await _finish()
	return true

func test_run_all_records_rows_results_and_verdict() -> bool:
	var good := FakeCheck.new("A1")
	var bad := FakeCheck.new("B1", "READ_FAILED")
	_start([good, bad])
	mode.repeat_box.value = 3
	var summary: Dictionary = await mode.run_all()
	check(summary.A1.passes == 3 and summary.A1.runs == 3, "A1 ran 3 times: %s" % [summary.A1])
	check(mode.check_list.get_item_text(0) == "A1 · Check A1 · 3/3 · -", "row A1: %s" % mode.check_list.get_item_text(0))
	check(mode.check_list.get_item_text(1) == "B1 · Check B1 · 0/3 · READ_FAILED", "row B1: %s" % mode.check_list.get_item_text(1))
	check(mode.verdict_line.text.begins_with("Verdict: FAIL (exit code 1)"), "verdict: %s" % mode.verdict_line.text)
	check(mode.status_text().contains(ADDRESS) and not mode.status_text().ends_with("firmware -"),
		"the peripheral's address and firmware: %s" % mode.status_text())
	var lines := _lines()
	check(lines.size() == 6, "six results lines (%d)" % lines.size())
	check(lines.all(func(line: Dictionary) -> bool: return line.peripheral.fw != null), "each line carries the firmware revision")
	check(not mode.run_all_button.disabled and not mode.stop_button.disabled, "the buttons are usable after a run")
	check(made == 1, "one manager served the whole run (%d)" % made)
	await _finish()
	return true

## FW-13 (Codex CX11 = M7-3): results that couldn't be written fail the run, as CheckCli exits 1
## for them, and the verdict says why. Here the results file's folder is a file, so nothing opens.
func test_unwritten_results_fail_the_verdict() -> bool:
	_start([FakeCheck.new("A1")])
	var blocker := FOLDER + "/blocker"
	var file := FileAccess.open(blocker, FileAccess.WRITE)
	file.store_string("not a folder")
	file.close()
	mode.results_path = blocker + "/run.jsonl"
	var codes := []
	mode.run_finished.connect(func(_summary: Dictionary, code: int) -> void: codes.append(code))
	mode.repeat_box.value = 2
	Engine.print_error_messages = false # ResultsWriter reports each unopened file; expected here.
	var summary: Dictionary = await mode.run_all()
	Engine.print_error_messages = true
	check(summary.get("A1", {}).get("passes") == 2, "the check itself passed twice: %s" % [summary])
	check(mode.verdict_line.text.begins_with("Verdict: FAIL (exit code 1)") and mode.verdict_line.text.contains("2 results lines were not written: cannot open"),
		"the verdict fails and names the write error: %s" % mode.verdict_line.text)
	check(codes == [1], "run_finished reports exit code 1: %s" % [codes])
	DirAccess.remove_absolute(blocker)
	await _finish()
	return true

func test_known_failing_is_left_out_of_the_verdict_and_marked() -> bool:
	_start([FakeCheck.new("A1"), FakeCheck.new("B1", "READ_FAILED")])
	mode.known_failing = {"B1": "https://example.invalid/issue/1"}
	await mode.run_all()
	check(mode.verdict_line.text.begins_with("Verdict: PASS (exit code 0)"), "verdict: %s" % mode.verdict_line.text)
	check(mode.check_list.get_item_text(1).ends_with("· known-failing"), "row B1: %s" % mode.check_list.get_item_text(1))
	check(mode.check_list.get_item_text(0).find("known-failing") == -1, "row A1 is not marked")
	await _finish()
	return true

func test_run_selected_and_the_detail_line() -> bool:
	var first := FakeCheck.new("A1")
	var second := FakeCheck.new("B1")
	_start([first, second])
	mode.repeat_box.value = 2
	mode.check_list.select(1)
	var summary: Dictionary = await mode.run_selected()
	check(summary.keys() == ["B1"] and second.runs == 2 and first.runs == 0, "only B1 ran: %s" % [summary.keys()])
	mode.check_list.item_selected.emit(1)
	check(mode.detail_line.text.contains("cycles_passed = 7") and mode.detail_line.text.contains("slowest_cycle_ms = 1234"),
		"the detail line shows the notable keys: %s" % mode.detail_line.text)
	mode.check_list.deselect_all()
	var nothing: Dictionary = await mode.run_selected()
	check(nothing.is_empty() and mode.activity_line.text.begins_with("Select at least one"), "nothing selected, nothing runs: %s" % mode.activity_line.text)
	await _finish()
	return true

## S1 / R-P3-33: the activity line tells a repeat's preparation (reset, reconnect) from the run
## itself. Both texts are captured at the moment the runner enters the step, so no frame time
## is involved.
func test_activity_line_tells_preparing_from_running() -> bool:
	var probed := FakeCheck.new("A1")
	var runs_seen := []
	var preps_seen := []
	_start([probed])
	probed.probe = func() -> void: runs_seen.append(mode.activity_text())
	mode.runner.step_changed.connect(func(kind: String, check_id: String) -> void:
		if kind == "preparation":
			preps_seen.append([check_id, mode.activity_text()]))
	mode.repeat_box.value = 2
	await mode.run_all()
	check(preps_seen.size() == 2, "two preparations, one per repeat (%d)" % preps_seen.size())
	check(not preps_seen.is_empty() and preps_seen[0][0] == "A1" and preps_seen[0][1].begins_with("Preparing A1 for run 1 of 2"),
		"preparation text: %s" % [preps_seen])
	check(preps_seen.size() == 2 and preps_seen[1][1].begins_with("Preparing A1 for run 2 of 2"), "the second preparation: %s" % [preps_seen])
	check(runs_seen.size() == 2 and runs_seen[0].begins_with("Running A1, run 1 of 2"), "run text: %s" % [runs_seen])
	check(mode.runner.step_kind == "", "no step once the run is over: %s" % mode.runner.step_kind)
	await _finish()
	return true

func test_stop_ends_a_run_and_keeps_the_session() -> bool:
	var hang := HangingCheck.new("H1")
	_start([hang])
	mode.run_all()
	for _frame in 600:
		if hang.started:
			break
		await tree.process_frame
	check(hang.started, "the check began")
	check(mode.is_running() and mode.run_all_button.disabled and not mode.stop_button.disabled, "running: Run is off, Stop stays reachable")
	var shown := mode.activity_text()
	check(shown.begins_with("Running H1, run 1 of 1"), "the activity line names the check: %s" % shown)
	var started := Time.get_ticks_msec()
	mode.stop()
	await mode.run_finished
	var elapsed := Time.get_ticks_msec() - started
	check(elapsed < 1500, "Stop ended the run in %d ms" % elapsed)
	check(not mode.is_running() and mode.verdict_line.text.begins_with("Stopped."), "stopped: %s" % mode.verdict_line.text)
	check(not mode.run_all_button.disabled and not mode.stop_button.disabled, "the buttons are usable again")
	check(FakeBle.Manager.live_count == 1, "the one manager stays for the owner (live %d)" % FakeBle.Manager.live_count)
	await _finish()
	return true

func test_activity_before_discovery() -> bool:
	var hang := HangingCheck.new("H1")
	_start([hang])
	mode.run_all()
	check(mode.activity_line.text.begins_with("Finding the peripheral, then running H1."), "activity: %s" % mode.activity_line.text)
	check(mode.activity_line.text.contains("45 s") and mode.activity_line.text.contains("Stop is always available"), "it mentions the long preparation and Stop")
	mode.stop()
	await mode.run_finished
	await _finish()
	return true

## shutdown() cancels a run, hands the session's one manager to AppMode.shutdown(), and leaves
## nothing behind once the mode is freed.
func test_shutdown_during_a_run_leaves_exactly_one_manager() -> bool:
	var hang := HangingCheck.new("H1")
	_start([hang])
	mode.run_all()
	for _frame in 600:
		if hang.started:
			break
		await tree.process_frame
	check(hang.started, "the check began")
	var finished_runs := []
	mode.run_finished.connect(func(summary: Dictionary, _code: int) -> void: finished_runs.append(summary))
	var started := Time.get_ticks_msec()
	await mode.shutdown()
	var elapsed := Time.get_ticks_msec() - started
	check(elapsed < 3000, "shutdown took %d ms; the mode's share is 3 s" % elapsed)
	# cancel() is what stops the check from driving the peripheral during the teardown (R-P3-17):
	# the run ends on the next idle frame and the mode reports it.
	await tree.process_frame
	await tree.process_frame
	check(not mode.runner.is_running() and not mode.is_running(), "shutdown cancelled the run")
	check(finished_runs.size() == 1, "run_finished fired once (%d)" % finished_runs.size())
	check(is_instance_valid(mode.manager) and mode.manager == mode.ctx.manager, "the mode names the session's manager")
	check(FakeBle.Manager.live_count == 1, "exactly one manager is left for the shell's one free (live %d)" % FakeBle.Manager.live_count)
	await _finish()
	return true

## Carries item 3: stop the real ChecksMode at several points of a manager swap, with a blocking
## free as a native manager's. Each time exactly one manager is left, it is the mode's, no manager
## is made afterwards, and none outlives the mode; the FakeManager + FakeBle sum never passes 1.
func test_shutdown_during_manager_swaps_leaves_one_manager() -> bool:
	var swaps_seen := 0
	var ones := 0
	for offset in [0, 3, 9]:
		var swapper := SwappingCheck.new()
		_start([swapper])
		free_delay_ms = 120
		mode.run_all()
		for _frame in 600:
			if swapper.started:
				break
			await tree.process_frame
		check(swapper.started, "offset %d: the check began" % offset)
		for _frame in offset:
			await tree.process_frame
		var started := Time.get_ticks_msec()
		await mode.shutdown()
		check(Time.get_ticks_msec() - started < 3000, "offset %d: shutdown fits the mode's 3 s" % offset)
		await tree.process_frame
		await tree.process_frame
		var sum := FakeBle.Manager.live_count + FakeManager.live_count
		# A stop between a swap's free and its make leaves no manager at all: that is correct, since
		# the abandoned swap never makes the new one. Otherwise the one left is the mode's.
		check(sum <= 1, "offset %d: at most one manager is live (%d)" % [offset, sum])
		check((sum == 1) == is_instance_valid(mode.manager), "offset %d: mode.manager names the live manager, if any (live %d)" % [offset, sum])
		if sum == 1:
			ones += 1
			check(mode.manager == mode.ctx.manager, "offset %d: it is the session's manager" % offset)
		var made_then := made
		for _frame in 20:
			await tree.process_frame
		check(made == made_then, "offset %d: no manager was made after shutdown (%d -> %d)" % [offset, made_then, made])
		swaps_seen += swapper.swaps
		await _finish()
	check(ones >= 1, "at least one stop left the one live manager (%d of 3)" % ones)
	check(swaps_seen >= 1, "the offsets reached at least one finished swap (%d)" % swaps_seen)
	return true

func test_shutdown_when_idle_and_when_never_run() -> bool:
	_start([FakeCheck.new("A1")])
	await mode.shutdown()
	check(mode.manager == null and FakeBle.Manager.live_count == 0, "a mode that never ran has no manager")
	await mode.run_all()
	await mode.shutdown()
	check(is_instance_valid(mode.manager) and FakeBle.Manager.live_count == 1, "after a run the one manager is the mode's")
	await _finish()
	return true

func test_manual_checks_write_through_the_results_writer() -> bool:
	_start([])
	var manual = mode.manual
	check(manual.record("M01", true, "denied cleanly"), "M01 recorded")
	check(manual.record("M02", false, "no recovery"), "M02 recorded")
	check(manual.record("M04", null, "ID survived a relaunch"), "M04 recorded as an observation")
	Engine.print_error_messages = false # The error about the unknown check is expected here.
	check(not manual.record("M09", true, ""), "an unknown check is refused")
	Engine.print_error_messages = true
	var lines := _lines()
	check(lines.size() == 3, "three lines (%d)" % lines.size())
	check(lines[0].check == "M01" and lines[0].pass == true and lines[0].run == 1 and lines[0].detail.note == "denied cleanly", "M01: %s" % [lines[0]])
	check(lines[1].check == "M02" and lines[1].pass == false, "M02: %s" % [lines[1]])
	check(lines[2].check == "M04" and lines[2].has("pass") and lines[2].pass == null and lines[2].detail.note == "ID survived a relaunch", "M04: %s" % [lines[2]])
	check(lines[0].keys().size() == 15 and lines[0].has("addon") and lines[0].has("ts") and lines[0].has("peripheral"), "a manual line has the shared keys")
	var sessions := lines.map(func(line: Dictionary): return line.detail.get("session", ""))
	check(sessions.all(func(session) -> bool: return session is String and not session.is_empty())
		and sessions[0] != sessions[1] and sessions[1] != sessions[2] and sessions[0] != sessions[2],
		"each recorded line is a session of its own (R-P3-47): %s" % [sessions])
	await _finish()
	return true

func test_manual_rows_take_pass_fail_and_note() -> bool:
	_start([])
	var manual = mode.manual
	manual._on_record_pressed("M01")
	check(manual.status_text("M01").begins_with("Choose Pass or Fail"), "no choice, no line: %s" % manual.status_text("M01"))
	check(_lines().is_empty(), "nothing was written")
	manual._fail_buttons["M01"].button_pressed = true
	manual._notes["M01"].text = "crashed"
	manual._on_record_pressed("M01")
	manual._on_record_pressed("M04")
	var lines := _lines()
	check(lines.size() == 2 and lines[0].pass == false and lines[0].detail.note == "crashed", "M01 failed with its note: %s" % [lines])
	check(lines[1].check == "M04" and lines[1].pass == null, "M04 needs no choice and records null: %s" % [lines[1]])
	check(not manual._pass_buttons.has("M04"), "M04 has no Pass or Fail")
	check(manual.status_text("M04").begins_with("Recorded observation"), "status: %s" % manual.status_text("M04"))
	check(manual.get_child(3).find_children("*", "Label", true, false).any(func(label: Label) -> bool: return label.text.contains("not pass/fail")),
		"the M04 row says it is an observation, not pass/fail")
	await _finish()
	return true

func _start(listed: Array) -> void:
	check(FakeBle.Manager.live_count == 0, "a FakeBle manager from an earlier test is still alive (live: %d)" % FakeBle.Manager.live_count)
	DirAccess.make_dir_recursive_absolute(FOLDER)
	_remove(RESULTS)
	made = 0
	free_delay_ms = 0
	live_samples = []
	clock = VirtualClock.new()
	clock.time_scale = TIME_SCALE
	peripherals = [FakeBle.Peripheral.new(ProfileGen.NAME, ADDRESS, clock)]
	mode = ChecksMode.new(_make_manager, clock, listed)
	mode.results_path = RESULTS
	mode.settings_path = FOLDER + "/settings.cfg"
	_on_frame = func(): live_samples.append(FakeBle.Manager.live_count + FakeManager.live_count)
	_on_node = func(_node: Node): live_samples.append(FakeBle.Manager.live_count + FakeManager.live_count)
	tree.process_frame.connect(_on_frame)
	tree.node_added.connect(_on_node)
	tree.root.add_child(mode)

func _make_manager() -> Node:
	made += 1
	var fake := FakeBle.Manager.new(clock, peripherals)
	fake.free_delay_ms = free_delay_ms
	return fake

## Frees the mode as the shell does and checks that no manager outlived it, or had company.
func _finish() -> void:
	mode.queue_free()
	for _frame in 60:
		if FakeBle.Manager.live_count == 0 and not is_instance_valid(mode):
			break
		await tree.process_frame
	tree.process_frame.disconnect(_on_frame)
	tree.node_added.disconnect(_on_node)
	_on_frame = Callable()
	_on_node = Callable()
	check(live_samples.is_empty() or live_samples.max() <= 1, "managers alive at once (FakeManager + FakeBle), at most: %s" % [live_samples.max() if not live_samples.is_empty() else 0])
	check(FakeBle.Manager.live_count == 0, "a FakeBle manager outlived the mode (live: %d)" % FakeBle.Manager.live_count)
	_remove(RESULTS)

func _lines() -> Array:
	var parsed := []
	if FileAccess.file_exists(RESULTS):
		for text in FileAccess.get_file_as_string(RESULTS).split("\n", false):
			parsed.append(JSON.parse_string(text))
	return parsed

func _remove(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)
