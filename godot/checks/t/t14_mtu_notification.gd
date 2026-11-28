extends "res://checks/acceptance_check.gd"
## T14, MTU-sized notification (spec 7.5). btleplug's set_notification_payload stores PAYLOAD_SIZE
## bytes, byte i being (i * PATTERN_STEP) % 256: spec 6.3 keeps every notification the checks rely
## on within 180 bytes, which iOS's usual MTU of 185 carries whole. notify/configurable_notify is
## subscribed, and btleplug's start_notifications has the firmware notify that payload every
## ProfileGen.LIMITS.notification_interval_ms: the first value within WINDOW_S equals it, byte for
## byte. Then btleplug's stop_notifications, and an unsubscribe.

const CheckAnalysis = preload("res://checks/analysis.gd")
const CheckFindings = preload("res://checks/check_findings.gd")

const PAYLOAD_SIZE := 180
const PATTERN_STEP := 7
## Long enough for the first notification, a notification interval after the command, to arrive.
const WINDOW_S := 2.5

func _init() -> void:
	id = "T14"
	title = "MTU-sized notification"
	requires = PackedStringArray(["peripheral"])
	start_state = &"connected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_connected(), "connecting"):
		return found.result()
	var payload := PackedByteArray()
	payload.resize(PAYLOAD_SIZE)
	for index in PAYLOAD_SIZE:
		payload[index] = (index * PATTERN_STEP) % 256
	if not found.succeeded(await ctx.btleplug(&"set_notification_payload", payload), "setting the notification payload"):
		return found.result()
	var target := ctx.uuids("notify/configurable_notify")
	var subscribed: Dictionary = await ctx.client.subscribe(ctx.device, target[0], target[1])
	found.succeeded_with(subscribed, null, "subscribing to notify/configurable_notify")
	if not subscribed.ok:
		return found.result()
	if not found.succeeded(await ctx.btleplug(&"start_notifications"), "starting btleplug's notifications"):
		return found.result()
	var values: Array = await ctx.client.collect(ctx.peripheral.get("address", ""), target[0], target[1], WINDOW_S)
	found.succeeded(await ctx.btleplug(&"stop_notifications"), "stopping btleplug's notifications")
	found.succeeded_with(await ctx.client.unsubscribe(ctx.device, target[0], target[1]), null, "unsubscribing")
	found.detail["received"] = values.size()
	if not found.expect(not values.is_empty(), "no notification arrived within %s s" % WINDOW_S):
		return found.result()
	var first: PackedByteArray = values[0].data
	found.detail["first_size"] = first.size()
	var differs_at := CheckAnalysis.first_difference(first, payload)
	found.expect(differs_at < 0, "the first notification held %d bytes, which differ from the %d-byte payload from byte %d on" % [
		first.size(), payload.size(), differs_at])
	return found.result()
