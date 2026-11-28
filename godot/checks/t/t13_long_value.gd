extends "res://checks/acceptance_check.gd"
## T13, long value (spec 7.5). ProfileGen.LIMITS.long_value_size bytes, byte i being
## i % PATTERN_MODULUS, are written to rw/long_value with response, which takes a long write
## (prepare and execute requests), and read back, which takes read blob requests: the bytes are
## identical.

const CheckAnalysis = preload("res://checks/analysis.gd")
const CheckFindings = preload("res://checks/check_findings.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")

const PATTERN_MODULUS := 251

func _init() -> void:
	id = "T13"
	title = "Long value"
	requires = PackedStringArray(["peripheral"])
	start_state = &"connected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_connected(), "connecting"):
		return found.result()
	var payload := PackedByteArray()
	payload.resize(ProfileGen.LIMITS.long_value_size)
	for index in payload.size():
		payload[index] = index % PATTERN_MODULUS
	found.detail["size"] = payload.size()
	var target := ctx.uuids("rw/long_value")
	if not found.succeeded(await ctx.client.write(ctx.device, target[0], target[1], payload, true), "writing rw/long_value with response"):
		return found.result()
	var read: Dictionary = await ctx.client.read(ctx.device, target[0], target[1])
	if found.succeeded_with_bytes(read, "reading rw/long_value back"):
		var back: PackedByteArray = read.value
		found.detail["read_size"] = back.size()
		var differs_at := CheckAnalysis.first_difference(back, payload)
		found.expect(differs_at < 0, "rw/long_value read back %d bytes, which differ from the %d written from byte %d on" % [
			back.size(), payload.size(), differs_at])
	return found.result()
