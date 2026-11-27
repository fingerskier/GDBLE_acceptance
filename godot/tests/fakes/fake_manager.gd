extends Node
## Test double for GDBLE's BluetoothManager, with the calls the vendored explorer and the shell
## make. live_count counts the live instances, so tests can prove that two modes' managers never
## coexist. Devices model the shell's teardown surface: `disconnected` and a zero-argument
## disconnect().

signal ble_event(event: Dictionary)

## Instances alive now, across every test: counted from construction until destruction has
## finished, as a real BluetoothManager's core worker runs from its constructor until freeing
## the manager has joined it.
static var live_count := 0

## When true, devices accept disconnect() but never report `disconnected`.
var never_disconnect := false
## Milliseconds that freeing this manager blocks the main thread, as freeing a real
## BluetoothManager does while it joins its core worker.
var free_delay_ms := 0
## Calls on this manager and its devices, in order. Keep a reference to read it after the
## manager is freed.
var calls: Array[String] = []
var _initialized := false
var _devices := {}
var _last_id := 0
var _scan_id := 0

func _init() -> void:
	live_count += 1

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		if free_delay_ms > 0:
			OS.delay_msec(free_delay_ms)
		live_count -= 1

func initialize() -> int:
	calls.append("initialize")
	_initialized = true
	var id := _next_id()
	ble_event.emit(_event(&"initialize", &"succeeded", id, {"name": "Fake adapter", "address": null}))
	return id

func is_initialized() -> bool:
	return _initialized

func start_scan(_timeout_seconds: float) -> int:
	calls.append("start_scan")
	_scan_id = _next_id()
	ble_event.emit(_event(&"scan", &"started", _scan_id))
	return _scan_id

## Like GDBLE: returns the running scan's ID, or 0 when no scan is running.
func stop_scan() -> int:
	calls.append("stop_scan")
	var id := _scan_id
	if id != 0:
		_scan_id = 0
		ble_event.emit(_event(&"scan", &"succeeded", id, "stopped"))
	return id

func get_or_create_device(address: String) -> Device:
	var key := address.strip_edges().to_lower()
	if not _devices.has(key):
		_devices[key] = Device.new(self, address.strip_edges())
	return _devices[key]

func get_connected_devices() -> Array:
	return _devices.values().filter(func(device): return device.connected)

## Test setup: a device that is already connected.
func add_connected_device(address: String) -> Device:
	var device := get_or_create_device(address)
	device.connected = true
	return device

func _next_id() -> int:
	_last_id += 1
	return _last_id

func _event(operation: StringName, phase: StringName, id: int, data = null) -> Dictionary:
	return {
		"operation": operation, "phase": phase, "operation_id": id,
		"terminal": phase in [&"succeeded", &"failed", &"cancelled"],
		"device_address": "", "service_uuid": "", "characteristic_uuid": "", "data": data,
		"error": {"code": "", "message": "", "retryable": false, "details": {}},
	}


class Device extends RefCounted:
	signal disconnected

	var address := ""
	var connected := false
	## Like the manager's switch, for this device alone.
	var never_disconnect := false
	var _manager: WeakRef

	func _init(owner: Node, device_address: String) -> void:
		_manager = weakref(owner)
		address = device_address

	## GDBLE's BleDevice shadows Object.disconnect(signal, callable) with a zero-argument
	## disconnect request. With arguments, this keeps Object's behaviour. Unlike BleDevice it
	## returns nothing (an override must keep Object's signature), and it reports
	## `disconnected` before returning: stricter than GDBLE, which reports it later, so a
	## caller that connects too late misses it.
	@warning_ignore("native_method_override")
	func disconnect(signal_name: StringName = &"", callable: Callable = Callable()) -> void:
		if signal_name != &"":
			super.disconnect(signal_name, callable)
			return
		var manager = _manager.get_ref()
		if manager == null:
			return
		manager.calls.append("disconnect " + address)
		if manager.never_disconnect or never_disconnect:
			return
		connected = false
		disconnected.emit()
