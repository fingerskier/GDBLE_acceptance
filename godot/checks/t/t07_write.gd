extends "res://checks/acceptance_check.gd"
## T07, write with response (spec 7.5). PAYLOAD_SIZE random bytes are written to rw/read_write with
## response: the write succeeds, characteristic_written fires once for rw/read_write, and reading
## it back gives the same bytes.

const CheckFindings = preload("res://checks/check_findings.gd")
const SignalLog = preload("res://checks/signal_log.gd")

const PAYLOAD_SIZE := 16

func _init() -> void:
	id = "T07"
	title = "Write with response"
	requires = PackedStringArray(["peripheral"])
	start_state = &"connected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_connected(), "connecting"):
		return found.result()
	var signals := SignalLog.new(ctx.clock)
	signals.listen(ctx.device, [&"characteristic_written"])
	var target := ctx.uuids("rw/read_write")
	var payload := _random_bytes(PAYLOAD_SIZE)
	found.detail["written"] = payload
	if not found.succeeded(await ctx.client.write(ctx.device, target[0], target[1], payload, true), "writing rw/read_write with response"):
		return found.result()
	var written := signals.count(&"characteristic_written", target[1])
	found.expect(written == 1, "characteristic_written fired %d times for rw/read_write, not once" % written)
	found.succeeded_with(await ctx.client.read(ctx.device, target[0], target[1]), payload, "reading rw/read_write back")
	return found.result()

## `size` random bytes, so no repeat reads back a value an earlier one left.
func _random_bytes(size: int) -> PackedByteArray:
	var random := RandomNumberGenerator.new()
	random.randomize()
	var bytes := PackedByteArray()
	bytes.resize(size)
	for index in size:
		bytes[index] = random.randi_range(0, 255)
	return bytes
