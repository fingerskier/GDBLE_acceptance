extends "res://checks/acceptance_check.gd"
## T06, read (spec 7.5). rw/static_read reads the profile's fixed value (01 02 03 04), and
## characteristic_read fires with its UUID and that value. Two reads of rw/counter_read give
## consecutive numbers: the firmware counts its reads in a little-endian u32.

const CheckAnalysis = preload("res://checks/analysis.gd")
const CheckFindings = preload("res://checks/check_findings.gd")
const SignalLog = preload("res://checks/signal_log.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")

func _init() -> void:
	id = "T06"
	title = "Read"
	requires = PackedStringArray(["peripheral"])
	start_state = &"connected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_connected(), "connecting"):
		return found.result()
	var signals := SignalLog.new(ctx.clock)
	signals.listen(ctx.device, [&"characteristic_read"])
	var fixed := ctx.uuids("rw/static_read")
	var expected: PackedByteArray = ProfileGen.CHARS["rw/static_read"].value
	var read: Dictionary = await ctx.client.read(ctx.device, fixed[0], fixed[1])
	found.succeeded_with(read, expected, "reading rw/static_read")
	if read.ok:
		found.detail["static_read"] = read.value
		found.expect(signals.args_of(&"characteristic_read").has([fixed[1], read.value]),
			"characteristic_read was not emitted with rw/static_read's UUID and the value read: %s" % [signals.args_of(&"characteristic_read")])
	var counter := ctx.uuids("rw/counter_read")
	var first: Dictionary = await ctx.client.read(ctx.device, counter[0], counter[1])
	var second: Dictionary = await ctx.client.read(ctx.device, counter[0], counter[1])
	var both := found.succeeded_with_bytes(first, "the first read of rw/counter_read")
	both = found.succeeded_with_bytes(second, "the second read of rw/counter_read") and both
	if both:
		var first_count := CheckAnalysis.u32_le(first.value)
		var second_count := CheckAnalysis.u32_le(second.value)
		found.detail["counter"] = [first_count, second_count]
		found.expect(second_count == (first_count + 1) & 0xFFFFFFFF,
			"rw/counter_read read %d, then %d, not %d" % [first_count, second_count, first_count + 1])
	return found.result()
