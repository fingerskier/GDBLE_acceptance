class_name BleClient
extends Node
## Turns GDBLE's request IDs and `ble_event` dictionaries into awaitable calls, following
## docs/API_CONTRACT.md of the pinned addon:
## - Every `ble_event` is connected with CONNECT_DEFERRED, so a call stores the ID its GDBLE
##   method returned, in the ledger and as the request it waits for, before any handler runs. A
##   rejected request reports before its method returns.
## - Device work is submitted through the BleDevice, and every event is consumed from exactly
##   one stream: device work from the watched device's own `ble_event`; initialize, scan,
##   resolve_device and unsolicited (ID 0) events from the Manager, which also delivers any device
##   work that no watched device does. The Manager forwards accepted device events as well, so
##   taking both streams unfiltered would count them twice.
##
## Each call returns {ok, id, phase, value, error, event}. `event` is the terminal event and
## `error` its error dictionary, so GDBLE codes pass through unchanged. A call whose terminal event
## doesn't arrive within timeout_s (virtual seconds, CALL_TIMEOUT_S by default) gives ok = false
## and error.code = "HARNESS_TIMEOUT", with phase the last one seen for the request.
##
## A client serves one Manager for its lifetime: IDs are unique only within their Manager, and
## the ledger counts one ID space. Discovery is deduplicated for a Manager's lifetime, so a check
## that needs a fresh discovery uses a fresh client on a fresh Manager.
##
## The check runner freezes a client it abandons (freeze(), R-P3-17). From then on none of its
## calls returns, the ones in flight included, and a new call parks before it submits anything.
## Nothing unfreezes a client.

## A notification, routed to (address, service UUID, characteristic UUID). `address` is GDBLE's
## normalized device address; t_ms is the clock's time when the client got it.
signal value_received(address: String, service_uuid: String, characteristic_uuid: String, data: PackedByteArray, t_ms: int)
## An ID-0 event other than a notification: a remote disconnect, an adapter change, an
## advertisement outside any scan.
signal unsolicited(event: Dictionary)
## A wait ended. Calls await only this signal of the client's own, never a timer or another
## object's signal, so freeing the client mid-call resumes nothing; on Godot 4.2 a coroutine
## suspended on another object's signal also leaks that object.
signal _woke
## Never emitted: a frozen client's calls park on it for good.
signal _never

const EventLedger = preload("res://checks/event_ledger.gd")
const VirtualClock = preload("res://checks/virtual_clock.gd")

const HARNESS_TIMEOUT := "HARNESS_TIMEOUT"
const PERIPHERAL_NOT_FOUND := "PERIPHERAL_NOT_FOUND"
## GDBLE's one deadline: CoreOptions.operation_timeout in src/core.rs, which `guarded` applies to
## initialize, the scan's start and stop, every device operation and notifications.
const GDBLE_DEADLINE_S := 30.0
## The default wait for a call's terminal event. Spec 7.4 makes it longer than GDBLE's deadline,
## so an operation that stalls ends with GDBLE's TIMEOUT, not HARNESS_TIMEOUT.
const CALL_TIMEOUT_S := 35.0
## The ledger source of what the Manager delivers.
const MANAGER_SOURCE := "manager"
## The Manager meta naming the client it serves, by instance ID. A second client on the same
## Manager would count the first one's requests as never registered (false T20 violations), so
## setup() refuses it, even after the first client is freed: that Manager's pending requests
## still belong to it.
const CLIENT_META := &"gdble_acceptance_client"
## The operations a Manager owns: their events come from the Manager.
const MANAGER_OPERATIONS: Array[StringName] = [&"initialize", &"scan", &"resolve_device"]
## Device work: its events come from the device that does it, once watched.
const DEVICE_OPERATIONS: Array[StringName] = [
	&"connect", &"disconnect", &"discover_services", &"read", &"write", &"subscribe", &"unsubscribe",
]

## Every request this client made, and every terminal event it consumed.
var ledger: EventLedger = EventLedger.new()
## The BluetoothManager (or FakeBle.Manager) set by setup().
var manager: Node
var clock: VirtualClock

## Watched devices, by instance ID, and the ledger source of each by normalized address.
var _watched_ids := {}
var _watched := {}
## Open waits by wait ID: {done, timed_out, event, last_phase, deadline_ms}.
var _waits := {}
var _last_wait := 0
## The wait of each pending request, by request ID.
var _requests := {}
## Waits for the resolve_device failure behind a null get_or_create_device(), oldest first.
var _resolves: Array[int] = []
## scan_until's match: {wait, id, matcher}, or {} when no scan_until runs.
var _scan_match := {}
## The scan this client started and has not yet reported the end of, and that end once it came.
var _scan_id := 0
var _scan_end := {}
## Active subscriptions by normalized address: [service_uuid, characteristic_uuid] pairs, in the
## order they were made.
var _subscriptions := {}
## Running collect_each() windows by wait ID: {routes, samples}, one sample list per route.
var _collectors := {}
## Requests start_read() made whose result_of() hasn't been taken, by request ID: {id, operation,
## wait, timeout_s}.
var _started := {}
## Set for good by freeze().
var _frozen := false

## Binds the client to `bluetooth_manager` (in the tree, as GDBLE requires) and to the clock that
## times every call. A client serves one Manager, and a Manager one client (CLIENT_META): make a
## new client and Manager together.
func setup(bluetooth_manager: Node, virtual_clock: VirtualClock) -> void:
	if _frozen:
		return
	if manager != null and manager != bluetooth_manager:
		push_error("BleClient serves one Manager; create another client for another Manager")
		return
	var served_by: int = bluetooth_manager.get_meta(CLIENT_META, 0)
	if served_by != 0 and served_by != get_instance_id():
		push_error("This Manager already serves another BleClient; give each client its own Manager")
		return
	clock = virtual_clock
	if manager == null:
		manager = bluetooth_manager
		manager.set_meta(CLIENT_META, get_instance_id())
		manager.connect(&"ble_event", _on_manager_event, CONNECT_DEFERRED)

## Connects `device`'s ble_event, once and deferred. The calls watch their device themselves;
## code that submits device work directly must watch first, since a rejection reports at once.
func watch(device: RefCounted) -> void:
	if _frozen or _watched_ids.has(device.get_instance_id()):
		return
	var address := _normalized(device.call(&"get_address"))
	_watched_ids[device.get_instance_id()] = true
	_watched[address] = "device " + address
	device.connect(&"ble_event", _on_device_event.bind(_watched[address]), CONNECT_DEFERRED)

## Abandons the client for good (R-P3-17): its signals are blocked, so no call in flight returns,
## and every later call parks before it submits anything. Nothing unfreezes it.
func freeze() -> void:
	_frozen = true
	set_block_signals(true)

func is_frozen() -> bool:
	return _frozen

func initialize(timeout_s := CALL_TIMEOUT_S) -> Dictionary:
	await _halt_if_frozen()
	var id: int = manager.initialize()
	return await _request(id, &"initialize", MANAGER_SOURCE, timeout_s)

## Scans (start_scan(scan_seconds); 0 scans until stopped) until a scan/progress DeviceInfo
## satisfies `matcher`, and returns it as `value`. The scan is then stopped unless keep_scanning,
## which leaves it to stop_scan(). Without a match, ok is false and the scan is stopped: error is
## the scan's own if it failed, PERIPHERAL_NOT_FOUND if it ended, HARNESS_TIMEOUT after timeout_s.
## Its 10 s default is the discovery window (spec 7.5, T02), not a backstop for a terminal event.
## (GDScript reserves `match`, the brief's name for the first parameter.)
func scan_until(matcher: Callable, timeout_s := 10.0, scan_seconds := 0.0, keep_scanning := false) -> Dictionary:
	await _halt_if_frozen()
	var id: int = manager.start_scan(scan_seconds)
	ledger.register(id, &"scan", MANAGER_SOURCE)
	_scan_id = id
	_scan_end = {}
	var wait_id := _open_wait(timeout_s)
	_scan_match = {"wait": wait_id, "id": id, "matcher": matcher}
	var wait: Dictionary = await _wait_for(wait_id)
	_scan_match = {}
	var event: Dictionary = wait.event
	if not wait.timed_out and event.phase == &"progress":
		if not keep_scanning:
			await stop_scan()
		return _result(id, true, &"progress", event.data, _no_error(), event)
	if wait.timed_out:
		await stop_scan()
		return _timed_out(id, &"scan", wait, timeout_s)
	# The scan ended without a match, and this reports that end.
	if _scan_id == id:
		_scan_id = 0
		_scan_end = {}
	if event.error.code != "":
		return _result(id, false, event.phase, null, event.error, event)
	var detail := "the scan ended (%s) without a match" % [event.data]
	return _result(id, false, event.phase, null, _harness_error(PERIPHERAL_NOT_FOUND, detail), event)

## Stops the running scan and returns its terminal event: value "stopped", or "timeout" when it
## had ended on its own first. With no scan to stop, ok is true with id 0 and value null.
func stop_scan(timeout_s := CALL_TIMEOUT_S) -> Dictionary:
	await _halt_if_frozen()
	var id: int = manager.stop_scan()
	if id == 0:
		# Nothing runs, but this client's last scan may have ended without being reported.
		id = _scan_id
	if id == 0:
		return _result(0, true, &"", null, _no_error(), {})
	var result: Dictionary
	if id == _scan_id and not _scan_end.is_empty():
		result = _from_event(_scan_end)
	else:
		result = await _request(id, &"scan", MANAGER_SOURCE, timeout_s)
	if id == _scan_id:
		_scan_id = 0
		_scan_end = {}
	return result

## get_or_create_device(address), watch() and connect_async(). `value` is the BleDevice, or null
## when the Manager refused the address: the result then carries the resolve_device failure that
## get_or_create_device() reported in place of an ID.
func connect_device(address: String, timeout_s := CALL_TIMEOUT_S) -> Dictionary:
	await _halt_if_frozen()
	var device = manager.get_or_create_device(address)
	if device == null:
		var wait_id := _open_wait(timeout_s)
		_resolves.append(wait_id)
		var wait: Dictionary = await _wait_for(wait_id)
		_resolves.erase(wait_id)
		if wait.timed_out:
			return _timed_out(0, &"resolve_device", wait, timeout_s)
		return _from_event(wait.event)
	watch(device)
	var id: int = device.connect_async()
	var result: Dictionary = await _request(id, &"connect", _source(device), timeout_s)
	result.value = device
	return result

## The way to connect to `address` again after any disconnect, local or remote (R-P3-12).
## btleplug's CoreBluetooth backend forgets a peripheral when it disconnects and ignores a connect
## to it until a scan sees it again, so a plain connect_device() then ends with GDBLE's TIMEOUT.
## This scans until it sees `address` (scan_until's 10 s window), stops the scan, then returns
## connect_device(address, timeout_s). A scan that fails reports GDBLE's own error.
##
## When the scan reports no sighting (R-P3-30), this client's Manager may have seen the peripheral
## anyway. On CoreBluetooth, after a disconnect, GDBLE is predicted not to report an unchanged
## rediscovery on the same Manager:
## - its backend keeps the btleplug Peripheral it cached (src/backend.rs:138-140, cleared only in
##   initialize, :291), and a rediscovery's snapshot reads that object (:317);
## - btleplug dropped that object at the disconnect (corebluetooth/internal.rs:815) and built a
##   new one on rediscovery (corebluetooth/adapter.rs:58-72), so the snapshot is stale;
## - device_progress drops a DeviceInfo equal to the known one (src/core.rs:1167-1171), and only
##   initialize or teardown clears what is known (:1413), so this spans scans.
## Yet btleplug re-adds the peripheral during the scan and connects by UUID, so a connect still
## works. So with no sighting reported:
## - for an address this client's Manager never reported, no connect is tried: PERIPHERAL_NOT_FOUND;
## - otherwise exactly one connect_device(address, timeout_s) is made. Its success is returned and
##   counted in the ledger (note_reconnect_without_sighting(), in all and per address), which the
##   runner records in the run's results.
##   Its failure gives PERIPHERAL_NOT_FOUND, with the connect's code and message in error.details
##   (connect_code, connect_message).
## Also predicted: GDBLE takes a device's notifications from that same cached object
## (backend.rs:459-463), so after such a reconnect none may arrive. When results carry
## reconnects_without_sighting, read T22 and the notification checks (T09–T11, T14) with that in
## mind. All of this is unverified on hardware; T9 will confirm or refute it.
func reconnect_device(address: String, timeout_s := CALL_TIMEOUT_S) -> Dictionary:
	await _halt_if_frozen()
	var target := _normalized(address)
	var sighting: Dictionary = await scan_until(func(info: Dictionary) -> bool:
		return _normalized(str(info.get("address", ""))) == target)
	if sighting.ok:
		return await connect_device(address, timeout_s)
	if sighting.error.code != HARNESS_TIMEOUT and sighting.error.code != PERIPHERAL_NOT_FOUND:
		return sighting
	var detail := "no sighting of %s while scanning" % address
	if not _reported(target):
		return _result(sighting.id, false, sighting.phase, null, _harness_error(PERIPHERAL_NOT_FOUND, detail), sighting.event)
	var attempt: Dictionary = await connect_device(address, timeout_s)
	if attempt.ok:
		ledger.note_reconnect_without_sighting(target)
		return attempt
	var code: String = attempt.error.code
	var failed := _harness_error(PERIPHERAL_NOT_FOUND, "%s, and connecting without one failed with %s" % [detail, code],
		{"connect_code": code, "connect_message": attempt.error.message})
	return _result(attempt.id, false, attempt.phase, null, failed, attempt.event)

func discover(device, timeout_s := CALL_TIMEOUT_S) -> Dictionary:
	await _halt_if_frozen()
	watch(device)
	var id: int = device.discover_services()
	return await _request(id, &"discover_services", _source(device), timeout_s)

func read(device, service_uuid: String, characteristic_uuid: String, timeout_s := CALL_TIMEOUT_S) -> Dictionary:
	await _halt_if_frozen()
	watch(device)
	var id: int = device.read_characteristic(service_uuid, characteristic_uuid)
	return await _request(id, &"read", _source(device), timeout_s)

## read() without the wait: submits the read and opens its wait, then returns its request ID at
## once, so several requests can be in flight together (T17). Each wait is open before the next
## request is made, so a request GDBLE refuses at once still reports its own error. Pass the ID to
## result_of(), once, for what read() would have returned. A frozen client submits nothing and
## returns 0, whose result_of() never returns.
func start_read(device, service_uuid: String, characteristic_uuid: String, timeout_s := CALL_TIMEOUT_S) -> int:
	if _frozen:
		return 0
	watch(device)
	var id: int = device.read_characteristic(service_uuid, characteristic_uuid)
	_started[id] = _start(id, &"read", _source(device), timeout_s)
	return id

## The result of the request start_read() returned `id` for, as read() returns it: at once when its
## terminal event, or its timeout, has come, else when it comes.
func result_of(id: int) -> Dictionary:
	await _halt_if_frozen()
	if not _started.has(id):
		push_error("BleClient.result_of(): no started request %d, or its result was taken" % id)
		return _result(id, false, &"", null, _harness_error("INVALID_ARGUMENT", "no started request %d" % id), {})
	var ticket: Dictionary = _started[id]
	_started.erase(id)
	return await _finish(ticket)

func write(device, service_uuid: String, characteristic_uuid: String, data: PackedByteArray, with_response: bool, timeout_s := CALL_TIMEOUT_S) -> Dictionary:
	await _halt_if_frozen()
	watch(device)
	var id: int = device.write_characteristic(service_uuid, characteristic_uuid, data, with_response)
	return await _request(id, &"write", _source(device), timeout_s)

## value is null, or "already_subscribed".
func subscribe(device, service_uuid: String, characteristic_uuid: String, timeout_s := CALL_TIMEOUT_S) -> Dictionary:
	await _halt_if_frozen()
	watch(device)
	var id: int = device.subscribe_characteristic(service_uuid, characteristic_uuid)
	return await _request(id, &"subscribe", _source(device), timeout_s)

## value is null, or "already_unsubscribed".
func unsubscribe(device, service_uuid: String, characteristic_uuid: String, timeout_s := CALL_TIMEOUT_S) -> Dictionary:
	await _halt_if_frozen()
	watch(device)
	var id: int = device.unsubscribe_characteristic(service_uuid, characteristic_uuid)
	return await _request(id, &"unsubscribe", _source(device), timeout_s)

## BleDevice.disconnect(). value is null, or "already_disconnected".
func disconnect_device(device, timeout_s := CALL_TIMEOUT_S) -> Dictionary:
	await _halt_if_frozen()
	watch(device)
	var id := _submit_disconnect(device)
	return await _request(id, &"disconnect", _source(device), timeout_s)

## The subscriptions GDBLE confirmed to this client that nothing has ended since, by GDBLE's
## normalized device address: {address: [[service_uuid, characteristic_uuid], ...]}, each device's
## oldest first, as a copy. An unsubscribe or a disconnect, local or remote, ends them. The runner
## ends the ones a repeat leaves before the next repeat (CheckContext.drop_subscriptions(), R-P3-20).
func active_subscriptions() -> Dictionary:
	var active := {}
	for address: String in _subscriptions:
		if not _subscriptions[address].is_empty():
			active[address] = _subscriptions[address].duplicate(true)
	return active

## Awaits the terminal event of a request the caller made itself, such as
## manager.disconnect_device(address) or a second initialize(), from the ID its GDBLE method
## returned. `device` is the BleDevice the request went to, or null for the Manager. Call it
## before any other await after the request.
func await_request(id: int, operation: StringName, device: RefCounted = null, timeout_s := CALL_TIMEOUT_S) -> Dictionary:
	await _halt_if_frozen()
	var source := MANAGER_SOURCE
	if device != null:
		watch(device)
		source = "device " + _normalized(device.call(&"get_address"))
	return await _request(id, operation, source, timeout_s)

## The notifications routed to (address, service_uuid, characteristic_uuid) during the next
## `seconds` of virtual time, as [{t_ms, data}].
func collect(address: String, service_uuid: String, characteristic_uuid: String, seconds: float) -> Array:
	var each: Array = await collect_each([[address, service_uuid, characteristic_uuid]], seconds)
	return each[0]

## collect() for several routes over the same `seconds`: `routes` holds [address, service_uuid,
## characteristic_uuid] triples, and the result one [{t_ms, data}] list per route, in their order.
func collect_each(routes: Array, seconds: float) -> Array:
	await _halt_if_frozen()
	var wait_id := _open_wait(seconds)
	var keys := routes.map(func(route: Array) -> String: return _route(route[0], route[1], route[2]))
	_collectors[wait_id] = {"routes": keys, "samples": keys.map(func(_key: String) -> Array: return [])}
	await _wait_for(wait_id)
	var samples: Array = _collectors[wait_id].samples
	_collectors.erase(wait_id)
	return samples

## BleDevice.disconnect() returns its request ID. A GDScript double can't: Godot only lets a
## script override Object.disconnect() with its void signature, and reading the value of a void
## call is a script error. So a double offers disconnect_request() -> int for the same request.
func _submit_disconnect(device) -> int:
	if device.has_method(&"disconnect_request"):
		return device.disconnect_request()
	return device.disconnect()

func _request(id: int, operation: StringName, source: String, timeout_s: float) -> Dictionary:
	return await _finish(_start(id, operation, source, timeout_s))

## Registers a request in the ledger and opens its wait, before any handler can run. Returns what
## _finish() needs.
func _start(id: int, operation: StringName, source: String, timeout_s: float) -> Dictionary:
	ledger.register(id, operation, source)
	var wait_id := _open_wait(timeout_s)
	_requests[id] = wait_id
	return {"id": id, "operation": operation, "wait": wait_id, "timeout_s": timeout_s}

## Waits until the request _start() began has its terminal event, or its timeout, and returns the
## call's result.
func _finish(ticket: Dictionary) -> Dictionary:
	var wait: Dictionary = await _wait_for(ticket.wait)
	if _requests.get(ticket.id) == ticket.wait:
		_requests.erase(ticket.id)
	if wait.timed_out:
		return _timed_out(ticket.id, ticket.operation, wait, ticket.timeout_s)
	return _from_event(wait.event)

func _on_manager_event(event: Dictionary) -> void:
	if event.operation_id == 0:
		_on_unsolicited(event)
	elif MANAGER_OPERATIONS.has(event.operation) or not _watched.has(event.device_address):
		_consume(event, MANAGER_SOURCE)

func _on_device_event(event: Dictionary, source: String) -> void:
	# The Manager delivers unsolicited events and scan progress; the device forwards copies.
	if event.operation_id != 0 and DEVICE_OPERATIONS.has(event.operation):
		_consume(event, source)

func _consume(event: Dictionary, source: String) -> void:
	var id: int = event.operation_id
	var terminal: bool = event.terminal
	if terminal and event.operation == &"resolve_device":
		# get_or_create_device() returns null instead of this ID, so it's registered on arrival.
		ledger.register(id, &"resolve_device", source)
	ledger.record(event, source)
	if terminal and event.phase == &"succeeded":
		_track_subscriptions(event)
	var wait_id: int = _requests.get(id, 0)
	if _waits.has(wait_id):
		if terminal:
			_requests.erase(id)
			_end(wait_id, event)
		else:
			_waits[wait_id].last_phase = event.phase
	if event.operation == &"scan":
		_on_scan(event)
	elif terminal and event.operation == &"resolve_device" and not _resolves.is_empty():
		_end(_resolves.pop_front(), event)

func _on_scan(event: Dictionary) -> void:
	if event.terminal and event.operation_id == _scan_id:
		_scan_end = event
	if _scan_match.is_empty() or event.operation_id != _scan_match.id:
		return
	if event.phase == &"progress":
		if _scan_match.matcher.call(event.data):
			_end(_scan_match.wait, event)
	elif event.terminal:
		_end(_scan_match.wait, event)

func _on_unsolicited(event: Dictionary) -> void:
	if event.operation == &"notification" and event.phase == &"received":
		_on_notification(event)
		return
	if event.operation == &"disconnect" and event.phase == &"received":
		_subscriptions.erase(event.device_address)
	unsolicited.emit(event)

func _on_notification(event: Dictionary) -> void:
	var address: String = event.device_address
	var service: String = event.service_uuid
	var characteristic: String = event.characteristic_uuid
	if service.is_empty():
		service = _subscribed_service(address, characteristic)
		if service.is_empty():
			return # No active subscription to route it to.
	var data: PackedByteArray = event.data
	var t_ms := clock.now_ms()
	var route := _route(address, service, characteristic)
	for collector in _collectors.values():
		var index: int = collector.routes.find(route)
		if index >= 0:
			collector.samples[index].append({"t_ms": t_ms, "data": data})
	value_received.emit(address, service, characteristic, data, t_ms)

## Keeps the active subscriptions from successful terminal events, whoever made the request.
func _track_subscriptions(event: Dictionary) -> void:
	var address: String = event.device_address
	var pair := [_normalized(event.service_uuid), _normalized(event.characteristic_uuid)]
	match event.operation:
		&"subscribe":
			if not _subscriptions.has(address):
				_subscriptions[address] = []
			if not _subscriptions[address].has(pair):
				_subscriptions[address].append(pair)
		&"unsubscribe":
			if _subscriptions.has(address):
				_subscriptions[address].erase(pair)
		&"disconnect":
			_subscriptions.erase(address)

func _subscribed_service(address: String, characteristic_uuid: String) -> String:
	for pair in _subscriptions.get(address, []):
		if pair[1] == _normalized(characteristic_uuid):
			return pair[0]
	return ""

func _open_wait(timeout_s: float) -> int:
	_last_wait += 1
	_waits[_last_wait] = {
		"done": false, "timed_out": false, "event": {}, "last_phase": &"",
		"deadline_ms": clock.now_ms() + ceili(maxf(timeout_s, 0.0) * 1000.0),
	}
	_arm(_last_wait)
	return _last_wait

## A timer calls _on_deadline: freeing the client drops the connection with it.
func _arm(wait_id: int) -> void:
	var remaining_s: float = (_waits[wait_id].deadline_ms - clock.now_ms()) / 1000.0
	clock.create_timer(remaining_s).timeout.connect(_on_deadline.bind(wait_id))

func _on_deadline(wait_id: int) -> void:
	if not _waits.has(wait_id) or _waits[wait_id].done:
		return
	if clock.now_ms() < _waits[wait_id].deadline_ms:
		_arm(wait_id) # A SceneTree timer can fire up to a frame early.
		return
	_waits[wait_id].timed_out = true
	_end(wait_id, {})

func _end(wait_id: int, event: Dictionary) -> void:
	var wait: Dictionary = _waits[wait_id]
	if wait.done:
		return
	wait.done = true
	wait.event = event
	_woke.emit()

## Returns the wait once it has ended, and forgets it. A frozen client's waits never return, even
## if something unblocks its signals.
func _wait_for(wait_id: int) -> Dictionary:
	while not _waits[wait_id].done:
		await _woke
		await _halt_if_frozen()
	var wait: Dictionary = _waits[wait_id]
	_waits.erase(wait_id)
	return wait

## Parks the calling coroutine for good once the client is frozen.
func _halt_if_frozen() -> void:
	if _frozen:
		await _never

func _from_event(event: Dictionary) -> Dictionary:
	var ok: bool = event.phase == &"succeeded"
	return _result(event.operation_id, ok, event.phase, event.data if ok else null, event.error, event)

func _timed_out(id: int, operation: StringName, wait: Dictionary, timeout_s: float) -> Dictionary:
	var message := "no terminal event for %s request %d within %s s" % [operation, id, timeout_s]
	return _result(id, false, wait.last_phase, null, _harness_error(HARNESS_TIMEOUT, message), {})

func _source(device) -> String:
	return "device " + _normalized(device.get_address())

func _result(id: int, ok: bool, phase: StringName, value: Variant, error: Dictionary, event: Dictionary) -> Dictionary:
	return {"ok": ok, "id": id, "phase": phase, "value": value, "error": error, "event": event}

func _no_error() -> Dictionary:
	return {"code": "", "message": "", "retryable": false, "details": {}}

func _harness_error(code: String, message: String, details := {}) -> Dictionary:
	return {"code": code, "message": message, "retryable": false, "details": details}

## Whether this client's Manager has reported the device at normalized `address` in a scan: its
## get_discovered_devices() lists it.
func _reported(address: String) -> bool:
	for info in manager.get_discovered_devices():
		if info is Dictionary and _normalized(str(info.get("address", ""))) == address:
			return true
	return false

## The routing key of a GATT value: GDBLE's addresses and UUIDs are trimmed and lowercase.
func _route(address: String, service_uuid: String, characteristic_uuid: String) -> String:
	return "%s|%s|%s" % [_normalized(address), _normalized(service_uuid), _normalized(characteristic_uuid)]

func _normalized(text: String) -> String:
	return text.strip_edges().to_lower()
