extends "res://checks/acceptance_check.gd"
## T19, connection failure (spec 7.5). gdble go_silent with SILENCE_S, a little-endian u16, makes
## the peripheral drop the link and stop advertising for that long.
## - Once the link is down (within CheckContext.DROP_WITHIN_S), a plain connect_device() must
##   fail within CONNECT_FAILS_WITHIN_S with one of FAILURE_CODES and fire connection_failed once,
##   leaving the device disconnected (detail.connect). GDBLE ends a connect at its own 30 s
##   deadline (TIMEOUT), so the client waits CONNECT_TIMEOUT_S. This connect is deliberately not
##   reconnect_device(): its scan would find nothing to connect to while the peripheral is silent.
## - RECONNECT_AFTER_S after the command, past the silence, connecting works again: a fresh
##   sighting, R-P3-12 (detail.reconnected_ms, from the command).
## Three repeats, which must all pass; the next preparation discovers on the new link.

const CheckFindings = preload("res://checks/check_findings.gd")
const SignalLog = preload("res://checks/signal_log.gd")

const SILENCE_S := 40
const CONNECT_TIMEOUT_S := 36.0
const CONNECT_FAILS_WITHIN_S := 35.0
const RECONNECT_AFTER_S := 42.0
const FAILURE_CODES := ["CONNECTION_FAILED", "TIMEOUT"]

func _init() -> void:
	id = "T19"
	title = "Connection failure"
	requires = PackedStringArray(["peripheral"])
	start_state = &"connected"
	repeat = 3
	timeout_s = 120.0

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_connected(), "connecting"):
		return found.result()
	var address: String = ctx.peripheral.get("address", "")
	var silence := PackedByteArray([SILENCE_S & 0xFF, (SILENCE_S >> 8) & 0xFF])
	if not found.succeeded(await ctx.gdble(&"go_silent", silence), "gdble go_silent"):
		return found.result()
	var commanded := ctx.clock.now_ms()
	var dropped := await ctx.wait_until(func() -> bool: return not ctx.is_linked(address), CheckContext.DROP_WITHIN_S)
	if not found.expect(dropped, "the peripheral was still connected %s s after go_silent" % CheckContext.DROP_WITHIN_S):
		return found.result()
	var signals := SignalLog.new(ctx.clock)
	signals.listen(ctx.client.manager.get_device(address), [&"connection_failed"])
	var started := ctx.clock.now_ms()
	var attempt: Dictionary = await ctx.client.connect_device(address, CONNECT_TIMEOUT_S)
	var took_ms := ctx.clock.now_ms() - started
	_judge_attempt(ctx, found, signals, address, attempt, took_ms)
	await ctx.clock.sleep(maxf(0.0, RECONNECT_AFTER_S - (ctx.clock.now_ms() - commanded) / 1000.0))
	if found.succeeded(await ctx.client.reconnect_device(address), "connecting after the silence"):
		found.detail["reconnected_ms"] = ctx.clock.now_ms() - commanded
	return found.result()

## The connect while the peripheral is silent: refused in time, with connection_failed, and no link.
func _judge_attempt(ctx: CheckContext, found: CheckFindings, signals: SignalLog, address: String, attempt: Dictionary, took_ms: int) -> void:
	var code: String = attempt.error.code
	found.detail["connect"] = {"code": code, "ms": took_ms}
	if attempt.ok:
		found.note("connecting while the peripheral was silent succeeded; expected %s" % " or ".join(FAILURE_CODES))
	elif not FAILURE_CODES.has(code):
		found.succeeded(attempt, "connecting while the peripheral was silent") # Notes its code.
	found.expect(took_ms <= CONNECT_FAILS_WITHIN_S * 1000.0,
		"connecting while the peripheral was silent took %d ms, not at most %s s" % [took_ms, CONNECT_FAILS_WITHIN_S])
	var failed := signals.args_of(&"connection_failed").size()
	found.expect(failed == 1, "connection_failed was emitted %d times, not once" % failed)
	found.expect(not ctx.is_linked(address), "is_connected() is true after the failed connect")
