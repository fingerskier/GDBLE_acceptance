extends "res://checks/acceptance_check.gd"
## T21, soak (spec 7.5): CYCLES cycles of connect, discover, read and disconnect. It passes when at
## least MIN_PASSED cycles had every step succeed, the read giving rw/static_read's value.
## detail.cycles_passed counts those cycles, detail.failures names each failed cycle's step and
## error, and detail.slowest_cycle_ms is the longest cycle.
## - Each cycle connects with client.reconnect_device(), as after a disconnect CoreBluetooth
##   connects again only after a fresh sighting (R-P3-12), then discovers on the new link.
## - A cycle that fails part-way is disconnected before the next one, outside the count.
##
## Budget: timeout_s = CYCLES × CYCLE_ALLOWANCE_S = 1200 s, the 20 minute cap. A healthy cycle on
## a real stack takes about 1–5 s when the scan reports the sighting:
## - the sighting, the scan's stop and the connect, about 0.3–1.2 s. The Pico W advertises every
##   30–60 ms from the moment a link drops (main.c's ADV_INTERVAL_MIN/MAX; ProfileGen has no
##   advertising interval);
## - discovery of the profile's seven services with their characteristics and descriptors, some
##   40–60 ATT round trips at a 15–50 ms connection interval, about 0.6–3 s;
## - a read and a disconnect, under 0.6 s.
## When it doesn't (R-P3-30, predicted on CoreBluetooth, where every cycle's sighting would go
## unreported), reconnect_device() waits out its 10 s scan window before it connects, so a cycle
## takes about 11–15 s. Fifty cycles then take 50–250 s, or 550–750 s unreported. CYCLE_ALLOWANCE_S
## is 4.8× a reported cycle's slow end but only 1.6× an unreported one's; three times would need
## 37 minutes. It is an average: the two cycles that may fail can each take up to about 85 s (the
## 10 s scan, a step that waits out its 35 s call timeout, then a cleanup disconnect that does too),
## and an unreported run still fits, 48 × 15 s + 2 × 85 s = 890 s. With the peripheral gone, each
## cycle waits 10 s plus GDBLE's 30 s connect deadline, so T21 ends with HARNESS_TIMEOUT: it fails
## either way.

const CheckAnalysis = preload("res://checks/analysis.gd")
const CheckFindings = preload("res://checks/check_findings.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")

const CYCLES := 50
const MIN_PASSED := 48
const CYCLE_ALLOWANCE_S := 24.0

func _init() -> void:
	id = "T21"
	title = "Soak"
	requires = PackedStringArray(["peripheral"])
	start_state = &"disconnected"
	repeat = 1
	timeout_s = CYCLES * CYCLE_ALLOWANCE_S

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_client(), "initialize()"):
		return found.result()
	var address: String = ctx.peripheral.get("address", "")
	var passed := 0
	var failures := []
	var slowest_ms := 0
	for cycle in range(1, CYCLES + 1):
		var started := ctx.clock.now_ms()
		var failure: Dictionary = await _cycle(ctx, address)
		slowest_ms = maxi(slowest_ms, ctx.clock.now_ms() - started)
		if failure.is_empty():
			passed += 1
			continue
		failure["cycle"] = cycle
		failures.append(failure)
		if ctx.is_linked(address):
			await ctx.client.disconnect_device(ctx.client.manager.get_device(address))
	found.detail["cycles_passed"] = passed
	found.detail["slowest_cycle_ms"] = slowest_ms
	if not failures.is_empty():
		found.detail["failures"] = failures
	if passed < MIN_PASSED:
		found.note("%d of %d cycles passed, not at least %d" % [passed, CYCLES, MIN_PASSED], failures[0].error.code)
	return found.result()

## One cycle: {} when every step succeeded, else {stage, error} of the first step that didn't.
func _cycle(ctx: CheckContext, address: String) -> Dictionary:
	var linked: Dictionary = await ctx.client.reconnect_device(address)
	if not linked.ok:
		return {"stage": "connecting", "error": linked.error}
	var discovered: Dictionary = await ctx.client.discover(ctx.client.manager.get_device(address))
	if not discovered.ok:
		return {"stage": "discovering", "error": discovered.error}
	var fixed := ctx.uuids("rw/static_read")
	var read: Dictionary = await ctx.client.read(ctx.client.manager.get_device(address), fixed[0], fixed[1])
	if not read.ok:
		return {"stage": "reading", "error": read.error}
	var expected: PackedByteArray = ProfileGen.CHARS["rw/static_read"].value
	if not CheckAnalysis.same_value(read.value, expected):
		var message := "rw/static_read gave %s, not %s" % [read.value, expected]
		return {"stage": "reading", "error": {"code": CheckResult.MISMATCH, "message": message, "retryable": false, "details": {}}}
	var unlinked: Dictionary = await ctx.client.disconnect_device(ctx.client.manager.get_device(address))
	if not unlinked.ok:
		return {"stage": "disconnecting", "error": unlinked.error}
	return {}
