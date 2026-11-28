class_name ChecksMode
extends "res://app/app_mode.gd"
## The Checks tab (spec 7.6): runs the acceptance checks against the Pico W peripheral from the UI,
## the way CheckCli does from the command line. The mode owns the session: one CheckContext (so
## one BLE manager at a time, R-P3-7), one CheckRunner and a real-time VirtualClock. It builds no
## manager itself; the context makes it from `manager_factory` when a run first needs one.
##
## The UI holds no manager, client or device across a run. It reads the session's plain data
## (ctx.peripheral, ctx.peripheral_info) and the runner's tally, and ChecksMode.shutdown() is the
## one place that touches ctx.manager, after cancel() and an is_instance_valid() check.
## Stop is always reachable: it sits in the header, outside the scrolling body.

const _ChecksMode = preload("res://app/checks_mode.gd")
const AcceptanceCheck = preload("res://checks/acceptance_check.gd")
const CheckContext = preload("res://checks/check_context.gd")
const CheckRegistry = preload("res://checks/check_registry.gd")
const CheckResult = preload("res://checks/check_result.gd")
const CheckRunner = preload("res://checks/check_runner.gd")
const GdbleLoader = preload("res://checks/gdble_loader.gd")
const KnownFailing = preload("res://checks/known_failing.gd")
const ManualChecks = preload("res://app/manual_checks.gd")
const ResultsWriter = preload("res://checks/results_writer.gd")
const Settings = preload("res://app/settings.gd")
const VirtualClock = preload("res://checks/virtual_clock.gd")

## How often the status and activity lines refresh while a run is going, in seconds. A process
## tick counts it, so no timer is made per refresh.
const REFRESH_S := 0.25
## The longest a repeat's preparation (reset, reconnect) can take when the peripheral is gone, in
## seconds (R-P3-33); the activity line tells the user so.
const PREPARE_MAX_S := 45
## The detail keys worth showing for the selected row (spec 7.5, R-P3-30, FW-7, FW-8).
const DETAIL_KEYS: Array[String] = ["cycles_passed", "slowest_cycle_ms", "violations", "streams", "connect",
	"reconnects_without_sighting", "reconnects_without_sighting_by_address", "cleanup", "notification_failures"]
const PLACEHOLDER := "-"

## One run finished: its summary and the exit code CheckCli would give.
signal run_finished(summary: Dictionary, exit_code: int)

## func() -> Node: a new BLE manager. By default one of GDBLE's BluetoothManager, through
## GdbleLoader (R-P3-24); tests inject a fake and never make a real one.
var manager_factory: Callable
## The session's clock: real time. Tests give it a time scale.
var clock: VirtualClock
## The checks listed, in run order. CheckRegistry.all() by default; tests inject their own.
var checks: Array = []
## Where the next run's results go, or "" for ResultsWriter.default_path() with the platform label.
var results_path := ""
## Where the settings are kept.
var settings_path := Settings.PATH
## The ids left out of the verdict, and why (KnownFailing.entries()).
var known_failing := {}

var ctx: CheckContext
var runner: CheckRunner
var manual: ManualChecks
var status_line: Label
var activity_line: Label
var verdict_line: Label
var detail_line: Label
var repeat_box: SpinBox
var check_list: ItemList
var run_all_button: Button
var run_selected_button: Button
var stop_button: Button

var _running := false
var _stopped := false
var _row_of := {}
## The runner's tally per check id, as of its last result or the end of the last run.
var _final := {}
## The last result's {passed, skipped, error_code, detail} per check id, for the detail line.
var _last := {}
## The ids in run order, how many results each has had, and how many it is due.
var _plan: Array[String] = []
var _by_id := {}
var _results_in := {}
var _due := {}
var _started_ms := 0
var _last_result_ms := 0
var _since_refresh := 0.0

func _init(factory := Callable(), session_clock: VirtualClock = null, listed_checks: Array = []) -> void:
	manager_factory = factory if factory.is_valid() else _ChecksMode.native_manager_factory()
	clock = session_clock if session_clock != null else VirtualClock.new()
	checks = listed_checks

## A factory of GDBLE BluetoothManagers, or of nothing when the extension can't be loaded.
static func native_manager_factory() -> Callable:
	return func() -> Node:
		if not GdbleLoader.ensure_loaded():
			return null
		return ClassDB.instantiate(&"BluetoothManager")

func _ready() -> void:
	if checks.is_empty():
		checks = CheckRegistry.all()
	known_failing = KnownFailing.entries()
	ctx = CheckContext.new()
	ctx.clock = clock
	ctx.manager_factory = manager_factory
	ctx.host = self
	runner = CheckRunner.new()
	add_child(runner)
	runner.progress.connect(_on_progress)
	runner.step_changed.connect(func(_kind: String, _check_id: String) -> void:
		if _running:
			activity_line.text = activity_text())
	_build_ui()
	_show_status()
	set_process(false)

func _process(delta: float) -> void:
	_since_refresh += delta
	if _since_refresh >= REFRESH_S:
		_since_refresh = 0.0
		_show_status()
		activity_line.text = activity_text()

func is_running() -> bool:
	return _running

## Runs every listed check.
func run_all() -> Dictionary:
	return await run_checks(checks)

## Runs the selected rows.
func run_selected() -> Dictionary:
	var chosen: Array = []
	for index in check_list.get_selected_items():
		chosen.append(checks[index])
	if chosen.is_empty():
		activity_line.text = "Select at least one check."
		return {}
	return await run_checks(chosen)

## Runs `selected` (AcceptanceChecks) and returns the runner's summary, or {} when a run is going
## or nothing was selected. T20 always runs last; the repeat box replaces the default count only.
func run_checks(selected: Array) -> Dictionary:
	if _running or selected.is_empty():
		return {}
	_running = true
	_stopped = false
	verdict_line.text = ""
	var meta := ResultsWriter.build_meta(ctx.peripheral_info if not ctx.peripheral_info.is_empty() else {"name": ctx.name})
	var writer := _new_writer(meta)
	var repeat := int(repeat_box.value)
	_begin_plan(selected, repeat)
	_set_busy(true)
	activity_line.text = activity_text()
	var summary: Dictionary = await runner.run(selected, repeat, ctx, writer)
	_running = false
	for check_id in summary:
		_final[check_id] = summary[check_id]
		_refresh_row(check_id)
	_set_busy(false)
	_show_status()
	var code := CheckRunner.exit_code(summary, PackedStringArray(known_failing.keys()))
	# Results that couldn't be written fail the run, as CheckCli's exit code does: the evidence is gone.
	var unwritten := ""
	if writer.failed > 0:
		code = 1
		unwritten = " %d results lines were not written: %s" % [writer.failed, writer.last_error]
	if _stopped:
		verdict_line.text = "Stopped. Results so far are in %s.%s" % [writer.path.get_file(), unwritten]
		activity_line.text = "Stopped."
	else:
		verdict_line.text = "Verdict: %s (exit code %d). Results: %s.%s" % ["PASS" if code == 0 else "FAIL", code, writer.path.get_file(), unwritten]
		activity_line.text = "Finished."
	run_finished.emit(summary, code)
	return summary

## Stops a run at once; a no-op when none is going.
func stop() -> void:
	if _running:
		_stopped = true
		runner.cancel()
		activity_line.text = "Stopping ..."

## The text of row `index`: id, title, passes/runs, last error (and a known-failing mark).
func row_text(check: AcceptanceCheck) -> String:
	var entry: Dictionary = _entry(check.id)
	var text := "%s %s %s %s %d/%d %s %s" % [check.id, "·", check.title, "·", entry.passes, entry.runs,
		"·", entry.last_error if not entry.last_error.is_empty() else PLACEHOLDER]
	if known_failing.has(check.id):
		text += " · known-failing"
	return text

## The peripheral line: name, address, firmware revision. Plain session data only.
func status_text() -> String:
	var info: Dictionary = ctx.peripheral_info
	var found: Dictionary = ctx.peripheral
	var fw = info.get("fw")
	return "Peripheral: %s · %s · firmware %s" % [info.get("name", ctx.name),
		found.get("address", PLACEHOLDER), fw if fw != null else PLACEHOLDER]

## Which check is running and for how long, so a long run does not look hung (T21 runs up to
## 1200 s without a result; T19 has three runs of up to 120 s).
func activity_text() -> String:
	if not _running:
		return ""
	var current := _current_id()
	var total_s := int((clock.now_ms() - _started_ms) / 1000.0)
	if current.is_empty():
		return "Working for %d s." % total_s
	var waiting_s := int((clock.now_ms() - _last_result_ms) / 1000.0)
	var number: int = _results_in.get(current, 0) + 1
	if ctx.peripheral.is_empty() and _by_id[current].requires.has("peripheral"):
		return "Finding the peripheral, then running %s. %d s so far. A reset or reconnect can take up to %d s; Stop is always available." % [
			current, total_s, PREPARE_MAX_S]
	if runner.step_kind == CheckRunner.STEP_PREPARATION:
		return "Preparing %s for run %d of %d: resetting and reconnecting the peripheral, %d s since the last result (up to %d s). Stop is always available." % [
			current, number, _due.get(current, 1), waiting_s, PREPARE_MAX_S]
	return "Running %s, run %d of %d: %d s since the last result, %d s in all. A reset or reconnect can take up to %d s." % [
		current, number, _due.get(current, 1), waiting_s, total_s, PREPARE_MAX_S]

## The detail line of the row `check_id`: its last result's notable detail keys.
func detail_text(check_id: String) -> String:
	if not _last.has(check_id):
		return "%s: no result yet." % check_id
	var last: Dictionary = _last[check_id]
	var parts := PackedStringArray()
	parts.append("last run: %s" % ("skipped " + last.error_code if last.skipped else ("pass" if last.passed == true else "fail " + last.error_code)))
	for key in DETAIL_KEYS:
		if last.detail.has(key):
			parts.append("%s = %s" % [key, JSON.stringify(last.detail[key])])
	return "%s: %s" % [check_id, "; ".join(parts)]

## Cancels a run in flight, then hands the session's one manager to AppMode.shutdown() (R-P3-7).
## cancel() is synchronous; `manager` is set only while ctx.manager is alive (M3-6).
func shutdown(timeout_s: float = 3.0) -> void:
	if is_instance_valid(runner):
		runner.cancel()
	var session_manager = ctx.manager if ctx != null else null
	if is_instance_valid(session_manager):
		manager = session_manager
	await super.shutdown(timeout_s)

func _build_ui() -> void:
	var layout := VBoxContainer.new()
	layout.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layout.add_theme_constant_override("separation", 6)
	add_child(layout)
	status_line = Label.new()
	status_line.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	layout.add_child(status_line)
	var controls := HBoxContainer.new()
	layout.add_child(controls)
	var repeat_label := Label.new()
	repeat_label.text = "Repeat"
	controls.add_child(repeat_label)
	repeat_box = SpinBox.new()
	repeat_box.min_value = 1
	repeat_box.max_value = 50
	repeat_box.step = 1
	repeat_box.value = 10
	controls.add_child(repeat_box)
	run_all_button = _button("Run all", run_all, controls)
	run_selected_button = _button("Run selected", run_selected, controls)
	stop_button = _button("Stop", stop, controls)
	activity_line = Label.new()
	activity_line.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	layout.add_child(activity_line)
	verdict_line = Label.new()
	verdict_line.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	layout.add_child(verdict_line)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	layout.add_child(scroll)
	var body := VBoxContainer.new()
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 10)
	scroll.add_child(body)
	check_list = ItemList.new()
	check_list.select_mode = ItemList.SELECT_MULTI
	check_list.custom_minimum_size.y = 380
	check_list.item_selected.connect(_on_row_picked)
	check_list.multi_selected.connect(func(index: int, _selected: bool) -> void: _on_row_picked(index))
	body.add_child(check_list)
	for check in checks:
		_row_of[check.id] = check_list.add_item(row_text(check))
	detail_line = Label.new()
	detail_line.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.add_child(detail_line)
	var heading := Label.new()
	heading.text = "Manual checks"
	body.add_child(heading)
	manual = ManualChecks.new()
	manual.writer_provider = func() -> ResultsWriter:
		return _new_writer(ResultsWriter.build_meta(ctx.peripheral_info if not ctx.peripheral_info.is_empty() else {"name": ctx.name}))
	body.add_child(manual)

func _button(text: String, handler: Callable, parent: Control) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size = Vector2(96, 44)
	button.pressed.connect(handler)
	parent.add_child(button)
	return button

func _new_writer(meta: Dictionary) -> ResultsWriter:
	var path := results_path
	if path.is_empty():
		path = ResultsWriter.default_path(meta, Settings.platform_label(settings_path))
	return ResultsWriter.new(path, meta)

func _set_busy(busy: bool) -> void:
	run_all_button.disabled = busy
	run_selected_button.disabled = busy
	set_process(busy)
	_since_refresh = 0.0
	if busy:
		_started_ms = clock.now_ms()
		_last_result_ms = _started_ms

func _show_status() -> void:
	status_line.text = status_text()

## The tally of `check_id`, or zeros before its first result.
func _entry(check_id: String) -> Dictionary:
	return _final.get(check_id, {"passes": 0, "runs": 0, "skipped": 0, "last_error": ""})

func _begin_plan(selected: Array, repeat: int) -> void:
	var ordered := selected.filter(func(check) -> bool: return check.id != CheckRunner.LAST)
	ordered.append_array(selected.filter(func(check) -> bool: return check.id == CheckRunner.LAST))
	_plan.clear()
	_by_id.clear()
	_results_in.clear()
	_due.clear()
	for check in ordered:
		_plan.append(check.id)
		_by_id[check.id] = check
		_results_in[check.id] = 0
		_due[check.id] = repeat if check.repeat == AcceptanceCheck.DEFAULT_REPEAT else check.repeat
		_final[check.id] = {"passes": 0, "runs": 0, "skipped": 0, "last_error": ""}
		_last.erase(check.id)
		_refresh_row(check.id)

func _on_progress(check_id: String, _run: int, result: CheckResult) -> void:
	_results_in[check_id] = _results_in.get(check_id, 0) + 1
	# A check whose requirement is missing is recorded once and has no more repeats.
	if result.skipped and result.detail.has("requires"):
		_results_in[check_id] = _due.get(check_id, 1)
	_last[check_id] = {"passed": result.passed, "skipped": result.skipped, "error_code": result.error_code,
		"detail": result.detail.duplicate(true)}
	_last_result_ms = clock.now_ms()
	var tally: Dictionary = runner.snapshot()
	for each in tally:
		_final[each] = tally[each]
	_refresh_row(check_id)
	_show_status()
	if check_list.get_selected_items().has(_row_of.get(check_id, -1)):
		detail_line.text = detail_text(check_id)

func _refresh_row(check_id: String) -> void:
	if not _row_of.has(check_id):
		return
	for check in checks:
		if check.id == check_id:
			check_list.set_item_text(_row_of[check_id], row_text(check))
			return

func _on_row_picked(index: int) -> void:
	if index >= 0 and index < checks.size():
		detail_line.text = detail_text(checks[index].id)

## The first planned check that is not done, or "".
func _current_id() -> String:
	for check_id in _plan:
		if _results_in.get(check_id, 0) < _due.get(check_id, 1):
			return check_id
	return ""
