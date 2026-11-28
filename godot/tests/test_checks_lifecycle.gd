extends "res://tests/test_case.gd"
## Checks T17–T23 (plan Task 6) against FakeBle, each run by CheckRunner as a session runs it
## (tests/check_rig.gd): a pass test per check; fail tests for T20 (a doubled terminal event, also
## one an abandoned client saw), T21 (failing connects), T22 (a misrouted counter read, stalled
## streams, a stream on the wrong device) and T23 (a peripheral that keeps its alternate
## advertising set); T22 skipped without a second peripheral; T20 after later ids, with no client
## left, judging only its own run of a session that runs again (R3), and naming an ID a later run
## reused (R3b); the reconnect counts; and their registry rows. Every rig is freed at the end, and
## no FakeBle manager outlives a test or ever has company (R-P3-7). Each test's time scale keeps a
## long frame from deciding it (R-P3-27): the file also passes with run_tests.gd's
## --frame-delay-ms=25.

const AcceptanceCheck = preload("res://checks/acceptance_check.gd")
const BleClient = preload("res://checks/ble_client.gd")
const CheckContext = preload("res://checks/check_context.gd")
const CheckFindings = preload("res://checks/check_findings.gd")
const CheckRegistry = preload("res://checks/check_registry.gd")
const CheckResult = preload("res://checks/check_result.gd")
const CheckRunner = preload("res://checks/check_runner.gd")
const CheckRig = preload("res://tests/check_rig.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")
const FakeBle = preload("res://tests/fakes/fake_ble.gd")
const T02 = preload("res://checks/t/t02_scan.gd")
const T15 = preload("res://checks/t/t15_error_paths.gd")
const T17 = preload("res://checks/t/t17_peripheral_disconnect.gd")
const T18 = preload("res://checks/t/t18_local_disconnect.gd")
const T19 = preload("res://checks/t/t19_connection_failure.gd")
const T20 = preload("res://checks/t/t20_operation_ids.gd")
const T21 = preload("res://checks/t/t21_soak.gd")
const T22 = preload("res://checks/t/t22_multi_device.gd")
const T23 = preload("res://checks/t/t23_adv_change.gd")

## Repeats per check in the pass tests: a second repeat shows the first left the session fit.
const REPEATS := 2
const SECOND_ADDRESS := "AA:BB:CC:DD:EE:02"
## Time scales for the tests a long frame could otherwise decide (R-P3-27). A frame lasts its real
## length times the scale in virtual time (CheckRig.TIME_SCALE): about 1.6 s at the default scale
## when frames take 32 ms. Then T17's drop, half a second after its command, could be recorded
## after its 3 s window; T21's 50 cycles, about six requests each, would take half of their
## 1000 s; and T22's rate over a 5 s window, measured on frame batches, would be about 30 % high
## against its 20 % tolerance. At 10, a 32 ms frame is 320 virtual ms.
const DROP_TIME_SCALE := 10.0
const SOAK_TIME_SCALE := 10.0
const STREAM_TIME_SCALE := 10.0
## Spec 7.5's names of T17–T23.
const TITLES := {
	"T17": "Peripheral disconnect", "T18": "Local disconnect", "T19": "Connection failure",
	"T20": "Operation-ID contract", "T21": "Soak", "T22": "Multi-device", "T23": "Advertising change",
}


## Reads once while GDBLE doubles each read's terminal event, then starts a read whose terminal
## event comes too late and sleeps past its own timeout: the runner abandons it with that read in
## flight, and its client with it (R-P3-50). With `reused_id`, GDBLE also hands the doubled read
## that ID again (FakeBle's reuse_id).
class DoubledThenAbandoned extends "res://checks/acceptance_check.gd":
	var faults: Dictionary
	var reuse := 0
	## The IDs of the doubled read and of the one in flight at the abandonment.
	var doubled_id := 0
	var late_id := 0

	func _init(shared_faults: Dictionary, reused_id := 0) -> void:
		id = "T05"
		requires = PackedStringArray(["peripheral"])
		repeat = 1
		timeout_s = 5.0
		faults = shared_faults
		reuse = reused_id

	func run(ctx: CheckContext) -> CheckResult:
		var static_read := ctx.uuids("rw/static_read")
		if reuse > 0:
			faults["reuse_id"] = reuse
		faults["double_terminal"] = &"read"
		var doubled: Dictionary = await ctx.client.read(ctx.device, static_read[0], static_read[1])
		doubled_id = doubled.id
		faults.erase("double_terminal")
		faults["delay_terminal"] = &"read"
		faults["delay_terminal_ms"] = 60000
		late_id = ctx.client.start_read(ctx.device, static_read[0], static_read[1])
		await ctx.clock.sleep(60.0)
		return CheckResult.ok()


## Reads rw/static_read once, and keeps the read's ID. With `reused_id`, GDBLE hands the read that
## ID again (FakeBle's reuse_id), an ID an earlier request on the Manager had, and doubles its
## terminal event: Codex's case for R3b (R-P3-56 (a), (d)).
class ReadOnce extends "res://checks/acceptance_check.gd":
	var faults: Dictionary
	var reuse := 0
	var read_id := 0

	func _init(shared_faults: Dictionary, reused_id := 0) -> void:
		id = "T05"
		requires = PackedStringArray(["peripheral"])
		repeat = 1
		faults = shared_faults
		reuse = reused_id

	func run(ctx: CheckContext) -> CheckResult:
		var static_read := ctx.uuids("rw/static_read")
		if reuse > 0:
			faults["reuse_id"] = reuse
			faults["double_terminal"] = &"read"
		var done: Dictionary = await ctx.client.read(ctx.device, static_read[0], static_read[1])
		if reuse > 0:
			faults.erase("double_terminal")
		read_id = done.id
		return CheckResult.ok()


## The firmware with a defect T23 must catch: a connection doesn't clear the alternate advertising
## set (main.c's ps_on_connected does), so the peripheral advertises it on after a reconnect.
class StickyAlternate extends FakeBle.Peripheral:
	func link(central: Object) -> void:
		var pending := alt_adv_pending
		super.link(central)
		alt_adv_pending = pending


var rig: CheckRig

func timeout_s(method: String) -> float:
	# T21 makes about 300 requests a run, a frame each; give a slow machine room.
	return 60.0 if method.begins_with("test_t21_") else super.timeout_s(method)

func test_registry_lists_t17_to_t23() -> bool:
	var checks := CheckRegistry.all()
	var ids := _ids(checks)
	var expected := []
	for number in 24:
		expected.append("T%02d" % number)
	check(ids == expected, "the registry lists the 24 checks T00–T23, in order: %s" % [ids])
	var fields := {}
	for each in checks:
		if TITLES.has(each.id):
			fields[each.id] = [Array(each.requires), each.start_state, each.repeat, each.timeout_s, each.title]
	var defaults := AcceptanceCheck.new()
	var expected_fields := {
		"T17": [["peripheral"], &"connected", AcceptanceCheck.DEFAULT_REPEAT, defaults.timeout_s, TITLES.T17],
		"T18": [["peripheral"], &"connected", AcceptanceCheck.DEFAULT_REPEAT, defaults.timeout_s, TITLES.T18],
		"T19": [["peripheral"], &"connected", 3, 120.0, TITLES.T19],
		"T20": [["peripheral"], &"connected", 1, defaults.timeout_s, TITLES.T20],
		"T21": [["peripheral"], &"disconnected", 1, T21.CYCLES * T21.CYCLE_ALLOWANCE_S, TITLES.T21],
		"T22": [["peripheral", "second_peripheral"], &"disconnected", AcceptanceCheck.DEFAULT_REPEAT, defaults.timeout_s, TITLES.T22],
		"T23": [["peripheral"], &"connected", AcceptanceCheck.DEFAULT_REPEAT, 120.0, TITLES.T23],
	}
	for check_id in expected_fields:
		check(fields.get(check_id) == expected_fields[check_id], "%s: requires, start state, repeats, timeout and title %s, not %s" % [
			check_id, expected_fields[check_id], fields.get(check_id)])
	# T21's budget: fifty cycles of CYCLE_ALLOWANCE_S each, within 20 minutes.
	check(T21.CYCLES == 50 and T21.MIN_PASSED == 48 and T21.CYCLES * T21.CYCLE_ALLOWANCE_S <= 20.0 * 60.0,
		"T21 runs 50 cycles, passes at 48, and its timeout stays within 20 minutes: %s s" % (T21.CYCLES * T21.CYCLE_ALLOWANCE_S))
	return true

## T17 on a healthy peripheral: the drop's three signals within its window, every read in flight
## ended with its own terminal event, and the reconnect read back the value.
func test_t17_survives_the_peripheral_disconnecting() -> bool:
	rig = CheckRig.new("t17", DROP_TIME_SCALE)
	var summary: Dictionary = await rig.run([T17.new()], REPEATS)
	check(summary == {"T17": _entry(REPEATS, REPEATS, 0, "")}, "T17 passed every repeat: %s\n%s" % [summary, _problems()])
	for line in rig.lines():
		var reads: Array = line.detail.get("reads", [])
		check(reads.size() == T17.READ_COUNT and reads.all(func(outcome: String) -> bool: return outcome in ["ok", "NOT_CONNECTED", "CANCELLED"]),
			"each of the five reads ended with a success, NOT_CONNECTED or CANCELLED: %s" % [reads])
		var drop: Dictionary = line.detail.get("drop_ms", {})
		check(drop.size() == 3 and drop.values().all(func(ms) -> bool: return ms <= CheckContext.DROP_WITHIN_S * 1000.0),
			"the three signs of the drop each came within 3 s of the command: %s" % [drop])
	check(rig.ctx.client.active_subscriptions().is_empty(), "T17 unsubscribed its new subscription: %s" % [rig.ctx.client.active_subscriptions()])
	await _finish()
	return true

## T17's verdict on each read in flight as the link drops (R-P3-35), which the pass test can't
## steer: at its time scale the reads start after the drop, so all end NOT_CONNECTED there. A
## success with the value passes, and so does a failure with any GDBLE code: READ_FAILED, as
## CoreBluetooth's pending reads end, NOT_CONNECTED, CANCELLED, or another such as TIMEOUT. No
## terminal event (HARNESS_TIMEOUT), another harness code (HARNESS_ERROR) and another value fail,
## and the first failing read's code is the run's.
func test_t17_judges_each_read_by_its_outcome() -> bool:
	var judge := T17.new()
	var value: PackedByteArray = ProfileGen.CHARS["rw/static_read"].value
	var accepted := CheckFindings.new()
	judge.judge_reads(accepted, [_read_outcome(value, ""), _read_outcome(null, "READ_FAILED"), _read_outcome(null, "NOT_CONNECTED"),
		_read_outcome(null, "CANCELLED"), _read_outcome(null, "TIMEOUT")])
	check(accepted.problems.is_empty() and accepted.detail.get("reads") == ["ok", "READ_FAILED", "NOT_CONNECTED", "CANCELLED", "TIMEOUT"],
		"a success with the value and any GDBLE failure are what the drop may bring: %s, %s" % [accepted.problems, accepted.detail])
	var refused := CheckFindings.new()
	judge.judge_reads(refused, [_read_outcome(null, CheckResult.HARNESS_TIMEOUT), _read_outcome(null, CheckResult.HARNESS_ERROR),
		_read_outcome(PackedByteArray([9]), "")])
	check(refused.problems.size() == 3 and refused.code == CheckResult.HARNESS_TIMEOUT
		and refused.detail.get("reads") == [CheckResult.HARNESS_TIMEOUT, CheckResult.HARNESS_ERROR, "ok"],
		"no terminal event, a harness code and another value each fail it, the first one's code first: %s, %s" % [refused.problems, refused.detail])
	var behind := CheckFindings.new()
	judge.judge_reads(behind, [_read_outcome(null, "READ_FAILED"), _read_outcome(null, CheckResult.HARNESS_ERROR),
		_read_outcome(null, CheckResult.HARNESS_TIMEOUT)])
	check(behind.problems.size() == 2 and behind.code == CheckResult.HARNESS_ERROR,
		"after a GDBLE failure, the first failing read's code is the run's: %s, %s" % [behind.problems, behind.code])
	return true

func test_t18_disconnects_both_ways() -> bool:
	rig = CheckRig.new("t18")
	var summary: Dictionary = await rig.run([T18.new()], REPEATS)
	check(summary == {"T18": _entry(REPEATS, REPEATS, 0, "")}, "T18 passed every repeat: %s\n%s" % [summary, _problems()])
	check(rig.ctx.device != null and rig.ctx.device.is_connected(), "T18 leaves the peripheral connected")
	check(rig.ctx.client.ledger.violations().is_empty(), "every request got one terminal event: %s" % [rig.ctx.client.ledger.violations()])
	for line in rig.lines():
		check(not line.detail.has("reconnects_without_sighting"), "every sighting was reported, so no line counts a reconnect without one: %s" % [line.detail])
	await _finish()
	return true

## R-P3-30. With faults.unreported_resighting the session's Manager reports the peripheral once, in
## discovery, so every later reconnect goes without a sighting: discovery's own, to read the Device
## Information, among them. T15 leaves the peripheral disconnected, so T18's preparation reconnects
## once before T18 reconnects twice itself. T18's result counts each of them, and T15's, which
## made none, carries discovery's one, as the first result of a peripheral check (FW-8).
func test_reconnects_without_sighting_reach_results() -> bool:
	rig = CheckRig.new("reconnects")
	rig.faults["unreported_resighting"] = true
	var connected_at := []
	var makes: Callable = rig.ctx.manager_factory
	var clock = rig.clock
	rig.ctx.manager_factory = func() -> Node:
		var made: Node = makes.call()
		made.device_connected.connect(func(_address: String): connected_at.append(clock.now_ms()))
		return made
	var recorded_at := {}
	rig.runner.progress.connect(func(check_id: String, _run: int, _result: CheckResult): recorded_at[check_id] = clock.now_ms())
	var summary: Dictionary = await rig.run([T15.new(), T18.new()], 1)
	check(summary == {"T15": _entry(1, 1, 0, ""), "T18": _entry(1, 1, 0, "")}, "T15 and T18 passed: %s\n%s" % [summary, _problems()])
	var reconnects := connected_at.filter(func(t_ms: int) -> bool:
		return t_ms > recorded_at.get("T15", INF) and t_ms <= recorded_at.get("T18", -INF)).size()
	check(reconnects == 3, "T18's preparation reconnected once and T18 twice: %d connects" % reconnects)
	check(int(_line_of("T18").get("detail", {}).get("reconnects_without_sighting", -1)) == reconnects,
		"T18's result counts its reconnects without a sighting, preparation included: %s" % [_line_of("T18").get("detail")])
	var address := CheckRig.ADDRESS.to_lower()
	check(_line_of("T18").get("detail", {}).get("reconnects_without_sighting_by_address") == {address: float(reconnects)},
		"and by address: %s" % [_line_of("T18").get("detail")])
	check(int(_line_of("T15").get("detail", {}).get("reconnects_without_sighting", -1)) == 1
		and _line_of("T15").get("detail", {}).get("reconnects_without_sighting_by_address") == {address: 1.0},
		"T15 made none, so its result carries only discovery's one: %s" % [_line_of("T15").get("detail")])
	check(_ledger_reconnects() == 1 + reconnects, "every reconnect without a sighting is on a line: the ledgers count %d" % _ledger_reconnects())
	await _finish()
	return true

## FW-8 (final review m-2): discovery reads the Device Information over a reconnect, which goes
## without a sighting here. Its count reaches the first result line, and no later one.
func test_discovery_reconnect_reaches_the_first_result() -> bool:
	rig = CheckRig.new("discovery_reconnect")
	rig.faults["unreported_resighting"] = true
	var summary: Dictionary = await rig.run([T18.new()], 2)
	check(summary == {"T18": _entry(2, 2, 0, "")}, "T18 passed twice: %s\n%s" % [summary, _problems()])
	var counts := rig.lines().map(func(line: Dictionary) -> int: return int(line.detail.get("reconnects_without_sighting", 0)))
	# T18 reconnects twice a run; the first run's line adds discovery's one.
	check(counts == [3, 2], "the first line carries discovery's reconnect too: %s" % [counts])
	check(_ledger_reconnects() == 5, "and the lines account for every one the ledgers counted: %d" % _ledger_reconnects())
	await _finish()
	return true

## FW-8 (final review m-3): T22's reconnects are counted per unit, so a results reader can tell which
## unit's resighting went unreported. The fault starts with the first preparation: discovery's scans,
## which report both units, must still find the second by its name.
func test_t22_counts_reconnects_per_unit() -> bool:
	rig = CheckRig.new("t22_reconnects", STREAM_TIME_SCALE)
	rig.peripherals.append(FakeBle.Peripheral.new(ProfileGen.SECOND_NAME, SECOND_ADDRESS, rig.clock))
	var faults := rig.faults
	rig.runner.step_changed.connect(func(kind: String, _check_id: String) -> void:
		if kind == CheckRunner.STEP_PREPARATION:
			faults["unreported_resighting"] = true)
	var summary: Dictionary = await rig.run([T22.new()], 1)
	check(summary == {"T22": _entry(1, 1, 0, "")}, "T22 passed: %s\n%s" % [summary, _problems()])
	var detail: Dictionary = _line_of("T22").get("detail", {})
	# T22 starts disconnected, so it reconnects to the first unit, and its first connect to the second,
	# which discovery saw but never connected, goes without a sighting too.
	check(detail.get("reconnects_without_sighting_by_address") == {CheckRig.ADDRESS.to_lower(): 1.0, SECOND_ADDRESS.to_lower(): 1.0}
		and detail.get("reconnects_without_sighting") == 2.0, "each unit's count: %s" % [detail])
	await _finish()
	return true

## T19 at time_scale 50 (plan Task 6): its own three repeats, each a connect that fails while the
## peripheral is silent and one that works once the silence is over.
func test_t19_fails_to_connect_while_silent() -> bool:
	rig = CheckRig.new("t19")
	var summary: Dictionary = await rig.run([T19.new()])
	check(summary == {"T19": _entry(3, 3, 0, "")}, "T19 passed its three repeats: %s\n%s" % [summary, _problems()])
	for line in rig.lines():
		var failure: Dictionary = line.detail.get("connect", {})
		check(failure.get("code") in T19.FAILURE_CODES and failure.get("ms", INF) <= T19.CONNECT_FAILS_WITHIN_S * 1000.0,
			"the connect while silent failed with CONNECTION_FAILED or TIMEOUT within 35 s: %s" % [failure])
		check(line.detail.get("reconnected_ms", 0) >= T19.SILENCE_S * 1000.0,
			"it connected again only after the %d s silence: %s ms" % [T19.SILENCE_S, line.detail.get("reconnected_ms")])
	await _finish()
	return true

## T20 after another check: every request of the session got its one terminal event.
func test_t20_finds_every_request_answered() -> bool:
	rig = CheckRig.new("t20")
	var summary: Dictionary = await rig.run([T18.new(), T20.new()], 1)
	check(summary.get("T20") == _entry(1, 1, 0, ""), "T20 passed: %s\n%s" % [summary, _problems()])
	var audit: Dictionary = _line_of("T20").get("detail", {})
	check(audit.get("clients", 0) == 1 and audit.get("requests", 0) > 10 and not audit.has("violations"),
		"it audited the session client's requests and found nothing: %s" % [audit])
	await _finish()
	return true

## Review Focus 2: GDBLE emits two terminal events for each read. T20 fails, and each violation
## names a read's ID and its operation.
func test_t20_names_a_doubled_terminal() -> bool:
	rig = CheckRig.new("t20_fail")
	rig.faults["double_terminal"] = &"read"
	var read_ids := {}
	var makes: Callable = rig.ctx.manager_factory
	rig.ctx.manager_factory = func() -> Node:
		var made: Node = makes.call()
		made.ble_event.connect(func(event: Dictionary):
			if event.terminal and event.operation == &"read":
				read_ids[event.operation_id] = read_ids.get(event.operation_id, 0) + 1)
		return made
	var summary: Dictionary = await rig.run([T18.new(), T20.new()], 1)
	check(summary.get("T18") == _entry(1, 1, 0, ""), "T18 itself passed: %s" % [summary])
	check(summary.get("T20") == _entry(0, 1, 0, CheckResult.MISMATCH), "T20 failed: %s" % [summary])
	var violations: Array = _line_of("T20").get("detail", {}).get("violations", [])
	var named := {}
	var pattern := RegEx.create_from_string("^client 1 \\(session\\): id (\\d+) \\(read, device aa:bb:cc:dd:ee:01\\): 2 terminal events$")
	for line: String in violations:
		var matched := pattern.search(line)
		check(matched != null, "the violation names a read's ID and its operation: %s" % line)
		if matched != null:
			named[int(matched.get_string(1))] = true
	var doubled := read_ids.keys().filter(func(id: int) -> bool: return read_ids[id] == 2)
	doubled.sort()
	var ids := named.keys()
	ids.sort()
	check(not doubled.is_empty() and ids == doubled, "it names exactly the reads whose terminal event came twice: %s, %s" % [ids, doubled])
	await _finish()
	return true

## FW-3 (Codex CX3 = M6-4, R-P3-50): a doubled terminal event seen before a timeout's abandonment is
## evidence T20 keeps. The abandoned client's ledger is audited, labelled as such; the read it had in
## flight when it was abandoned got no terminal event, by design, and is exempt.
func test_t20_reports_a_doubled_terminal_from_an_abandoned_client() -> bool:
	rig = CheckRig.new("t20_abandoned")
	var abandoned := DoubledThenAbandoned.new(rig.faults)
	var summary: Dictionary = await rig.run([abandoned, T20.new()], 1)
	check(summary.get("T05") == _entry(0, 1, 0, CheckResult.HARNESS_TIMEOUT), "the check was abandoned at its timeout: %s" % [summary])
	check(summary.get("T20") == _entry(0, 1, 0, CheckResult.MISMATCH), "T20 failed: %s\n%s" % [summary, _problems()])
	var audit: Dictionary = _line_of("T20").get("detail", {})
	check(abandoned.doubled_id > 0 and abandoned.late_id > 0, "both reads were made: %d, %d" % [abandoned.doubled_id, abandoned.late_id])
	check(audit.get("violations", []) == ["client 1 (abandoned): id %d (read, device aa:bb:cc:dd:ee:01): 2 terminal events" % abandoned.doubled_id],
		"it names the doubled read, from the abandoned client, and spares the read in flight: %s" % [audit])
	check(audit.get("clients") == 2.0 and audit.get("abandoned") == 1.0,
		"it audited the abandoned client and the replacement: %s" % [audit])
	await _finish()
	return true

## Selected with later ids, T20 still runs last, and audits what the checks after it in id order
## did: T23's two fresh clients leave their ledgers in ctx.retired_ledgers.
func test_t20_runs_after_later_ids() -> bool:
	rig = CheckRig.new("t20_order")
	var order := []
	rig.runner.progress.connect(func(check_id: String, _run: int, _result: CheckResult): order.append(check_id))
	var selected := CheckRegistry.select("T18,T20,T23")
	check(_ids(selected) == ["T18", "T20", "T23"], "the selection is in id order: %s" % [_ids(selected)])
	var summary: Dictionary = await rig.run(selected, 1)
	check(order == ["T18", "T23", "T20"], "T20 ran after every other selected check: %s" % [order])
	check(summary.values().all(func(entry: Dictionary) -> bool: return entry == _entry(1, 1, 0, "")), "all three passed: %s\n%s" % [summary, _problems()])
	check(_line_of("T20").get("detail", {}).get("clients", 0) == 3, "it audited the session client and the two T23 retired: %s" % [_line_of("T20").get("detail")])
	await _finish()
	return true

## T02 frees its fresh client, so T20 finds no session client and audits the retired ledgers.
func test_t20_audits_retired_ledgers_without_a_client() -> bool:
	rig = CheckRig.new("t20_retired")
	var summary: Dictionary = await rig.run([T02.new(), T20.new()], 1)
	check(summary.get("T20") == _entry(1, 1, 0, ""), "T20 passed: %s\n%s" % [summary, _problems()])
	check(rig.ctx.client == null, "no session client was left for T20")
	var audit: Dictionary = _line_of("T20").get("detail", {})
	check(audit.get("clients", 0) == 2 and audit.get("requests", 0) > 0,
		"it audited discovery's client and T02's, both retired: %s" % [audit])
	await _finish()
	return true

## R3 (re-review): the Checks tab runs many times on one session context, and its client outlives a
## run. T20 judges only the run it ends: the first run's reads get two terminal events each, so its
## T20 fails; the second run's don't, so its T20 passes, though the session client's ledger still
## holds the first run's reads.
func test_t20_judges_only_its_own_run() -> bool:
	rig = CheckRig.new("t20_per_run")
	rig.faults["double_terminal"] = &"read"
	var first: Dictionary = await rig.run([T18.new(), T20.new()], 1)
	check(first.get("T20") == _entry(0, 1, 0, CheckResult.MISMATCH), "the first run's T20 failed: %s" % [first])
	var session_client: BleClient = rig.ctx.client
	rig.faults.erase("double_terminal")
	var second: Dictionary = await rig.run([T18.new(), T20.new()], 1)
	check(second.get("T20") == _entry(1, 1, 0, ""), "the second run's T20 passed: %s\n%s" % [second, _problems()])
	check(session_client != null and rig.ctx.client == session_client, "both runs used the one session client")
	var lines := _lines_of("T20")
	check(lines.size() == 2 and lines[0].detail.session != lines[1].detail.session, "one T20 line per run: %s" % [lines])
	var audit: Dictionary = lines.back().get("detail", {}) if not lines.is_empty() else {}
	check(audit.get("clients", 0) == 1 and audit.get("requests", 0) > 0 and not audit.has("violations"),
		"it audited the second run's requests of the session client, and found nothing: %s" % [audit])
	await _finish()
	return true

## R3: nor does a later run's T20 audit the clients an earlier run abandoned or freed. The first run
## abandons a client that saw a doubled terminal event, so its T20 fails. The second run's T02 frees
## the replacement client and its own; its T20 audits those two alone, and passes.
func test_t20_leaves_out_the_clients_of_earlier_runs() -> bool:
	rig = CheckRig.new("t20_per_run_clients")
	var abandoned := DoubledThenAbandoned.new(rig.faults)
	var first: Dictionary = await rig.run([abandoned, T20.new()], 1)
	check(first.get("T20") == _entry(0, 1, 0, CheckResult.MISMATCH), "the first run's T20 failed on the abandoned client: %s" % [first])
	rig.faults.erase("delay_terminal")
	rig.faults.erase("delay_terminal_ms")
	var second: Dictionary = await rig.run([T02.new(), T20.new()], 1)
	check(second.get("T20") == _entry(1, 1, 0, ""), "the second run's T20 passed: %s\n%s" % [second, _problems()])
	var lines := _lines_of("T20")
	var audit: Dictionary = lines.back().get("detail", {}) if lines.size() == 2 else {}
	check(audit.get("clients", 0) == 2 and not audit.has("abandoned") and not audit.has("violations"),
		"it audited the two clients the second run's T02 freed, and none of the first run's: %s" % [audit])
	await _finish()
	return true

## R3b (Codex, R-P3-56): a run's T20 judges every request of its run, including one whose ID an
## earlier run's request already had. The first run's read is clean, and its T20 passes. In the
## second run, GDBLE hands a read that read's ID again and doubles its terminal event; that run's
## T20 names the reuse and the two terminal events, on the session client both runs used.
func test_t20_names_an_id_a_later_run_reused() -> bool:
	rig = CheckRig.new("t20_reused")
	var first_read := ReadOnce.new(rig.faults)
	var first: Dictionary = await rig.run([first_read, T20.new()], 1)
	check(first.get("T20") == _entry(1, 1, 0, ""), "the first run's T20 passed: %s\n%s" % [first, _problems()])
	var again := ReadOnce.new(rig.faults, first_read.read_id)
	var second: Dictionary = await rig.run([again, T20.new()], 1)
	check(first_read.read_id > 0 and again.read_id == first_read.read_id, "the second run's read got the first's ID: %d, %d" % [first_read.read_id, again.read_id])
	check(second.get("T20") == _entry(0, 1, 0, CheckResult.MISMATCH), "the second run's T20 failed: %s" % [second])
	var lines := _lines_of("T20")
	var audit: Dictionary = lines.back().get("detail", {}) if lines.size() == 2 else {}
	check(audit.get("violations", []) == ["client 1 (session): id %d (read, device aa:bb:cc:dd:ee:01): 2 terminal events, and an earlier run's request returned that ID too" % again.read_id],
		"it names the reused ID and its two terminal events: %s" % [audit])
	await _finish()
	return true

## R3b: the same reuse on a client the second run then abandons is evidence that run's T20 keeps
## (R-P3-50 within the run), while the read in flight at the abandonment stays exempt.
func test_t20_names_a_reused_id_on_a_client_abandoned_in_its_run() -> bool:
	rig = CheckRig.new("t20_reused_abandoned")
	var first_read := ReadOnce.new(rig.faults)
	var first: Dictionary = await rig.run([first_read, T20.new()], 1)
	check(first.get("T20") == _entry(1, 1, 0, ""), "the first run's T20 passed: %s\n%s" % [first, _problems()])
	var abandoned := DoubledThenAbandoned.new(rig.faults, first_read.read_id)
	var second: Dictionary = await rig.run([abandoned, T20.new()], 1)
	check(second.get("T05") == _entry(0, 1, 0, CheckResult.HARNESS_TIMEOUT), "the second run's check was abandoned at its timeout: %s" % [second])
	check(abandoned.doubled_id == first_read.read_id, "its doubled read got the first run's read's ID: %d, %d" % [abandoned.doubled_id, first_read.read_id])
	check(second.get("T20") == _entry(0, 1, 0, CheckResult.MISMATCH), "the second run's T20 failed: %s" % [second])
	var lines := _lines_of("T20")
	var audit: Dictionary = lines.back().get("detail", {}) if lines.size() == 2 else {}
	check(audit.get("violations", []) == ["client 1 (abandoned): id %d (read, device aa:bb:cc:dd:ee:01): 2 terminal events, and an earlier run's request returned that ID too" % abandoned.doubled_id],
		"it names the reuse from the abandoned client, and spares the read in flight: %s" % [audit])
	check(audit.get("clients") == 2.0 and audit.get("abandoned") == 1.0, "it audited the abandoned client and the replacement: %s" % [audit])
	await _finish()
	return true

func test_t21_soaks_fifty_cycles() -> bool:
	rig = CheckRig.new("t21", SOAK_TIME_SCALE)
	var summary: Dictionary = await rig.run([T21.new()])
	check(summary == {"T21": _entry(1, 1, 0, "")}, "T21 passed: %s\n%s" % [summary, _problems()])
	var detail: Dictionary = _line_of("T21").get("detail", {})
	check(int(detail.get("cycles_passed", -1)) == 50 and not detail.has("failures"), "every cycle passed: %s" % [detail])
	check(rig.managers.size() == 1, "one manager served all fifty: %d" % rig.managers.size())
	await _finish()
	return true

## Every tenth connection attempt fails, so five of the fifty cycles do: 45 is under the bar of 48.
func test_t21_fails_when_cycles_fail() -> bool:
	rig = CheckRig.new("t21_fail", SOAK_TIME_SCALE)
	rig.faults["connect_fail_every"] = 10
	var summary: Dictionary = await rig.run([T21.new()])
	check(summary == {"T21": _entry(0, 1, 0, "CONNECTION_FAILED")}, "T21 failed with the connects' code: %s" % [summary])
	var detail: Dictionary = _line_of("T21").get("detail", {})
	check(int(detail.get("cycles_passed", -1)) == 45, "45 of 50 cycles passed: %s" % [detail.get("cycles_passed")])
	var failed_cycles: Array = detail.get("failures", [])
	check(failed_cycles.size() == 5 and failed_cycles.all(func(failure: Dictionary) -> bool:
		return failure.get("stage") == "connecting" and failure.get("error", {}).get("code") == "CONNECTION_FAILED"),
		"each failed cycle names its connect and its code: %s" % [failed_cycles])
	check(_problems() == ["45 of 50 cycles passed, not at least 48"], "it says so: %s" % [_problems()])
	await _finish()
	return true

func test_t22_runs_two_peripherals_at_once() -> bool:
	rig = CheckRig.new("t22", STREAM_TIME_SCALE)
	rig.peripherals.append(FakeBle.Peripheral.new(ProfileGen.SECOND_NAME, SECOND_ADDRESS, rig.clock))
	var summary: Dictionary = await rig.run([T22.new()], REPEATS)
	check(summary == {"T22": _entry(REPEATS, REPEATS, 0, "")}, "T22 passed every repeat: %s\n%s" % [summary, _problems()])
	for line in rig.lines():
		var counters: Dictionary = line.detail.get("counters", {})
		check(counters.size() == 2 and counters.values().all(func(values: Array) -> bool: return values.size() == T22.READS),
			"ten counts from each peripheral: %s" % [counters])
		var streams: Dictionary = line.detail.get("streams", {})
		check(streams.size() == 2 and streams.values().all(func(stream: Dictionary) -> bool:
			return stream.get("ok") == true and stream.get("count", 0) >= 80 and stream.get("expected") == 100.0 and stream.get("wrong_length") == 0.0),
			"each peripheral's stream passed on its own, and filled its window: %s" % [streams])
		check(streams.get(CheckRig.ADDRESS, {}).get("length") == float(T22.LENGTHS[0]) and streams.get(SECOND_ADDRESS, {}).get("length") == float(T22.LENGTHS[1]),
			"each unit streamed its own length (R-P3-49): %s" % [streams])
	check(T22.LENGTHS[0] != T22.LENGTHS[1] and T22.LENGTHS.all(func(length: int) -> bool: return length >= ProfileGen.LIMITS.stream_len_min and length <= 20),
		"the lengths differ, and fit ATT's minimum MTU: %s" % [T22.LENGTHS])
	var second = rig.ctx.client.manager.get_device(SECOND_ADDRESS)
	check(second != null and not second.is_connected(), "T22 reached the second peripheral, then let it go")
	check(rig.ctx.client.active_subscriptions().is_empty(), "and left no subscription: %s" % [rig.ctx.client.active_subscriptions()])
	await _finish()
	return true

## R-P3-36. Each of the second unit's counter reads is answered by the first unit's counter, as by
## a GDBLE that sent it over the other link. Every event still names the device it was made for,
## and each device's counts still rise, but by two: the first unit counts both devices' reads. Only
## the +1 rule shows it, naming each device and its first offending pair.
func test_t22_fails_when_a_counter_read_is_misrouted() -> bool:
	rig = CheckRig.new("t22_misrouted", STREAM_TIME_SCALE)
	rig.peripherals.append(FakeBle.Peripheral.new(ProfileGen.SECOND_NAME, SECOND_ADDRESS, rig.clock))
	rig.faults["misrouted_counter"] = {SECOND_ADDRESS.to_lower(): CheckRig.ADDRESS.to_lower()}
	var summary: Dictionary = await rig.run([T22.new()], 1)
	check(summary == {"T22": _entry(0, 1, 0, CheckResult.MISMATCH)}, "T22 failed: %s\n%s" % [summary, _problems()])
	var counters: Dictionary = _line_of("T22").get("detail", {}).get("counters", {})
	check(_ints(counters.get(CheckRig.ADDRESS, [])).slice(0, 3) == [0, 2, 4] and _ints(counters.get(SECOND_ADDRESS, [])).slice(0, 3) == [1, 3, 5],
		"the first unit counted every read: %s" % [counters])
	check(_problems() == ["%s counted 0, then 2, not 1" % CheckRig.ADDRESS, "%s counted 1, then 3, not 2" % SECOND_ADDRESS],
		"it names each device and its first offending pair: %s" % [_problems()])
	await _finish()
	return true

## FW-1 (final review I-1): both units' streams stop for good half-way through the 5 s window. The
## samples that came are clean and at 20 Hz, so the rate alone passed them; T22 fails on the
## coverage of each, naming both units.
func test_t22_fails_when_the_streams_stall() -> bool:
	rig = CheckRig.new("t22_stall", STREAM_TIME_SCALE)
	var stall_after := roundi(T22.COLLECT_S / 2.0 * CheckContext.STREAM_HZ)
	rig.peripherals[0] = CheckRig.StallingPeripheral.new(ProfileGen.NAME, CheckRig.ADDRESS, rig.clock, stall_after)
	rig.peripherals.append(CheckRig.StallingPeripheral.new(ProfileGen.SECOND_NAME, SECOND_ADDRESS, rig.clock, stall_after))
	var summary: Dictionary = await rig.run([T22.new()], 1)
	check(summary == {"T22": _entry(0, 1, 0, CheckResult.MISMATCH)}, "T22 failed: %s\n%s" % [summary, _problems()])
	var streams: Dictionary = _line_of("T22").get("detail", {}).get("streams", {})
	check(streams.size() == 2 and streams.values().all(func(stream: Dictionary) -> bool:
		return stream.get("ok") == false and stream.get("count", 999) <= stall_after and stream.get("gaps") == 0.0 and stream.get("wrong_length") == 0.0),
		"each stream stopped by %d samples, cleanly: %s" % [stall_after, streams])
	var named := _problems().filter(func(problem: String) -> bool: return problem.contains("of the 100 samples the window holds (at least 80 wanted)"))
	check(named.size() == 2 and named[0].contains(CheckRig.ADDRESS) and named[1].contains(SECOND_ADDRESS),
		"it names each unit's coverage: %s" % [_problems()])
	await _finish()
	return true

## FW-2 (Codex CX5, R-P3-49): GDBLE publishes the first unit's stream under both addresses and drops
## the second's, or swaps the two. Each route's samples are clean and at 20 Hz, so only their length
## shows whose they are: T22 fails and names each unit that got another's stream.
func test_t22_fails_when_a_stream_lands_on_the_wrong_device() -> bool:
	var first := CheckRig.ADDRESS.to_lower()
	var other := SECOND_ADDRESS.to_lower()
	var cases := {
		"mirrored": {"routes": {first: [first, other], other: []}, "named": [SECOND_ADDRESS]},
		"swapped": {"routes": {first: [other], other: [first]}, "named": [CheckRig.ADDRESS, SECOND_ADDRESS]},
	}
	for label in cases:
		rig = CheckRig.new("t22_%s" % label, STREAM_TIME_SCALE)
		rig.peripherals.append(FakeBle.Peripheral.new(ProfileGen.SECOND_NAME, SECOND_ADDRESS, rig.clock))
		rig.faults["misrouted_stream"] = cases[label].routes
		var summary: Dictionary = await rig.run([T22.new()], 1)
		check(summary == {"T22": _entry(0, 1, 0, CheckResult.MISMATCH)}, "%s: T22 failed: %s\n%s" % [label, summary, _problems()])
		var streams: Dictionary = _line_of("T22").get("detail", {}).get("streams", {})
		var wrong := []
		for address in [CheckRig.ADDRESS, SECOND_ADDRESS]:
			var stream: Dictionary = streams.get(address, {})
			check(stream.get("gaps") == 0.0 and stream.get("duplicates") == 0.0 and stream.get("count", 0) >= 80,
				"%s: %s's route got a clean, full stream: %s" % [label, address, stream])
			if stream.get("wrong_length", 0.0) > 0.0:
				wrong.append(address)
		check(wrong == cases[label].named, "%s: the units that got another's samples: %s, %s" % [label, wrong, streams])
		var problems := _problems()
		check(problems.size() == cases[label].named.size() and cases[label].named.all(func(address: String) -> bool:
			return problems.any(func(problem: String) -> bool: return problem.contains(address) and problem.contains("bytes long, as its own are"))),
			"%s: it names each such unit: %s" % [label, problems])
		await _finish()
	return true

## Without a second peripheral, the runner skips T22 with SKIPPED_REQUIREMENT, which doesn't count
## as a run, so the run's exit code ignores it.
func test_t22_skipped_without_a_second_peripheral() -> bool:
	rig = CheckRig.new("t22_skip")
	var summary: Dictionary = await rig.run([T22.new()])
	check(summary == {"T22": _entry(0, 0, 1, CheckResult.SKIPPED_REQUIREMENT)}, "T22 was skipped: %s" % [summary])
	var line := _line_of("T22")
	check(line.get("skipped") == true and line.get("error_code") == CheckResult.SKIPPED_REQUIREMENT
		and line.get("detail", {}).get("requires") == "second_peripheral", "its line says why: %s" % [line])
	check(CheckRunner.exit_code(summary) == 0, "a requirement skip doesn't fail the run")
	await _finish()
	return true

## T23 on a healthy peripheral: the alternate set after the drop, the default one after a
## reconnect, each seen by a fresh Manager.
func test_t23_sees_both_advertising_sets() -> bool:
	rig = CheckRig.new("t23")
	var summary: Dictionary = await rig.run([T23.new()], REPEATS)
	check(summary == {"T23": _entry(REPEATS, REPEATS, 0, "")}, "T23 passed every repeat: %s\n%s" % [summary, _problems()])
	var control: String = ProfileGen.ADV.scan_response_service
	for line in rig.lines():
		var alternate: Dictionary = line.detail.get("alternate", {})
		var default_set: Dictionary = line.detail.get("default", {})
		check(alternate.get("service_data", {}).has(control) and alternate.get("services", ["x"]).is_empty(),
			"the alternate set, as a fresh Manager saw it: %s" % [alternate])
		check(default_set.get("services", []).has(control) and default_set.get("service_data", {"x": 0}).is_empty(),
			"the default set, as a fresh Manager saw it: %s" % [default_set])
	check(rig.managers.size() == 1 + 2 * REPEATS, "two fresh managers a repeat, one at a time: %d" % rig.managers.size())
	check(not rig.peripherals[0].alt_adv_pending, "T23 ends with the peripheral reset")
	await _finish()
	return true

## A peripheral that keeps its alternate set after a reconnect fails T23: a fresh Manager sees no
## service list. (On the Manager that saw the default set, its service list would linger and hide
## the defect: GDBLE merges advertisement fields per address.)
func test_t23_fails_when_the_default_set_stays_away() -> bool:
	rig = CheckRig.new("t23_sticky")
	rig.peripherals[0] = StickyAlternate.new(ProfileGen.NAME, CheckRig.ADDRESS, rig.clock)
	var summary: Dictionary = await rig.run([T23.new()], 1)
	check(summary == {"T23": _entry(0, 1, 0, CheckResult.MISMATCH)}, "T23 failed: %s" % [summary])
	var services_problem: String = "default set: services do not list %s" % ProfileGen.ADV.scan_response_service
	check(_problems().any(func(problem: String) -> bool: return problem.ends_with(services_problem)),
		"it names the missing service list: %s" % [_problems()])
	await _finish()
	return true

## A read's result as BleClient returns it: a success with `value` when `code` is empty.
func _read_outcome(value: Variant, code: String) -> Dictionary:
	var ok := code.is_empty()
	return {"ok": ok, "id": 1, "phase": &"succeeded" if ok else &"failed", "value": value,
		"error": {"code": code, "message": "", "retryable": false, "details": {}}, "event": {}}

## JSON numbers parse as floats.
func _ints(values: Array) -> Array:
	return values.map(func(value) -> int: return int(value))

## The results line of `check_id`'s first run, or {}.
func _line_of(check_id: String) -> Dictionary:
	for line in rig.lines():
		if line.get("check") == check_id:
			return line
	return {}

## Every results line of `check_id`, in the order written.
func _lines_of(check_id: String) -> Array:
	return rig.lines().filter(func(line: Dictionary) -> bool: return line.get("check") == check_id)

## The reconnects without a sighting that every ledger of the session counted.
func _ledger_reconnects() -> int:
	var ledgers: Array = rig.ctx.retired_ledgers + rig.ctx.abandoned_ledgers
	if is_instance_valid(rig.ctx.client):
		ledgers.append(rig.ctx.client.ledger)
	var total := 0
	for ledger in ledgers:
		total += ledger.reconnects_without_sighting
	return total

## Every problem the session's results lines record.
func _problems() -> Array:
	var problems := []
	for line in rig.lines():
		problems.append_array(line.detail.get("problems", []))
	return problems

func _finish() -> void:
	for problem in await rig.finish():
		check(false, problem)

func _entry(passes: int, runs: int, skipped: int, last_error: String) -> Dictionary:
	return {"passes": passes, "runs": runs, "skipped": skipped, "last_error": last_error}

func _ids(checks: Array) -> Array:
	return checks.map(func(each) -> String: return each.id)
