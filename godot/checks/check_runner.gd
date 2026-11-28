class_name CheckRunner
extends Node
## Runs checks against the session's peripheral and records every repeat (spec 7.4–7.6, plan
## Task 3). Add it to the tree, then await run(). A run:
## 1. Discovers, once per session, when a selected check needs the peripheral: scan_until finds
##    ctx.name within DISCOVERY_TIMEOUT_S, then the peripheral's Device Information revisions are
##    read once (ctx.peripheral_info, which the writer also gets). When a check needs the second
##    peripheral, ctx.name2 is found the same way.
## 2. Runs each check in order, T20 last. A check with a missing requirement is recorded once as
##    skipped: PERIPHERAL_NOT_FOUND for the peripheral, SKIPPED_REQUIREMENT for the second
##    peripheral or a manual check.
## 3. Prepares each repeat of a check that needs the peripheral, except T00, T01 and T20, with
##    ctx.reset_peripheral(): it first ends every subscription the session's client still holds
##    (ctx.drop_subscriptions(), R-P3-20), since the peripheral's reset keeps a link's CCCs, so no
##    subscription a repeat made outlives it. A check that starts disconnected is then
##    disconnected, and gets ADVERTISING_RESUME_S, since the Pico W advertises only while
##    unconnected. A preparation that fails is the repeat's result. When a leftover wouldn't
##    unsubscribe and the preparation disconnected its device instead, that repeat's result says
##    so in detail.cleanup (FW-7): the line of the repeat after the one that left the
##    subscription, which may be the next check's first.
## 4. Races each repeat against check.timeout_s on the session clock. A timeout records
##    fail(HARNESS_TIMEOUT), freezes and frees the session's client, then replaces the manager: the
##    old one is freed, and gone, before manager_factory makes the new one (R-P3-7).
## The repeat override replaces only the default repeat count (AcceptanceCheck.DEFAULT_REPEAT).
## Each run() is one invocation: its lines carry a detail.session of their own (the writer's
## new_session(), R-P3-47), so the pass bar is judged per invocation, as R-P3-15 sets it, in the
## summaries of results files too. T20 judges what arrives during the invocation alone: run()
## starts the session context's audit afresh (CheckContext.begin_run(), R3, R-P3-56).
##
## Abandoned work (R-P3-17). Every step (discovery, a preparation, a repeat, a replacement) has a
## generation and a context of its own (CheckContext.for_step()). A timeout or cancel() retires that
## context and freezes the session's client, so the abandoned coroutine never acts or records again,
## and the writer refuses a stale generation too. run() only ever waits for this node's own signal,
## so cancel() returns at once and run() returns on the next idle frame.

signal progress(check_id: String, run: int, result: CheckResult)
signal finished(summary: Dictionary)
## A new step began: its kind (STEP_*) and the id of the check it serves ("" for discovery).
signal step_changed(kind: String, check_id: String)
## The step in flight ended, or cancel() was called.
signal _woke

const AcceptanceCheck = preload("res://checks/acceptance_check.gd")
const CheckContext = preload("res://checks/check_context.gd")
const CheckResult = preload("res://checks/check_result.gd")
const ResultsWriter = preload("res://checks/results_writer.gd")

## Discovery's scan window, per peripheral.
const DISCOVERY_TIMEOUT_S := 15.0
## The wait after disconnecting a check that starts disconnected, so the peripheral advertises.
const ADVERTISING_RESUME_S := 1.0
## Checks whose repeats start without a reset.
const NO_RESET: Array[String] = ["T00", "T01", "T20"]
## The check that runs after every other.
const LAST := "T20"
## The kinds of step a UI can tell apart (step_kind): finding the peripheral, a repeat's
## preparation (reset, reconnect), the repeat itself, and replacing a timed-out manager.
const STEP_DISCOVERY := "discovery"
const STEP_PREPARATION := "preparation"
const STEP_RUN := "run"
const STEP_REPLACEMENT := "replacement"
const DIS_FIRMWARE := "dis/firmware_revision"
const DIS_BOARD := "dis/model_number"

## The kind of the step in flight and the check it serves, or "" between steps and outside a run.
## For display only; the run's semantics don't read them.
var step_kind := ""
var step_check := ""
var _running := false
var _cancelled := false
var _generation := 0
## The step in flight: {generation, done, value, timed_out, deadline_ms}.
var _step := {}
var _step_context: CheckContext
var _session: CheckContext
var _writer: ResultsWriter
var _summary := {}
## Why discovery found no peripheral, or no second one: {peripheral, second} error dictionaries.
var _discovery_errors := {}
## Discovery's reconnects without a reported sighting, by address, until the first result of a
## check that needs a peripheral carries them (FW-8).
var _discovery_reconnects := {}

## Runs `checks` (AcceptanceChecks) and returns {check_id: {passes, runs, skipped, last_error}}.
## `runs` counts every result but a SKIPPED_REQUIREMENT skip, and `skipped` every skip (R-P3-15).
## A repeat_override above 0 replaces the default repeat count. `writer` may be null.
func run(checks: Array, repeat_override: int, ctx: CheckContext, writer: ResultsWriter) -> Dictionary:
	if _running or not is_inside_tree():
		push_error("CheckRunner.run() needs the runner in the tree, and no run in progress")
		return {}
	_running = true
	_cancelled = false
	_session = ctx
	# T20 judges only what arrives during this run (R3, R-P3-56): the Checks tab's context
	# outlives its runs.
	ctx.begin_run()
	_writer = writer
	if _writer != null:
		_writer.session = ResultsWriter.new_session()
	_discovery_errors = {}
	if ctx.host == null:
		ctx.host = self
	var ordered := _in_run_order(checks)
	_summary = {}
	for check in ordered:
		_summary[check.id] = {"passes": 0, "runs": 0, "skipped": 0, "last_error": ""}
	var before_discovery := _reconnect_counts()
	await _discover(ordered)
	_discovery_reconnects = _reconnects_since(before_discovery)
	for check in ordered:
		if _cancelled:
			break
		await _run_check(check, repeat_override)
	if _writer != null:
		_writer.generation = -1
	_running = false
	step_kind = ""
	step_check = ""
	var summary := _summary.duplicate(true)
	finished.emit(summary)
	return summary

## Stops the run: the step in flight is abandoned at once, nothing more is recorded, and run()
## returns its summary on the next idle frame. The session's client is frozen and freed; its manager
## stays, for its owner to tear down (AppMode.shutdown()) or a later run to replace.
func cancel() -> void:
	if not _running or _cancelled:
		return
	_cancelled = true
	_abandon()
	_wake.call_deferred()

func is_running() -> bool:
	return _running

## The tally so far, in run()'s return shape: {check_id: {passes, runs, skipped, last_error}}. A UI
## reads it from its progress handler, since the runner counts each result before it emits it.
func snapshot() -> Dictionary:
	return _summary.duplicate(true)

## Whether a summary entry met the pass bar (R-P3-15): passes * 10 >= runs * 9, so 9/10 at the
## default repeat count, 1/1 for one run and 3/3 for three. An entry without runs did not.
static func meets_bar(entry: Dictionary) -> bool:
	var runs: int = entry.get("runs", 0)
	var passes: int = entry.get("passes", 0)
	return runs > 0 and passes * 10 >= runs * 9

## A run's exit code (Global Constraints, R-P3-15): 0 only when every check that ran met the pass
## bar. A check whose only results are SKIPPED_REQUIREMENT skips did not run, and ids in
## `known_failing` (spec 7.8) are not counted. A check with no result at all, as after cancel(),
## fails the run.
static func exit_code(summary: Dictionary, known_failing := PackedStringArray()) -> int:
	for check_id in summary:
		if known_failing.has(check_id):
			continue
		var entry: Dictionary = summary[check_id]
		if entry.get("runs", 0) == 0:
			if entry.get("skipped", 0) == 0:
				return 1
		elif not meets_bar(entry):
			return 1
	return 0

## `checks` in their order, with T20 after every other.
func _in_run_order(checks: Array) -> Array:
	var ordered := checks.filter(func(check) -> bool: return check.id != LAST)
	ordered.append_array(checks.filter(func(check) -> bool: return check.id == LAST))
	return ordered

func _discover(ordered: Array) -> void:
	var wants_second := ordered.any(func(check) -> bool: return check.requires.has("second_peripheral"))
	if not wants_second and not ordered.any(func(check) -> bool: return check.requires.has("peripheral")):
		return
	var outcome := await _in_step(_find_peripherals.bind(wants_second), 0.0, STEP_DISCOVERY, "")
	if _cancelled or not (outcome.value is Dictionary):
		return
	var found: Dictionary = outcome.value
	_session.peripheral = found.peripheral
	_session.second = found.second
	_session.peripheral_info = found.info
	_discovery_errors = {"peripheral": found.peripheral_error, "second": found.second_error}
	if _writer != null and not found.info.is_empty():
		_writer.set_peripheral(found.info)

## Discovery's step: finds the peripheral, and the second one when wanted, unless the session
## already knows them, and reads the peripheral's Device Information once.
func _find_peripherals(step: CheckContext, want_second: bool) -> Dictionary:
	var found := {"peripheral": step.peripheral, "second": step.second, "info": step.peripheral_info,
		"peripheral_error": {}, "second_error": {}}
	if found.peripheral.is_empty():
		var sighting := await _sight(step, step.name)
		if not sighting.ok:
			found.peripheral_error = sighting.error
			return found
		found.peripheral = sighting.value
		step.peripheral = sighting.value
	if found.info.is_empty():
		found.info = await _read_info(step)
	if want_second and found.second.is_empty():
		var other := await _sight(step, step.name2)
		if other.ok:
			found.second = other.value
		else:
			found.second_error = other.error
	return found

## ensure_client(), then scan_until a sighting named `wanted`, within DISCOVERY_TIMEOUT_S.
func _sight(step: CheckContext, wanted: String) -> Dictionary:
	var init := await step.ensure_client()
	if not init.ok:
		return init
	return await step.client.scan_until(func(info: Dictionary) -> bool: return info.get("name") == wanted, DISCOVERY_TIMEOUT_S)

## {name, fw, board}, with null for a revision that couldn't be read.
func _read_info(step: CheckContext) -> Dictionary:
	var info := {"name": step.name, "fw": null, "board": null}
	var linked := await step.ensure_connected()
	if linked.ok:
		info.fw = await _read_text(step, DIS_FIRMWARE)
		info.board = await _read_text(step, DIS_BOARD)
	return info

## The UTF-8 text of characteristic `key`, or null.
func _read_text(step: CheckContext, key: String):
	var target := step.uuids(key)
	var read: Dictionary = await step.client.read(step.device, target[0], target[1])
	if read.ok and read.value is PackedByteArray:
		return read.value.get_string_from_utf8()
	return null

func _run_check(check: AcceptanceCheck, repeat_override: int) -> void:
	var gap := _missing_requirement(check)
	if not gap.is_empty():
		_record(check, 1, _noted(check, CheckResult.skip(gap.code, gap.detail), _reconnect_counts()), 0)
		return
	var repeats := check.repeat
	if repeat_override > 0 and check.repeat == AcceptanceCheck.DEFAULT_REPEAT:
		repeats = repeat_override
	for run_number in range(1, maxi(repeats, 1) + 1):
		if _cancelled:
			return
		var counted := _reconnect_counts()
		var cleanup := []
		if check.requires.has("peripheral") and not NO_RESET.has(check.id):
			var prepared := await _in_step(_prepare.bind(check), 0.0, STEP_PREPARATION, check.id)
			if _cancelled:
				return
			var preparation: Dictionary = prepared.value if prepared.value is Dictionary else {}
			cleanup = preparation.get("cleanup", [])
			if not preparation.get("ok", false):
				var error: Dictionary = preparation.get("error", {})
				var code: String = error.get("code", CheckResult.HARNESS_ERROR)
				var unprepared := CheckResult.fail(code, {"stage": "prepare", "error": error})
				_record(check, run_number, _noted(check, unprepared, counted, cleanup), 0)
				continue
		var started := _session.clock.now_ms()
		var outcome := await _in_step(Callable(check, &"run"), check.timeout_s, STEP_RUN, check.id)
		if _cancelled:
			return
		var elapsed := _session.clock.now_ms() - started
		if outcome.timed_out:
			var timed_out := CheckResult.fail(CheckResult.HARNESS_TIMEOUT, {"timeout_s": check.timeout_s})
			_record(check, run_number, _noted(check, timed_out, counted, cleanup), elapsed)
			await _in_step(_replace_manager, 0.0, STEP_REPLACEMENT, check.id)
		else:
			_record(check, run_number, _noted(check, _as_result(outcome.value), counted, cleanup), elapsed)

## Each client ledger the session can see now (the retired, abandoned and session clients'), with
## its reconnects without a reported sighting by address (R-P3-30): {ledger: {address: count}}.
func _reconnect_counts() -> Dictionary:
	var ledgers: Array = _session.retired_ledgers + _session.abandoned_ledgers
	if is_instance_valid(_session.client):
		ledgers.append(_session.client.ledger)
	var counts := {}
	for ledger in ledgers:
		counts[ledger] = ledger.reconnects_by_address.duplicate()
	return counts

## The reconnects without a reported sighting made since `before` (_reconnect_counts()), by
## address, summed over every client: those the session can see now, and any `before` saw that it
## no longer does. Only clients the runner can see write to a ledger (a frozen client's calls never
## return, R-P3-17).
func _reconnects_since(before: Dictionary) -> Dictionary:
	var now := _reconnect_counts()
	for ledger in before:
		if not now.has(ledger):
			now[ledger] = ledger.reconnects_by_address.duplicate()
	var made := {}
	for ledger in now:
		for address in now[ledger]:
			var since: int = now[ledger][address] - before.get(ledger, {}).get(address, 0)
			if since > 0:
				made[address] = made.get(address, 0) + since
	return made

## `result`, with what the harness did around the repeat in detail:
## - reconnects_without_sighting, and reconnects_without_sighting_by_address, when the repeat
##   whose counts were `before` (_reconnect_counts(), taken ahead of its preparation) made any: the
##   run's and its preparation's, over every client they used. Discovery's are added to the first
##   result of a check that needs a peripheral (FW-8).
## - cleanup: the preparation's notes of a leftover subscription that wouldn't end (FW-7).
func _noted(check: AcceptanceCheck, result: CheckResult, before: Dictionary, cleanup := []) -> CheckResult:
	var made := _reconnects_since(before)
	if not _discovery_reconnects.is_empty() and (check.requires.has("peripheral") or check.requires.has("second_peripheral")):
		for address in _discovery_reconnects:
			made[address] = made.get(address, 0) + _discovery_reconnects[address]
		_discovery_reconnects = {}
	if not made.is_empty():
		var total := 0
		for address in made:
			total += made[address]
		result.detail["reconnects_without_sighting"] = total
		result.detail["reconnects_without_sighting_by_address"] = made
	if not cleanup.is_empty():
		result.detail["cleanup"] = cleanup
	return result

## {} when `check` can run, else {code, detail} of its skip.
func _missing_requirement(check: AcceptanceCheck) -> Dictionary:
	if check.requires.has("peripheral") and _session.peripheral.is_empty():
		return {"code": CheckResult.PERIPHERAL_NOT_FOUND,
			"detail": {"requires": "peripheral", "name": _session.name, "error": _discovery_errors.get("peripheral", {})}}
	if check.requires.has("second_peripheral") and _session.second.is_empty():
		return {"code": CheckResult.SKIPPED_REQUIREMENT,
			"detail": {"requires": "second_peripheral", "name": _session.name2, "error": _discovery_errors.get("second", {})}}
	if check.requires.has("manual"):
		return {"code": CheckResult.SKIPPED_REQUIREMENT, "detail": {"requires": "manual"}}
	return {}

## A repeat's preparation: reset the peripheral, then, for a check that starts disconnected,
## disconnect and give the peripheral ADVERTISING_RESUME_S to advertise again. The reset's
## `cleanup` notes stay on what it returns.
func _prepare(step: CheckContext, check: AcceptanceCheck) -> Dictionary:
	var reset := await step.reset_peripheral()
	if not reset.ok or check.start_state != &"disconnected":
		return reset
	var dropped: Dictionary = await step.client.disconnect_device(step.device)
	if dropped.ok:
		await step.clock.sleep(ADVERTISING_RESUME_S)
	if reset.has("cleanup"):
		dropped["cleanup"] = reset.cleanup
	return dropped

## After a timeout the session's client is already frozen and freed. ensure_client() frees the
## manager it leaves, waits until it is gone, then makes and initializes a fresh one (R-P3-7).
func _replace_manager(step: CheckContext) -> Dictionary:
	return await step.ensure_client()

## Runs work(step) as the current step, on a context of its own, and waits until it returns, its
## timeout passes on the session clock, or cancel() is called. Returns the step's state:
## {generation, done, value, timed_out, deadline_ms}.
func _in_step(work: Callable, timeout_s := 0.0, kind := "", check_id := "") -> Dictionary:
	step_kind = kind
	step_check = check_id
	step_changed.emit(kind, check_id)
	_generation += 1
	var generation := _generation
	var scope := CheckContext.Scope.new()
	add_child(scope)
	var step := _session.for_step(scope)
	_step_context = step
	if _writer != null:
		_writer.generation = generation
	_step = {"generation": generation, "done": false, "value": null, "timed_out": false,
		"deadline_ms": _session.clock.now_ms() + ceili(maxf(timeout_s, 0.0) * 1000.0)}
	if timeout_s > 0.0:
		_arm(generation)
	_drive(work, step, generation)
	while not _step.done and not _cancelled:
		await _woke
	var outcome := _step
	step.retire()
	if _step_context == step:
		_step_context = null
	return outcome

## Calls the step's work without the run waiting on it directly, so work that never returns holds
## nothing up: the run waits for _woke only.
func _drive(work: Callable, step: CheckContext, generation: int) -> void:
	var value = await work.call(step)
	_arrive(generation, value)

func _arrive(generation: int, value) -> void:
	if _step.get("generation") != generation or _step.done:
		return
	_step.done = true
	_step.value = value
	_wake.call_deferred()

## A timer calls _on_deadline, so its connection goes with this node.
func _arm(generation: int) -> void:
	var remaining_s: float = (_step.deadline_ms - _session.clock.now_ms()) / 1000.0
	_session.clock.create_timer(remaining_s).timeout.connect(_on_deadline.bind(generation))

func _on_deadline(generation: int) -> void:
	if _step.get("generation") != generation or _step.done:
		return
	if _session.clock.now_ms() < _step.deadline_ms:
		_arm(generation) # A SceneTree timer can fire up to a frame early.
		return
	_step.done = true
	_step.timed_out = true
	_abandon()
	_wake.call_deferred()

## Retires the step context in flight and freezes the session's client (R-P3-17).
func _abandon() -> void:
	if _step_context != null:
		_step_context.retire()
	if _session != null:
		_session.abandon_client()

func _wake() -> void:
	_woke.emit()

func _record(check: AcceptanceCheck, run_number: int, result: CheckResult, elapsed_ms: int) -> void:
	result.ms = elapsed_ms
	var entry: Dictionary = _summary[check.id]
	if result.skipped and result.error_code == CheckResult.SKIPPED_REQUIREMENT:
		entry.skipped += 1
	else:
		entry.runs += 1
		if result.skipped:
			entry.skipped += 1
		elif result.passed == true:
			entry.passes += 1
	if result.passed != true and not result.error_code.is_empty():
		entry.last_error = result.error_code
	if _writer != null:
		_writer.write(check.id, run_number, result, _generation)
	progress.emit(check.id, run_number, result)

func _as_result(value) -> CheckResult:
	if value is CheckResult:
		return value
	return CheckResult.fail(CheckResult.HARNESS_ERROR, {"returned": str(value)})
