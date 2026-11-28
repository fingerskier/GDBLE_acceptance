extends "res://checks/acceptance_check.gd"
## T15, error paths (spec 7.5). Four reads fail as GDBLE documents, and each fires
## operation_failed("read_characteristic"):
## - rw/error_char, which the firmware refuses with ATT error ProfileGen.LIMITS.error_att_code:
##   READ_FAILED. Its error, message and details, is recorded for whatever ATT detail the platform
##   adds.
## - ProfileGen.PROBES.absent_characteristic in the rw service: CHARACTERISTIC_NOT_FOUND.
## - MALFORMED_UUID as the characteristic: INVALID_UUID, refused before anything is sent.
## - rw/static_read after disconnect_device(): NOT_CONNECTED.
## T15 leaves the peripheral disconnected; the next preparation connects again (R-P3-12).

const CheckFindings = preload("res://checks/check_findings.gd")
const SignalLog = preload("res://checks/signal_log.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")

const MALFORMED_UUID := "not-a-uuid"

func _init() -> void:
	id = "T15"
	title = "Error paths"
	requires = PackedStringArray(["peripheral"])
	start_state = &"connected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_connected(), "connecting"):
		return found.result()
	var signals := SignalLog.new(ctx.clock)
	signals.listen(ctx.device, [&"operation_failed"])
	var rw: String = ProfileGen.SERVICES.rw
	var absent: String = ProfileGen.PROBES.absent_characteristic
	var error_char := ctx.uuids("rw/error_char")
	# Each read's result, by what it reads.
	var reads := {}
	reads["rw/error_char"] = await ctx.client.read(ctx.device, error_char[0], error_char[1])
	found.failed_with(reads["rw/error_char"], "READ_FAILED", "reading rw/error_char")
	reads["absent"] = await ctx.client.read(ctx.device, rw, absent)
	found.failed_with(reads["absent"], "CHARACTERISTIC_NOT_FOUND", "reading %s in the rw service" % absent)
	reads["malformed"] = await ctx.client.read(ctx.device, rw, MALFORMED_UUID)
	found.failed_with(reads["malformed"], "INVALID_UUID", "reading characteristic \"%s\"" % MALFORMED_UUID)
	if found.succeeded(await ctx.client.disconnect_device(ctx.device), "disconnecting"):
		var fixed := ctx.uuids("rw/static_read")
		reads["disconnected"] = await ctx.client.read(ctx.device, fixed[0], fixed[1])
		found.failed_with(reads["disconnected"], "NOT_CONNECTED", "reading rw/static_read while disconnected")
	var errors := {}
	var failed := 0
	for key: String in reads:
		errors[key] = reads[key].error
		if not reads[key].ok:
			failed += 1
	found.detail["reads"] = errors
	var fired := signals.count(&"operation_failed", "read_characteristic")
	found.detail["operation_failed"] = fired
	found.expect(fired == failed, "operation_failed fired %d times for read_characteristic, for %d failed reads" % [fired, failed])
	return found.result()
