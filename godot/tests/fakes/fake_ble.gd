extends RefCounted
## A GDScript stand-in for GDBLE 0.6 and the reference peripheral, so checks run headless at
## accelerated virtual time:
## - Manager mirrors BluetoothManager and simulates GDBLE's core: per-device request queues,
##   latencies and deadlines, and the request rules of docs/API_CONTRACT.md.
## - Device mirrors BleDevice: its methods, signals and `ble_event` dictionaries.
## - Peripheral is the firmware (peripheral/pico_w/src), driven by ProfileGen: its GATT, the
##   btleplug and gdble opcodes, the counter, the write-without-response log, the error
##   characteristic, the refused CCC, the duplicate UUID and both advertising sets.
##
## Mirrored from GDBLE at the pinned ecae959 (src/bluetooth_manager.rs, ble_device.rs, core.rs,
## core/{client,protocol,notifications}.rs, event_cache.rs, types.rs) and from the installed
## addon's ClassDB. GDScript forces two differences:
## - BleDevice.disconnect() returns its request ID, but a script may override Object.disconnect()
##   only with its void signature. Device.disconnect() returns nothing, and
##   Device.disconnect_request() -> int makes the same request; BleClient uses it when present.
## - get_connected_devices() returns an Array of Device rather than of BleDevice.
##
## Two rules of btleplug 0.12 (GDBLE's pin) are mirrored, from its strictest backend, CoreBluetooth:
## - GATT needs discover_services on each link. btleplug knows a peripheral's characteristics only
##   after discovery, and only until the link drops. Until then, read, write and subscribe fail
##   with CHARACTERISTIC_NOT_FOUND, as GDBLE's lookup does.
## - After any disconnect, local or remote, connecting again needs a new scan sighting (R-P3-12).
##   CoreBluetooth forgets the peripheral and ignores a connect until a scan sees it again, so
##   such a connect ends with TIMEOUT at GDBLE's deadline. BleClient.reconnect_device() scans
##   first.
## And GDBLE's own: a Manager merges each sighting into the peripheral's DeviceInfo field by field
## for its lifetime (Wire.merged_device_info), so a field one advertising set lacks keeps the value
## another set gave it.
##
## One fault is a predicted behavior, not a mirrored rule: faults.unreported_resighting (R-P3-30).
## On CoreBluetooth GDBLE is predicted never to report an unchanged rediscovery after a disconnect,
## because its backend keeps the btleplug Peripheral that btleplug replaced (src/backend.rs:138-140,
## :317; corebluetooth/internal.rs:815, adapter.rs:58-72) and device_progress drops an unchanged
## DeviceInfo (src/core.rs:1167-1171). With the fault, a Manager reports none of a peripheral's
## sightings after its first report, though each still makes the device connectable. It is stricter
## than the prediction, which needs a disconnect in between: it also silences the updates before one.
## Unverified on hardware (T9 will tell).
##
## The Manager's _process replays, in order, every timed step due up to clock.now_ms(), so keep
## it in the tree, as GDBLE requires of a BluetoothManager.

const ProfileGen = preload("res://checks/profile_gen.gd")
const VirtualClock = preload("res://checks/virtual_clock.gd")

## GDBLE's core connection states (ConnectionState in src/core/protocol.rs).
enum Link { DISCONNECTED, CONNECTING, CONNECTED, DISCONNECTING }
enum ScanStatus { STARTING, SCANNING, STOPPING }

## Virtual milliseconds each step takes. Real stacks are slower; only the order matters.
const INITIALIZE_MS := 50
const SCAN_START_MS := 20
const SCAN_STOP_MS := 20
const CONNECT_MS := 150
const CONNECT_RETRY_MS := 100
const DISCONNECT_MS := 50
const DISCOVER_MS := 100
const GATT_MS := 20
const WRITE_WITHOUT_RESPONSE_MS := 2
## How often a scan sees each advertising peripheral.
const ADVERTISING_INTERVAL_MS := 100
## GDBLE's per-operation deadline (CoreOptions.operation_timeout): a connection to a peripheral
## that isn't advertising fails with TIMEOUT after it.
const OPERATION_TIMEOUT_MS := 30000
## The most events a Manager emits per frame, like BluetoothManager's EVENTS_PER_FRAME.
const EVENTS_PER_FRAME := 256
## start_scan()'s largest timeout: Rust's Duration rejects more seconds than u64 holds.
const MAX_SCAN_TIMEOUT_S := 1.8e19
## The ATT MTU of every link: the profile assumes 247, so notifications carry up to 244 bytes.
const ATT_MTU := 247
const ATT_READ_NOT_PERMITTED := 0x02
const ATT_WRITE_NOT_PERMITTED := 0x03
const ATT_INVALID_OFFSET := 0x07
const ADAPTER_NAME := "FakeBle adapter"
## The stream's characteristic key, where the stream faults apply.
const STREAM := "gdble_extras/stream"

## The error codes the fake reports, from BleError in src/types.rs: [message, legacy message
## (the 0.5.x signal text), retryable]. A "%s" takes the error's detail.
const ERRORS := {
	"INVALID_ARGUMENT": ["Invalid argument: %s", "参数无效: %s", false],
	"INVALID_UUID": ["Invalid UUID: %s", "无效的 UUID: %s", false],
	"NOT_INITIALIZED": ["Bluetooth is not initialized", "蓝牙尚未初始化", false],
	"ADAPTER_NOT_FOUND": ["Bluetooth adapter not found", "未找到蓝牙适配器，请确保系统蓝牙已启用", false],
	"BUSY": ["Operation is busy: %s", "操作忙: %s", false],
	"DEVICE_NOT_FOUND": ["Device not found: %s", "未找到指定的蓝牙设备: %s", false],
	"NOT_CONNECTED": ["Device is not connected", "设备未连接，请先连接设备", false],
	"CHARACTERISTIC_NOT_FOUND": ["Characteristic not found: %s", "未找到特征值 UUID: %s", false],
	"AMBIGUOUS_CHARACTERISTIC": ["Characteristic UUID is ambiguous across services: %s", "特征值 UUID 在多个服务中重复: %s", false],
	"CONNECTION_FAILED": ["Connection failed: %s", "连接失败: %s", true],
	"TIMEOUT": ["Operation timed out: %s", "操作超时: %s", true],
	"READ_FAILED": ["Read failed: %s", "读取特征值失败: %s", false],
	"WRITE_FAILED": ["Write failed: %s", "写入特征值失败: %s", false],
	"SUBSCRIBE_FAILED": ["Subscribe failed: %s", "订阅通知失败: %s", false],
	"CANCELLED": ["Operation cancelled: %s", "操作已取消: %s", false],
	"EVENT_OVERFLOW": ["Event buffer overflow: %s", "事件缓冲溢出: %s", true],
}
## BleDevice's operation_failed names (emit_operation_failed in src/ble_device.rs).
const OPERATION_NAMES := {
	&"discover_services": "discover_services", &"read": "read_characteristic",
	&"write": "write_characteristic", &"subscribe": "subscribe_characteristic",
	&"unsubscribe": "unsubscribe_characteristic", &"notification": "notification",
}


## GDBLE's BluetoothManager, with the core it runs on a worker simulated in virtual time.
class Manager extends Node:
	signal ble_event(event: Dictionary)
	signal adapter_initialized(success: bool, error: String)
	signal device_discovered(device_info: Dictionary)
	signal device_updated(device_info: Dictionary)
	signal scan_started
	signal scan_stopped
	signal error_occurred(error_message: String)
	signal device_connecting(address: String)
	signal device_connected(address: String)
	signal device_disconnected(address: String)

	## Managers constructed and not yet destroyed, across every test, as FakeManager counts.
	static var live_count := 0
	## set_debug_mode()'s flag, process-wide as GDBLE's is.
	static var _debug_mode := false

	## Faults, each read when it applies, so a test may set one at any time:
	## - no_adapter: bool. initialize() fails with ADAPTER_NOT_FOUND.
	## - absent: bool. Nothing advertises: scans see no peripheral, and connecting times out.
	## - double_terminal: StringName. Each terminal event of that operation is emitted twice.
	## - drop_terminal: StringName. No terminal event of that operation is emitted; the request
	##   still ends inside the fake, so later requests go on.
	## - delay_terminal: StringName, with delay_terminal_ms: int. Each terminal event of that
	##   operation is emitted that many virtual ms late, with the state it carries; the request
	##   still ends inside the fake on time, so later requests go on.
	## - stream_drop_every: int n. The stream samples whose sequence number + 1 is a multiple of
	##   n are lost.
	## - stream_reorder_at: int k. The stream sample with sequence number k arrives after k + 1.
	##   Sequence numbers restart only at btleplug's reset_state. At time_scale 50 a frame spans
	##   ~350 virtual ms (7 samples at 20 Hz), so choose k past the samples that arrive before the
	##   test starts collecting.
	## - advert_missing_manufacturer: bool. Advertisements carry no manufacturer data.
	## - omit_chars: PackedStringArray of "svc/chr" keys. Discovery leaves them out, and GATT
	##   requests to them fail with CHARACTERISTIC_NOT_FOUND.
	## - wwr_drop_one: bool. This manager's first write without response is lost, so the
	##   peripheral's write log counts one less.
	## - accept_ambiguous: bool. A subscription sharing its characteristic UUID with an active one
	##   in another service is accepted, instead of failing with AMBIGUOUS_CHARACTERISTIC.
	## - connect_fail_every: int n. Every n-th connection attempt fails with CONNECTION_FAILED.
	## - misrouted_counter: Dictionary {address: other address}, both normalized. A read of
	##   rw/counter_read on the device at a key's address is answered by the counter of the
	##   peripheral at its value's address, as if GDBLE had sent it over that link; the event still
	##   names the device the read was made for. An injected GDBLE defect, for T22 (R-P3-36).
	## - unreported_resighting: bool. Once this Manager has reported an address, its later sightings
	##   bring no scan/progress event and no device_updated, but still make the device connectable
	##   (R-P3-12). A new Manager reports as usual. An injected fault, the predicted CoreBluetooth
	##   behavior of R-P3-30 (see the header), not a mirrored GDBLE rule.
	## - misrouted_stream: Dictionary {address: [addresses]}, all normalized. The stream notifications
	##   of the peripheral at a key's address are published under each address of its value instead
	##   of its own: [the other unit's] swaps two streams, [its own, the other's] mirrors it onto both,
	##   [] drops it. A target must be connected and subscribed to the stream, as any notification's
	##   device must. An injected GDBLE defect, for T22 (R-P3-49).
	## - notification_overflow_after: int n. Once this Manager has published n stream notifications,
	##   the next one overflows GDBLE's outbound buffer, once per Manager: GDBLE's stop_notifications
	##   (src/core/notifications.rs:99-166, from :230-236). That notification is lost, an unsolicited
	##   notification/failed with EVENT_OVERFLOW "outbound_notifications" follows, the device's
	##   subscriptions are dropped (its pump's cleanup unsubscribes each), so an unsubscribe then gives
	##   "already_unsubscribed", and none of its notifications arrive afterwards. An injected
	##   condition with GDBLE's response mirrored, for T09.
	## - reuse_id: int. The next request on this Manager or one of its devices gets that ID again,
	##   once (the fault is then erased): IDs are unique within a Manager (docs/API_CONTRACT.md), so
	##   this is an injected GDBLE defect, for T20 (R-P3-56).
	## The double_terminal and drop_terminal faults apply to what the Manager emits: every
	## accepted request's events, and its own rejections.
	var faults: Dictionary = {}
	var clock: VirtualClock
	## The peripherals in radio range.
	var peripherals: Array = []
	## Milliseconds that freeing this manager blocks the main thread, as freeing a real
	## BluetoothManager does while it joins its core worker (up to 2.1 s, R-P2-25).
	var free_delay_ms := 0

	# What BluetoothManager keeps on the main thread.
	var _ids := IdSource.new()
	var _initialized := false
	var _adapter_info := {}
	var _discovered := {}
	var _devices := {}
	var _scan_cache_id := 0
	var _scan_cache_started := false
	# The simulated core.
	var _core_ready := false
	var _core_initializing := false
	## Discovery, deduplicated over the Manager's lifetime: normalized address -> DeviceInfo.
	var _known := {}
	## The peripherals CoreBluetooth knows now, by normalized address: a scan sighting adds one, any
	## disconnect drops it, and connecting needs it (R-P3-12).
	var _sighted := {}
	var _sessions := {}
	## The scan: {id, status, timeout_ms, stop}, or {} with none.
	var _scan := {}
	## Unfinished scan submissions, which stop_scan() cancels.
	var _scan_requests: Array[int] = []
	var _cancelled_scans := {}
	## Timed steps: [due_ms, order, Callable].
	var _timeline: Array = []
	var _order := 0
	## The virtual time of the step being run.
	var _sim_ms := 0
	var _emitted := 0
	var _connect_attempts := 0
	var _wwr_dropped := false
	var _held_sample := PackedByteArray()
	## Stream notifications published, and whether the notification_overflow_after fault has fired.
	var _stream_published := 0
	var _overflowed := false

	## `nearby` holds the Peripherals in range. Without a clock, the Manager runs in real time.
	func _init(virtual_clock: VirtualClock = null, nearby: Array = []) -> void:
		clock = virtual_clock if virtual_clock != null else VirtualClock.new()
		peripherals = nearby
		live_count += 1
		_ids.manager = weakref(self)

	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE:
			if free_delay_ms > 0:
				OS.delay_msec(free_delay_ms)
			# GDBLE's core shutdown: drop the links, leave retained devices unattached.
			for session in _sessions.values():
				if session.peripheral != null and session.peripheral.is_linked_to(self):
					session.peripheral.unlink()
			for device in _devices.values():
				device._detach()
			live_count -= 1

	func _process(_delta: float) -> void:
		_advance(clock.now_ms())

	func set_debug_mode(enabled: bool) -> void:
		_debug_mode = enabled

	func is_debug_mode() -> bool:
		return _debug_mode

	func initialize() -> int:
		var id := _ids.next()
		_at_now(_core_initialize.bind(id))
		return id

	func is_initialized() -> bool:
		return _initialized

	func get_adapter_info() -> Dictionary:
		return _adapter_info.duplicate()

	func start_scan(timeout_seconds: float) -> int:
		var invalid := ""
		if is_nan(timeout_seconds) or is_inf(timeout_seconds):
			invalid = "scan timeout must be a finite number"
		elif timeout_seconds < 0.0:
			invalid = "scan timeout must be greater than or equal to 0"
		elif timeout_seconds > MAX_SCAN_TIMEOUT_S:
			invalid = "scan timeout is out of range"
		if not invalid.is_empty():
			return _reject(&"scan", Wire.context(), "INVALID_ARGUMENT", invalid)
		var id := _ids.next()
		_scan_requests.append(id)
		if _scan_cache_id == 0:
			_scan_cache_id = id
			_scan_cache_started = false
		_at_now(_core_start_scan.bind(id, int(minf(timeout_seconds * 1000.0, 1e15))))
		return id

	## Cancels every unfinished scan submission and returns the oldest one's ID, or 0.
	func stop_scan() -> int:
		if _scan_requests.is_empty():
			return 0
		for id in _scan_requests:
			_cancelled_scans[id] = true
		_at_now(_core_cancel_scans)
		return _scan_requests.min()

	func get_discovered_devices() -> Array[Dictionary]:
		var devices: Array[Dictionary] = []
		for info in _discovered.values():
			devices.append(info.duplicate(true))
		return devices

	func get_or_create_device(address: String) -> Device:
		var key := Wire.normalized_address(address)
		if key.is_empty():
			_reject(&"resolve_device", Wire.context(), "INVALID_ARGUMENT", "device address is empty")
			return null
		if not _initialized:
			_reject(&"resolve_device", Wire.context(key), "NOT_INITIALIZED", "")
			return null
		if not _devices.has(key):
			var known: Dictionary = _discovered.get(key, {})
			var known_name = known.get("name")
			_devices[key] = Device.new(self, _ids, key, known.get("address", address.strip_edges()),
				known_name if known_name != null else "")
		return _devices[key]

	## GDBLE's compatibility name for get_or_create_device().
	func connect_device(address: String) -> Device:
		return get_or_create_device(address)

	func disconnect_device(address: String) -> int:
		var key := Wire.normalized_address(address)
		if key.is_empty():
			return _reject(&"disconnect", Wire.context(), "INVALID_ARGUMENT", "device address is empty")
		if not _devices.has(key):
			return _reject(&"disconnect", Wire.context(key), "DEVICE_NOT_FOUND", address.strip_edges())
		var id := _ids.next()
		_submit(id, key, &"disconnect")
		return id

	func get_device(address: String) -> Device:
		return _devices.get(Wire.normalized_address(address))

	func get_connected_devices() -> Array[Device]:
		var connected: Array[Device] = []
		for device in _devices.values():
			if device.is_connected():
				connected.append(device)
		return connected

	## Queues a device request with the core; Device calls it.
	func _submit(id: int, key: String, operation: StringName, service_uuid := "", characteristic_uuid := "",
			data := PackedByteArray(), with_response := true) -> void:
		_at_now(_core_device_command.bind({
			"id": id, "key": key, "operation": operation, "service": service_uuid,
			"characteristic": characteristic_uuid, "data": data, "with_response": with_response,
		}))

	# ---- Time ------------------------------------------------------------------------------

	func _at_now(step: Callable) -> void:
		_timeline.append([maxi(clock.now_ms(), _sim_ms), _next_order(), step])

	func _schedule(delay_ms: int, step: Callable) -> void:
		_timeline.append([_sim_ms + delay_ms, _next_order(), step])

	func _next_order() -> int:
		_order += 1
		return _order

	## Runs the steps due by `now` in time order: the timeline's, and the timers of the
	## peripherals linked to this Manager.
	func _advance(now: int) -> void:
		_emitted = 0
		while _emitted < EVENTS_PER_FRAME:
			var best := -1
			for index in _timeline.size():
				if _timeline[index][0] <= now and (best < 0 or _timeline[index][0] < _timeline[best][0]
						or (_timeline[index][0] == _timeline[best][0] and _timeline[index][1] < _timeline[best][1])):
					best = index
			var peripheral: Peripheral = null
			for session in _sessions.values():
				if session.peripheral == null:
					continue
				var due: int = session.peripheral.next_due_ms()
				if due >= 0 and due <= now and (best < 0 or due < _timeline[best][0]) \
						and (peripheral == null or due < peripheral.next_due_ms()):
					peripheral = session.peripheral
			if peripheral != null:
				_sim_ms = peripheral.next_due_ms()
				_step_peripheral(peripheral)
			elif best >= 0:
				var step: Array = _timeline[best]
				_timeline.remove_at(best)
				_sim_ms = step[0]
				step[2].call()
			else:
				return

	# ---- Initialize and scan ---------------------------------------------------------------

	func _core_initialize(id: int) -> void:
		if _core_ready:
			_emit(&"initialize", &"succeeded", id, true, Wire.context(), _adapter())
		elif _core_initializing:
			_fail(&"initialize", id, Wire.context(), "BUSY", "initialization already in progress")
		else:
			_core_initializing = true
			_emit(&"initialize", &"started", id, false, Wire.context(), null)
			_schedule(INITIALIZE_MS, _core_initialized.bind(id))

	func _core_initialized(id: int) -> void:
		_core_initializing = false
		if faults.get("no_adapter", false):
			_fail(&"initialize", id, Wire.context(), "ADAPTER_NOT_FOUND", "")
			return
		_core_ready = true
		_emit(&"initialize", &"succeeded", id, true, Wire.context(), _adapter())

	func _core_start_scan(id: int, timeout_ms: int) -> void:
		if not _core_ready:
			_fail(&"scan", id, Wire.context(), "NOT_INITIALIZED", "")
		elif not _scan.is_empty():
			_fail(&"scan", id, Wire.context(), "BUSY", "scan already active")
		else:
			_scan = {"id": id, "status": ScanStatus.STARTING, "timeout_ms": timeout_ms, "stop": _cancelled_scans.has(id)}
			_schedule(SCAN_START_MS, _scan_began.bind(id))

	func _scan_began(id: int) -> void:
		if _scan.get("id") != id:
			return
		_scan.status = ScanStatus.SCANNING
		_emit(&"scan", &"started", id, false, Wire.context(), null)
		if _scan.stop or _cancelled_scans.has(id):
			_stop_scan_now("stopped")
			return
		_schedule(0, _sighting.bind(id))
		if _scan.timeout_ms > 0:
			_schedule(_scan.timeout_ms, _scan_timed_out.bind(id))

	func _core_cancel_scans() -> void:
		if _scan.is_empty() or not _cancelled_scans.has(_scan.id):
			return
		if _scan.status == ScanStatus.STARTING:
			_scan.stop = true
		elif _scan.status == ScanStatus.SCANNING:
			_stop_scan_now("stopped")

	func _scan_timed_out(id: int) -> void:
		if _scan.get("id") == id and _scan.status == ScanStatus.SCANNING:
			_stop_scan_now("timeout")

	func _stop_scan_now(reason: String) -> void:
		if _scan.status == ScanStatus.STOPPING:
			return
		_scan.status = ScanStatus.STOPPING
		_schedule(SCAN_STOP_MS, _scan_ended.bind(_scan.id, reason))

	func _scan_ended(id: int, reason: String) -> void:
		if _scan.get("id") != id:
			return
		_scan = {}
		_emit(&"scan", &"succeeded", id, true, Wire.context(), reason)

	## One advertising interval of the scan: every advertising peripheral is seen.
	func _sighting(id: int) -> void:
		if _scan.get("id") != id or _scan.status != ScanStatus.SCANNING:
			return
		if not faults.get("absent", false):
			for peripheral in peripherals:
				if peripheral.is_advertising(_sim_ms):
					_sighted[Wire.normalized_address(peripheral.address)] = true
					_device_progress(peripheral.advertisement(faults.get("advert_missing_manufacturer", false)))
		_schedule(ADVERTISING_INTERVAL_MS, _sighting.bind(id))

	## GDBLE's advertisement and device_progress: `advertised` (the fields one advertisement
	## carries) merges into the address's DeviceInfo, field by field, for the Manager's lifetime
	## (Wire.merged_device_info). A first sighting is `discovered`, a changed view `updated`, and an
	## unchanged one nothing.
	func _device_progress(advertised: Dictionary) -> void:
		var key := Wire.normalized_address(advertised.address)
		if _known.has(key) and faults.get("unreported_resighting", false):
			return # The injected fault: reported once, never again on this Manager.
		var info := Wire.merged_device_info(_known.get(key, {}), advertised)
		var kind := &"discovered"
		if _known.has(key):
			if _known[key] == info:
				return
			kind = &"updated"
		_known[key] = info.duplicate(true)
		var data := info.duplicate(true)
		data["kind"] = kind
		_emit(&"scan", &"progress", _scan.get("id", 0), false, Wire.context(key), data, {}, _state_of(key))

	# ---- Device requests -------------------------------------------------------------------

	func _core_device_command(command: Dictionary) -> void:
		if not _core_ready:
			_fail_command(command, "NOT_INITIALIZED", "")
			return
		_session(command.key).pending.append(command)
		_start_next(command.key)

	## GDBLE's start_next_device_action: one request in flight per device. Requests that need no
	## backend work end at once, in order.
	func _start_next(key: String) -> void:
		var session: Session = _sessions[key]
		while session.in_flight.is_empty() and not session.pending.is_empty():
			var command: Dictionary = session.pending.pop_front()
			var verdict := _validate(session, command)
			if verdict.has("code"):
				_fail_command(command, verdict.code, verdict.detail)
			elif verdict.has("data"):
				_succeed_command(command, verdict.data)
			else:
				session.in_flight = command
				_begin(session, command)

	## GDBLE's validate_device_action: {} to run the request, {data} to succeed at once, or
	## {code, detail} to fail at once.
	func _validate(session: Session, command: Dictionary) -> Dictionary:
		var operation: StringName = command.operation
		if operation == &"connect" and session.state == Link.CONNECTED:
			return {"data": "already_connected"}
		if operation == &"disconnect" and session.state == Link.DISCONNECTED:
			return {"data": "already_disconnected"}
		if operation != &"connect" and operation != &"disconnect" and session.state != Link.CONNECTED:
			return {"code": "NOT_CONNECTED", "detail": ""}
		var pair := [command.service, command.characteristic]
		if operation == &"subscribe":
			if session.subscriptions.has(pair):
				return {"data": "already_subscribed"}
			if not faults.get("accept_ambiguous", false):
				for active in session.subscriptions:
					if active[1] == pair[1] and active[0] != pair[0]:
						return {"code": "AMBIGUOUS_CHARACTERISTIC", "detail": pair[1]}
		if operation == &"unsubscribe" and not session.subscriptions.has(pair):
			return {"data": "already_unsubscribed"}
		return {}

	func _begin(session: Session, command: Dictionary) -> void:
		var operation: StringName = command.operation
		if operation == &"connect":
			session.state = Link.CONNECTING
		elif operation == &"disconnect":
			session.state = Link.DISCONNECTING
		_emit(operation, &"started", command.id, false, _context_of(command), null, {}, session.state)
		match operation:
			&"connect":
				_begin_connect(command)
			&"disconnect":
				_schedule(DISCONNECT_MS, _finish_disconnect.bind(command.key, command.id))
			&"discover_services":
				_schedule(DISCOVER_MS, _finish_discover.bind(command.key, command.id))
			&"write":
				_schedule(GATT_MS if command.with_response else WRITE_WITHOUT_RESPONSE_MS, _finish_gatt.bind(command.key, command.id))
			_:
				_schedule(GATT_MS, _finish_gatt.bind(command.key, command.id))

	func _begin_connect(command: Dictionary) -> void:
		_connect_attempts += 1
		var every := int(faults.get("connect_fail_every", 0))
		if every > 0 and _connect_attempts % every == 0:
			var detail := "fake fault: every %d-th connection fails" % every
			_schedule(CONNECT_MS, _fail_in_flight.bind(command.key, command.id, "CONNECTION_FAILED", detail))
		elif _peripheral_at(command.key) == null or not _known.has(command.key):
			# btleplug only connects to a peripheral its adapter has discovered.
			_schedule(CONNECT_MS, _fail_in_flight.bind(command.key, command.id, "DEVICE_NOT_FOUND", command.key))
		elif not _sighted.has(command.key):
			# CoreBluetooth forgot the peripheral at its last disconnect and ignores this connect,
			# even if a scan sees it later, so GDBLE ends it at its deadline (R-P3-12).
			_schedule(OPERATION_TIMEOUT_MS, _fail_in_flight.bind(command.key, command.id, "TIMEOUT", "connect"))
		else:
			command["deadline_ms"] = _sim_ms + OPERATION_TIMEOUT_MS
			_schedule(CONNECT_MS, _try_connect.bind(command.key, command.id))

	## A peripheral that isn't advertising can't be reached; GDBLE gives up at its deadline.
	func _try_connect(key: String, id: int) -> void:
		var command := _in_flight(key, id)
		if command.is_empty():
			return
		var peripheral := _peripheral_at(key)
		if not faults.get("absent", false) and peripheral != null and peripheral.is_advertising(_sim_ms):
			peripheral.link(self)
			_sessions[key].peripheral = peripheral
			_complete(command, null, {})
		elif _sim_ms >= command.deadline_ms:
			_complete(command, null, {"code": "TIMEOUT", "detail": "connect"})
		else:
			_schedule(CONNECT_RETRY_MS, _try_connect.bind(key, id))

	func _finish_disconnect(key: String, id: int) -> void:
		var command := _in_flight(key, id)
		if command.is_empty():
			return
		var session: Session = _sessions[key]
		if session.peripheral != null and session.peripheral.is_linked_to(self):
			session.peripheral.unlink()
		session.peripheral = null
		_sighted.erase(key)
		_complete(command, null, {})

	func _finish_discover(key: String, id: int) -> void:
		var command := _in_flight(key, id)
		if not command.is_empty():
			_complete(command, _sessions[key].peripheral.services(_omitted()), {})

	func _finish_gatt(key: String, id: int) -> void:
		var command := _in_flight(key, id)
		if command.is_empty():
			return
		var session: Session = _sessions[key]
		var peripheral: Peripheral = session.peripheral
		var char_key := peripheral.char_key(command.service, command.characteristic)
		# GDBLE looks the characteristic up in btleplug's characteristics(), empty until this link's
		# discovery. (An unsubscribe here is for an active pair, so its link was discovered.)
		var undiscovered: bool = not session.discovered and command.operation != &"unsubscribe"
		if undiscovered or char_key.is_empty() or _omitted().has(char_key):
			var detail := "%s in service %s" % [command.characteristic, command.service]
			_complete(command, null, {"code": "CHARACTERISTIC_NOT_FOUND", "detail": detail})
			return
		var outcome := _gatt_outcome(_answering(peripheral, char_key, command), char_key, command)
		_complete(command, outcome[0], outcome[1])

	## The peripheral that answers `command`: the device's own, unless the misrouted_counter fault
	## sends a read of rw/counter_read to another one.
	func _answering(peripheral: Peripheral, char_key: String, command: Dictionary) -> Peripheral:
		var misrouted: Dictionary = faults.get("misrouted_counter", {})
		if command.operation == &"read" and char_key == "rw/counter_read" and misrouted.has(command.key):
			var other := _peripheral_at(Wire.normalized_address(misrouted[command.key]))
			if other != null:
				return other
		return peripheral

	## [data, failure] of a GATT request to an existing characteristic: GDBLE's backend checks
	## the properties, then the firmware answers.
	func _gatt_outcome(peripheral: Peripheral, char_key: String, command: Dictionary) -> Array:
		var flags: PackedStringArray = ProfileGen.CHARS[char_key].properties
		match command.operation:
			&"read":
				if not flags.has("read"):
					return [null, {"code": "READ_FAILED", "detail": Wire.att(ATT_READ_NOT_PERMITTED)}]
				var read: Dictionary = peripheral.read(char_key)
				if read.has("att"):
					return [null, {"code": "READ_FAILED", "detail": Wire.att(read.att)}]
				return [read.value, {}]
			&"write":
				if command.with_response:
					if not flags.has("write"):
						return [null, {"code": "WRITE_FAILED", "detail": "characteristic does not support writes with response"}]
					var write_error := peripheral.write(char_key, command.data, _sim_ms)
					return [null, {} if write_error == 0 else {"code": "WRITE_FAILED", "detail": Wire.att(write_error)}]
				if not flags.has("write_without_response"):
					return [null, {"code": "WRITE_FAILED", "detail": "characteristic does not support writes without response"}]
				if faults.get("wwr_drop_one", false) and not _wwr_dropped:
					_wwr_dropped = true # Lost on the air: no ATT response to say so.
				else:
					peripheral.write_without_response(command.data)
				return [null, {}]
			&"subscribe":
				if not flags.has("notify") and not flags.has("indicate"):
					return [null, {"code": "SUBSCRIBE_FAILED", "detail": "characteristic does not support notifications or indications"}]
				var ccc_error := peripheral.set_ccc(char_key, true)
				return [null, {} if ccc_error == 0 else {"code": "SUBSCRIBE_FAILED", "detail": Wire.att(ccc_error)}]
		peripheral.set_ccc(char_key, false) # unsubscribe
		return [null, {}]

	func _fail_in_flight(key: String, id: int, code: String, detail: String) -> void:
		var command := _in_flight(key, id)
		if not command.is_empty():
			_complete(command, null, {"code": code, "detail": detail})

	## GDBLE's device_completed: applies the result to the session, reports it, starts the next.
	func _complete(command: Dictionary, data: Variant, failure: Dictionary) -> void:
		var session: Session = _sessions[command.key]
		session.in_flight = {}
		var pair := [command.service, command.characteristic]
		if failure.is_empty():
			match command.operation:
				&"connect":
					session.state = Link.CONNECTED
					session.discovered = false
				&"disconnect":
					session.state = Link.DISCONNECTED
					session.subscriptions.clear()
					session.discovered = false
				&"discover_services":
					session.discovered = true
				&"subscribe":
					if not session.subscriptions.has(pair):
						session.subscriptions.append(pair)
				&"unsubscribe":
					session.subscriptions.erase(pair)
			_succeed_command(command, data)
		else:
			if command.operation == &"connect":
				session.state = Link.DISCONNECTED
			elif command.operation == &"disconnect":
				session.state = Link.CONNECTED
			_fail_command(command, failure.code, failure.detail)
		_start_next(command.key)

	## The peripheral dropped the link: GDBLE's remote_disconnect (src/core/lifecycle.rs:127-148).
	## While a local disconnect is in flight, GDBLE only notes the drop, and that disconnect then
	## succeeds: nothing is cancelled and no `disconnect/received` follows (lifecycle.rs:133-136,
	## src/core.rs:1285-1289). Otherwise it is invalidate_device: the request in flight and the
	## queued ones fail with CANCELLED, then `disconnect/received` "remote".
	func _link_lost(peripheral: Peripheral) -> void:
		var key := Wire.normalized_address(peripheral.address)
		if not _sessions.has(key):
			return
		var session: Session = _sessions[key]
		session.peripheral = null
		_sighted.erase(key)
		if session.state == Link.DISCONNECTING:
			return # _finish_disconnect completes it, and the requests queued behind it stay queued.
		session.state = Link.DISCONNECTED
		session.subscriptions.clear()
		session.discovered = false
		var cancelled: Array[Dictionary] = []
		if not session.in_flight.is_empty():
			cancelled.append(session.in_flight)
		session.in_flight = {}
		cancelled.append_array(session.pending)
		session.pending.clear()
		for command in cancelled:
			_fail_command(command, "CANCELLED", "device disconnected remotely")
		_emit(&"disconnect", &"received", 0, false, Wire.context(key), "remote", {}, Link.DISCONNECTED)

	func _step_peripheral(peripheral: Peripheral) -> void:
		for outcome in peripheral.step():
			if outcome.has("disconnect"):
				_link_lost(peripheral)
			else:
				_deliver(peripheral, outcome.notify, outcome.value)

	## GDBLE routes a notification by its characteristic UUID to the first active subscription
	## with it: the backend's payload has no service. The stream faults apply to the stream; with
	## misrouted_stream, its samples go to other devices than the one that sent them.
	func _deliver(peripheral: Peripheral, char_key: String, value: PackedByteArray) -> void:
		var source := Wire.normalized_address(peripheral.address)
		var characteristic: String = ProfileGen.CHARS[char_key].uuid
		var targets: Array = [source]
		var values: Array = [value]
		if char_key == STREAM:
			targets = faults.get("misrouted_stream", {}).get(source, targets)
			values = _stream_faults(value)
		for key: String in targets:
			var service := _subscribed_service(key, characteristic)
			if service.is_empty():
				continue
			for each in values:
				if char_key == STREAM and _overflows():
					_stop_notifications(key, "outbound_notifications")
					break
				_emit(&"notification", &"received", 0, false, Wire.context(key, service, characteristic), each, {}, Link.CONNECTED)

	## The service of `key`'s active subscription to `characteristic` while it is connected, or "".
	func _subscribed_service(key: String, characteristic: String) -> String:
		if _state_of(key) != Link.CONNECTED:
			return ""
		for active in _sessions[key].subscriptions:
			if active[1] == characteristic:
				return active[0]
		return ""

	## Whether the stream notification about to be published overflows GDBLE's outbound buffer
	## (notification_overflow_after); it counts the ones that don't.
	func _overflows() -> bool:
		var after := int(faults.get("notification_overflow_after", -1))
		if after >= 0 and not _overflowed and _stream_published >= after:
			_overflowed = true
			return true
		_stream_published += 1
		return false

	## GDBLE's stop_notifications for a device whose pump runs: its subscriptions go to the pump's
	## cleanup, which unsubscribes each in the backend, then an unsolicited notification/failed
	## reports why. Nothing it was subscribed to notifies afterwards.
	func _stop_notifications(key: String, source: String) -> void:
		var session: Session = _sessions[key]
		for pair in session.subscriptions:
			if session.peripheral != null:
				session.peripheral.set_ccc(session.peripheral.char_key(pair[0], pair[1]), false)
		session.subscriptions.clear()
		_emit(&"notification", &"failed", 0, false, Wire.context(key), null, {"code": "EVENT_OVERFLOW", "detail": source}, session.state)

	func _stream_faults(sample: PackedByteArray) -> Array:
		var sequence := sample.decode_u32(0)
		var every := int(faults.get("stream_drop_every", 0))
		if every > 0 and (sequence + 1) % every == 0:
			return []
		var reorder_at := int(faults.get("stream_reorder_at", -1))
		if reorder_at >= 0 and sequence == reorder_at:
			_held_sample = sample
			return []
		if reorder_at >= 0 and sequence == reorder_at + 1 and not _held_sample.is_empty():
			var late := _held_sample
			_held_sample = PackedByteArray()
			return [sample, late]
		return [sample]

	# ---- Events ----------------------------------------------------------------------------

	func _succeed_command(command: Dictionary, data: Variant) -> void:
		_emit(command.operation, &"succeeded", command.id, true, _context_of(command), data, {}, _state_of(command.key))

	func _fail_command(command: Dictionary, code: String, detail: String) -> void:
		_fail(command.operation, command.id, _context_of(command), code, detail, _state_of(command.key))

	func _fail(operation: StringName, id: int, context: Dictionary, code: String, detail: String, state: Variant = null) -> void:
		_emit(operation, Wire.failure_phase(code), id, true, context, null, {"code": code, "detail": detail}, state)

	## Emits a core event, with the connection state GDBLE attaches for the device's cache.
	func _emit(operation: StringName, phase: StringName, id: int, terminal: bool, context: Dictionary,
			data: Variant, failure := {}, state: Variant = null) -> void:
		if operation == &"scan" and terminal:
			_scan_requests.erase(id)
			_cancelled_scans.erase(id)
		var error := Wire.no_error() if failure.is_empty() else Wire.error(failure.code, failure.detail)
		var legacy := "" if failure.is_empty() else Wire.legacy(failure.code, failure.detail)
		_publish(Wire.event(operation, phase, id, terminal, context, data, error), legacy, state)

	## A rejection on the Manager, reported before its method returns (finish_submission).
	func _reject(operation: StringName, context: Dictionary, code: String, detail: String) -> int:
		var id := _ids.next()
		var event := Wire.event(operation, Wire.failure_phase(code), id, true, context, null, Wire.error(code, detail))
		_publish(event, Wire.legacy(code, detail), null)
		return id

	func _publish(event: Dictionary, legacy: String, state: Variant) -> void:
		var copies := 1
		if event.terminal and event.operation_id > 0:
			if faults.get("drop_terminal", &"") == event.operation:
				copies = 0
			elif faults.get("double_terminal", &"") == event.operation:
				copies = 2
			elif faults.get("delay_terminal", &"") == event.operation:
				_schedule(int(faults.get("delay_terminal_ms", 0)), _publish_late.bind(event, legacy, state))
				return
		for _copy in copies:
			_emitted += 1
			_dispatch(event, legacy, state)

	## A terminal event the delay_terminal fault held back.
	func _publish_late(event: Dictionary, legacy: String, state: Variant) -> void:
		_emitted += 1
		_dispatch(event, legacy, state)

	## BluetoothManager.apply_core_event: the caches, the device's callbacks, then the Manager's.
	func _dispatch(event: Dictionary, legacy: String, state: Variant) -> void:
		var scan_signals := _apply_caches(event)
		var address: String = event.device_address
		if not address.is_empty() and _devices.has(address):
			_devices[address]._apply_event(event.duplicate(true), legacy, state)
		ble_event.emit(event.duplicate(true))
		var operation: StringName = event.operation
		var phase: StringName = event.phase
		var failed := phase == &"failed" or phase == &"cancelled"
		match operation:
			&"initialize":
				if phase == &"succeeded":
					adapter_initialized.emit(true, "")
				elif failed:
					adapter_initialized.emit(false, legacy)
					error_occurred.emit(legacy)
			&"scan":
				if phase == &"started" and scan_signals.started:
					scan_started.emit()
				elif phase == &"progress" and event.data is Dictionary:
					var info: Dictionary = event.data.duplicate(true)
					info.erase("kind")
					if event.data.kind == &"discovered":
						device_discovered.emit(info)
					else:
						device_updated.emit(info)
				elif event.terminal or failed:
					if failed:
						error_occurred.emit(legacy)
					if scan_signals.stopped:
						scan_stopped.emit()
			&"connect":
				if phase == &"started":
					device_connecting.emit(address)
				elif phase == &"succeeded":
					device_connected.emit(address)
			&"disconnect":
				if phase == &"succeeded" or phase == &"received":
					device_disconnected.emit(address)
			&"resolve_device":
				if failed:
					error_occurred.emit(legacy)

	## BluetoothManager's update_caches and ScanCache.apply. Returns {started, stopped}: whether
	## to emit scan_started or scan_stopped.
	func _apply_caches(event: Dictionary) -> Dictionary:
		var operation: StringName = event.operation
		if operation == &"initialize":
			if event.phase == &"succeeded" and event.data is Dictionary:
				_initialized = true
				_adapter_info = event.data.duplicate()
			elif not _core_ready:
				_initialized = false
				_adapter_info = {}
				_discovered.clear()
		elif operation == &"scan" and event.phase == &"progress" and event.data is Dictionary:
			var info: Dictionary = event.data.duplicate(true)
			info.erase("kind")
			_discovered[Wire.normalized_address(info.address)] = info
		var signals := {"started": false, "stopped": false}
		if operation != &"scan" or event.operation_id == 0:
			return signals
		if not event.terminal and event.phase == &"started":
			signals.started = not _scan_cache_started or _scan_cache_id != event.operation_id
			_scan_cache_id = event.operation_id
			_scan_cache_started = true
		elif event.terminal and event.operation_id == _scan_cache_id:
			signals.stopped = _scan_cache_started
			_scan_cache_id = 0
			_scan_cache_started = false
		return signals

	# ---- Lookups ---------------------------------------------------------------------------

	func _session(key: String) -> Session:
		if not _sessions.has(key):
			_sessions[key] = Session.new()
		return _sessions[key]

	func _state_of(key: String) -> Variant:
		return _sessions[key].state if _sessions.has(key) else null

	## The request in flight on `key` if it is still `id`; a remote disconnect may have ended it.
	func _in_flight(key: String, id: int) -> Dictionary:
		if _sessions.has(key) and _sessions[key].in_flight.get("id", 0) == id:
			return _sessions[key].in_flight
		return {}

	func _peripheral_at(key: String) -> Peripheral:
		for peripheral in peripherals:
			if Wire.normalized_address(peripheral.address) == key:
				return peripheral
		return null

	func _context_of(command: Dictionary) -> Dictionary:
		if command.operation in [&"read", &"write", &"subscribe", &"unsubscribe"]:
			return Wire.context(command.key, command.service, command.characteristic)
		return Wire.context(command.key)

	func _omitted() -> PackedStringArray:
		return PackedStringArray(faults.get("omit_chars", PackedStringArray()))

	func _adapter() -> Dictionary:
		return {"name": ADAPTER_NAME, "address": null}


## GDBLE's BleDevice: a handle the Manager owns. Constructed directly, it is unattached and
## rejects every request with NOT_INITIALIZED; after its Manager is freed, with CANCELLED.
class Device extends RefCounted:
	signal ble_event(event: Dictionary)
	signal connected
	signal disconnected
	signal connection_failed(error: String)
	signal services_discovered(services: Array[Dictionary])
	signal characteristic_read(char_uuid: String, data: PackedByteArray)
	signal characteristic_written(char_uuid: String)
	signal characteristic_notified(char_uuid: String, data: PackedByteArray)
	signal operation_failed(operation: String, error: String)

	var _manager: WeakRef
	## The Manager's request IDs, kept after it is freed; null when never attached.
	var _ids: IdSource
	var _key := ""
	var _display_address := ""
	var _name := ""
	var _state: int = Link.DISCONNECTED
	var _services: Array[Dictionary] = []
	## An unattached device's own request IDs.
	var _local_ids := 0

	func _init(owner_manager: Node = null, ids: IdSource = null, key := "", display_address := "", device_name := "") -> void:
		if owner_manager != null:
			_manager = weakref(owner_manager)
		_ids = ids
		_key = key
		_display_address = display_address
		_name = device_name

	func connect_async() -> int:
		return _device_request(&"connect")

	## BleDevice's zero-argument disconnect request; with arguments, Object.disconnect().
	## BleDevice returns the request's ID, which no script override may: disconnect_request()
	## returns it.
	@warning_ignore("native_method_override")
	func disconnect(signal_name: StringName = &"", callable: Callable = Callable()) -> void:
		if signal_name != &"":
			super.disconnect(signal_name, callable)
			return
		disconnect_request()

	## The request BleDevice.disconnect() makes, returning its ID.
	func disconnect_request() -> int:
		return _device_request(&"disconnect")

	## BleDevice's connection state; with arguments, Object.is_connected().
	@warning_ignore("native_method_override")
	func is_connected(signal_name: StringName = &"", callable: Callable = Callable()) -> bool:
		if signal_name != &"":
			return super.is_connected(signal_name, callable)
		return _state == Link.CONNECTED

	func get_address() -> String:
		return _display_address

	func get_name() -> String:
		return _name

	func discover_services() -> int:
		return _device_request(&"discover_services")

	func get_services() -> Array[Dictionary]:
		return _services.duplicate(true)

	func read_characteristic(service_uuid: String, char_uuid: String) -> int:
		return _gatt_request(&"read", service_uuid, char_uuid)

	func write_characteristic(service_uuid: String, char_uuid: String, data: PackedByteArray, with_response: bool) -> int:
		return _gatt_request(&"write", service_uuid, char_uuid, data, with_response)

	func subscribe_characteristic(service_uuid: String, char_uuid: String) -> int:
		return _gatt_request(&"subscribe", service_uuid, char_uuid)

	func unsubscribe_characteristic(service_uuid: String, char_uuid: String) -> int:
		return _gatt_request(&"unsubscribe", service_uuid, char_uuid)

	func _device_request(operation: StringName) -> int:
		if _ids == null:
			return _reject_local(operation, Wire.context())
		var id := _ids.next()
		var manager: Node = _manager.get_ref()
		if manager == null:
			_reject(operation, id, Wire.context(_key), "CANCELLED", "BLE core is closed")
		else:
			manager._submit(id, _key, operation)
		return id

	## GDBLE's gatt_command: both UUIDs are parsed before anything is sent, and an invalid one is
	## reported at once, with the original text.
	func _gatt_request(operation: StringName, service_uuid: String, characteristic_uuid: String,
			data := PackedByteArray(), with_response := true) -> int:
		if _ids == null:
			return _reject_local(operation, Wire.context("", service_uuid, characteristic_uuid))
		var id := _ids.next()
		var service := Wire.canonical_uuid(service_uuid)
		var characteristic := Wire.canonical_uuid(characteristic_uuid)
		if service.is_empty() or characteristic.is_empty():
			var invalid := service_uuid if service.is_empty() else characteristic_uuid
			_reject(operation, id, Wire.context(_key, service_uuid, characteristic_uuid), "INVALID_UUID", invalid.strip_edges())
			return id
		var manager: Node = _manager.get_ref()
		if manager == null:
			_reject(operation, id, Wire.context(_key, service, characteristic), "CANCELLED", "BLE core is closed")
		else:
			manager._submit(id, _key, operation, service, characteristic, data, with_response)
		return id

	## BleDevice.reject_local: an unattached device numbers its rejections itself.
	func _reject_local(operation: StringName, context: Dictionary) -> int:
		_local_ids += 1
		_reject(operation, _local_ids, context, "NOT_INITIALIZED", "")
		return _local_ids

	## A rejection only this device reports, before its method returns.
	func _reject(operation: StringName, id: int, context: Dictionary, code: String, detail: String) -> void:
		var event := Wire.event(operation, Wire.failure_phase(code), id, true, context, null, Wire.error(code, detail))
		_apply_event(event, Wire.legacy(code, detail), null)

	## BleDevice.apply_core_event: the cache, `ble_event`, then the 0.5.x signals.
	func _apply_event(event: Dictionary, legacy: String, state: Variant) -> void:
		if event.device_address != _key:
			return
		if event.operation == &"scan" and event.data is Dictionary:
			_display_address = event.data.address
			if event.data.name != null:
				_name = event.data.name
		if event.error.code == "SERVICES_CHANGED":
			_services.clear()
		if state != null:
			_state = state
			if _state == Link.DISCONNECTED:
				_services.clear()
		if event.operation == &"discover_services" and event.phase == &"succeeded" and event.data is Array:
			_services.assign(event.data)
		ble_event.emit(event)
		var operation: StringName = event.operation
		var phase: StringName = event.phase
		var failed := phase == &"failed" or phase == &"cancelled"
		if operation == &"connect":
			if phase == &"succeeded":
				connected.emit()
			elif failed:
				connection_failed.emit(legacy)
		elif operation == &"disconnect":
			if phase == &"succeeded" or phase == &"received":
				disconnected.emit()
			elif failed:
				operation_failed.emit("disconnect", legacy)
		elif failed:
			if OPERATION_NAMES.has(operation):
				operation_failed.emit(OPERATION_NAMES[operation], legacy)
		elif operation == &"discover_services" and phase == &"succeeded" and event.data is Array:
			var services: Array[Dictionary] = []
			services.assign(event.data)
			services_discovered.emit(services)
		elif operation == &"read" and phase == &"succeeded" and event.data is PackedByteArray:
			characteristic_read.emit(event.characteristic_uuid, event.data)
		elif operation == &"write" and phase == &"succeeded":
			characteristic_written.emit(event.characteristic_uuid)
		elif operation == &"notification" and phase == &"received" and event.data is PackedByteArray:
			characteristic_notified.emit(event.characteristic_uuid, event.data)

	## Its Manager is being freed: BluetoothManager detaches its devices.
	func _detach() -> void:
		_state = Link.DISCONNECTED
		_services.clear()


## The reference peripheral's firmware (peripheral_state.c and main.c) and its radio presence.
## A Manager links to it while connected; one link at a time, like the Pico W.
class Peripheral extends RefCounted:
	var name := ""
	var address := ""
	var clock: VirtualClock
	## The Device Information values (the firmware's board and firmware revision).
	var model_number := "fake_ble"
	var firmware_revision := "gdble-ref fake"
	# peripheral_state.c's ps_state_t; btleplug's reset_state clears it, CCCs aside.
	var read_counter := 0
	var rw_value := PackedByteArray()
	var long_value := PackedByteArray()
	var write_with_resp_value := PackedByteArray()
	var notify_payload := PackedByteArray()
	var wwr_count := 0
	var wwr_last_seq := 0
	var wwr_out_of_order := 0
	var alt_adv_pending := false
	var periodic_active := false
	var stream_active := false
	var stream_interval_ms := 0
	var stream_len := 0
	var stream_seq := 0
	# main.c's counters, which reset_state keeps.
	var _notify_counter := 0
	var _indicate_counter := 0
	## The CCCs of the current link: char key -> true while it notifies or indicates.
	var _ccc := {}
	var _central: WeakRef
	## Virtual times of the timers, or -1.
	var _periodic_due := -1
	var _stream_due := -1
	var _disconnect_due := -1
	var _silent_until := 0
	var _sightings := 0

	func _init(peripheral_name: String, peripheral_address: String, virtual_clock: VirtualClock) -> void:
		name = peripheral_name
		address = peripheral_address
		clock = virtual_clock

	## Advertising, so seen by scans and connectable: no link and not silent. `now` is virtual
	## ms, by default the clock's.
	func is_advertising(now := -1) -> bool:
		if now < 0:
			now = clock.now_ms()
		return not _is_linked() and now >= _silent_until

	## What one sighting (an advertisement and its scan response) carries, as the DeviceInfo fields
	## it sets; a field it doesn't carry is absent, and the Manager keeps that field's last value
	## (Wire.merged_device_info). Per main.c's advertising_data_init: the name and RSSI always,
	## which varies; the default set the control service's UUID list and the TX power; the
	## alternate set (btleplug's change_advertisements, applied at the next advertising start) the
	## control service's data instead; both the manufacturer data.
	func advertisement(missing_manufacturer := false) -> Dictionary:
		_sightings += 1
		var adv: Dictionary = ProfileGen.ADV
		var carried := {"address": address, "name": name, "rssi": -50 - _sightings % 7}
		if alt_adv_pending:
			carried["service_data"] = {adv.scan_response_service: adv.alt_service_data}
		else:
			var service_uuids: Array[String] = [adv.scan_response_service]
			carried["services"] = service_uuids
			carried["tx_power_level"] = adv.tx_power
		if not missing_manufacturer:
			carried["manufacturer_data"] = {adv.manufacturer_id: adv.manufacturer_data}
		return carried

	func link(central: Object) -> void:
		_central = weakref(central)
		alt_adv_pending = false # ps_on_connected

	## The link dropped, by either side (on_disconnection_complete).
	func unlink() -> void:
		_central = null
		_disconnect_due = -1
		_periodic_stop()
		_stream_stop()
		_ccc.clear()

	func is_linked_to(central: Object) -> bool:
		return _central != null and _central.get_ref() == central

	## The profile's GATT in GDBLE's shape (discover_services), without the `omit` keys.
	func services(omit := PackedStringArray()) -> Array[Dictionary]:
		var result: Array[Dictionary] = []
		for service_name in ProfileGen.SERVICES:
			var characteristics: Array[Dictionary] = []
			for key in ProfileGen.CHARS:
				if key.get_slice("/", 0) == service_name and not omit.has(key):
					characteristics.append({"uuid": ProfileGen.CHARS[key].uuid, "properties": Wire.properties(ProfileGen.CHARS[key].properties)})
			result.append({"uuid": ProfileGen.SERVICES[service_name], "characteristics": characteristics})
		return result

	## The "svc/chr" key of a characteristic, or "".
	func char_key(service_uuid: String, characteristic_uuid: String) -> String:
		for key in ProfileGen.CHARS:
			if ProfileGen.CHARS[key].service == service_uuid and ProfileGen.CHARS[key].uuid == characteristic_uuid:
				return key
		return ""

	## att_read_callback: {value}, or {att} with the ATT error.
	func read(key: String) -> Dictionary:
		match key:
			"rw/static_read", "included/included_char", "descriptor/descriptor_test":
				return {"value": ProfileGen.CHARS[key].value}
			"rw/counter_read":
				var counter := PackedByteArray()
				counter.resize(4)
				counter.encode_u32(0, read_counter)
				read_counter = (read_counter + 1) & 0xFFFFFFFF
				return {"value": counter}
			"rw/read_write":
				return {"value": rw_value}
			"rw/long_value":
				return {"value": long_value}
			"rw/error_char":
				return {"att": ProfileGen.LIMITS.error_att_code}
			"rw/write_log":
				return {"value": PackedByteArray([wwr_count & 0xFF, (wwr_count >> 8) & 0xFF, wwr_last_seq, wwr_out_of_order])}
			"dis/model_number":
				return {"value": model_number.to_utf8_buffer()}
			"dis/firmware_revision":
				return {"value": firmware_revision.to_utf8_buffer()}
		return {"att": ATT_READ_NOT_PERMITTED}

	## value_write for a write with response: 0, or the ATT error. A long value arrives whole:
	## long writes are the host's business.
	func write(key: String, data: PackedByteArray, now: int) -> int:
		var limits: Dictionary = ProfileGen.LIMITS
		match key:
			"control/control_point":
				_btleplug_command(data, now)
			"gdble_extras/gdble_control":
				_gdble_command(data, now)
			"rw/write_with_resp":
				if data.size() > limits.rw_value_size:
					return ATT_INVALID_OFFSET
				write_with_resp_value = data.duplicate()
			"rw/read_write":
				if data.size() > limits.rw_value_size:
					return ATT_INVALID_OFFSET
				rw_value = data.duplicate()
			"rw/long_value":
				if data.size() > limits.long_value_size:
					return ATT_INVALID_OFFSET
				long_value = Wire.grown(long_value, data)
			"rw/error_char":
				return limits.error_att_code
			_:
				return ATT_WRITE_NOT_PERMITTED
		return 0

	## ps_write_without_response: the value goes to the read/write buffer, and the first byte is
	## a sequence number for the write log.
	func write_without_response(data: PackedByteArray) -> void:
		if data.size() > ProfileGen.LIMITS.rw_value_size:
			return # Overflow changes nothing, the log included.
		rw_value = data.duplicate()
		if data.is_empty():
			return
		var sequence := data[0]
		if wwr_count != 0 and sequence != (wwr_last_seq + 1) & 0xFF and wwr_out_of_order < 255:
			wwr_out_of_order += 1
		wwr_last_seq = sequence
		wwr_count = (wwr_count + 1) & 0xFFFF

	## A CCC write: 0, or the ATT error. The refused characteristic refuses every write.
	func set_ccc(key: String, enabled: bool) -> int:
		if key == "notify/refused_notify":
			return ProfileGen.LIMITS.refused_ccc_att_code
		if enabled:
			_ccc[key] = true
		else:
			_ccc.erase(key)
		return 0

	## The earliest timer's virtual time, or -1.
	func next_due_ms() -> int:
		var due := -1
		for timer in [_disconnect_due, _periodic_due, _stream_due]:
			if timer >= 0 and (due < 0 or timer < due):
				due = timer
		return due

	## Runs the earliest timer. Returns what it sends, in order: {notify: key, value} for a
	## notification or indication, or {disconnect: true} when it drops the link.
	func step() -> Array:
		var due := next_due_ms()
		if due < 0:
			return []
		if due == _disconnect_due:
			unlink()
			return [{"disconnect": true}]
		if due == _periodic_due:
			_periodic_due = due + ProfileGen.LIMITS.notification_interval_ms
			return _periodic_tick()
		_stream_due = due + stream_interval_ms
		return _stream_tick()

	## periodic_tick: a counter byte on each subscribed characteristic, every second.
	func _periodic_tick() -> Array:
		var sent := []
		var notify := _ccc.has("notify/notify")
		var duplicate := _ccc.has("gdble_extras/dup_notify")
		if notify or duplicate:
			var value := PackedByteArray([_notify_counter])
			_notify_counter = (_notify_counter + 1) & 0xFF
			if notify:
				sent.append({"notify": "notify/notify", "value": value})
			if duplicate:
				sent.append({"notify": "gdble_extras/dup_notify", "value": value})
		if _ccc.has("notify/indicate"):
			sent.append({"notify": "notify/indicate", "value": PackedByteArray([_indicate_counter])})
			_indicate_counter = (_indicate_counter + 1) & 0xFF
		if _ccc.has("notify/configurable_notify") and not notify_payload.is_empty() and notify_payload.size() <= ATT_MTU - 3:
			sent.append({"notify": "notify/configurable_notify", "value": notify_payload})
		return sent

	## stream_send: a u32 sequence number then 0xA5 filler, stream_len bytes in all.
	func _stream_tick() -> Array:
		if not stream_active or not _ccc.has(STREAM):
			return []
		var payload := PackedByteArray()
		payload.resize(stream_len)
		payload.fill(0xA5)
		payload.encode_u32(0, stream_seq)
		stream_seq = (stream_seq + 1) & 0xFFFFFFFF
		return [{"notify": STREAM, "value": payload}]

	## ps_btleplug_command and its effects.
	func _btleplug_command(data: PackedByteArray, now: int) -> void:
		if data.is_empty():
			return
		var opcodes: Dictionary = ProfileGen.OPCODES.btleplug
		var opcode := data[0]
		if opcode == opcodes.start_notifications:
			periodic_active = true
			_periodic_due = now + ProfileGen.LIMITS.notification_interval_ms
		elif opcode == opcodes.stop_notifications:
			_periodic_stop()
		elif opcode == opcodes.trigger_disconnect:
			_disconnect_due = now + ProfileGen.LIMITS.disconnect_delay_ms
		elif opcode == opcodes.change_advertisements:
			alt_adv_pending = true
		elif opcode == opcodes.reset_state:
			_reset()
			_periodic_stop()
			_stream_stop()
		elif opcode == opcodes.set_notification_payload and data.size() > 1:
			notify_payload = data.slice(1, 1 + mini(data.size() - 1, ProfileGen.LIMITS.notify_payload_max))

	## ps_gdble_command and its effects.
	func _gdble_command(data: PackedByteArray, now: int) -> void:
		if data.is_empty():
			return
		var opcodes: Dictionary = ProfileGen.OPCODES.gdble
		var limits: Dictionary = ProfileGen.LIMITS
		var opcode := data[0]
		if opcode == opcodes.stream_start and data.size() >= 4 and data.decode_u16(1) != 0:
			stream_interval_ms = data.decode_u16(1)
			stream_len = clampi(data[3], limits.stream_len_min, limits.stream_len_max)
			stream_active = true
			_stream_due = now + stream_interval_ms
		elif opcode == opcodes.stream_stop:
			_stream_stop()
		elif opcode == opcodes.go_silent and data.size() >= 3 and data.decode_u16(1) != 0:
			# Stop advertising for that long, and drop the link as trigger_disconnect does.
			_silent_until = now + data.decode_u16(1) * 1000
			if _is_linked():
				_disconnect_due = now + limits.disconnect_delay_ms

	## ps_reset: everything but the CCCs, which belong to the link.
	func _reset() -> void:
		read_counter = 0
		rw_value = PackedByteArray()
		long_value = PackedByteArray()
		write_with_resp_value = PackedByteArray()
		notify_payload = PackedByteArray()
		wwr_count = 0
		wwr_last_seq = 0
		wwr_out_of_order = 0
		alt_adv_pending = false
		periodic_active = false
		stream_active = false
		stream_interval_ms = 0
		stream_len = 0
		stream_seq = 0

	func _periodic_stop() -> void:
		periodic_active = false
		_periodic_due = -1

	func _stream_stop() -> void:
		stream_active = false
		_stream_due = -1

	func _is_linked() -> bool:
		return _central != null and _central.get_ref() != null


## One device in GDBLE's core (DeviceSession).
class Session extends RefCounted:
	var state: int = Link.DISCONNECTED
	## Whether discover_services succeeded on the current link; GATT requests need it.
	var discovered := false
	var in_flight := {}
	var pending: Array[Dictionary] = []
	## Active subscriptions, [service_uuid, characteristic_uuid], in the order they were made.
	var subscriptions: Array = []
	## The linked Peripheral while connected.
	var peripheral: Peripheral


## A Manager's request IDs (GDBLE's CoreClient counter), shared with its devices.
class IdSource extends RefCounted:
	var _last := 0
	## The Manager whose faults it reads (reuse_id), weakly: its devices keep the IDs after it is freed.
	var manager: WeakRef

	func next() -> int:
		var issuer = manager.get_ref() if manager != null else null
		if issuer != null and issuer.faults.has("reuse_id"):
			var again: int = issuer.faults["reuse_id"]
			issuer.faults.erase("reuse_id")
			return again
		_last += 1
		return _last


## GDBLE's dictionaries and parsing rules.
class Wire:
	## A `ble_event` dictionary, keyed as src/godot_event.rs builds it.
	static func event(operation: StringName, phase: StringName, id: int, terminal: bool, where: Dictionary,
			data: Variant, event_error: Dictionary) -> Dictionary:
		return {
			"operation": operation, "phase": phase, "operation_id": id, "terminal": terminal,
			"device_address": where.device_address, "service_uuid": where.service_uuid,
			"characteristic_uuid": where.characteristic_uuid, "data": data, "error": event_error,
		}

	static func context(address := "", service_uuid := "", characteristic_uuid := "") -> Dictionary:
		return {"device_address": address, "service_uuid": service_uuid, "characteristic_uuid": characteristic_uuid}

	static func no_error() -> Dictionary:
		return {"code": "", "message": "", "retryable": false, "details": {}}

	static func error(code: String, detail: String) -> Dictionary:
		return {"code": code, "message": _format(ERRORS[code][0], detail), "retryable": ERRORS[code][2], "details": {}}

	static func legacy(code: String, detail: String) -> String:
		return _format(ERRORS[code][1], detail)

	## BleEvent::failed: a CANCELLED error is the `cancelled` phase.
	static func failure_phase(code: String) -> StringName:
		return &"cancelled" if code == "CANCELLED" else &"failed"

	## GDBLE's DeviceInfo of an address after one more sighting. `known` is the info so far, or {}
	## for a first sighting, and `advertised` holds only the fields the sighting carried
	## (Peripheral.advertisement()). The sighting's address, name, RSSI, service list and TX power
	## replace the known ones; its manufacturer and service data join the known ones key by key; a
	## field it didn't carry keeps its value. That is GDBLE's AdvertisementUpdate::apply on the
	## known info (src/core/lifecycle.rs:15-30, src/backend.rs:60-70) over btleplug's CoreBluetooth
	## properties, which fill in the same way (corebluetooth/peripheral.rs:139-181).
	static func merged_device_info(known: Dictionary, advertised: Dictionary) -> Dictionary:
		var info := known.duplicate(true)
		if info.is_empty():
			var no_services: Array[String] = []
			info = {"address": "", "name": null, "rssi": null, "services": no_services, "manufacturer_data": {},
				"service_data": {}, "tx_power_level": null}
		for field in ["address", "name", "rssi", "services", "tx_power_level"]:
			if advertised.has(field):
				var value: Variant = advertised[field]
				info[field] = value.duplicate() if value is Array else value
		for field in ["manufacturer_data", "service_data"]:
			if advertised.has(field):
				info[field].merge(advertised[field].duplicate(true), true)
		return info

	## DeviceId::parse: trimmed and lowercase; "" is invalid.
	static func normalized_address(address: String) -> String:
		return address.strip_edges().to_lower()

	## GattKey's canonical_uuid (Uuid::parse_str): the lowercase hyphenated form of a simple,
	## hyphenated, braced or URN UUID, or "" if it isn't one.
	static func canonical_uuid(text: String) -> String:
		var value := text.strip_edges().to_lower()
		if value.begins_with("urn:uuid:"):
			value = value.trim_prefix("urn:uuid:")
		elif value.begins_with("{") and value.ends_with("}"):
			value = value.substr(1, value.length() - 2)
		var digits := value.replace("-", "")
		# is_valid_hex_number() also takes a leading sign.
		if digits.length() != 32 or digits.begins_with("+") or not digits.is_valid_hex_number():
			return ""
		if value.length() == 36:
			for index in [8, 13, 18, 23]:
				if value[index] != "-":
					return ""
		elif value.length() != 32:
			return ""
		return "%s-%s-%s-%s-%s" % [digits.substr(0, 8), digits.substr(8, 4), digits.substr(12, 4), digits.substr(16, 4), digits.substr(20)]

	## CharacteristicProperties::to_dictionary, from the profile's property names.
	static func properties(flags: PackedStringArray) -> Dictionary:
		return {
			"read": flags.has("read"), "write": flags.has("write"),
			"write_without_response": flags.has("write_without_response"),
			"notify": flags.has("notify"), "indicate": flags.has("indicate"),
		}

	static func att(code: int) -> String:
		return "ATT error 0x%02x" % code

	## ps_write_buffer with grow_only: a shorter write keeps the rest of the value.
	static func grown(value: PackedByteArray, data: PackedByteArray) -> PackedByteArray:
		var result := value.duplicate()
		if result.size() < data.size():
			result.resize(data.size())
		for index in data.size():
			result[index] = data[index]
		return result

	static func _format(template: String, detail: String) -> String:
		return template % detail if template.contains("%s") else template
