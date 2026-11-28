class_name CheckContext
extends RefCounted
## What a check works with (spec 7.4, plan Task 3): the session's BLE client and clock, the
## peripherals found, and helpers that connect to, command and reset the peripheral. The helpers
## return results shaped like BleClient's: {ok, id, phase, value, error, event}.
##
## One BLE manager at a time (R-P3-7). The context owns the session's manager and its client.
## fresh_client() and every replacement free the old client and manager, and wait until both are
## gone, before manager_factory makes another. The session keeps a dying manager until it is gone,
## so a run abandoned mid-free leaves it as the orphan the replacement waits for. For an
## uninitialized manager call fresh_client(false), never manager_factory itself, which would leave
## two alive.
##
## Steps (R-P3-17). The runner gives each step of a run (discovery, a repeat's preparation, the
## repeat itself) a context of its own, made by for_step(). It shares the session's client, manager
## and device, works on copies of the rest, and its clock and helpers wait through a Scope node of
## that step. When the runner abandons a step (a timeout or cancel()), it retires the step's context
## and freezes the session's client. From then on nothing that waits through them returns: not the
## frozen client's calls (which submit nothing more, even through a reference kept from before),
## not the step clock's sleeps or timers, not the stale context's helpers. The stale context reads
## null for its client, manager, device and manager_factory, and empty for its data, so code that
## resumes some other way can't reach the session or the client and manager that replaced the old
## ones. On Godot 4.2.2 every coroutine parked or dropped this way leaks a few objects until exit
## ("ObjectDB instances leaked at exit"); 4.7.2 frees them.

## Never emitted: a stale context's helpers wait on it forever.
signal _never

const BleClient = preload("res://checks/ble_client.gd")
const EventLedger = preload("res://checks/event_ledger.gd")
const VirtualClock = preload("res://checks/virtual_clock.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")
const _CheckContext = preload("res://checks/check_context.gd")

const PERIPHERAL_NOT_FOUND := "PERIPHERAL_NOT_FOUND"
## The checks' stream (spec 7.5: T09, T11, T22): a sample every STREAM_INTERVAL_MS, STREAM_LEN bytes
## each, so STREAM_HZ samples a second. start_stream() starts it.
const STREAM_INTERVAL_MS := 50
const STREAM_LEN := 20
const STREAM_HZ := 1000.0 / STREAM_INTERVAL_MS
## How often wait_until() looks again, in virtual seconds.
const POLL_S := 0.05
## How soon after a command that makes the peripheral drop the link the drop must show: T17's
## 3 s after btleplug trigger_disconnect (plan Task 6), which T19 (gdble go_silent) and T23 use as
## well. The firmware drops the link ProfileGen.LIMITS.disconnect_delay_ms after the command.
const DROP_WITHIN_S := 3.0

## The client of the session's manager, or null until a helper makes one.
var client: BleClient
## The session's one BLE manager, or null; client.manager while there is a client. After the
## runner's cancel() it stays without a client, for its owner's teardown or a helper's replacement.
var manager: Node
## The session's clock. A step context's clock shares its time, but its sleeps end with the step.
var clock: VirtualClock
## The DeviceInfo of the peripheral's sighting, or {} until discovery finds it.
var peripheral := {}
## The second peripheral's DeviceInfo, or {}.
var second := {}
## The peripheral's connected BleDevice, or null.
var device = null
## func() -> Node: a new, uninitialized BLE manager, not yet in the tree.
var manager_factory: Callable
## {name, fw, board}: the peripheral's name and its Device Information firmware revision and
## model number, read once per session; {} until read.
var peripheral_info := {}
## The names discovery looks for: ProfileGen.NAME and SECOND_NAME, or --name and --name2.
var name := ProfileGen.NAME
var name2 := ProfileGen.SECOND_NAME
## The node that the managers and clients this context makes are added to. It must be in the tree.
var host: Node
## The ledgers of clients freed in good order (free_client(), fresh_client()) during the run in
## progress, oldest first, for a check of the whole run (T20) to read beside client.ledger.
## begin_run() empties it.
var retired_ledgers: Array = []
## The ledgers of clients the runner abandoned (abandon_client(): a timeout or Stop) during the run
## in progress, oldest first. Their requests in flight never get a terminal event, by design, but
## what they did get is still evidence: T20 audits them for IDs with more than one terminal event
## (R-P3-50). begin_run() empties it.
var abandoned_ledgers: Array = []

## A step context's session; null for the session itself.
var _session: _CheckContext
var _scope: Scope
var _stale := false

## A context for one step of a run, sharing this session's client, manager and device (R-P3-17).
## Its peripheral, second, peripheral_info, retired_ledgers and abandoned_ledgers are copies, so
## nothing a step keeps can change the session's. Its clock and helpers wait through `step_scope`,
## a node in the tree; retire() ends them.
func for_step(step_scope: Scope) -> _CheckContext:
	var session := _session_or_self()
	var step := _CheckContext.new()
	step._session = session
	step._scope = step_scope
	step.client = _alive(session.client)
	step.manager = _alive(session.manager)
	step.device = session.device
	step.clock = ScopedClock.new(session.clock, step_scope)
	step.peripheral = session.peripheral.duplicate(true)
	step.second = session.second.duplicate(true)
	step.manager_factory = session.manager_factory
	step.peripheral_info = session.peripheral_info.duplicate(true)
	step.name = session.name
	step.name2 = session.name2
	step.host = session.host
	step.retired_ledgers = session.retired_ledgers.duplicate()
	step.abandoned_ledgers = session.abandoned_ledgers.duplicate()
	return step

## Ends a step context: it goes stale, its scope freezes and is freed, so nothing waiting through
## it returns, and it lets go of everything the session can see (R-P3-17).
func retire() -> void:
	_stale = true
	client = null
	manager = null
	device = null
	manager_factory = Callable()
	host = null
	peripheral = {}
	second = {}
	peripheral_info = {}
	retired_ledgers = []
	abandoned_ledgers = []
	if is_instance_valid(_scope):
		_scope.set_block_signals(true)
		_scope.queue_free()

func is_stale() -> bool:
	return _stale

## Starts a run's audit, so T20 judges only the evidence that arrives during the run that begins
## (R3, R-P3-56): the Checks tab's session context, and its client, outlive their runs. It lets go
## of the ledgers of the clients earlier runs freed or abandoned, and starts the session client's
## ledger on its next run (EventLedger.begin_run()). CheckRunner.run() calls it on the session
## first; the CLI's context is new for its one run, so there it changes nothing.
func begin_run() -> void:
	retired_ledgers = []
	abandoned_ledgers = []
	if is_instance_valid(client):
		client.ledger.begin_run()

## Freezes this session's client for good (BleClient.freeze()): none of its calls returns, and none
## submits anything more. Then frees it, keeping its ledger in abandoned_ledgers (R-P3-50). The
## manager stays, for its owner's teardown or the next helper's replacement, which waits until it is
## gone (R-P3-7, R-P3-17).
func abandon_client() -> void:
	if is_instance_valid(client):
		client.freeze()
		abandoned_ledgers.append(client.ledger)
		if _session != null:
			_session.abandoned_ledgers.append(client.ledger)
		client.queue_free()
	_adopt(null, _alive(manager), null)

## "svc/chr" -> [service UUID, characteristic UUID], from ProfileGen.CHARS.
func uuids(key: String) -> Array:
	if not ProfileGen.CHARS.has(key):
		push_error("CheckContext.uuids: the profile has no characteristic %s" % key)
		return ["", ""]
	var characteristic: Dictionary = ProfileGen.CHARS[key]
	return [characteristic.service, characteristic.uuid]

## The session's client, made from manager_factory and initialized if there is none, and the
## result of initializing it: ok at once when it already is. A manager left without a client is
## freed first, and gone before the new one exists.
func ensure_client() -> Dictionary:
	await _halt_if_stale()
	if is_instance_valid(client):
		if client.manager.is_initialized():
			return _success(null)
		var again: Dictionary = await client.initialize()
		await _halt_if_stale()
		return again
	await _free_orphan()
	if not _make_client():
		return _failure("NOT_INITIALIZED", "manager_factory made no BLE manager; is the GDBLE extension loaded?")
	var init: Dictionary = await client.initialize()
	await _halt_if_stale()
	return init

## Connects to the session's peripheral and discovers its services when needed
## (ensure_connected_to()). Returns ok with the connected device as `value`, now also `device`, or
## the result of the call that failed.
func ensure_connected() -> Dictionary:
	var init := await ensure_client()
	if not init.ok:
		return init
	if peripheral.is_empty():
		return _failure(PERIPHERAL_NOT_FOUND, "%s was not found in this session" % name)
	var linked := await ensure_connected_to(peripheral.address)
	if linked.ok:
		_adopt(client, manager, linked.value)
	return linked

## Connects to the peripheral at `address` and discovers its services when needed (R-P3-12). After
## any disconnect, connecting needs a fresh scan sighting, so a disconnected device is reconnected
## with client.reconnect_device(). Each new link needs discover before GATT work, so a link whose
## services are not known yet is discovered. Returns ok with the connected device as `value`, or
## the result of the call that failed. Unlike ensure_connected(), it leaves `device` alone, so T22
## connects its second peripheral with it.
func ensure_connected_to(address: String) -> Dictionary:
	var init := await ensure_client()
	if not init.ok:
		return init
	var handle = client.manager.get_device(address)
	if handle == null or not handle.is_connected():
		var linked: Dictionary = await client.reconnect_device(address)
		await _halt_if_stale()
		if not linked.ok:
			return linked
		handle = linked.value
	if handle.get_services().is_empty():
		var discovered: Dictionary = await client.discover(handle)
		await _halt_if_stale()
		if not discovered.ok:
			return discovered
	return _success(handle)

## Writes btleplug's opcode `op` (a key of ProfileGen.OPCODES.btleplug), then `args`, with
## response to control/control_point of `device`, or of `target` (another peripheral's device).
func btleplug(op: StringName, args := PackedByteArray(), target = null) -> Dictionary:
	return await _command("btleplug", op, args, "control/control_point", target)

## Writes gdble's opcode `op` (a key of ProfileGen.OPCODES.gdble), then `args`, with response to
## gdble_extras/gdble_control of `device`, or of `target`.
func gdble(op: StringName, args := PackedByteArray(), target = null) -> Dictionary:
	return await _command("gdble", op, args, "gdble_extras/gdble_control", target)

## gdble's stream_start, with its arguments as spec 6.3 lays them out: the interval in ms as a
## little-endian u16, then the sample length in bytes. The checks' stream by default, on `device`
## or `target`.
func start_stream(interval_ms := STREAM_INTERVAL_MS, length := STREAM_LEN, target = null) -> Dictionary:
	return await gdble(&"stream_start", PackedByteArray([interval_ms & 0xFF, (interval_ms >> 8) & 0xFF, length]), target)

## Whether the session client's device for `address` is connected; false with no client or no
## device for it.
func is_linked(address: String) -> bool:
	if not is_instance_valid(client):
		return false
	var handle = client.manager.get_device(address)
	return handle != null and handle.is_connected()

## Waits until `condition` holds, looking again every POLL_S of this context's clock, for at most
## `within_s` virtual seconds. Returns whether it held when last looked at, which may be up to a
## frame after `within_s`. For what comes without a request of the check's own, such as the
## peripheral dropping the link: a condition reads ctx afresh each time (R-P3-22).
func wait_until(condition: Callable, within_s: float) -> bool:
	await _halt_if_stale()
	var deadline := clock.now_ms() + ceili(maxf(within_s, 0.0) * 1000.0)
	while not condition.call():
		var left_ms := deadline - clock.now_ms()
		if left_ms <= 0:
			return false
		await clock.sleep(minf(POLL_S, left_ms / 1000.0))
		await _halt_if_stale()
	return true

## A repeat's preparation (spec 7.4): drop_subscriptions() (R-P3-20), ensure_connected(), then
## btleplug reset_state and gdble stream_stop. Returns the first failure, or the last write's
## result, with drop_subscriptions()' `cleanup` notes when it fell back.
func reset_peripheral() -> Dictionary:
	var dropped := await drop_subscriptions()
	if not dropped.ok:
		return dropped
	var outcome := await ensure_connected()
	if outcome.ok:
		outcome = await btleplug(&"reset_state")
	if outcome.ok:
		outcome = await gdble(&"stream_stop")
	return _with_cleanup(outcome, dropped.get("cleanup", []))

## Ends every subscription the session's client still holds (R-P3-20). The peripheral's reset
## (btleplug reset_state, the firmware's ps_reset) keeps a link's CCCs, so a subscription that a
## failed repeat left would outlive it, and the next repeat's subscribe would give
## "already_subscribed". Each one is unsubscribed. When an unsubscribe fails, its device is
## disconnected instead, which ends all of its subscriptions with the link; reset_peripheral()
## then connects the session's peripheral again. Each such fallback leaves a note (FW-7):
## {address, service, characteristic, unsubscribe_failed: the unsubscribe's error code,
## disconnected: whether the disconnect succeeded}. Returns ok, or the failure of that disconnect,
## with the notes in `cleanup` when there are any; the runner records them in the result.
func drop_subscriptions() -> Dictionary:
	await _halt_if_stale()
	if not is_instance_valid(client):
		return _success(null)
	var notes := []
	var active: Dictionary = client.active_subscriptions()
	for address: String in active:
		for pair: Array in active[address]:
			var handle = client.manager.get_device(address)
			if handle == null:
				break
			var dropped: Dictionary = await client.unsubscribe(handle, pair[0], pair[1])
			await _halt_if_stale()
			if dropped.ok:
				continue
			var unlinked: Dictionary = await client.disconnect_device(client.manager.get_device(address))
			await _halt_if_stale()
			notes.append({"address": address, "service": pair[0], "characteristic": pair[1],
				"unsubscribe_failed": dropped.error.code, "disconnected": unlinked.ok})
			if not unlinked.ok:
				return _with_cleanup(unlinked, notes)
			break
	return _with_cleanup(_success(null), notes)

## A client bound to a new manager from manager_factory, initialized unless `initialize` is false
## (T01 initializes its own). The session's client and manager are first freed in good order
## (free_client()) and gone before the new manager exists (R-P3-7). Discovery is deduplicated per
## manager, so a check that needs a first discovery (T02) starts from a fresh client. Returns the
## new client, now the session's, or null when manager_factory made no manager.
func fresh_client(initialize := true) -> BleClient:
	await _halt_if_stale()
	if is_instance_valid(client):
		await free_client(client)
	await _free_orphan()
	if not _make_client():
		return null
	if initialize:
		await client.initialize()
		await _halt_if_stale()
	return client

## Stops `retired`'s scan and disconnects each of its manager's connected devices, keeps its ledger
## in retired_ledgers, then frees it and its manager and waits until both are gone. When it is the
## session's client, the session has none until a helper makes one.
func free_client(retired: BleClient) -> void:
	await _halt_if_stale()
	if not is_instance_valid(retired):
		return
	var retired_manager = retired.manager
	if is_instance_valid(retired_manager):
		await retired.stop_scan()
		for each in retired_manager.get_connected_devices():
			await retired.disconnect_device(each)
		await _halt_if_stale()
	_keep_ledger(retired.ledger)
	var was_session_client := retired == client
	# The session keeps the dying client and manager until both are gone: if the run is abandoned
	# meanwhile, the manager stays the session's orphan, and the replacement waits for it (R-P3-7).
	await _free_nodes([retired, retired_manager])
	if was_session_client:
		_adopt(null, null, null)

func _session_or_self() -> _CheckContext:
	return self if _session == null else _session

## Sets the session's client, manager and device, here and in the session. A stale context
## changes nothing.
func _adopt(new_client: BleClient, new_manager: Node, new_device) -> void:
	if _stale:
		return
	client = new_client
	manager = new_manager
	device = new_device
	if _session != null:
		_session._adopt(new_client, new_manager, new_device)

func _make_client() -> bool:
	if host == null or not manager_factory.is_valid():
		push_error("CheckContext: making a client needs a host node and a manager_factory")
		return false
	var made = manager_factory.call()
	if not (made is Node):
		push_error("CheckContext: manager_factory made no BLE manager")
		return false
	host.add_child(made)
	var made_client := BleClient.new()
	host.add_child(made_client)
	made_client.setup(made, _session_or_self().clock)
	_adopt(made_client, made, null)
	return true

## Adds a ledger to retired_ledgers, here and in the session.
func _keep_ledger(ledger: EventLedger) -> void:
	retired_ledgers.append(ledger)
	if _session != null:
		_session.retired_ledgers.append(ledger)

## Frees the session's manager when no client serves it any more, as after the runner's cancel()
## or a timeout. The session keeps it until it is gone (R-P3-7).
func _free_orphan() -> void:
	if is_instance_valid(client):
		return
	if is_instance_valid(manager):
		await _free_nodes([manager])
	_adopt(null, null, null)

## `node`, or null once it has been freed. The session can still name a manager whose free finished
## after the run that started it was abandoned, and a freed object can't go into a typed field.
func _alive(node) -> Node:
	return node if is_instance_valid(node) else null

## Frees `nodes` and waits until all of them are gone, since a new manager may exist only after the
## old one's free, which blocks for a native BluetoothManager (R-P3-7). It queues the frees: a
## helper may run inside the old client's own call, where freeing that client at once is an error.
func _free_nodes(nodes: Array) -> void:
	var alive := nodes.filter(func(node) -> bool: return is_instance_valid(node))
	for node in alive:
		node.queue_free()
	while alive.any(func(node) -> bool: return is_instance_valid(node)):
		await _waits().frame()
		await _halt_if_stale()

## The scope this context waits through: its step's, or for the session one of its own under host.
func _waits() -> Scope:
	if _session == null and not is_instance_valid(_scope):
		_scope = Scope.new()
		host.add_child(_scope)
	return _scope

## Never returns once the context is stale (R-P3-17).
func _halt_if_stale() -> void:
	if _stale:
		await _never

func _command(family: String, op: StringName, args: PackedByteArray, key: String, target = null) -> Dictionary:
	await _halt_if_stale()
	var opcodes: Dictionary = ProfileGen.OPCODES[family]
	if not opcodes.has(String(op)):
		return _failure("INVALID_ARGUMENT", "ProfileGen has no %s opcode %s" % [family, op])
	var receiver = device if target == null else target
	if not is_instance_valid(client) or receiver == null:
		return _failure("NOT_CONNECTED", "no connected device; call ensure_connected() first")
	var data := PackedByteArray([opcodes[String(op)]])
	data.append_array(args)
	var characteristic := uuids(key)
	var written: Dictionary = await client.write(receiver, characteristic[0], characteristic[1], data, true)
	await _halt_if_stale()
	return written

## `result`, with `notes` as its `cleanup` when there are any.
func _with_cleanup(result: Dictionary, notes: Array) -> Dictionary:
	if notes.is_empty():
		return result
	var noted := result.duplicate()
	noted["cleanup"] = notes
	return noted

func _success(value) -> Dictionary:
	return {"ok": true, "id": 0, "phase": &"", "value": value, "error": _error("", ""), "event": {}}

func _failure(code: String, message: String) -> Dictionary:
	return {"ok": false, "id": 0, "phase": &"", "value": null, "error": _error(code, message), "event": {}}

func _error(code: String, message: String) -> Dictionary:
	return {"code": code, "message": message, "retryable": false, "details": {}}


## A step's waits (R-P3-17): its context's sleeps and frame waits suspend on `woke`. Freezing the
## scope (set_block_signals) stops every one of them for good, and freeing it drops them.
class Scope extends Node:
	signal woke

	func wake() -> void:
		woke.emit()

	## Waits for the next frame, or any earlier wake of this scope. A timer per wait: on 4.2.2 a
	## one-shot connection to process_frame still reads as connected while it fires, so a wait that
	## resumes inside it could not re-arm it.
	func frame() -> void:
		get_tree().create_timer(0.0).timeout.connect(wake)
		await woke


## A step context's clock: the session clock's time, with sleeps and timers that wait through the
## step's scope, so they end with the step.
class ScopedClock extends VirtualClock:
	## Never emitted: a sleep begun after its step ended waits on it forever.
	signal _never

	## Real seconds before the timer create_timer() hands out would fire on its own: far beyond any
	## run, so only the step fires it.
	const HELD_S := 1.0e9

	var _source: VirtualClock
	var _scope: Scope

	func _init(source: VirtualClock, step_scope: Scope) -> void:
		_source = source
		_scope = step_scope
		time_scale = source.time_scale

	func now_ms() -> int:
		return _source.now_ms()

	## A timer whose timeout comes after `seconds` of virtual time while the step lasts, and never
	## once it has ended (R-P3-17). The step's scope emits it, so it never fires early either.
	## (VirtualClock's own timer may fire up to a frame early.)
	func create_timer(seconds: float) -> SceneTreeTimer:
		var held := (Engine.get_main_loop() as SceneTree).create_timer(HELD_S)
		_fire_at(held, now_ms() + ceili(maxf(seconds, 0.0) * 1000.0))
		return held

	## Emits `held`'s timeout at virtual time `deadline_ms`, through the step's scope. It waits a
	## timer pass first: a timer of no time must fire after create_timer() returned and its caller
	## waits on it, not inside the call.
	func _fire_at(held: SceneTreeTimer, deadline_ms: int) -> void:
		if not _live():
			await _never
		await _scope.frame()
		await sleep((deadline_ms - now_ms()) / 1000.0)
		held.timeout.emit()

	func sleep(seconds: float) -> void:
		var deadline := now_ms() + ceili(maxf(seconds, 0.0) * 1000.0)
		while now_ms() < deadline:
			if not _live():
				await _never
			_source.create_timer((deadline - now_ms()) / 1000.0).timeout.connect(_scope.wake)
			await _scope.woke

	## Whether the step still lasts: its scope is neither frozen nor freed.
	func _live() -> bool:
		return is_instance_valid(_scope) and not _scope.is_blocking_signals() and not _scope.is_queued_for_deletion()
