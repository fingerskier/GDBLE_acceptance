extends "res://checks/acceptance_check.gd"
## T03, scan busy (spec 7.5). Two start_scan(SCAN_S) back to back: the second fails with BUSY and
## error_occurred fires, and stop_scan() returns the first, running scan's ID and ends that scan
## with scan/succeeded "stopped".

const CheckFindings = preload("res://checks/check_findings.gd")
const SignalLog = preload("res://checks/signal_log.gd")

const SCAN_S := 10.0

func _init() -> void:
	id = "T03"
	title = "Scan busy"
	requires = PackedStringArray(["peripheral"])
	start_state = &"disconnected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_client(), "initialize()"):
		return found.result()
	var signals := SignalLog.new(ctx.clock)
	signals.listen(ctx.client.manager, [&"error_occurred"])
	var first_id: int = ctx.client.manager.start_scan(SCAN_S)
	var second_id: int = ctx.client.manager.start_scan(SCAN_S)
	# GDBLE's core refuses the second scan as soon as it sees it, while the first runs, and the
	# first ends only when stopped (or after SCAN_S), so each wait opens before its own terminal
	# event arrives (BleClient.await_request()).
	var second: Dictionary = await ctx.client.await_request(second_id, &"scan")
	var stop_id: int = ctx.client.manager.stop_scan()
	var first: Dictionary = await ctx.client.await_request(first_id, &"scan")
	found.detail["scan_ids"] = {"first": first_id, "second": second_id, "stop_scan": stop_id}
	if found.succeeded(first, "the first scan"):
		found.expect(first.value == "stopped", "the first scan ended with %s, not \"stopped\"" % [first.value])
	found.expect(stop_id == first_id, "stop_scan() returned %d, not the running scan's ID %d" % [stop_id, first_id])
	found.failed_with(second, "BUSY", "start_scan() during a scan")
	found.expect(not signals.args_of(&"error_occurred").is_empty(), "error_occurred was not emitted for the refused scan")
	# Ends a scan that a failure left running, so the next repeat can scan; otherwise a no-op.
	await ctx.client.stop_scan()
	return found.result()
