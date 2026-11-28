extends "res://checks/acceptance_check.gd"
## T16, ambiguous subscription (spec 7.5). gdble_extras/dup_notify has notify/notify's
## characteristic UUID, and GDBLE's backend notifications carry no service, so while notify/notify
## is subscribed, subscribing to dup_notify fails with AMBIGUOUS_CHARACTERISTIC and
## operation_failed fires. Then notify/notify is unsubscribed.

const CheckFindings = preload("res://checks/check_findings.gd")
const SignalLog = preload("res://checks/signal_log.gd")

func _init() -> void:
	id = "T16"
	title = "Ambiguous subscription"
	requires = PackedStringArray(["peripheral"])
	start_state = &"connected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_connected(), "connecting"):
		return found.result()
	var signals := SignalLog.new(ctx.clock)
	signals.listen(ctx.device, [&"operation_failed"])
	var notify := ctx.uuids("notify/notify")
	var dup_notify := ctx.uuids("gdble_extras/dup_notify")
	var subscribed: Dictionary = await ctx.client.subscribe(ctx.device, notify[0], notify[1])
	found.succeeded_with(subscribed, null, "subscribing to notify/notify")
	if not subscribed.ok:
		return found.result()
	var ambiguous: Dictionary = await ctx.client.subscribe(ctx.device, dup_notify[0], dup_notify[1])
	found.detail["dup_notify"] = ambiguous.error
	found.failed_with(ambiguous, "AMBIGUOUS_CHARACTERISTIC", "subscribing to gdble_extras/dup_notify")
	if not ambiguous.ok:
		var fired := signals.count(&"operation_failed", "subscribe_characteristic")
		found.expect(fired == 1, "operation_failed fired %d times for the ambiguous subscribe, not once" % fired)
	found.succeeded_with(await ctx.client.unsubscribe(ctx.device, notify[0], notify[1]), null, "unsubscribing from notify/notify")
	return found.result()
