extends "res://checks/acceptance_check.gd"
## T04, connect (spec 7.5). It starts disconnected. After any disconnect, CoreBluetooth connects
## again only after a fresh sighting (R-P3-12), so T04 connects with client.reconnect_device(): a
## sighting, stop_scan(), then get_or_create_device() and connect_async(). That connect must emit
## device_connecting, connected and device_connected, in that order, and is_connected(),
## get_address(), get_name(), get_device() and get_connected_devices() must then agree. Connecting
## again gives "already_connected", and the Manager's connect_device() alias returns the handle
## get_device() does. T04 leaves the peripheral connected; the next preparation resets it.

const CheckFindings = preload("res://checks/check_findings.gd")
const SignalLog = preload("res://checks/signal_log.gd")

## A connect's signals, in the order GDBLE emits them: the Manager's at connect/started, then the
## device's and the Manager's at connect/succeeded.
const CONNECT_SIGNALS := [&"device_connecting", &"connected", &"device_connected"]

func _init() -> void:
	id = "T04"
	title = "Connect"
	requires = PackedStringArray(["peripheral"])
	start_state = &"disconnected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_client(), "initialize()"):
		return found.result()
	var address: String = ctx.peripheral.get("address", "")
	if not await _connect(ctx, found, address):
		return found.result()
	var again: Dictionary = await ctx.client.connect_device(address)
	if found.succeeded(again, "connecting again"):
		found.expect(again.event.get("data") == "already_connected",
			"connecting again reported %s, not \"already_connected\"" % [again.event.get("data")])
	var alias = ctx.client.manager.connect_device(address)
	found.expect(alias != null and alias == ctx.client.manager.get_device(address),
		"the Manager's connect_device() alias did not return get_device()'s handle")
	return found.result()

## The first connect and what must hold after it. Returns whether it connected. Its handles end
## with it, so none is kept across a later wait (R-P3-22).
func _connect(ctx: CheckContext, found: CheckFindings, address: String) -> bool:
	var signals := _watch(ctx, found, address)
	var linked: Dictionary = await ctx.client.reconnect_device(address)
	if not found.succeeded(linked, "connecting"):
		return false
	found.expect(linked.event.get("data") == null,
		"the connect reported %s, as if the peripheral had stayed connected" % [linked.event.get("data")])
	var order := []
	for entry: Dictionary in signals.entries:
		if entry.name == &"connected" or _same_address(entry.args[0], address):
			order.append(entry.name)
	found.detail["connect_signals"] = order
	found.expect(order == CONNECT_SIGNALS, "the connect emitted %s, not %s" % [order, CONNECT_SIGNALS])
	_agree(ctx, found, address, linked.value)
	return true

## Records the Manager's connect signals, and the connected signal of the one handle the Manager
## keeps for `address`, which the connect then uses. The handle isn't kept (R-P3-22).
func _watch(ctx: CheckContext, found: CheckFindings, address: String) -> SignalLog:
	var signals := SignalLog.new(ctx.clock)
	signals.listen(ctx.client.manager, [&"device_connecting", &"device_connected"])
	var handle = ctx.client.manager.get_or_create_device(address)
	if handle != null: # Else the connect reports the resolve_device failure.
		found.expect(not handle.is_connected(), "%s was connected before T04 connected it" % address)
		signals.listen(handle, [&"connected"])
	return signals

## is_connected(), get_address(), get_name(), get_device() and get_connected_devices() agree about
## `handle`, the device the connect returned.
func _agree(ctx: CheckContext, found: CheckFindings, address: String, handle) -> void:
	var manager := ctx.client.manager
	if not found.expect(handle != null and handle == manager.get_device(address), "get_device() is not the handle the connect returned"):
		return
	found.expect(handle.is_connected(), "is_connected() is false after connect/succeeded")
	found.expect(_same_address(handle.get_address(), address), "get_address() is %s, not %s" % [handle.get_address(), address])
	found.expect(handle.get_name() == ctx.name, "get_name() is %s, not %s" % [handle.get_name(), ctx.name])
	found.expect(manager.get_connected_devices().has(handle), "get_connected_devices() does not include the device")

## GDBLE keeps device identities trimmed and lowercase; display addresses may keep their case.
func _same_address(one, other: String) -> bool:
	return str(one).strip_edges().to_lower() == other.strip_edges().to_lower()
