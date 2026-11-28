extends "res://checks/acceptance_check.gd"
## T09, notify stream (spec 7.5). gdble's stream runs at the checks' rate (ctx.start_stream():
## CheckContext.STREAM_INTERVAL_MS and STREAM_LEN), and gdble_extras/stream is subscribed;
## subscribing again gives "already_subscribed". COLLECT_S of samples then hold sequence numbers
## that rise by one with no gap, duplicate or reordering, at CheckContext.STREAM_HZ within
## RATE_TOLERANCE, and fill the window: at least COLLECT_S * STREAM_HZ * (1 - RATE_TOLERANCE) of
## them, 540 of 600, so a stream that stalls, starts late or comes in a burst fails
## (CheckAnalysis.analyze_stream(), detail.stream with its expected count and coverage). And
## characteristic_notified fires for the stream. Then it unsubscribes and stops the stream.
##
## GDBLE stops a device's notifications when its outbound buffer overflows
## (src/core/notifications.rs:230-236): it emits an unsolicited notification/failed, EVENT_OVERFLOW,
## and nothing arrives after it. Every unsolicited notification/failed for the peripheral during the
## window is recorded in detail.notification_failures ({code, message, at_ms into the window}).

const CheckAnalysis = preload("res://checks/analysis.gd")
const CheckFindings = preload("res://checks/check_findings.gd")
const SignalLog = preload("res://checks/signal_log.gd")

const COLLECT_S := 30.0
const RATE_TOLERANCE := 0.10

func _init() -> void:
	id = "T09"
	title = "Notify stream"
	requires = PackedStringArray(["peripheral"])
	start_state = &"connected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_connected(), "connecting"):
		return found.result()
	var signals := SignalLog.new(ctx.clock)
	signals.listen(ctx.device, [&"characteristic_notified"])
	if not found.succeeded(await ctx.start_stream(), "starting the stream"):
		return found.result()
	var stream := ctx.uuids("gdble_extras/stream")
	var subscribed: Dictionary = await ctx.client.subscribe(ctx.device, stream[0], stream[1])
	found.succeeded_with(subscribed, null, "subscribing to gdble_extras/stream")
	if not subscribed.ok:
		return found.result()
	found.succeeded_with(await ctx.client.subscribe(ctx.device, stream[0], stream[1]), "already_subscribed", "subscribing again")
	var address: String = ctx.peripheral.get("address", "")
	signals.listen(ctx.client, [&"unsolicited"])
	var opened := ctx.clock.now_ms()
	var samples: Array = await ctx.client.collect(address, stream[0], stream[1], COLLECT_S)
	var closed := ctx.clock.now_ms()
	found.succeeded_with(await ctx.client.unsubscribe(ctx.device, stream[0], stream[1]), null, "unsubscribing")
	found.succeeded(await ctx.gdble(&"stream_stop"), "stopping the stream")
	var analysis := CheckAnalysis.analyze_stream(samples, CheckContext.STREAM_HZ, RATE_TOLERANCE, COLLECT_S)
	found.detail["stream"] = analysis
	found.expect(analysis.ok, "in %s s the stream had %s" % [COLLECT_S, CheckAnalysis.describe_stream(analysis, CheckContext.STREAM_HZ, RATE_TOLERANCE)])
	var failures := _notification_failures(signals, address, opened, closed)
	if not failures.is_empty():
		found.detail["notification_failures"] = failures
	var notified := signals.count(&"characteristic_notified", stream[1])
	found.detail["notified"] = notified
	found.expect(notified > 0, "characteristic_notified was not emitted for gdble_extras/stream")
	return found.result()

## The unsolicited notification/failed events for `address` that the client reported between
## `opened` and `closed`, as {code, message, at_ms}.
func _notification_failures(signals: SignalLog, address: String, opened: int, closed: int) -> Array:
	var failures := []
	for entry: Dictionary in signals.entries:
		if entry.name != &"unsolicited" or entry.t_ms < opened or entry.t_ms > closed:
			continue
		var event: Dictionary = entry.args[0]
		if event.get("operation") == &"notification" and event.get("phase") == &"failed" \
				and CheckAnalysis.same_address(event.get("device_address", ""), address):
			var error: Dictionary = event.get("error", {})
			failures.append({"code": error.get("code", ""), "message": error.get("message", ""), "at_ms": entry.t_ms - opened})
	return failures
