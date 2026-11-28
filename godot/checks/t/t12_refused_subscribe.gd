extends "res://checks/acceptance_check.gd"
## T12, refused subscribe (spec 7.5). The firmware refuses every write to notify/refused_notify's
## CCC (ATT error ProfileGen.LIMITS.refused_ccc_att_code), so subscribing fails with
## EXPECTED_CODE, and operation_failed fires. The run passes on that code only. Another one is
## recorded and fails the run; spec 7.8 has results/README.md document a platform whose code
## differs, through CheckRunner's known_failing list, which Tasks 7 and 9 supply. The link
## survives: the device stays connected, and rw/static_read then reads its value.

const CheckFindings = preload("res://checks/check_findings.gd")
const SignalLog = preload("res://checks/signal_log.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")

const EXPECTED_CODE := "SUBSCRIBE_FAILED"

func _init() -> void:
	id = "T12"
	title = "Refused subscribe"
	requires = PackedStringArray(["peripheral"])
	start_state = &"connected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_connected(), "connecting"):
		return found.result()
	var signals := SignalLog.new(ctx.clock)
	signals.listen(ctx.device, [&"operation_failed"])
	var refused := ctx.uuids("notify/refused_notify")
	var outcome: Dictionary = await ctx.client.subscribe(ctx.device, refused[0], refused[1])
	found.detail["subscribe_error"] = outcome.error
	found.failed_with(outcome, EXPECTED_CODE, "subscribing to notify/refused_notify")
	if not outcome.ok:
		var fired := signals.count(&"operation_failed", "subscribe_characteristic")
		found.expect(fired == 1, "operation_failed fired %d times for the refused subscribe, not once" % fired)
	found.expect(ctx.device != null and ctx.device.is_connected(), "the device is no longer connected after the refused subscribe")
	var fixed := ctx.uuids("rw/static_read")
	found.succeeded_with(await ctx.client.read(ctx.device, fixed[0], fixed[1]), ProfileGen.CHARS["rw/static_read"].value,
		"reading rw/static_read after the refused subscribe")
	return found.result()
