extends "res://checks/acceptance_check.gd"
## T09, notify stream (spec 7.5). gdble's stream runs at the checks' rate (ctx.start_stream():
## CheckContext.STREAM_INTERVAL_MS and STREAM_LEN), and gdble_extras/stream is subscribed;
## subscribing again gives "already_subscribed". COLLECT_S of samples then hold sequence numbers
## that rise by one with no gap, duplicate or reordering, at CheckContext.STREAM_HZ within
## RATE_TOLERANCE (CheckAnalysis.analyze_stream()), and characteristic_notified fires for the
## stream. Then it unsubscribes and stops the stream.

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
	var samples: Array = await ctx.client.collect(ctx.peripheral.get("address", ""), stream[0], stream[1], COLLECT_S)
	found.succeeded_with(await ctx.client.unsubscribe(ctx.device, stream[0], stream[1]), null, "unsubscribing")
	found.succeeded(await ctx.gdble(&"stream_stop"), "stopping the stream")
	var analysis := CheckAnalysis.analyze_stream(samples, CheckContext.STREAM_HZ, RATE_TOLERANCE)
	found.detail["stream"] = analysis
	found.expect(analysis.ok, "in %s s the stream had %d gaps, %d duplicates and %d reordered samples, at %.2f Hz; wanted none, at %.1f Hz ± %d%%" % [
		COLLECT_S, analysis.gaps, analysis.duplicates, analysis.reordered, analysis.rate_hz, CheckContext.STREAM_HZ,
		roundi(RATE_TOLERANCE * 100.0)])
	var notified := signals.count(&"characteristic_notified", stream[1])
	found.detail["notified"] = notified
	found.expect(notified > 0, "characteristic_notified was not emitted for gdble_extras/stream")
	return found.result()
