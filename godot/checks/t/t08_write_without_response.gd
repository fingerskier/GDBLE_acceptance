extends "res://checks/acceptance_check.gd"
## T08, write without response (spec 7.5). WRITE_COUNT writes without response to
## rw/write_without_resp, write i being [i, FILLER], each awaited to its terminal event. The
## firmware logs each such write by its first byte, a sequence number, so rw/write_log then reads a
## count of WRITE_COUNT, a last sequence number of WRITE_COUNT - 1 and none out of order: the
## profile documents no drops.

const CheckAnalysis = preload("res://checks/analysis.gd")
const CheckFindings = preload("res://checks/check_findings.gd")

const WRITE_COUNT := 50
const FILLER := 0xEE

func _init() -> void:
	id = "T08"
	title = "Write without response"
	requires = PackedStringArray(["peripheral"])
	start_state = &"connected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_connected(), "connecting"):
		return found.result()
	var target := ctx.uuids("rw/write_without_resp")
	for sequence in WRITE_COUNT:
		var written: Dictionary = await ctx.client.write(ctx.device, target[0], target[1], PackedByteArray([sequence, FILLER]), false)
		if not found.succeeded(written, "write %d without response" % sequence):
			return found.result()
	var log_char := ctx.uuids("rw/write_log")
	var read: Dictionary = await ctx.client.read(ctx.device, log_char[0], log_char[1])
	if found.succeeded_with_bytes(read, "reading rw/write_log"):
		var write_log := CheckAnalysis.parse_write_log(read.value)
		found.detail["write_log"] = write_log
		var wanted := {"count": WRITE_COUNT, "last_seq": WRITE_COUNT - 1, "out_of_order": 0}
		found.expect(write_log == wanted, "rw/write_log reads %s, not %s" % [write_log, wanted])
	return found.result()
