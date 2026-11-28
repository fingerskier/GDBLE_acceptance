extends "res://checks/acceptance_check.gd"
## T18, local disconnect (spec 7.5).
## - BleDevice.disconnect() ends with disconnect/succeeded and no reason, emits the device's
##   disconnected and the Manager's device_disconnected for the address once each, and leaves
##   is_connected() false. Disconnecting again gives "already_disconnected".
## - After connecting again, the Manager's compatibility disconnect_device(address) does the same
##   (its request awaited through BleClient.await_request()).
## - Connecting again, a read of rw/static_read gives its value.
## Every connect after a disconnect is ensure_connected(): a fresh sighting (R-P3-12), then
## discovery on the new link. T18 leaves the peripheral connected.

const CheckAnalysis = preload("res://checks/analysis.gd")
const CheckFindings = preload("res://checks/check_findings.gd")
const SignalLog = preload("res://checks/signal_log.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")

func _init() -> void:
	id = "T18"
	title = "Local disconnect"
	requires = PackedStringArray(["peripheral"])
	start_state = &"connected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_connected(), "connecting"):
		return found.result()
	var address: String = ctx.peripheral.get("address", "")
	var signals := _watch(ctx)
	found.succeeded_with(await ctx.client.disconnect_device(ctx.device), null, "disconnect()")
	_judge_disconnected(ctx, found, signals, address, "disconnect()")
	found.succeeded_with(await ctx.client.disconnect_device(ctx.device), "already_disconnected", "disconnecting again")
	if not found.succeeded(await ctx.ensure_connected(), "connecting again"):
		return found.result()
	signals = _watch(ctx)
	var request: int = ctx.client.manager.disconnect_device(address)
	found.succeeded_with(await ctx.client.await_request(request, &"disconnect", ctx.device), null, "the Manager's disconnect_device()")
	_judge_disconnected(ctx, found, signals, address, "the Manager's disconnect_device()")
	if not found.succeeded(await ctx.ensure_connected(), "connecting a third time"):
		return found.result()
	var fixed := ctx.uuids("rw/static_read")
	found.succeeded_with(await ctx.client.read(ctx.device, fixed[0], fixed[1]), ProfileGen.CHARS["rw/static_read"].value,
		"reading rw/static_read after connecting again")
	return found.result()

## Records the device's disconnected and the Manager's device_disconnected from now on.
func _watch(ctx: CheckContext) -> SignalLog:
	var signals := SignalLog.new(ctx.clock)
	signals.listen(ctx.device, [&"disconnected"])
	signals.listen(ctx.client.manager, [&"device_disconnected"])
	return signals

## After `how` disconnected the device: each signal once, for the address, and the device down.
func _judge_disconnected(ctx: CheckContext, found: CheckFindings, signals: SignalLog, address: String, how: String) -> void:
	var dropped := signals.args_of(&"disconnected").size()
	var announced := signals.args_of(&"device_disconnected")
	found.expect(dropped == 1, "%s emitted disconnected %d times, not once" % [how, dropped])
	found.expect(announced.size() == 1 and CheckAnalysis.same_address(announced[0][0], address),
		"%s emitted device_disconnected %s, not once for %s" % [how, announced, address])
	found.expect(not ctx.device.is_connected(), "is_connected() is true after %s" % how)
