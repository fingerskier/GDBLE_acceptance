extends "res://checks/acceptance_check.gd"
## T11, unsubscribe (spec 7.5). With the checks' stream running (ctx.start_stream()) and
## gdble_extras/stream subscribed, BEFORE_S of collecting gets at least MIN_BEFORE samples. Once
## unsubscribe_characteristic succeeds, AFTER_S of collecting gets none, and unsubscribing again
## gives "already_unsubscribed". Then the stream stops.

const CheckFindings = preload("res://checks/check_findings.gd")

const BEFORE_S := 1.0
const MIN_BEFORE := 10
const AFTER_S := 2.0

func _init() -> void:
	id = "T11"
	title = "Unsubscribe"
	requires = PackedStringArray(["peripheral"])
	start_state = &"connected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_connected(), "connecting"):
		return found.result()
	if not found.succeeded(await ctx.start_stream(), "starting the stream"):
		return found.result()
	var stream := ctx.uuids("gdble_extras/stream")
	var address: String = ctx.peripheral.get("address", "")
	var subscribed: Dictionary = await ctx.client.subscribe(ctx.device, stream[0], stream[1])
	found.succeeded_with(subscribed, null, "subscribing to gdble_extras/stream")
	if not subscribed.ok:
		return found.result()
	var before: Array = await ctx.client.collect(address, stream[0], stream[1], BEFORE_S)
	found.detail["before"] = before.size()
	found.expect(before.size() >= MIN_BEFORE, "%d samples arrived in %s s while subscribed, not at least %d" % [before.size(), BEFORE_S, MIN_BEFORE])
	var unsubscribed: Dictionary = await ctx.client.unsubscribe(ctx.device, stream[0], stream[1])
	found.succeeded_with(unsubscribed, null, "unsubscribing")
	if unsubscribed.ok:
		var after: Array = await ctx.client.collect(address, stream[0], stream[1], AFTER_S)
		found.detail["after"] = after.size()
		found.expect(after.is_empty(), "%d samples arrived in the %s s after the unsubscribe" % [after.size(), AFTER_S])
		found.succeeded_with(await ctx.client.unsubscribe(ctx.device, stream[0], stream[1]), "already_unsubscribed", "unsubscribing again")
	found.succeeded(await ctx.gdble(&"stream_stop"), "stopping the stream")
	return found.result()
