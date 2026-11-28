extends "res://checks/acceptance_check.gd"
## T10, indicate (spec 7.5). notify/indicate is subscribed, then btleplug's start_notifications has
## the firmware indicate a counter byte every ProfileGen.LIMITS.notification_interval_ms: COLLECT_S
## of collecting gets at least MIN_VALUES, and characteristic_notified fires for notify/indicate.
## Then btleplug's stop_notifications, and an unsubscribe.

const CheckFindings = preload("res://checks/check_findings.gd")
const SignalLog = preload("res://checks/signal_log.gd")

const COLLECT_S := 3.5
const MIN_VALUES := 2

func _init() -> void:
	id = "T10"
	title = "Indicate"
	requires = PackedStringArray(["peripheral"])
	start_state = &"connected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_connected(), "connecting"):
		return found.result()
	var signals := SignalLog.new(ctx.clock)
	signals.listen(ctx.device, [&"characteristic_notified"])
	var indicate := ctx.uuids("notify/indicate")
	var subscribed: Dictionary = await ctx.client.subscribe(ctx.device, indicate[0], indicate[1])
	found.succeeded_with(subscribed, null, "subscribing to notify/indicate")
	if not subscribed.ok:
		return found.result()
	if not found.succeeded(await ctx.btleplug(&"start_notifications"), "starting btleplug's notifications"):
		return found.result()
	var values: Array = await ctx.client.collect(ctx.peripheral.get("address", ""), indicate[0], indicate[1], COLLECT_S)
	found.succeeded(await ctx.btleplug(&"stop_notifications"), "stopping btleplug's notifications")
	found.succeeded_with(await ctx.client.unsubscribe(ctx.device, indicate[0], indicate[1]), null, "unsubscribing")
	found.detail["indications"] = values.map(func(sample: Dictionary): return sample.data)
	found.expect(values.size() >= MIN_VALUES, "%d indications arrived in %s s, not at least %d" % [values.size(), COLLECT_S, MIN_VALUES])
	var notified := signals.count(&"characteristic_notified", indicate[1])
	found.detail["notified"] = notified
	found.expect(notified > 0, "characteristic_notified was not emitted for notify/indicate")
	return found.result()
