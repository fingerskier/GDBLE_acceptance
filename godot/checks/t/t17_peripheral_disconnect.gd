extends "res://checks/acceptance_check.gd"
## T17, peripheral disconnect (spec 7.5). With gdble_extras/stream subscribed, btleplug
## trigger_disconnect makes the peripheral drop the link ProfileGen.LIMITS.disconnect_delay_ms
## after the command.
## - Within CheckContext.DROP_WITHIN_S of the command's success come the device's disconnected,
##   the Manager's device_disconnected for the address and a disconnect/received event with
##   "remote" (detail.drop_ms, each from the command).
## - is_connected() is then false, get_services() is empty and the client holds no subscription.
## - READS_AFTER_S after the command's success, READ_COUNT reads of rw/static_read are in flight
##   at once (BleClient.start_read(), so each wait is open before the next read is made). Each
##   must end with its own terminal event: a success with the value, or a failure with any of
##   GDBLE's codes (R-P3-35). Spec 7.5 says only that in-flight or queued work fails, and the code
##   depends on the stack:
##   - On CoreBluetooth, btleplug fails every pending read with "Device disconnected"
##     (corebluetooth/internal.rs:358-399), at :814, before it dispatches the disconnect at :816.
##     GDBLE maps that to READ_FAILED (backend.rs:399-405), and the read reaches GDBLE's core
##     first, through the same internal_tx queue (core.rs:745-759, :1002).
##   - GDBLE itself cancels what is still in flight or queued at the drop (CANCELLED), and refuses
##     a read after it (NOT_CONNECTED).
##   Only no terminal event (HARNESS_TIMEOUT), another harness code (CheckResult.HARNESS_CODES) or
##   a wrong value fails T17. detail.reads keeps each read's "ok" or code, for T9 to compare stacks.
## - Then connecting again (ensure_connected(): a fresh sighting, R-P3-12, and discovery on the new
##   link) and a read of rw/static_read work, and subscribing to the stream again is a clean
##   subscribe, so GDBLE ended the old one with the link. T17 then unsubscribes.

const CheckAnalysis = preload("res://checks/analysis.gd")
const CheckFindings = preload("res://checks/check_findings.gd")
const SignalLog = preload("res://checks/signal_log.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")

const READS_AFTER_S := 0.45
const READ_COUNT := 5

func _init() -> void:
	id = "T17"
	title = "Peripheral disconnect"
	requires = PackedStringArray(["peripheral"])
	start_state = &"connected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_connected(), "connecting"):
		return found.result()
	var address: String = ctx.peripheral.get("address", "")
	var stream := ctx.uuids("gdble_extras/stream")
	if not found.succeeded_with(await ctx.client.subscribe(ctx.device, stream[0], stream[1]), null, "subscribing to gdble_extras/stream"):
		return found.result()
	var signals := SignalLog.new(ctx.clock)
	signals.listen(ctx.device, [&"disconnected"])
	signals.listen(ctx.client.manager, [&"device_disconnected"])
	signals.listen(ctx.client, [&"unsolicited"])
	if not found.succeeded(await ctx.btleplug(&"trigger_disconnect"), "btleplug trigger_disconnect"):
		return found.result()
	var commanded := ctx.clock.now_ms()
	await ctx.clock.sleep(READS_AFTER_S)
	judge_reads(found, await _reads_in_flight(ctx))
	var window_s := CheckContext.DROP_WITHIN_S - (ctx.clock.now_ms() - commanded) / 1000.0
	await ctx.wait_until(func() -> bool: return _drop_times(signals, address, commanded).size() == 3, window_s)
	_judge_drop(found, _drop_times(signals, address, commanded))
	found.expect(not ctx.device.is_connected(), "is_connected() is true after the peripheral disconnected")
	found.expect(ctx.device.get_services().is_empty(), "get_services() still lists services after the drop")
	found.expect(not ctx.client.active_subscriptions().has(address.to_lower()),
		"the client still holds subscriptions after the drop: %s" % [ctx.client.active_subscriptions()])
	if not found.succeeded(await ctx.ensure_connected(), "connecting again"):
		return found.result()
	var fixed := ctx.uuids("rw/static_read")
	found.succeeded_with(await ctx.client.read(ctx.device, fixed[0], fixed[1]), ProfileGen.CHARS["rw/static_read"].value,
		"reading rw/static_read after connecting again")
	if found.succeeded_with(await ctx.client.subscribe(ctx.device, stream[0], stream[1]), null, "subscribing to the stream again"):
		found.succeeded_with(await ctx.client.unsubscribe(ctx.device, stream[0], stream[1]), null, "unsubscribing")
	return found.result()

## READ_COUNT reads of rw/static_read, all started before any is awaited.
func _reads_in_flight(ctx: CheckContext) -> Array:
	var fixed := ctx.uuids("rw/static_read")
	var started: Array[int] = []
	for _read in READ_COUNT:
		started.append(ctx.client.start_read(ctx.device, fixed[0], fixed[1]))
	var outcomes := []
	for request in started:
		outcomes.append(await ctx.client.result_of(request))
	return outcomes

## Notes in `found` each read of `outcomes` (BleClient results) that didn't end as one may while
## the link drops (R-P3-35): a success with rw/static_read's value, or a failure with a GDBLE code.
## A failure with a harness code (HARNESS_TIMEOUT: no terminal event came), or with none, is noted
## with that code. detail.reads lists each one's "ok" or code.
func judge_reads(found: CheckFindings, outcomes: Array) -> void:
	var seen := []
	var expected: PackedByteArray = ProfileGen.CHARS["rw/static_read"].value
	for index in outcomes.size():
		var outcome: Dictionary = outcomes[index]
		var code: String = outcome.error.code
		seen.append("ok" if outcome.ok else code)
		var stage := "read %d of %d while the link dropped" % [index + 1, outcomes.size()]
		if outcome.ok:
			found.expect(CheckAnalysis.same_value(outcome.value, expected), "%s read %s, not %s" % [stage, outcome.value, expected])
		elif code.is_empty() or CheckResult.HARNESS_CODES.has(code):
			found.succeeded(outcome, stage)
	found.detail["reads"] = seen

## The virtual ms after the command at which each sign of the drop came, by name: the device's
## disconnected, the Manager's device_disconnected for `address`, and disconnect/received "remote".
func _drop_times(signals: SignalLog, address: String, commanded: int) -> Dictionary:
	var times := {}
	for entry: Dictionary in signals.entries:
		var what := ""
		if entry.name == &"disconnected":
			what = "disconnected"
		elif entry.name == &"device_disconnected" and CheckAnalysis.same_address(entry.args[0], address):
			what = "device_disconnected"
		elif entry.name == &"unsolicited" and _is_remote_drop(entry.args[0], address):
			what = "disconnect/received"
		if not what.is_empty() and not times.has(what):
			times[what] = entry.t_ms - commanded
	return times

func _is_remote_drop(event: Dictionary, address: String) -> bool:
	return event.get("operation") == &"disconnect" and event.get("phase") == &"received" \
		and CheckAnalysis.same_address(event.get("device_address", ""), address) and CheckAnalysis.same_value(event.get("data"), "remote")

func _judge_drop(found: CheckFindings, times: Dictionary) -> void:
	found.detail["drop_ms"] = times
	var limit_ms := CheckContext.DROP_WITHIN_S * 1000.0
	for what in ["disconnected", "device_disconnected", "disconnect/received"]:
		if not times.has(what):
			found.note("%s did not come within %s s of trigger_disconnect" % [what, CheckContext.DROP_WITHIN_S])
		else:
			found.expect(times[what] <= limit_ms, "%s came %d ms after trigger_disconnect, past %s s" % [what, times[what], CheckContext.DROP_WITHIN_S])
