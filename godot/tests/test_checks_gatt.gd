extends "res://tests/test_case.gd"
## Checks T06–T16 (plan Task 5) against FakeBle at time_scale 50, each run by CheckRunner as a
## session runs it (tests/check_rig.gd): a pass test per check, fail tests for T08 (a lost write
## without response), T09 (dropped and reordered samples, a stalled stream, GDBLE's notification
## overflow), T12 (a refusal with another code) and
## T16 (an ambiguous subscription accepted), and all eleven in one session. Also their registry
## rows and ctx.start_stream(). Every rig is freed at the end, and no FakeBle manager outlives a
## test or ever has company (R-P3-7).

const AcceptanceCheck = preload("res://checks/acceptance_check.gd")
const CheckContext = preload("res://checks/check_context.gd")
const CheckRegistry = preload("res://checks/check_registry.gd")
const CheckResult = preload("res://checks/check_result.gd")
const CheckRig = preload("res://tests/check_rig.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")
const T06 = preload("res://checks/t/t06_read.gd")
const T07 = preload("res://checks/t/t07_write.gd")
const T08 = preload("res://checks/t/t08_write_without_response.gd")
const T09 = preload("res://checks/t/t09_notify_stream.gd")
const T10 = preload("res://checks/t/t10_indicate.gd")
const T11 = preload("res://checks/t/t11_unsubscribe.gd")
const T12 = preload("res://checks/t/t12_refused_subscribe.gd")
const T13 = preload("res://checks/t/t13_long_value.gd")
const T14 = preload("res://checks/t/t14_mtu_notification.gd")
const T15 = preload("res://checks/t/t15_error_paths.gd")
const T16 = preload("res://checks/t/t16_ambiguous.gd")

## Repeats per check in the pass tests: a second repeat shows the first left the session fit.
const REPEATS := 2
## Time scales for the tests that a long frame could otherwise decide (R-P3-27). FakeBle answers
## one request a frame and a frame lasts its real length times the scale in virtual time (see
## CheckRig.TIME_SCALE), so on a machine whose frames take 34 ms T08's 51 requests take about 86 of
## its 90 virtual seconds at the default scale; at REQUESTS_TIME_SCALE they take about 18, and cost
## no more real time. A stream's samples are timed as each frame's batch arrives, which raises
## T09's measured rate by a frame's share of its 30 s window: 5.6 % at the default scale, 2.8 % at
## STREAM_TIME_SCALE.
const REQUESTS_TIME_SCALE := 10.0
const STREAM_TIME_SCALE := 25.0
## Spec 7.5's names of T06–T16.
const TITLES := {
	"T06": "Read", "T07": "Write with response", "T08": "Write without response", "T09": "Notify stream",
	"T10": "Indicate", "T11": "Unsubscribe", "T12": "Refused subscribe", "T13": "Long value",
	"T14": "MTU-sized notification", "T15": "Error paths", "T16": "Ambiguous subscription",
}


## Starts the stream with ctx.start_stream(): with 300 ms (two bytes as a u16) and 8-byte samples,
## or with its defaults.
class StreamStartCheck extends "res://checks/acceptance_check.gd":
	var explicit := false

	func _init(with_arguments: bool) -> void:
		id = "T09"
		requires = PackedStringArray(["peripheral"])
		repeat = 1
		explicit = with_arguments

	func run(ctx: CheckContext) -> CheckResult:
		var started: Dictionary
		if explicit:
			started = await ctx.start_stream(300, 8)
		else:
			started = await ctx.start_stream()
		return CheckResult.ok() if started.ok else CheckResult.fail(started.error.code)


var rig: CheckRig

func test_registry_lists_t06_to_t16() -> bool:
	var checks := CheckRegistry.all()
	var ids := _ids(checks)
	check(ids.slice(0, 17) == ["T00", "T01", "T02", "T03", "T04", "T05", "T06", "T07", "T08", "T09", "T10", "T11",
		"T12", "T13", "T14", "T15", "T16"], "the registry lists T06–T16 after T00–T05, in order: %s" % [ids])
	for each in checks.filter(func(registered) -> bool: return TITLES.has(registered.id)):
		check(Array(each.requires) == ["peripheral"] and each.start_state == &"connected" and each.repeat == AcceptanceCheck.DEFAULT_REPEAT
			and each.title == TITLES[each.id], "%s needs the peripheral, starts connected, repeats the default count and is \"%s\": %s" % [
			each.id, TITLES[each.id], [Array(each.requires), each.start_state, each.repeat, each.title]])
	return true

## ctx.start_stream() writes gdble's stream_start with the interval as a little-endian u16 and the
## sample length (spec 6.3), the checks' stream by default: 50 ms and 20 bytes, 20 Hz (spec 7.5).
func test_start_stream_encodes_its_arguments() -> bool:
	rig = CheckRig.new("start_stream")
	var peripheral = rig.peripherals[0]
	var summary: Dictionary = await rig.run([StreamStartCheck.new(true)])
	check(summary == {"T09": _entry(1, 1, 0, "")}, "start_stream(300, 8) succeeded: %s" % [summary])
	check([peripheral.stream_active, peripheral.stream_interval_ms, peripheral.stream_len] == [true, 300, 8],
		"the peripheral streams every 300 ms, 8 bytes a sample: %s" % [[peripheral.stream_active, peripheral.stream_interval_ms, peripheral.stream_len]])
	summary = await rig.run([StreamStartCheck.new(false)])
	check(summary == {"T09": _entry(1, 1, 0, "")}, "start_stream() succeeded: %s" % [summary])
	check([peripheral.stream_interval_ms, peripheral.stream_len] == [CheckContext.STREAM_INTERVAL_MS, CheckContext.STREAM_LEN],
		"by default, the checks' stream: %s" % [[peripheral.stream_interval_ms, peripheral.stream_len]])
	check(CheckContext.STREAM_INTERVAL_MS == 50 and CheckContext.STREAM_LEN == 20 and is_equal_approx(CheckContext.STREAM_HZ, 20.0),
		"the checks' stream is spec 7.5's 50 ms and 20 B, so 20 Hz")
	await _finish()
	return true

func test_t06_reads_the_fixed_value_and_the_counter() -> bool:
	rig = CheckRig.new("t06")
	var summary: Dictionary = await rig.run([T06.new()], REPEATS)
	check(summary == {"T06": _entry(REPEATS, REPEATS, 0, "")}, "T06 passed every repeat: %s\n%s" % [summary, _problems()])
	for line in rig.lines():
		check(line.detail.get("static_read") == "01020304", "it read rw/static_read's value: %s" % [line.detail])
		check(_ints(line.detail.get("counter", [])) == [0, 1], "two consecutive counts, from 0 after the reset: %s" % [line.detail])
	await _finish()
	return true

func test_t07_writes_and_reads_back() -> bool:
	rig = CheckRig.new("t07")
	var summary: Dictionary = await rig.run([T07.new()], REPEATS)
	check(summary == {"T07": _entry(REPEATS, REPEATS, 0, "")}, "T07 passed every repeat: %s\n%s" % [summary, _problems()])
	var written := rig.lines().map(func(line: Dictionary): return line.detail.get("written"))
	check(written.size() == REPEATS and written.all(func(hex) -> bool: return hex is String and hex.length() == 2 * T07.PAYLOAD_SIZE),
		"each repeat wrote %d bytes: %s" % [T07.PAYLOAD_SIZE, written])
	check(written.size() == REPEATS and written[0] != written[1], "random ones, a value the last repeat didn't write: %s" % [written])
	await _finish()
	return true

func test_t08_logs_every_write_in_order() -> bool:
	rig = CheckRig.new("t08", REQUESTS_TIME_SCALE)
	var summary: Dictionary = await rig.run([T08.new()], REPEATS)
	check(summary == {"T08": _entry(REPEATS, REPEATS, 0, "")}, "T08 passed every repeat: %s\n%s" % [summary, _problems()])
	for line in rig.lines():
		check(_log(line) == [50, 49, 0], "the write log counted 50 writes, the last 49, none out of order: %s" % [line.detail])
	await _finish()
	return true

## A write without response lost on the air has no ATT response to say so: only the write log tells.
func test_t08_fails_when_a_write_is_lost() -> bool:
	rig = CheckRig.new("t08_fail", REQUESTS_TIME_SCALE)
	rig.faults["wwr_drop_one"] = true
	var summary: Dictionary = await rig.run([T08.new()], 1)
	check(summary == {"T08": _entry(0, 1, 0, CheckResult.MISMATCH)}, "T08 failed: %s" % [summary])
	var lines := rig.lines()
	check(not lines.is_empty() and _log(lines[0]) == [49, 49, 0], "the log counted 49 writes: %s" % [lines])
	check(_problems().any(func(problem: String) -> bool: return problem.begins_with("rw/write_log reads")), "it says so: %s" % [_problems()])
	await _finish()
	return true

func test_t09_streams_at_twenty_hertz() -> bool:
	rig = CheckRig.new("t09", STREAM_TIME_SCALE)
	var summary: Dictionary = await rig.run([T09.new()], REPEATS)
	check(summary == {"T09": _entry(REPEATS, REPEATS, 0, "")}, "T09 passed every repeat: %s\n%s" % [summary, _problems()])
	for line in rig.lines():
		var stream: Dictionary = line.detail.get("stream", {})
		check(stream.get("ok") == true and stream.get("gaps") == 0.0 and stream.get("duplicates") == 0.0 and stream.get("reordered") == 0.0,
			"a clean stream: %s" % [stream])
		check(stream.get("count", 0) >= 550 and absf(stream.get("rate_hz", 0.0) - 20.0) <= 2.0,
			"about 600 samples in 30 s, at 20 Hz: %s" % [stream])
		check(stream.get("expected") == 600.0 and stream.get("coverage", 0.0) >= 0.9,
			"the 30 s window holds 600, and they came: %s" % [stream])
		check(line.detail.get("notified", 0) >= stream.get("count", 1), "characteristic_notified fired for each sample: %s" % [line.detail])
		check(not line.detail.has("notification_failures"), "GDBLE never stopped the notifications: %s" % [line.detail])
	await _finish()
	return true

## FW-1 (final review I-1, Codex CX1): a stream that stops for good half-way through the window has
## no gap, duplicate or reordering, and its samples came at 20 Hz, so the rate alone passed it. It
## fails T09 because it filled half of the 30 s window: under 540 of the 600 the window holds. At
## STREAM_TIME_SCALE its 15 s of samples measure 20 Hz within the tolerance, even with
## --frame-delay-ms=25, so coverage is what decides.
func test_t09_fails_when_the_stream_stalls() -> bool:
	rig = CheckRig.new("t09_stall", STREAM_TIME_SCALE)
	var stall_after := roundi(T09.COLLECT_S / 2.0 * CheckContext.STREAM_HZ)
	rig.peripherals[0] = CheckRig.StallingPeripheral.new(ProfileGen.NAME, CheckRig.ADDRESS, rig.clock, stall_after)
	var summary: Dictionary = await rig.run([T09.new()], 1)
	check(summary == {"T09": _entry(0, 1, 0, CheckResult.MISMATCH)}, "T09 failed: %s" % [summary])
	var lines := rig.lines()
	var stream: Dictionary = lines[0].detail.get("stream", {}) if not lines.is_empty() else {}
	check(stream.get("ok") == false and stream.get("count", 999) <= stall_after and stream.get("expected") == 600.0 and stream.get("coverage", 1.0) <= 0.5,
		"at most the %d samples, of the 600 the window holds: %s" % [stall_after, stream])
	check(stream.get("gaps") == 0.0 and stream.get("duplicates") == 0.0 and stream.get("reordered") == 0.0,
		"the samples that came are clean: %s" % [stream])
	check(_problems().size() == 1 and String(_problems()[0]).contains("of the 600 samples the window holds (at least 540 wanted)"),
		"it names the coverage: %s" % [_problems()])
	await _finish()
	return true

## FW-1: GDBLE stops a device's notifications when its outbound buffer overflows
## (notifications.rs:230-236), with an unsolicited notification/failed, EVENT_OVERFLOW. T09 records
## it, fails for the samples it lost, and its unsubscribe finds the subscription gone.
func test_t09_records_a_notification_overflow() -> bool:
	rig = CheckRig.new("t09_overflow")
	rig.faults["notification_overflow_after"] = 100
	var summary: Dictionary = await rig.run([T09.new()], 1)
	check(summary == {"T09": _entry(0, 1, 0, CheckResult.MISMATCH)}, "T09 failed: %s" % [summary])
	var lines := rig.lines()
	var detail: Dictionary = lines[0].detail if not lines.is_empty() else {}
	var failures: Array = detail.get("notification_failures", [])
	check(failures.size() == 1 and failures[0].get("code") == "EVENT_OVERFLOW"
		and failures[0].get("message") == "Event buffer overflow: outbound_notifications"
		and failures[0].get("at_ms", -1.0) >= 0.0 and failures[0].get("at_ms", INF) <= T09.COLLECT_S * 1000.0,
		"the overflow, within the window: %s" % [detail])
	check(detail.get("stream", {}).get("ok") == false and detail.get("stream", {}).get("count", 999) <= 100,
		"the samples stopped with it: %s" % [detail.get("stream")])
	check(_problems().any(func(problem: String) -> bool: return problem.begins_with("unsubscribing gave \"already_unsubscribed\"")),
		"the subscription was gone at the unsubscribe: %s" % [_problems()])
	await _finish()
	return true

func test_t09_fails_on_dropped_samples() -> bool:
	rig = CheckRig.new("t09_drop")
	rig.faults["stream_drop_every"] = 7
	var summary: Dictionary = await rig.run([T09.new()], 1)
	check(summary == {"T09": _entry(0, 1, 0, CheckResult.MISMATCH)}, "T09 failed: %s" % [summary])
	var lines := rig.lines()
	var stream: Dictionary = lines[0].detail.get("stream", {}) if not lines.is_empty() else {}
	check(stream.get("ok") == false and stream.get("gaps", 0) > 0 and stream.get("reordered") == 0.0, "it counted the gaps: %s" % [stream])
	await _finish()
	return true

## R-P3-27 (superseding R-P3-10's 40): the late sample is the one sent half-way through T09's
## collect window, so the swap falls inside it however long a frame takes.
func test_t09_fails_on_a_reordered_sample() -> bool:
	rig = CheckRig.new("t09_reorder")
	# Sequence numbers count stream periods from the subscribe, and the window opens a few frames
	# later, so the middle of the window is about this many periods in.
	var mid_window := roundi(T09.COLLECT_S / 2.0 * 1000.0 / CheckContext.STREAM_INTERVAL_MS)
	rig.faults["stream_reorder_at"] = mid_window
	var summary: Dictionary = await rig.run([T09.new()], 1)
	check(summary == {"T09": _entry(0, 1, 0, CheckResult.MISMATCH)}, "T09 failed: %s" % [summary])
	var lines := rig.lines()
	var stream: Dictionary = lines[0].detail.get("stream", {}) if not lines.is_empty() else {}
	check(stream.get("ok") == false and stream.get("reordered") == 1.0 and stream.get("gaps") == 0.0 and stream.get("duplicates") == 0.0,
		"one reordered sample, and neither a gap nor a duplicate: %s" % [stream])
	check(stream.get("first_seq", mid_window) < mid_window and stream.get("last_seq", 0) > mid_window + 1,
		"sample %d is well inside the window: %s" % [mid_window, stream])
	await _finish()
	return true

func test_t10_indications_arrive() -> bool:
	rig = CheckRig.new("t10")
	var summary: Dictionary = await rig.run([T10.new()], REPEATS)
	check(summary == {"T10": _entry(REPEATS, REPEATS, 0, "")}, "T10 passed every repeat: %s\n%s" % [summary, _problems()])
	for line in rig.lines():
		var indications: Array = line.detail.get("indications", [])
		check(indications.size() >= 2 and indications.all(func(hex) -> bool: return hex is String and hex.length() == 2),
			"at least two one-byte indications: %s" % [line.detail])
		check(line.detail.get("notified", 0) >= indications.size(), "characteristic_notified fired for each: %s" % [line.detail])
	await _finish()
	return true

func test_t11_no_values_after_unsubscribing() -> bool:
	rig = CheckRig.new("t11")
	var summary: Dictionary = await rig.run([T11.new()], REPEATS)
	check(summary == {"T11": _entry(REPEATS, REPEATS, 0, "")}, "T11 passed every repeat: %s\n%s" % [summary, _problems()])
	for line in rig.lines():
		check(line.detail.get("before", 0) >= 10 and line.detail.get("after") == 0.0,
			"samples while subscribed, none after: %s" % [line.detail])
		check(line.detail.get("before_expected") == 20.0, "the 1 s before-window holds 20 (FW-1): %s" % [line.detail])
	await _finish()
	return true

func test_t12_refused_subscribe_keeps_the_link() -> bool:
	rig = CheckRig.new("t12")
	var summary: Dictionary = await rig.run([T12.new()], REPEATS)
	check(summary == {"T12": _entry(REPEATS, REPEATS, 0, "")}, "T12 passed every repeat: %s\n%s" % [summary, _problems()])
	var att := "ATT error 0x%02x" % ProfileGen.LIMITS.refused_ccc_att_code
	for line in rig.lines():
		var refusal: Dictionary = line.detail.get("subscribe_error", {})
		check(refusal.get("code") == "SUBSCRIBE_FAILED" and String(refusal.get("message", "")).contains(att),
			"it records the code and the platform's message, with the firmware's %s: %s" % [att, refusal])
	await _finish()
	return true

## Decision 8: a code other than SUBSCRIBE_FAILED is recorded and fails the run (spec 7.8 documents a
## platform's own code). With the characteristic missing from discovery, GDBLE's lookup fails first.
func test_t12_fails_on_another_code() -> bool:
	rig = CheckRig.new("t12_other")
	rig.faults["omit_chars"] = ["notify/refused_notify"]
	var summary: Dictionary = await rig.run([T12.new()], 1)
	check(summary == {"T12": _entry(0, 1, 0, "CHARACTERISTIC_NOT_FOUND")}, "T12 failed with that code: %s" % [summary])
	var lines := rig.lines()
	check(not lines.is_empty() and lines[0].detail.get("subscribe_error", {}).get("code") == "CHARACTERISTIC_NOT_FOUND",
		"it records the code: %s" % [lines])
	check(_problems().size() == 1 and String(_problems()[0]).contains("not SUBSCRIBE_FAILED"),
		"only the code is wrong; the link and the read after it are fine: %s" % [_problems()])
	await _finish()
	return true

func test_t13_long_value_round_trips() -> bool:
	rig = CheckRig.new("t13")
	var summary: Dictionary = await rig.run([T13.new()], REPEATS)
	check(summary == {"T13": _entry(REPEATS, REPEATS, 0, "")}, "T13 passed every repeat: %s\n%s" % [summary, _problems()])
	for line in rig.lines():
		check(line.detail.get("size") == float(ProfileGen.LIMITS.long_value_size) and line.detail.get("read_size") == line.detail.get("size"),
			"it wrote and read back %d bytes: %s" % [ProfileGen.LIMITS.long_value_size, line.detail])
	await _finish()
	return true

func test_t14_first_notification_is_the_payload() -> bool:
	rig = CheckRig.new("t14")
	var summary: Dictionary = await rig.run([T14.new()], REPEATS)
	check(summary == {"T14": _entry(REPEATS, REPEATS, 0, "")}, "T14 passed every repeat: %s\n%s" % [summary, _problems()])
	for line in rig.lines():
		check(line.detail.get("first_size") == float(T14.PAYLOAD_SIZE) and line.detail.get("received", 0) >= 1,
			"the first notification held the %d-byte payload: %s" % [T14.PAYLOAD_SIZE, line.detail])
	await _finish()
	return true

## T15 ends disconnected: the next repeat's preparation connects again (R-P3-12), and it passes too.
func test_t15_reports_each_error_path() -> bool:
	rig = CheckRig.new("t15")
	var summary: Dictionary = await rig.run([T15.new()], REPEATS)
	check(summary == {"T15": _entry(REPEATS, REPEATS, 0, "")}, "T15 passed every repeat: %s\n%s" % [summary, _problems()])
	var wanted := {"rw/error_char": "READ_FAILED", "absent": "CHARACTERISTIC_NOT_FOUND", "malformed": "INVALID_UUID",
		"disconnected": "NOT_CONNECTED"}
	var att := "ATT error 0x%02x" % ProfileGen.LIMITS.error_att_code
	for line in rig.lines():
		var reads: Dictionary = line.detail.get("reads", {})
		var codes := {}
		for key in reads:
			codes[key] = reads[key].get("code")
		check(codes == wanted, "each read failed with GDBLE's code: %s" % [codes])
		check(String(reads.get("rw/error_char", {}).get("message", "")).contains(att) and reads.get("rw/error_char", {}).has("details"),
			"it records rw/error_char's error, with the firmware's %s and the details: %s" % [att, reads.get("rw/error_char")])
		check(line.detail.get("operation_failed") == 4.0, "operation_failed fired for each failed read: %s" % [line.detail])
	check(rig.ctx.device != null and not rig.ctx.device.is_connected(), "the last repeat left the peripheral disconnected")
	await _finish()
	return true

func test_t16_refuses_the_ambiguous_subscription() -> bool:
	rig = CheckRig.new("t16")
	var summary: Dictionary = await rig.run([T16.new()], REPEATS)
	check(summary == {"T16": _entry(REPEATS, REPEATS, 0, "")}, "T16 passed every repeat: %s\n%s" % [summary, _problems()])
	for line in rig.lines():
		check(line.detail.get("dup_notify", {}).get("code") == "AMBIGUOUS_CHARACTERISTIC", "it records the refusal: %s" % [line.detail])
	check(rig.ctx.client.active_subscriptions().is_empty(), "it ended its notify/notify subscription: %s" % [rig.ctx.client.active_subscriptions()])
	await _finish()
	return true

func test_t16_fails_when_the_ambiguity_is_accepted() -> bool:
	rig = CheckRig.new("t16_fail")
	rig.faults["accept_ambiguous"] = true
	var summary: Dictionary = await rig.run([T16.new()], 1)
	check(summary == {"T16": _entry(0, 1, 0, CheckResult.MISMATCH)}, "T16 failed: %s" % [summary])
	check(_problems() == ["subscribing to gdble_extras/dup_notify succeeded; expected AMBIGUOUS_CHARACTERISTIC"],
		"it names the accepted subscription: %s" % [_problems()])
	await _finish()
	return true

## T06–T16 once each in one session, as `--checks=T06,...` runs them: each one leaves the session fit
## for the next (T15 its link down), no subscription is left over, and every request got exactly
## one terminal event, as T20 will require.
func test_t06_to_t16_share_a_session() -> bool:
	rig = CheckRig.new("gatt_session", STREAM_TIME_SCALE) # It runs T08 and T09 too.
	var checks := [T06.new(), T07.new(), T08.new(), T09.new(), T10.new(), T11.new(), T12.new(), T13.new(), T14.new(),
		T15.new(), T16.new()]
	var summary: Dictionary = await rig.run(checks, 1)
	var failed := summary.keys().filter(func(check_id: String) -> bool: return summary[check_id] != _entry(1, 1, 0, ""))
	check(summary.size() == 11 and failed.is_empty(), "every check passed: %s\n%s" % [failed.map(func(check_id): return [check_id, summary[check_id]]), _problems()])
	check(rig.ctx.client.active_subscriptions().is_empty(), "no subscription is left over: %s" % [rig.ctx.client.active_subscriptions()])
	check(rig.ctx.client.ledger.violations().is_empty(), "every request got one terminal event: %s" % [rig.ctx.client.ledger.violations()])
	check(rig.managers.size() == 1, "one manager served the session: %d" % rig.managers.size())
	await _finish()
	return true

## The write log a results line records, as [count, last_seq, out_of_order].
func _log(line: Dictionary) -> Array:
	var write_log: Dictionary = line.detail.get("write_log", {})
	return _ints([write_log.get("count", -1), write_log.get("last_seq", -1), write_log.get("out_of_order", -1)])

## JSON numbers parse as floats.
func _ints(values: Array) -> Array:
	return values.map(func(value) -> int: return int(value))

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
