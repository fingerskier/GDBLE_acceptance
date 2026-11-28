extends "res://checks/acceptance_check.gd"
## T22, multi-device (spec 7.5). It needs the second peripheral, ctx.second: the unit discovery
## found as ctx.name2 (--name2, by default ProfileGen.SECOND_NAME). Without it the runner skips
## T22 with SKIPPED_REQUIREMENT. Both peripherals are served by the session's one Manager (R-P3-7).
## - Both are connected, each with a fresh sighting (R-P3-12) and discovery on its new link
##   (ensure_connected() and ensure_connected_to()), and get_connected_devices() lists the two.
## - READS interleaved reads of rw/counter_read on each must give, per device, counts that rise by
##   exactly one per read, and each read's event must name its device (detail.counters). Each unit
##   counts its own reads, one per read (peripheral_state.c, as T06 relies on), so a read that
##   landed on the other unit breaks the run of +1 even where the counts still rise (R-P3-36).
## - Both stream at the checks' rate (ctx.start_stream(): CheckContext.STREAM_INTERVAL_MS and
##   STREAM_LEN) and are subscribed. COLLECT_S of each device's samples, collected over one window,
##   pass CheckAnalysis.analyze_stream(samples, CheckContext.STREAM_HZ, RATE_TOLERANCE) on their own
##   (detail.streams). Then it unsubscribes and stops both streams.
## T22 ends by disconnecting the second peripheral on every path, so the session's peripheral is
## the one the next checks find connected.

const CheckAnalysis = preload("res://checks/analysis.gd")
const CheckFindings = preload("res://checks/check_findings.gd")

const READS := 10
const COLLECT_S := 5.0
const RATE_TOLERANCE := 0.2

func _init() -> void:
	id = "T22"
	title = "Multi-device"
	requires = PackedStringArray(["peripheral", "second_peripheral"])
	start_state = &"disconnected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	var first: String = ctx.peripheral.get("address", "")
	var second: String = ctx.second.get("address", "")
	if await _connect_both(ctx, found, first, second):
		await _read_interleaved(ctx, found, [first, second])
		await _stream_both(ctx, found, [first, second])
	if ctx.is_linked(second):
		found.succeeded(await ctx.client.disconnect_device(ctx.client.manager.get_device(second)), "disconnecting the second peripheral")
	return found.result()

## Whether both peripherals are connected and discovered, and get_connected_devices() lists both.
func _connect_both(ctx: CheckContext, found: CheckFindings, first: String, second: String) -> bool:
	if not found.succeeded(await ctx.ensure_connected(), "connecting %s" % ctx.name):
		return false
	if not found.succeeded(await ctx.ensure_connected_to(second), "connecting %s" % ctx.name2):
		return false
	var listed: Array = ctx.client.manager.get_connected_devices()
	found.detail["connected_devices"] = listed.size()
	var both := [first, second].all(func(address: String) -> bool: return listed.has(ctx.client.manager.get_device(address)))
	found.expect(listed.size() == 2 and both, "get_connected_devices() lists %d devices, not the two peripherals" % listed.size())
	return true

## READS rounds of one rw/counter_read on each address in turn.
func _read_interleaved(ctx: CheckContext, found: CheckFindings, addresses: Array) -> void:
	var counter := ctx.uuids("rw/counter_read")
	var counts := {}
	for address: String in addresses:
		counts[address] = []
	for _round in READS:
		for address: String in addresses:
			var read: Dictionary = await ctx.client.read(ctx.client.manager.get_device(address), counter[0], counter[1])
			if not found.succeeded_with_bytes(read, "reading rw/counter_read on %s" % address):
				found.detail["counters"] = counts
				return
			found.expect(CheckAnalysis.same_address(read.event.get("device_address", ""), address),
				"a read of %s reported device %s" % [address, read.event.get("device_address")])
			counts[address].append(CheckAnalysis.u32_le(read.value))
	found.detail["counters"] = counts
	for address: String in addresses:
		var values: Array = counts[address]
		for index in range(1, values.size()):
			var wanted: int = (values[index - 1] + 1) & 0xFFFFFFFF
			if not found.expect(values[index] == wanted, "%s counted %d, then %d, not %d" % [address, values[index - 1], values[index], wanted]):
				break

## Both streams over one window, each judged on its own.
func _stream_both(ctx: CheckContext, found: CheckFindings, addresses: Array) -> void:
	var stream := ctx.uuids("gdble_extras/stream")
	var routes := []
	for address: String in addresses:
		if not found.succeeded(await ctx.start_stream(CheckContext.STREAM_INTERVAL_MS, CheckContext.STREAM_LEN, ctx.client.manager.get_device(address)),
				"starting the stream on %s" % address):
			return
		if not found.succeeded_with(await ctx.client.subscribe(ctx.client.manager.get_device(address), stream[0], stream[1]), null,
				"subscribing to %s's stream" % address):
			return
		routes.append([address, stream[0], stream[1]])
	var samples: Array = await ctx.client.collect_each(routes, COLLECT_S)
	var judged := {}
	for index in addresses.size():
		var address: String = addresses[index]
		found.succeeded_with(await ctx.client.unsubscribe(ctx.client.manager.get_device(address), stream[0], stream[1]), null,
			"unsubscribing from %s's stream" % address)
		found.succeeded(await ctx.gdble(&"stream_stop", PackedByteArray(), ctx.client.manager.get_device(address)), "stopping the stream on %s" % address)
		var analysis := CheckAnalysis.analyze_stream(samples[index], CheckContext.STREAM_HZ, RATE_TOLERANCE)
		judged[address] = analysis
		found.expect(analysis.ok, "in %s s %s's stream had %d gaps, %d duplicates and %d reordered samples, at %.2f Hz; wanted none, at %.1f Hz ± %d%%" % [
			COLLECT_S, address, analysis.gaps, analysis.duplicates, analysis.reordered, analysis.rate_hz, CheckContext.STREAM_HZ,
			roundi(RATE_TOLERANCE * 100.0)])
	found.detail["streams"] = judged
