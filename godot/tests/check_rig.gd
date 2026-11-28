extends RefCounted
## A checks session for tests that run real checks (plan Tasks 4–6): a VirtualClock at TIME_SCALE
## or the test's own scale, one FakeBle peripheral named ProfileGen.NAME, a host node under the
## root, a CheckContext whose manager_factory makes FakeBle managers, a CheckRunner and a
## ResultsWriter. It notes every manager it makes and samples FakeBle.Manager.live_count on every
## frame and whenever a node enters the tree, so finish() can report a manager that outlived the
## session or had company (R-P3-7).
## (tests/test_check_runner.gd keeps its own rig, with the probes its runner tests need.)

const CheckContext = preload("res://checks/check_context.gd")
const CheckRunner = preload("res://checks/check_runner.gd")
const ResultsWriter = preload("res://checks/results_writer.gd")
const VirtualClock = preload("res://checks/virtual_clock.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")
const FakeBle = preload("res://tests/fakes/fake_ble.gd")

const ADDRESS := "AA:BB:CC:DD:EE:01"
const SECOND_ADDRESS := "AA:BB:CC:DD:EE:02"
## The default time scale. FakeBle runs its steps, and delivers their events, once a frame, so a
## frame lasts its real length times the time scale in virtual time: about 350 ms here, about 1.7 s
## on a machine whose frames take 34 ms. A test that counts requests against a check's timeout, or
## times values that arrive in a frame's batch, takes a lower scale (R-P3-27).
const TIME_SCALE := 50.0
const RESULTS_DIR := "user://test_checks"

## A peripheral whose stream stops for good after `stall_after` samples, as firmware that hangs
## would: everything else keeps working, and no error says why the samples stopped. The final
## review's probe (FW-1): before stream coverage, T09 and T22 passed with such a stream.
class StallingPeripheral extends FakeBle.Peripheral:
	var stall_after := 40

	func _init(peripheral_name: String, peripheral_address: String, virtual_clock: VirtualClock, samples := 40) -> void:
		super(peripheral_name, peripheral_address, virtual_clock)
		stall_after = samples

	func _stream_tick() -> Array:
		if stream_seq >= stall_after:
			return []
		return super._stream_tick()


var clock: VirtualClock
## The faults of every manager the rig makes: one dictionary, so a change applies to all of them.
var faults := {}
var peripherals: Array = []
## Every manager the rig made, in order.
var managers: Array = []
## FakeBle.Manager.live_count as each manager was made: 0 means the old one was already gone.
var live_at_creation: Array = []
## FakeBle.Manager.live_count on every frame and whenever a node entered the tree.
var live_samples: Array = []
var host: Node
var ctx: CheckContext
var runner: CheckRunner
var writer: ResultsWriter
var _tree: SceneTree
var _on_frame: Callable
var _on_node: Callable

## A session whose results go to RESULTS_DIR/<label>.jsonl, its clock at `time_scale`.
func _init(label: String, time_scale := TIME_SCALE) -> void:
	_tree = Engine.get_main_loop() as SceneTree
	clock = VirtualClock.new()
	clock.time_scale = time_scale
	peripherals = [FakeBle.Peripheral.new(ProfileGen.NAME, ADDRESS, clock)]
	host = Node.new()
	host.name = "CheckRig"
	_tree.root.add_child(host)
	ctx = CheckContext.new()
	ctx.clock = clock
	ctx.host = host
	ctx.manager_factory = make_manager
	runner = CheckRunner.new()
	host.add_child(runner)
	DirAccess.make_dir_recursive_absolute(RESULTS_DIR)
	writer = ResultsWriter.new("%s/%s.jsonl" % [RESULTS_DIR, label], ResultsWriter.build_meta({}))
	remove(writer.path)
	_on_frame = func(): live_samples.append(FakeBle.Manager.live_count)
	_on_node = func(_node: Node): live_samples.append(FakeBle.Manager.live_count)
	_tree.process_frame.connect(_on_frame)
	_tree.node_added.connect(_on_node)

## Runs `checks` through the session's runner, `repeats` times each (0: each check's own count),
## and returns the summary.
func run(checks: Array, repeats := 0) -> Dictionary:
	return await runner.run(checks, repeats, ctx, writer)

## The rig's manager_factory.
func make_manager() -> Node:
	live_at_creation.append(FakeBle.Manager.live_count)
	var made := FakeBle.Manager.new(clock, peripherals)
	made.faults = faults
	managers.append(made)
	return made

## The lines of a results file, parsed; the session writer's by default.
func lines(path := "") -> Array:
	var file_path := writer.path if path.is_empty() else path
	var parsed := []
	if not FileAccess.file_exists(file_path):
		return parsed
	for text in FileAccess.get_file_as_string(file_path).split("\n", false):
		parsed.append(JSON.parse_string(text))
	return parsed

## Frees the session and its results file. Returns what went wrong: a manager alive afterwards, or
## two alive at once.
func finish() -> PackedStringArray:
	host.queue_free()
	for _frame in 60:
		if FakeBle.Manager.live_count == 0 and not is_instance_valid(host):
			break
		await _tree.process_frame
	_tree.process_frame.disconnect(_on_frame)
	_tree.node_added.disconnect(_on_node)
	# The samplers capture this rig: drop them, or it would hold itself until exit.
	_on_frame = Callable()
	_on_node = Callable()
	var problems := PackedStringArray()
	if live_samples.is_empty() or live_samples.max() > 1:
		problems.append("FakeBle managers alive at once, at most: %s" % [live_samples.max()])
	if FakeBle.Manager.live_count != 0:
		problems.append("a FakeBle manager outlived the session (live: %d)" % FakeBle.Manager.live_count)
	remove(writer.path)
	return problems

## Deletes the file at `path`, if there is one.
func remove(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)
