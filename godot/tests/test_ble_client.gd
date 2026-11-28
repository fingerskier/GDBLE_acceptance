extends "res://tests/test_case.gd"
## BleClient against FakeBle at time_scale 50: awaitable calls, a local rejection, a harness
## timeout and notification routing. Each test frees its client and manager and checks that no
## FakeBle manager outlives it, since run_tests.gd only knows FakeManager's count.

const BleClient = preload("res://checks/ble_client.gd")
const VirtualClock = preload("res://checks/virtual_clock.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")
const FakeBle = preload("res://tests/fakes/fake_ble.gd")

const ADDRESS := "AA:BB:CC:DD:EE:01"
const TIME_SCALE := 50.0

var clock: VirtualClock
var manager: Node
var client: BleClient

func test_initialize_and_scan_until() -> bool:
	_start()
	var init: Dictionary = await client.initialize()
	check(init.ok and init.phase == &"succeeded" and init.id > 0, "initialize: %s" % [init])
	check(init.value is Dictionary and init.value.has("name"), "initialize's value is the adapter: %s" % [init.value])
	var found: Dictionary = await client.scan_until(_named(ProfileGen.NAME))
	check(found.ok and found.phase == &"progress" and found.id > 0, "scan_until: %s" % [found])
	if found.ok:
		check(found.value.name == ProfileGen.NAME and found.value.address == ADDRESS, "the match is the peripheral: %s" % [found.value])
		check(found.value.kind == &"discovered", "a fresh manager first reports a discovery, not %s" % found.value.kind)
	check(manager.stop_scan() == 0, "scan_until stopped its scan")
	# With keep_scanning, stop_scan() ends the scan. Discovery is deduplicated for the manager's
	# lifetime, so this time the same peripheral comes as an update.
	var again: Dictionary = await client.scan_until(_named(ProfileGen.NAME), 10.0, 0.0, true)
	check(again.ok and again.value.get("kind") == &"updated", "a second scan on the same manager: %s" % [again])
	var stopped: Dictionary = await client.stop_scan()
	check(stopped.ok and stopped.id == again.id and stopped.value == "stopped", "stop_scan: %s" % [stopped])
	check(client.ledger.violations().is_empty(), "ledger: %s" % [client.ledger.violations()])
	await _finish()
	return true

func test_connect_read_write_roundtrip() -> bool:
	_start()
	var device = await _connect()
	var static_read := _uuids("rw/static_read")
	var read: Dictionary = await client.read(device, static_read[0], static_read[1])
	check(read.ok and read.value == ProfileGen.CHARS["rw/static_read"].value, "rw/static_read: %s" % [read])
	var read_write := _uuids("rw/read_write")
	var payload := PackedByteArray([0x10, 0x20, 0x30, 0x40, 0x50])
	var write: Dictionary = await client.write(device, read_write[0], read_write[1], payload, true)
	check(write.ok and write.value == null, "write rw/read_write: %s" % [write])
	var back: Dictionary = await client.read(device, read_write[0], read_write[1])
	check(back.ok and back.value == payload, "rw/read_write reads back what was written: %s" % [back])
	var gone: Dictionary = await client.disconnect_device(device)
	check(gone.ok and gone.value == null and not device.is_connected(), "disconnect_device: %s" % [gone])
	check(client.ledger.violations().is_empty(), "ledger: %s" % [client.ledger.violations()])
	await _finish()
	return true

func test_local_rejection_resolves() -> bool:
	_start()
	var device = await _connect()
	var started := clock.now_ms()
	var read: Dictionary = await client.read(device, ProfileGen.SERVICES.rw, "not-a-uuid", 5.0)
	check(not read.ok and read.error.code == "INVALID_UUID", "a malformed UUID is GDBLE's INVALID_UUID: %s" % [read])
	check(read.id > 0 and read.phase == &"failed", "the rejection is a terminal failure with its own ID: %s" % [read])
	check(clock.now_ms() - started < 5000, "it resolved without waiting out the 5 s harness timeout")
	check(device.is_connected(), "a rejected request does not alter connection state")
	check(client.ledger.violations().is_empty(), "ledger: %s" % [client.ledger.violations()])
	await _finish()
	return true

func test_harness_timeout() -> bool:
	_start()
	var device = await _connect()
	var static_read := _uuids("rw/static_read")
	manager.faults["drop_terminal"] = &"read"
	var read: Dictionary = await client.read(device, static_read[0], static_read[1], 1.0)
	check(not read.ok and read.error.code == "HARNESS_TIMEOUT", "a read with no terminal event: %s" % [read])
	var violations := client.ledger.violations()
	check(violations.size() == 1 and violations[0].begins_with("id %d (read, " % read.id)
		and violations[0].ends_with(": 0 terminal events"), "the ledger names the missing terminal: %s" % [violations])
	manager.faults.erase("drop_terminal")
	var next: Dictionary = await client.read(device, static_read[0], static_read[1])
	check(next.ok, "the device is still usable after a dropped terminal: %s" % [next])
	await _finish()
	return true

func test_notifications_routed_by_key() -> bool:
	_start()
	var device = await _connect()
	var notify := _uuids("notify/notify")
	var stream := _uuids("gdble_extras/stream")
	var dup := _uuids("gdble_extras/dup_notify")
	for pair in [notify, stream]:
		var subscribed: Dictionary = await client.subscribe(device, pair[0], pair[1])
		check(subscribed.ok, "subscribe %s: %s" % [pair, subscribed])
	var seen := []
	client.value_received.connect(func(address: String, service: String, characteristic: String, data: PackedByteArray, t_ms: int):
		seen.append({"address": address, "service": service, "characteristic": characteristic, "data": data, "t_ms": t_ms}))
	# btleplug's start_notifications sends a counter byte on notify/notify every second; gdble's
	# stream_start sends 20-byte samples every 50 ms, each starting with a u32 sequence number.
	var opcodes: Dictionary = ProfileGen.OPCODES
	await _command("control/control_point", PackedByteArray([opcodes.btleplug.start_notifications]))
	await _command("gdble_extras/gdble_control", PackedByteArray([opcodes.gdble.stream_start, 50, 0, 20]))
	var samples: Array = await client.collect(ADDRESS, stream[0], stream[1], 3.0)
	check(samples.size() >= 40, "about 60 stream samples in 3 s, got %d" % samples.size())
	var in_order := not samples.is_empty()
	for index in samples.size():
		var data: PackedByteArray = samples[index].data
		in_order = in_order and data.size() == 20 and data.decode_u32(0) == samples[0].data.decode_u32(0) + index
	check(in_order, "collect returns only the stream's samples, in sequence")
	var on_notify := seen.filter(func(value): return value.characteristic == notify[1])
	var on_stream := seen.filter(func(value): return value.characteristic == stream[1])
	check(on_notify.size() >= 2 and on_notify.all(func(value): return value.service == notify[0] and value.data.size() == 1),
		"value_received routes the counter bytes to notify/notify: %s" % [on_notify])
	check(on_stream.size() == samples.size() and on_stream.all(func(value): return value.service == stream[0]),
		"value_received routes the samples to the stream: %d of %d" % [on_stream.size(), samples.size()])
	check(seen.all(func(value): return value.address == ADDRESS.to_lower()), "routes use GDBLE's normalized address")
	await _command("control/control_point", PackedByteArray([opcodes.btleplug.stop_notifications]))
	await _command("gdble_extras/gdble_control", PackedByteArray([opcodes.gdble.stream_stop]))
	await clock.sleep(1.5)
	# dup_notify shares notify/notify's characteristic UUID, so only the service tells them apart.
	# An event for dup_notify must not reach notify/notify's collector; an event without a
	# service goes to the one active subscription with its characteristic UUID.
	seen.clear()
	var crafted := func():
		manager.ble_event.emit(_notification_event(dup[0], dup[1], PackedByteArray([0xAB])))
		manager.ble_event.emit(_notification_event("", notify[1], PackedByteArray([0xCD])))
	crafted.call_deferred()
	var notify_samples: Array = await client.collect(ADDRESS, notify[0], notify[1], 1.0)
	check(notify_samples.size() == 1 and notify_samples[0].data == PackedByteArray([0xCD]),
		"notify/notify's collector gets the service-less value only: %s" % [notify_samples])
	var routes := seen.map(func(value): return [value.service, value.characteristic, value.data])
	check(routes == [[dup[0], dup[1], PackedByteArray([0xAB])], [notify[0], notify[1], PackedByteArray([0xCD])]],
		"the dup_notify value keeps its service, and the service-less one takes notify/notify's: %s" % [routes])
	await _finish()
	return true

## btleplug knows a peripheral's characteristics only after discover_services, and only for that
## link, so GDBLE's lookup fails before discovery and again on every new link.
func test_gatt_needs_discovery_on_each_link() -> bool:
	_start()
	check((await client.initialize()).ok, "initialize")
	check((await client.scan_until(_named(ProfileGen.NAME))).ok, "scan_until")
	var connected: Dictionary = await client.connect_device(ADDRESS)
	check(connected.ok, "connect_device: %s" % [connected])
	var device = connected.value
	var static_read := _uuids("rw/static_read")
	var read_write := _uuids("rw/read_write")
	var notify := _uuids("notify/notify")
	var early: Dictionary = await client.read(device, static_read[0], static_read[1])
	check(early.error.code == "CHARACTERISTIC_NOT_FOUND"
		and early.error.message == "Characteristic not found: %s in service %s" % [static_read[1], static_read[0]],
		"a read before discovery: %s" % [early.error])
	var early_write: Dictionary = await client.write(device, read_write[0], read_write[1], PackedByteArray([1]), true)
	check(early_write.error.code == "CHARACTERISTIC_NOT_FOUND", "a write before discovery: %s" % [early_write.error])
	var early_subscribe: Dictionary = await client.subscribe(device, notify[0], notify[1])
	check(early_subscribe.error.code == "CHARACTERISTIC_NOT_FOUND", "a subscribe before discovery: %s" % [early_subscribe.error])
	var unsubscribed: Dictionary = await client.unsubscribe(device, notify[0], notify[1])
	check(unsubscribed.ok and unsubscribed.value == "already_unsubscribed", "unsubscribing an inactive pair: %s" % [unsubscribed])
	check((await client.discover(device)).ok, "discover")
	var read: Dictionary = await client.read(device, static_read[0], static_read[1])
	check(read.ok and read.value == ProfileGen.CHARS["rw/static_read"].value, "a read after discovery: %s" % [read])
	check((await client.disconnect_device(device)).ok, "disconnect_device")
	check((await client.reconnect_device(ADDRESS)).ok, "reconnect_device")
	var stale: Dictionary = await client.read(device, static_read[0], static_read[1])
	check(stale.error.code == "CHARACTERISTIC_NOT_FOUND", "a read on the new link before its discovery: %s" % [stale.error])
	check((await client.discover(device)).ok, "discover again")
	check((await client.read(device, static_read[0], static_read[1])).ok, "a read after the new discovery")
	check(client.ledger.violations().is_empty(), "ledger: %s" % [client.ledger.violations()])
	await _finish()
	return true

## R-P3-12: btleplug's CoreBluetooth backend forgets a peripheral at every disconnect and ignores a
## connect to it until a scan sees it again, so GDBLE ends that connect at its own deadline.
func test_connect_without_fresh_sighting_times_out() -> bool:
	_start()
	var device = await _connect()
	check((await client.disconnect_device(device)).ok, "disconnect_device")
	var started := clock.now_ms()
	var attempt: Dictionary = await client.connect_device(ADDRESS)
	var elapsed := clock.now_ms() - started
	check(not attempt.ok and attempt.phase == &"failed" and attempt.error.code == "TIMEOUT" and attempt.error.retryable
		and attempt.error.message == "Operation timed out: connect", "a connect without a fresh sighting: %s" % [attempt])
	var deadline_ms := int(BleClient.GDBLE_DEADLINE_S * 1000.0)
	check(elapsed >= deadline_ms and elapsed < deadline_ms + 2000, "it ended at GDBLE's deadline, after %d virtual ms" % elapsed)
	check(not device.is_connected(), "the device stays disconnected")
	await clock.sleep(2.0) # Anything more for that request would arrive now.
	check(client.ledger.violations().is_empty(), "the connect has exactly one terminal event: %s" % [client.ledger.violations()])
	await _finish()
	return true

func test_reconnect_device_after_local_disconnect() -> bool:
	_start()
	var device = await _connect()
	check((await client.disconnect_device(device)).ok, "disconnect_device")
	var again: Dictionary = await client.reconnect_device(ADDRESS)
	check(again.ok and again.phase == &"succeeded" and again.value == device and device.is_connected(), "reconnect_device: %s" % [again])
	var static_read := _uuids("rw/static_read")
	var undiscovered: Dictionary = await client.read(device, static_read[0], static_read[1])
	check(undiscovered.error.code == "CHARACTERISTIC_NOT_FOUND", "the new link needs discover first: %s" % [undiscovered.error])
	check((await client.discover(device)).ok, "discover")
	check((await client.read(device, static_read[0], static_read[1])).ok, "a read after discover")
	check(client.ledger.violations().is_empty(), "ledger: %s" % [client.ledger.violations()])
	await _finish()
	return true

## gdble's go_silent drops the link and stops advertising. reconnect_device finds nothing while
## the peripheral is silent: its scan sees nothing, and the one connect it then tries, as the
## Manager knew the address (R-P3-30), times out. A plain connect times out too, even though the
## silence ends while it waits, because nothing saw the peripheral since the drop. reconnect_device
## then connects.
## The silence outlasts reconnect_device's 10 s scan window and the frames around it with room to
## spare, as a frame can last seconds of virtual time on a slow machine (R-P3-27): with 15 s, a
## run whose frames took 32 ms saw the silence end inside the window.
func test_reconnect_device_after_remote_disconnect() -> bool:
	const SILENCE_S := 25
	_start()
	var device = await _connect()
	var remote := []
	client.unsolicited.connect(func(event: Dictionary):
		if event.operation == &"disconnect" and event.phase == &"received":
			remote.append(event.data))
	await _command("gdble_extras/gdble_control", PackedByteArray([ProfileGen.OPCODES.gdble.go_silent, SILENCE_S, 0]))
	var silenced := clock.now_ms()
	# The device's state changes when the fake emits the drop, and the client hears of it when
	# deferred calls run, later in that frame: wait for both, as a long frame can bring the drop
	# in the frame the command ends in (R-P3-27).
	for _frame in 300:
		if not device.is_connected() and not remote.is_empty():
			break
		await tree.process_frame
	check(not device.is_connected() and remote == ["remote"], "the peripheral dropped the link: %s" % [remote])
	var silent: Dictionary = await client.reconnect_device(ADDRESS)
	check(not silent.ok and silent.error.code == "PERIPHERAL_NOT_FOUND" and silent.error.details.get("connect_code") == "TIMEOUT",
		"no sighting while silent, and the connect it tried anyway timed out: %s" % [silent.error])
	var unseen: Dictionary = await client.connect_device(ADDRESS)
	check(not unseen.ok and unseen.error.code == "TIMEOUT", "a plain connect after the remote drop: %s" % [unseen.error])
	var again: Dictionary = await client.reconnect_device(ADDRESS)
	check(again.ok and device.is_connected(), "reconnect_device once it advertises: %s" % [again])
	check(clock.now_ms() - silenced >= SILENCE_S * 1000, "it connected only after the %d s silence" % SILENCE_S)
	check((await client.discover(device)).ok, "discover")
	var static_read := _uuids("rw/static_read")
	check((await client.read(device, static_read[0], static_read[1])).ok, "a read after reconnecting")
	check(client.ledger.violations().is_empty(), "ledger: %s" % [client.ledger.violations()])
	await _finish()
	return true

## R-P3-30. With faults.unreported_resighting, a Manager that reported the peripheral reports none
## of its later sightings, as GDBLE is predicted to on CoreBluetooth after a disconnect. Those
## sightings still make the device connectable, so reconnect_device, whose scan sees nothing,
## connects anyway: once, counted in the client's ledger. The new link works.
func test_reconnect_without_reported_sighting_still_connects() -> bool:
	_start()
	var device = await _connect()
	manager.faults["unreported_resighting"] = true
	check((await client.disconnect_device(device)).ok, "disconnect_device")
	var reported := []
	manager.device_updated.connect(func(info: Dictionary): reported.append(info))
	var again: Dictionary = await client.reconnect_device(ADDRESS)
	check(again.ok and again.value == device and device.is_connected(), "reconnect_device connected: %s" % [again])
	check(reported.is_empty(), "the Manager reported none of the sightings: %s" % [reported])
	check(client.ledger.reconnects_without_sighting == 1, "the ledger counts one reconnect without a sighting: %s"
		% [client.ledger.reconnects_without_sighting])
	check((await client.discover(device)).ok, "discover")
	var static_read := _uuids("rw/static_read")
	var read: Dictionary = await client.read(device, static_read[0], static_read[1])
	check(read.ok and read.value == ProfileGen.CHARS["rw/static_read"].value, "a read on the new link: %s" % [read])
	check(client.ledger.violations().is_empty(), "ledger: %s" % [client.ledger.violations()])
	await _finish()
	return true

## R-P3-30. When the peripheral is really gone, reconnect_device's one connect fails at GDBLE's
## deadline, and it reports PERIPHERAL_NOT_FOUND with that connect's code and message in its
## details; nothing is counted. For an address its Manager never reported, it submits no connect.
func test_reconnect_to_an_absent_peripheral_is_not_found() -> bool:
	_start()
	var device = await _connect()
	check((await client.disconnect_device(device)).ok, "disconnect_device")
	manager.faults["absent"] = true
	var started := clock.now_ms()
	var gone: Dictionary = await client.reconnect_device(ADDRESS)
	var details: Dictionary = gone.get("error", {}).get("details", {})
	check(not gone.ok and gone.error.code == "PERIPHERAL_NOT_FOUND", "the absent peripheral is not found: %s" % [gone.get("error")])
	check(details.get("connect_code") == "TIMEOUT" and details.get("connect_message") == "Operation timed out: connect",
		"its details carry the connect's code and message: %s" % [details])
	var deadline_ms := int(BleClient.GDBLE_DEADLINE_S * 1000.0)
	check(clock.now_ms() - started >= 10000 + deadline_ms, "it scanned its 10 s, then waited out GDBLE's connect deadline: %d ms"
		% (clock.now_ms() - started))
	check(client.ledger.reconnects_without_sighting == 0, "nothing is counted: %s" % [client.ledger.reconnects_without_sighting])
	check(not device.is_connected(), "the device stays disconnected")
	var unknown := "AA:BB:CC:DD:EE:99"
	var connects := []
	manager.ble_event.connect(func(event: Dictionary):
		if event.operation == &"connect":
			connects.append(event))
	var never: Dictionary = await client.reconnect_device(unknown)
	check(not never.ok and never.error.code == "PERIPHERAL_NOT_FOUND" and never.error.details.is_empty(),
		"an address the Manager never reported is not found: %s" % [never.get("error")])
	check(connects.is_empty() and manager.get_device(unknown) == null, "and no connect was submitted for it: %s" % [connects])
	check(client.ledger.violations().is_empty(), "ledger: %s" % [client.ledger.violations()])
	await _finish()
	return true

## A remote drop that lands while a local disconnect is in flight: GDBLE notes it and lets the
## disconnect succeed, cancels nothing and reports no disconnect/received (src/core/lifecycle.rs:
## 133-136, src/core.rs:1285-1289). A read queued behind the disconnect then fails NOT_CONNECTED, as
## every request to a disconnected device does.
func test_remote_drop_during_local_disconnect() -> bool:
	_start()
	var device = await _connect()
	var peripheral = manager.peripherals[0]
	var unsolicited := []
	client.unsolicited.connect(func(event: Dictionary):
		if event.operation == &"disconnect":
			unsolicited.append(event.phase))
	var disconnects := []
	manager.device_disconnected.connect(func(address: String): disconnects.append(address))
	var dropped := []
	device.disconnected.connect(func(): dropped.append(true))
	var static_read := _uuids("rw/static_read")
	var outcomes := {}
	var disconnecting := func(): outcomes["disconnect"] = await client.disconnect_device(device)
	disconnecting.call()
	# The peripheral drops the link at the disconnect's own virtual time. The fake runs steps due at
	# the same time in the order they were made, so the disconnect starts first and the drop lands
	# while it is in flight (white-box).
	peripheral._disconnect_due = clock.now_ms()
	var reading := func(): outcomes["read"] = await client.read(device, static_read[0], static_read[1])
	reading.call()
	for _frame in 300:
		if outcomes.size() == 2:
			break
		await tree.process_frame
	await clock.sleep(1.0) # A late disconnect/received would arrive by now.
	var local: Dictionary = outcomes.get("disconnect", {})
	check(local.get("ok", false) and local.get("phase") == &"succeeded" and local.get("value") == null,
		"the local disconnect succeeded: %s" % [local])
	check(outcomes.get("read", {}).get("error", {}).get("code") == "NOT_CONNECTED",
		"the read queued behind it failed NOT_CONNECTED: %s" % [outcomes.get("read")])
	check(unsolicited.is_empty(), "no disconnect/received was reported: %s" % [unsolicited])
	check(disconnects == [ADDRESS.to_lower()] and dropped.size() == 1,
		"one device_disconnected and one disconnected: %s, %d" % [disconnects, dropped.size()])
	check(not device.is_connected(), "the device is disconnected")
	check(client.ledger.violations().is_empty(), "ledger: %s" % [client.ledger.violations()])
	check((await client.reconnect_device(ADDRESS)).ok, "reconnect_device after it")
	await _finish()
	return true

## GDBLE keeps one DeviceInfo per address for the Manager's lifetime and merges each advertisement
## into it field by field (src/core/lifecycle.rs:15-30): a field the advertisement carries replaces
## the old value, manufacturer and service data join what was known key by key (btleplug's
## CoreBluetooth properties), and a field it doesn't carry keeps its value. So after the alternate
## set, which lists no services and no TX power, the default set's linger on the Manager that saw
## it, beside the alternate set's service data. A fresh Manager sees the alternate set alone.
func test_advertisement_fields_merge_per_address() -> bool:
	_start()
	var device = await _connect()
	var adv: Dictionary = ProfileGen.ADV
	var control: String = adv.scan_response_service
	var opcodes: Dictionary = ProfileGen.OPCODES.btleplug
	await _command("control/control_point", PackedByteArray([opcodes.change_advertisements]))
	await _command("control/control_point", PackedByteArray([opcodes.trigger_disconnect]))
	for _frame in 300:
		if not device.is_connected():
			break
		await tree.process_frame
	var carries_alternate := func(info: Dictionary) -> bool: return info.get("service_data", {}).has(control)
	var merged: Dictionary = await client.scan_until(carries_alternate)
	check(merged.ok, "a scan sees the alternate set: %s" % [merged])
	if merged.ok:
		var info: Dictionary = merged.value
		check(info.kind == &"updated", "the Manager knew the peripheral, so its view was updated: %s" % [info.kind])
		check(info.service_data == {control: adv.alt_service_data}, "the alternate set's service data: %s" % [info.service_data])
		check(info.services.size() == 1 and info.services[0] == control and info.tx_power_level == adv.tx_power,
			"the default set's service list and TX power linger: %s" % [[info.services, info.tx_power_level]])
		check(info.manufacturer_data == {adv.manufacturer_id: adv.manufacturer_data}, "the manufacturer data: %s" % [info.manufacturer_data])
		var listed := {}
		for each in manager.get_discovered_devices():
			if each.address == ADDRESS:
				listed = each
		# Later sightings may have changed the RSSI since; every other field is the merged view.
		info.erase("kind")
		info.erase("rssi")
		listed.erase("rssi")
		check(listed == info, "get_discovered_devices() holds the same merged view: %s" % [listed])
	await _fresh_manager()
	var fresh: Dictionary = await client.scan_until(_named(ProfileGen.NAME))
	check(fresh.ok, "a fresh manager's scan: %s" % [fresh])
	if fresh.ok:
		var alone: Dictionary = fresh.value
		check(alone.kind == &"discovered" and alone.services.is_empty() and alone.tx_power_level == null
			and alone.service_data == {control: adv.alt_service_data}, "a fresh manager sees the alternate set alone: %s" % [alone])
	await _finish()
	return true

## Spec 7.4: a call waits longer than GDBLE's own 30 s deadline, so a stalled operation reports
## GDBLE's TIMEOUT before the harness gives up. scan_until's timeout is a discovery window instead.
func test_call_timeouts_exceed_gdble_deadline() -> bool:
	check(BleClient.CALL_TIMEOUT_S > BleClient.GDBLE_DEADLINE_S,
		"CALL_TIMEOUT_S (%s) exceeds GDBLE_DEADLINE_S (%s)" % [BleClient.CALL_TIMEOUT_S, BleClient.GDBLE_DEADLINE_S])
	# As a Script resource: BleClient itself reads as a class, whose methods need an instance.
	var client_script: Script = load("res://checks/ble_client.gd")
	var defaults := {}
	for method in client_script.get_script_method_list():
		defaults[String(method.name)] = method.default_args
	for method_name in ["initialize", "stop_scan", "connect_device", "reconnect_device", "discover", "read", "start_read",
			"write", "subscribe", "unsubscribe", "disconnect_device", "await_request"]:
		var values: Array = defaults.get(method_name, [])
		check(not values.is_empty() and values[-1] == BleClient.CALL_TIMEOUT_S,
			"%s() waits CALL_TIMEOUT_S by default; its default arguments are %s" % [method_name, values])
	return true

## M7: a Manager serves one client. A second client on it would count the first one's requests
## as never registered, so setup() refuses it, and keeps refusing after the first is freed.
func test_second_client_on_one_manager_is_refused() -> bool:
	_start()
	var second := BleClient.new()
	tree.root.add_child(second)
	Engine.print_error_messages = false # setup()'s refusal is expected here.
	second.setup(manager, clock)
	Engine.print_error_messages = true
	check(second.manager == null, "a second client is refused the manager another client serves")
	client.setup(manager, clock)
	check(client.manager == manager, "the serving client may set up again")
	check((await client.initialize()).ok, "the serving client still works")
	client.queue_free()
	for _frame in 30:
		if not is_instance_valid(client):
			break
		await tree.process_frame
	Engine.print_error_messages = false
	second.setup(manager, clock)
	Engine.print_error_messages = true
	check(second.manager == null, "a manager whose client was freed is still refused to another client")
	second.queue_free()
	manager.queue_free()
	for _frame in 30:
		if not is_instance_valid(manager) and not is_instance_valid(second):
			break
		await tree.process_frame
	check(FakeBle.Manager.live_count == 0, "the FakeBle manager outlived the test (live: %d)" % FakeBle.Manager.live_count)
	return true

## R-P3-17: a client the runner abandons is frozen for good. A call in flight never returns, even
## once its terminal event arrives and even if the client's signals are unblocked; a later call
## submits nothing and never returns either.
func test_frozen_client_parks_its_calls() -> bool:
	_start()
	var device = await _connect()
	var static_read := _uuids("rw/static_read")
	var returned := []
	var in_flight := func(): returned.append(await client.read(device, static_read[0], static_read[1]))
	in_flight.call()
	client.freeze()
	var requests_before: int = device._ids._last
	var later := func(): returned.append(await client.read(device, static_read[0], static_read[1]))
	later.call()
	check(device._ids._last == requests_before, "a frozen client submits nothing: %d new requests" % (device._ids._last - requests_before))
	client.set_block_signals(false) # Nothing unfreezes a frozen client.
	await clock.sleep(2.0) # The read in flight gets its terminal event meanwhile.
	check(client.is_frozen(), "the client stays frozen")
	check(returned.is_empty(), "no call of a frozen client returned: %s" % [returned])
	check(client.ledger.violations().is_empty(), "the read in flight still got its one terminal event: %s" % [client.ledger.violations()])
	await _finish()
	return true

## R-P3-20: the client keeps the subscriptions GDBLE confirmed and nothing has ended since, by
## device. An unsubscribe, a local disconnect and a remote one end them; a refused subscribe
## starts none, and an "already_subscribed" one adds nothing.
func test_active_subscriptions_follow_the_link() -> bool:
	_start()
	var device = await _connect()
	var key := ADDRESS.to_lower()
	var notify := _uuids("notify/notify")
	var stream := _uuids("gdble_extras/stream")
	var refused := _uuids("notify/refused_notify")
	check(client.active_subscriptions().is_empty(), "nothing is active before a subscribe: %s" % [client.active_subscriptions()])
	check((await client.subscribe(device, notify[0], notify[1])).ok, "subscribe notify/notify")
	check((await client.subscribe(device, stream[0], stream[1])).ok, "subscribe gdble_extras/stream")
	var again: Dictionary = await client.subscribe(device, notify[0], notify[1])
	check(again.ok and again.value == "already_subscribed", "subscribing again: %s" % [again])
	var refusal: Dictionary = await client.subscribe(device, refused[0], refused[1])
	check(refusal.error.code == "SUBSCRIBE_FAILED", "the refused subscribe fails: %s" % [refusal.error])
	check(client.active_subscriptions() == {key: [notify, stream]},
		"both subscriptions, oldest first, by GDBLE's address: %s" % [client.active_subscriptions()])
	var copy := client.active_subscriptions()
	copy[key].clear()
	check(client.active_subscriptions() == {key: [notify, stream]}, "it hands out a copy")
	check((await client.unsubscribe(device, notify[0], notify[1])).ok, "unsubscribe notify/notify")
	check(client.active_subscriptions() == {key: [stream]}, "an unsubscribe ends one: %s" % [client.active_subscriptions()])
	check((await client.disconnect_device(device)).ok, "disconnect_device")
	check(client.active_subscriptions().is_empty(), "a local disconnect ends the rest: %s" % [client.active_subscriptions()])
	check((await client.reconnect_device(ADDRESS)).ok and (await client.discover(device)).ok, "reconnect and discover")
	check((await client.subscribe(device, stream[0], stream[1])).ok, "subscribe gdble_extras/stream again")
	check(client.active_subscriptions() == {key: [stream]}, "a new link's subscription: %s" % [client.active_subscriptions()])
	await _command("control/control_point", PackedByteArray([ProfileGen.OPCODES.btleplug.trigger_disconnect]))
	for _frame in 300:
		if not device.is_connected():
			break
		await tree.process_frame
	await tree.process_frame # The deferred disconnect/received reaches the client.
	check(not device.is_connected() and client.active_subscriptions().is_empty(),
		"a remote disconnect ends it too: %s" % [client.active_subscriptions()])
	check(client.ledger.violations().is_empty(), "ledger: %s" % [client.ledger.violations()])
	await _finish()
	return true

## M4-1, for T17: start_read() submits a read and opens its wait before it returns, so reads made
## back to back are in flight together, and result_of() gives each its own result, in any order,
## even one whose terminal event came before anyone asked. A read GDBLE refuses at once keeps its
## own error (INVALID_UUID), not a harness timeout. A result is taken once, and a frozen client
## starts nothing.
func test_start_read_keeps_reads_in_flight_together() -> bool:
	_start()
	var device = await _connect()
	var static_read := _uuids("rw/static_read")
	var counter := _uuids("rw/counter_read")
	var ids: Array[int] = [
		client.start_read(device, static_read[0], static_read[1]),
		client.start_read(device, counter[0], counter[1]),
		client.start_read(device, static_read[0], "not-a-uuid", 5.0),
		client.start_read(device, counter[0], counter[1]),
	]
	check(ids.all(func(id: int) -> bool: return id > 0), "each read has its request ID: %s" % [ids])
	await clock.sleep(2.0) # Every terminal event arrives before anyone waits for one.
	var last: Dictionary = await client.result_of(ids[3])
	var refused: Dictionary = await client.result_of(ids[2])
	var first: Dictionary = await client.result_of(ids[0])
	var second: Dictionary = await client.result_of(ids[1])
	check(first.ok and first.id == ids[0] and first.value == ProfileGen.CHARS["rw/static_read"].value, "the first read: %s" % [first])
	check(second.ok and last.ok and last.value.decode_u32(0) == second.value.decode_u32(0) + 1,
		"the two counter reads each have their own value, in order: %s, %s" % [second.value, last.value])
	check(not refused.ok and refused.id == ids[2] and refused.error.code == "INVALID_UUID", "the refused read keeps its code: %s" % [refused.error])
	Engine.print_error_messages = false # result_of()'s refusal is expected here.
	var again: Dictionary = await client.result_of(ids[0])
	Engine.print_error_messages = true
	check(not again.ok and again.error.code == "INVALID_ARGUMENT", "a result is taken once: %s" % [again.error])
	check(client.ledger.violations().is_empty(), "ledger: %s" % [client.ledger.violations()])
	client.freeze()
	var requests_before: int = device._ids._last
	check(client.start_read(device, static_read[0], static_read[1]) == 0 and device._ids._last == requests_before,
		"a frozen client starts nothing")
	await _finish()
	return true

## T22: collect_each() collects several routes over one window, each route's samples in its own
## list, in the routes' order.
func test_collect_each_shares_one_window() -> bool:
	_start()
	var device = await _connect()
	var stream := _uuids("gdble_extras/stream")
	var notify := _uuids("notify/notify")
	for pair in [stream, notify]:
		check((await client.subscribe(device, pair[0], pair[1])).ok, "subscribe %s" % [pair])
	var opcodes: Dictionary = ProfileGen.OPCODES
	await _command("control/control_point", PackedByteArray([opcodes.btleplug.start_notifications]))
	await _command("gdble_extras/gdble_control", PackedByteArray([opcodes.gdble.stream_start, 50, 0, 20]))
	var started := clock.now_ms()
	var each: Array = await client.collect_each([[ADDRESS, stream[0], stream[1]], [ADDRESS, notify[0], notify[1]]], 3.0)
	var ended := clock.now_ms()
	check(each.size() == 2, "one list per route: %d" % each.size())
	if each.size() == 2:
		check(each[0].size() >= 40 and each[0].all(func(sample: Dictionary) -> bool: return sample.data.size() == 20),
			"the stream's samples, in the first: %d" % each[0].size())
		check(each[1].size() >= 2 and each[1].all(func(sample: Dictionary) -> bool: return sample.data.size() == 1),
			"notify/notify's counter bytes, in the second: %d" % each[1].size())
		var times: Array = each[0].map(func(sample: Dictionary) -> int: return sample.t_ms)
		times.append_array(each[1].map(func(sample: Dictionary) -> int: return sample.t_ms))
		check(times.all(func(t_ms: int) -> bool: return t_ms >= started and t_ms <= ended), "all of them inside the one window")
	await _command("control/control_point", PackedByteArray([opcodes.btleplug.stop_notifications]))
	await _command("gdble_extras/gdble_control", PackedByteArray([opcodes.gdble.stream_stop]))
	await _finish()
	return true

## Builds a fresh rig: a clock at TIME_SCALE, one peripheral, a manager and a client.
func _start() -> void:
	check(FakeBle.Manager.live_count == 0, "a FakeBle manager from an earlier test is still alive (live: %d)" % FakeBle.Manager.live_count)
	clock = VirtualClock.new()
	clock.time_scale = TIME_SCALE
	var peripheral := FakeBle.Peripheral.new(ProfileGen.NAME, ADDRESS, clock)
	manager = FakeBle.Manager.new(clock, [peripheral])
	tree.root.add_child(manager)
	client = BleClient.new()
	tree.root.add_child(client)
	client.setup(manager, clock)

## Frees the rig and checks that its manager is gone.
func _finish() -> void:
	client.queue_free()
	manager.queue_free()
	for _frame in 30:
		if not is_instance_valid(manager) and not is_instance_valid(client):
			break
		await tree.process_frame
	check(FakeBle.Manager.live_count == 0, "the FakeBle manager outlived the test (live: %d)" % FakeBle.Manager.live_count)

## Frees the client and manager, then makes a new pair, initialized, for the same peripherals.
func _fresh_manager() -> void:
	var nearby: Array = manager.peripherals
	await _finish()
	manager = FakeBle.Manager.new(clock, nearby)
	tree.root.add_child(manager)
	client = BleClient.new()
	tree.root.add_child(client)
	client.setup(manager, clock)
	check((await client.initialize()).ok, "the fresh manager initializes")

## Initializes, finds the peripheral, connects and discovers. Returns the connected device, or
## null after recording why.
func _connect():
	var init: Dictionary = await client.initialize()
	check(init.ok, "initialize: %s" % [init])
	var found: Dictionary = await client.scan_until(_named(ProfileGen.NAME))
	check(found.ok, "scan_until: %s" % [found])
	if not found.ok:
		return null
	var connected: Dictionary = await client.connect_device(found.value.address)
	check(connected.ok and connected.value != null and connected.value.is_connected(), "connect_device: %s" % [connected])
	if not connected.ok:
		return null
	var discovered: Dictionary = await client.discover(connected.value)
	check(discovered.ok and discovered.value is Array and not discovered.value.is_empty(), "discover: %s" % [discovered])
	return connected.value

## Writes `data` with response to the control characteristic `key` of the connected device.
func _command(key: String, data: PackedByteArray) -> void:
	var device = manager.get_device(ADDRESS)
	var pair := _uuids(key)
	var written: Dictionary = await client.write(device, pair[0], pair[1], data, true)
	check(written.ok, "write %s %s: %s" % [key, data, written])

func _uuids(key: String) -> Array:
	return [ProfileGen.CHARS[key].service, ProfileGen.CHARS[key].uuid]

func _named(peripheral_name: String) -> Callable:
	return func(info: Dictionary) -> bool: return info.get("name") == peripheral_name

## A notification event in GDBLE's ble_event shape, for the peripheral.
func _notification_event(service_uuid: String, characteristic_uuid: String, data: PackedByteArray) -> Dictionary:
	return {
		"operation": &"notification", "phase": &"received", "operation_id": 0, "terminal": false,
		"device_address": ADDRESS.to_lower(), "service_uuid": service_uuid, "characteristic_uuid": characteristic_uuid,
		"data": data, "error": {"code": "", "message": "", "retryable": false, "details": {}},
	}
