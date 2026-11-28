extends "res://checks/acceptance_check.gd"
## A fake check that swaps the session's BLE manager again and again through fresh_client(), as
## T02 and T23 do twice per repeat, so a test can stop its mode in the middle of a swap (carries
## item 3). Not a test file: the runner only loads test_*.gd.

var started := false
var swaps := 0

func _init(check_id := "S1") -> void:
	id = check_id
	title = "Swaps managers"
	requires = PackedStringArray(["peripheral"])
	repeat = 1
	timeout_s = 100000.0

func run(ctx: CheckContext) -> CheckResult:
	started = true
	for _swap in 400:
		var made = await ctx.fresh_client()
		if made == null:
			return CheckResult.fail(CheckResult.HARNESS_ERROR, {"reason": "no manager"})
		swaps += 1
		await ctx.clock.sleep(0.2)
	return CheckResult.ok()
