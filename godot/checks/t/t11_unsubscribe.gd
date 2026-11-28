extends "res://checks/acceptance_check.gd"
## T11, unsubscribe (spec 7.5). With the checks' stream running (ctx.start_stream()) and
## gdble_extras/stream subscribed, BEFORE_S of collecting gets enough samples to show the
## subscription delivers. Once unsubscribe_characteristic succeeds, AFTER_S of collecting gets none,
## and unsubscribing again gives "already_unsubscribed". Then the stream stops.
##
## The before-window is judged against its window, as T09's coverage is: it holds
## BEFORE_S * STREAM_HZ samples (detail.before_expected, 20), and at least
## CheckAnalysis.min_count(that, BEFORE_TOLERANCE) must come, 10 of 20 (plan Task 5's "≥ 10 in 1 s").
## It is a count inside the window, never a rate over the samples that came, so a stream that
## stalls or starts late shows in it.

const CheckAnalysis = preload("res://checks/analysis.gd")
const CheckFindings = preload("res://checks/check_findings.gd")

const BEFORE_S := 1.0
## The share of the before-window's samples that may be missing.
const BEFORE_TOLERANCE := 0.5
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
	var expected := roundi(BEFORE_S * CheckContext.STREAM_HZ)
	var wanted := CheckAnalysis.min_count(expected, BEFORE_TOLERANCE)
	found.detail["before"] = before.size()
	found.detail["before_expected"] = expected
	found.expect(before.size() >= wanted, "%d of the %d samples a %s s window holds arrived while subscribed, not at least %d" % [
		before.size(), expected, BEFORE_S, wanted])
	var unsubscribed: Dictionary = await ctx.client.unsubscribe(ctx.device, stream[0], stream[1])
	found.succeeded_with(unsubscribed, null, "unsubscribing")
	if unsubscribed.ok:
		var after: Array = await ctx.client.collect(address, stream[0], stream[1], AFTER_S)
		found.detail["after"] = after.size()
		found.expect(after.is_empty(), "%d samples arrived in the %s s after the unsubscribe" % [after.size(), AFTER_S])
		found.succeeded_with(await ctx.client.unsubscribe(ctx.device, stream[0], stream[1]), "already_unsubscribed", "unsubscribing again")
	found.succeeded(await ctx.gdble(&"stream_stop"), "stopping the stream")
	return found.result()
