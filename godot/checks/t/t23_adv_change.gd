extends "res://checks/acceptance_check.gd"
## T23, advertising change (spec 7.5). btleplug change_advertisements, then trigger_disconnect: the
## peripheral advertises its alternate set from its next advertising start, which the drop brings.
## - A scan of up to SCAN_S must then report the alternate set through device_updated for the
##   peripheral's address: CheckAnalysis.match_advert(info, true, ctx.name) finds nothing wrong
##   (detail.alternate).
## - A connection clears the alternate set (the firmware's ps_on_connected). So after a connect,
##   with a fresh sighting (R-P3-12), and a disconnect, a scan of up to SCAN_S must report the
##   default set again: match_advert(info, false, ctx.name) finds nothing (detail.default).
## - Finally it connects again, discovers (ensure_connected()) and sends btleplug reset_state.
## Each scan runs on a fresh client and Manager (ctx.fresh_client(), as T02 does). A Manager
## merges advertisement fields per address for its lifetime (src/core/lifecycle.rs:15-30), so on
## the Manager that saw the other set, a field that set gave lingers where this one gives none: the
## default set's service list through the alternate set, and the alternate set's service data
## through the default set. match_advert, which checks only what a set includes, would then pass
## on what lingered. A fresh Manager knows only what it sees (API_CONTRACT.md, "Ownership and cache
## lifetime"). The retired clients' ledgers stay in ctx.retired_ledgers for T20.

const CheckAnalysis = preload("res://checks/analysis.gd")
const CheckFindings = preload("res://checks/check_findings.gd")
const SignalLog = preload("res://checks/signal_log.gd")

## Spec 7.5's scan window, as T02's discovery window.
const SCAN_S := 10.0

func _init() -> void:
	id = "T23"
	title = "Advertising change"
	requires = PackedStringArray(["peripheral"])
	start_state = &"connected"
	# A healthy run takes about 15 s, or about 55 s when every reconnect goes unreported (R-P3-30).
	# A peripheral that vanishes after the alternate set showed costs two reconnects of up to 45 s
	# each (the 10 s scan, then a connect's 35 s call timeout): about 106 s in all.
	timeout_s = 120.0

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_connected(), "connecting"):
		return found.result()
	var address: String = ctx.peripheral.get("address", "")
	if not found.succeeded(await ctx.btleplug(&"change_advertisements"), "btleplug change_advertisements"):
		return found.result()
	if not found.succeeded(await ctx.btleplug(&"trigger_disconnect"), "btleplug trigger_disconnect"):
		return found.result()
	var dropped := await ctx.wait_until(func() -> bool: return not ctx.is_linked(address), CheckContext.DROP_WITHIN_S)
	if not found.expect(dropped, "the peripheral was still connected %s s after trigger_disconnect" % CheckContext.DROP_WITHIN_S):
		return found.result()
	if await _scan_for(ctx, found, address, true):
		if found.succeeded(await ctx.client.reconnect_device(address), "connecting after the alternate set"):
			if found.succeeded(await ctx.client.disconnect_device(ctx.client.manager.get_device(address)), "disconnecting"):
				await _scan_for(ctx, found, address, false)
	if found.succeeded(await ctx.ensure_connected(), "connecting to reset"):
		found.succeeded(await ctx.btleplug(&"reset_state"), "btleplug reset_state")
	return found.result()

## On a fresh client, scans until a device_updated for `address` brings the alternate set (or the
## default one), and records it. Returns whether it came within SCAN_S.
func _scan_for(ctx: CheckContext, found: CheckFindings, address: String, alternate: bool) -> bool:
	var which := "alternate" if alternate else "default"
	# fresh_client(false) and initialize() here, so a failed initialize reports its own code.
	await ctx.fresh_client(false)
	if ctx.client == null:
		found.note("manager_factory made no BLE manager; is the GDBLE extension loaded?", "NOT_INITIALIZED")
		return false
	if not found.succeeded(await ctx.client.initialize(), "initializing a fresh client for the %s set" % which):
		return false
	var signals := SignalLog.new(ctx.clock)
	signals.listen(ctx.client.manager, [&"device_updated"])
	var wanted := ctx.name
	var shown := func(info: Dictionary) -> bool:
		return CheckAnalysis.same_address(info.get("address", ""), address) and CheckAnalysis.match_advert(info, alternate, wanted).is_empty()
	var scanned: Dictionary = await ctx.client.scan_until(func(info: Dictionary) -> bool: return info.get("kind") == &"updated" and shown.call(info), SCAN_S)
	var updates: Array = signals.args_of(&"device_updated").map(func(args: Array) -> Dictionary: return args[0])
	var matching := updates.filter(func(info: Dictionary) -> bool: return shown.call(info))
	if scanned.ok and not matching.is_empty():
		found.detail[which] = matching[0]
		return true
	if not scanned.ok and not [CheckResult.HARNESS_TIMEOUT, CheckResult.PERIPHERAL_NOT_FOUND].has(scanned.error.code):
		found.succeeded(scanned, "scanning for the %s set" % which) # The scan's own failure, with its code.
		return false
	var latest := _latest(ctx, address)
	if latest.is_empty():
		found.note("no sighting of %s within %s s, scanning for the %s set" % [address, SCAN_S, which], CheckResult.PERIPHERAL_NOT_FOUND)
		return false
	found.detail[which] = latest
	var problems := CheckAnalysis.match_advert(latest, alternate, wanted)
	if problems.is_empty():
		problems = PackedStringArray(["device_updated did not report it"])
	for problem in problems:
		found.note("no device_updated brought the %s set within %s s: %s" % [which, SCAN_S, problem])
	return false

## The fresh Manager's view of `address`, or {} if it saw nothing of it.
func _latest(ctx: CheckContext, address: String) -> Dictionary:
	for info in ctx.client.manager.get_discovered_devices():
		if info is Dictionary and CheckAnalysis.same_address(info.get("address", ""), address):
			return info
	return {}
