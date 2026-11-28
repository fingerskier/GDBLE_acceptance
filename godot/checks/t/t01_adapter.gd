extends "res://checks/acceptance_check.gd"
## T01, adapter (spec 7.5). On a fresh, uninitialized manager, initialize() succeeds with
## adapter_initialized(true) and initialize/succeeded, while a second initialize() submitted right
## after it, so while the first is in progress, fails with BUSY. Then is_initialized() holds,
## get_adapter_info() has name and address, and set_debug_mode()/is_debug_mode() round-trip.
##
## Results never record the host adapter's address (R-P3-26 as corrected by R-P3-46): of each
## adapter info (initialize's and get_adapter_info()'s) detail keeps only adapter_summary(), the
## name and whether the address key is there and null. GDBLE ecae959 always reports null
## (AdapterInfo::new(name, None), src/backend.rs:299); the guard is for an addon that reports one,
## as one on BlueZ could, the Pi's own Bluetooth MAC, in committed results. The address's form is no
## pass condition: only spec 7.5's presence of the key is.
##
## Each repeat takes a manager of its own with fresh_client(false), never from manager_factory
## itself, and frees it at the end, so at most one manager is ever alive (R-P3-7). T01 needs no
## peripheral.

const CheckFindings = preload("res://checks/check_findings.gd")
const SignalLog = preload("res://checks/signal_log.gd")

func _init() -> void:
	id = "T01"
	title = "Adapter"
	start_state = &"connected" # Unused: T01 needs no peripheral, so the runner prepares nothing.

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	await ctx.fresh_client(false)
	if ctx.client == null:
		found.note("manager_factory made no BLE manager; is the GDBLE extension loaded?", "NOT_INITIALIZED")
		return found.result()
	found.expect(not ctx.client.manager.is_initialized(), "a fresh manager reports is_initialized() before initialize()")
	var signals := SignalLog.new(ctx.clock)
	signals.listen(ctx.client.manager, [&"adapter_initialized"])
	# Back to back, so the second arrives while the first is in progress. GDBLE's core refuses it
	# as soon as it sees it, before the first can end, so the second's terminal event comes first,
	# and each wait opens before its own terminal event arrives (BleClient.await_request()).
	var first_id: int = ctx.client.manager.initialize()
	var second_id: int = ctx.client.manager.initialize()
	var second: Dictionary = await ctx.client.await_request(second_id, &"initialize")
	var first: Dictionary = await ctx.client.await_request(first_id, &"initialize")
	if found.succeeded(first, "initialize()"):
		found.detail["adapter"] = adapter_summary(first.value)
	found.failed_with(second, "BUSY", "a second initialize() while the first is in progress")
	found.expect(signals.args_of(&"adapter_initialized").any(func(args: Array) -> bool: return args[0] == true),
		"adapter_initialized(true) was not emitted")
	found.expect(ctx.client.manager.is_initialized(), "is_initialized() is false after initialize/succeeded")
	var info: Dictionary = ctx.client.manager.get_adapter_info()
	found.detail["adapter_info"] = adapter_summary(info)
	found.expect(info.has("name") and info.has("address"), "get_adapter_info() lacks name or address; its keys are %s" % [info.keys()])
	_round_trip_debug_mode(ctx.client.manager, found)
	await ctx.free_client(ctx.client)
	return found.result()

## What results keep of an adapter info: {name, address_present, address_null}, never the address.
## A value that is no dictionary has neither.
static func adapter_summary(info: Variant) -> Dictionary:
	var adapter: Dictionary = info if info is Dictionary else {}
	return {"name": adapter.get("name"), "address_present": adapter.has("address"),
		"address_null": typeof(adapter.get("address")) == TYPE_NIL}

## set_debug_mode() to the opposite of is_debug_mode() and back, reading each back. The flag is
## process-wide, so it ends as it began.
func _round_trip_debug_mode(manager: Node, found: CheckFindings) -> void:
	var initial: bool = manager.is_debug_mode()
	var wanted := [not initial, initial]
	var seen := []
	for enabled: bool in wanted:
		manager.set_debug_mode(enabled)
		seen.append(manager.is_debug_mode())
	found.detail["debug_mode"] = seen
	found.expect(seen == wanted, "is_debug_mode() read %s after set_debug_mode(%s)" % [seen, wanted])
