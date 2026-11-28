extends "res://tests/test_case.gd"
## The shell keeps exactly one mode, and so one BluetoothManager, alive at a time.

const Shell = preload("res://app/main.tscn")
const ShellScript = preload("res://app/shell.gd")
const ExploreMode = preload("res://app/explore_mode.gd")
const ChecksMode = preload("res://app/checks_mode.gd")
const ResultsMode = preload("res://app/results_mode.gd")
const FakeBle = preload("res://tests/fakes/fake_ble.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")
const SwappingCheck = preload("res://tests/swapping_check.gd")
const VirtualClock = preload("res://checks/virtual_clock.gd")
const FakeManager = preload("res://tests/fakes/fake_manager.gd")
const GdbleLoader = preload("res://checks/gdble_loader.gd")
const ADDRESS := "AA:BB:CC:DD:EE:01"
const ADDRESSES: Array[String] = [ADDRESS, "AA:BB:CC:DD:EE:02", "AA:BB:CC:DD:EE:03"]
## Where a real Checks mode built here keeps its results and settings, never the user's own
## user://results/ and user://settings.cfg (FW-9).
const FOLDER := "user://test_shell"
const CHECKS_RESULTS := FOLDER + "/run.jsonl"
const CHECKS_SETTINGS := FOLDER + "/settings.cfg"

## Stands in for Checks and Results: owns a FakeManager, as the real Checks mode will own a
## BluetoothManager.
class FakeChecksMode extends "res://app/app_mode.gd":
	func _ready() -> void:
		manager = FakeManager.new()
		add_child(manager)

## A mode whose shutdown() never resolves, like a broken override.
class StuckMode extends "res://app/app_mode.gd":
	signal never

	func _ready() -> void:
		manager = FakeManager.new()
		add_child(manager)

	func shutdown(_timeout_s: float = 3.0) -> void:
		await never

## A mode that refuses to be freed, so the shell's wait for the free has to give up.
class UndeadMode extends "res://app/app_mode.gd":
	var refuse_free := true

	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE and refuse_free:
			cancel_free()

## Mode names in the order the shell asked the factory for them.
var built: Array[StringName] = []

func test_switch_frees_previous_mode() -> bool:
	var shell = _start_shell()
	var explore = shell.current
	check(explore is ExploreMode, "the shell starts in Explore")
	check(FakeManager.live_count == 1, "Explore owns one manager (live: %d)" % FakeManager.live_count)
	var changed := []
	shell.mode_changed.connect(func(mode_name): changed.append(mode_name))
	await shell.switch_to(&"checks")
	check(not is_instance_valid(explore), "the Explore mode was freed")
	check(FakeManager.live_count == 1, "one manager is alive after the switch (live: %d)" % FakeManager.live_count)
	check(shell.current is FakeChecksMode, "current is the Checks mode")
	check(changed == [&"checks"], "mode_changed reported %s" % [changed])
	return true

func test_rapid_switch_never_overlaps() -> bool:
	var shell = _start_shell()
	# Sample on every frame, and whenever any node enters the tree (right after a manager's
	# _enter_tree), so an overlap inside a single frame is caught too.
	var samples := []
	var on_frame := func(): samples.append(FakeManager.live_count)
	var on_node := func(_node): samples.append(FakeManager.live_count)
	tree.process_frame.connect(on_frame)
	tree.node_added.connect(on_node)
	shell.switch_to(&"checks")
	shell.switch_to(&"explore")
	await shell.switch_to(&"checks")
	tree.process_frame.disconnect(on_frame)
	tree.node_added.disconnect(on_node)
	check(not samples.is_empty() and samples.max() <= 1, "managers alive at once, per sample: %s" % [samples])
	check(shell.current is FakeChecksMode, "the last request (Checks) won")
	check(built == [&"explore", &"checks"], "a superseded request started no mode; built %s" % [built])
	check(FakeManager.live_count == 1, "one manager is alive after settling (live: %d)" % FakeManager.live_count)
	return true

func test_last_request_wins() -> bool:
	var shell = _start_shell()
	shell.switch_to(&"checks")
	await shell.switch_to(&"explore")
	check(shell.current is ExploreMode, "the newer request (Explore) won over the one in progress (Checks)")
	check(built == [&"explore", &"explore"], "built %s; a busy shell must keep the newer request and skip the superseded one" % [built])
	return true

func test_teardown_is_bounded() -> bool:
	var logs := []
	var shell = _start_shell(func(fake):
		fake.never_disconnect = true
		fake.add_connected_device(ADDRESS)
		logs.append(fake.calls))
	var manager = shell.current.manager
	var started := Time.get_ticks_msec()
	await shell.switch_to(&"checks")
	var elapsed := Time.get_ticks_msec() - started
	check(elapsed < 3500, "the switch took %d ms; AppMode.shutdown() gives up after 3 s" % elapsed)
	check(elapsed >= 2900, "the switch took %d ms; it should wait about 3 s for the device" % elapsed)
	check(logs[0].has("disconnect " + ADDRESS), "teardown asked the stuck device to disconnect: %s" % [logs[0]])
	check(not is_instance_valid(manager), "the stuck manager was freed")
	check(shell.current is FakeChecksMode, "current is the Checks mode")
	check(FakeManager.live_count == 1, "one manager is alive after the switch (live: %d)" % FakeManager.live_count)
	return true

func test_slow_native_free_fits_the_teardown_budget() -> bool:
	# The worst case of a real mode: a device that never reports `disconnected` (the 3 s wait in
	# AppMode.shutdown()), then a manager whose free blocks the main thread as long as GDBLE lets
	# a BluetoothManager's worker join take.
	var shell = _start_shell(func(fake):
		fake.never_disconnect = true
		fake.add_connected_device(ADDRESS)
		fake.free_delay_ms = int(ShellScript.NATIVE_FREE_S * 1000.0))
	var samples := []
	var on_frame := func(): samples.append(FakeManager.live_count)
	var on_node := func(_node): samples.append(FakeManager.live_count)
	tree.process_frame.connect(on_frame)
	tree.node_added.connect(on_node)
	var started := Time.get_ticks_msec()
	await shell.switch_to(&"checks")
	var elapsed := Time.get_ticks_msec() - started
	tree.process_frame.disconnect(on_frame)
	tree.node_added.disconnect(on_node)
	var budget_ms := int(shell.teardown_limit_s * 1000.0)
	check(shell.current is FakeChecksMode, "the switch completed, to Checks")
	check(not samples.is_empty() and samples.max() <= 1, "managers alive at once, per sample: %s" % [samples])
	check(FakeManager.live_count == 1, "one manager is alive after the switch (live: %d)" % FakeManager.live_count)
	check(elapsed >= 3000 + int(ShellScript.NATIVE_FREE_S * 1000.0) - 100, "the switch took %d ms; the test needs the full disconnect wait and the slow free" % elapsed)
	check(elapsed < budget_ms, "the switch took %d ms; the documented teardown budget is %d ms" % [elapsed, budget_ms])
	return true

func test_teardown_disconnects_devices() -> bool:
	var fakes := []
	var shell = _start_shell(func(fake):
		fakes.append(fake)
		fake.add_connected_device(ADDRESSES[0])
		fake.add_connected_device(ADDRESSES[1]))
	var calls: Array = fakes[0].calls
	var devices: Array = fakes[0].get_connected_devices()
	var started := Time.get_ticks_msec()
	await shell.switch_to(&"checks")
	var elapsed := Time.get_ticks_msec() - started
	check(devices.size() == 2 and devices.all(func(device): return not device.connected), "both connected devices were disconnected")
	check(elapsed < 1000, "the switch took %d ms; it should end once both devices report disconnected" % elapsed)
	var stopped := calls.find("stop_scan")
	for address in [ADDRESSES[0], ADDRESSES[1]]:
		var dropped := calls.find("disconnect " + address)
		check(stopped != -1 and dropped > stopped, "teardown stops the scan, then disconnects %s: %s" % [address, calls])
	return true

func test_teardown_waits_for_every_device() -> bool:
	var logs := []
	var devices := []
	var shell = _start_shell(func(fake):
		logs.append(fake.calls)
		for address in ADDRESSES:
			devices.append(fake.add_connected_device(address))
		devices[1].never_disconnect = true)
	var started := Time.get_ticks_msec()
	await shell.switch_to(&"checks")
	var elapsed := Time.get_ticks_msec() - started
	check(elapsed >= 2900 and elapsed < 3500, "the switch took %d ms; with one device stuck it should end at the 3 s timeout" % elapsed)
	for address in ADDRESSES:
		check(logs[0].has("disconnect " + address), "teardown asked %s to disconnect: %s" % [address, logs[0]])
	check(not devices[0].connected and not devices[2].connected, "the other devices disconnected")
	check(devices[1].connected, "the stuck device stayed connected, as configured")
	return true

func test_stuck_shutdown_is_bounded() -> bool:
	var shell = _start_shell(Callable(), func(): return StuckMode.new())
	var stuck = shell.current
	check(stuck is StuckMode, "the shell starts in the stuck mode")
	# shutdown() gets the teardown limit minus the time reserved for a native free: 0.5 s here.
	shell.teardown_limit_s = ShellScript.NATIVE_FREE_S + 0.5
	var started := Time.get_ticks_msec()
	Engine.print_error_messages = false # The shell's error about the stuck mode is expected here.
	await shell.switch_to(&"checks")
	Engine.print_error_messages = true
	var elapsed := Time.get_ticks_msec() - started
	check(elapsed >= 450 and elapsed < 1500, "the switch took %d ms; the shutdown's share of the limit is 0.5 s" % elapsed)
	check(not is_instance_valid(stuck), "the stuck mode was freed anyway")
	check(shell.current is FakeChecksMode, "the switch went on to Checks")
	check(FakeManager.live_count == 1, "one manager is alive after the switch (live: %d)" % FakeManager.live_count)
	return true

func test_unfreed_mode_is_bounded() -> bool:
	var shell = _start_shell(Callable(), func(): return UndeadMode.new())
	var undead = shell.current
	check(undead is UndeadMode, "the shell starts in the mode that refuses to be freed")
	shell.teardown_limit_s = 0.3
	var started := Time.get_ticks_msec()
	Engine.print_error_messages = false # The shell's error about the unfreed mode is expected here.
	await shell.switch_to(&"checks")
	Engine.print_error_messages = true
	var elapsed := Time.get_ticks_msec() - started
	check(elapsed >= 250 and elapsed < 1200, "the switch took %d ms; the shell's limit is 0.3 s" % elapsed)
	check(shell.current is FakeChecksMode, "the switch went on to Checks")
	check(is_instance_valid(undead) and not undead.is_inside_tree(), "the mode refused the free but left the tree")
	if is_instance_valid(undead):
		undead.refuse_free = false
		undead.free()
	return true

func test_waiters_return_only_when_idle() -> bool:
	var shell = _start_shell()
	var seen := []
	shell.switch_to(&"checks")
	# Two callers wait on the same switch. The first starts a new switch as soon as it resumes;
	# the second must not return until that one has finished too.
	var restart := func():
		await shell.switch_to(&"results")
		shell.switch_to(&"explore")
	var observe := func():
		await shell.switch_to(&"results")
		seen.append(shell.current)
	restart.call()
	observe.call()
	for _frame in 120:
		if not seen.is_empty():
			break
		await tree.process_frame
	check(seen.size() == 1 and seen[0] is ExploreMode, "the second waiter saw %s; it should see Explore, once the shell is idle" % [seen])
	check(shell.current is ExploreMode, "the shell settled on Explore")
	return true

func test_tabs_switch_modes() -> bool:
	var shell = _start_shell()
	var titles := []
	for index in shell.tabs.tab_count:
		titles.append(shell.tabs.get_tab_title(index))
	check(titles == ["Explore", "Checks", "Results"], "tab titles: %s" % [titles])
	check(shell.tabs.current_tab == 0, "the Explore tab starts selected")
	shell.tabs.current_tab = 1
	for _frame in 30:
		if shell.current is FakeChecksMode:
			break
		await tree.process_frame
	check(shell.current is FakeChecksMode, "selecting the Checks tab switches to Checks")
	await shell.switch_to(&"explore")
	check(shell.tabs.current_tab == 0, "switch_to selects the matching tab (tab %d)" % shell.tabs.current_tab)
	return true

func test_locale_forced_english() -> bool:
	var previous := TranslationServer.get_locale()
	TranslationServer.set_locale("zh")
	var shell = _start_shell()
	check(TranslationServer.get_locale().begins_with("en"), "locale is %s" % TranslationServer.get_locale())
	var titles: Array = shell.current.view.find_children("*", "Label", true, false).filter(
		func(label): return label.text.begins_with("GDBLE"))
	check(titles.size() == 1 and titles[0].text == "GDBLE Debugger",
		"explorer title: %s" % [titles.map(func(label): return label.text)])
	TranslationServer.set_locale(previous)
	return true

## A headless CLI run (--checks or --suite) branches before the UI and Explore's BluetoothManager
## exist, so the checks' manager is the only one (spec 7.3); the locale is still forced first.
func test_headless_arguments_skip_the_ui() -> bool:
	var previous := TranslationServer.get_locale()
	TranslationServer.set_locale("zh")
	var shell = Shell.instantiate()
	var runs := []
	shell.cli_args = PackedStringArray(["--suite=ci", "--out=../build/c02.jsonl"])
	shell.run_headless = func(shell_tree: SceneTree, options: Dictionary): runs.append([shell_tree, options])
	shell.mode_factory = func(mode_name: StringName):
		built.append(mode_name)
		return FakeChecksMode.new()
	tree.root.add_child(shell)
	check(runs.size() == 1 and runs[0][0] == tree and runs[0][1].mode == "ci" and runs[0][1].out == "../build/c02.jsonl",
		"the shell handed the parsed arguments to the headless run: %s" % [runs])
	check(built.is_empty() and shell.current == null and shell.tabs == null, "no tab bar and no mode were built: %s" % [built])
	check(FakeManager.live_count == 0, "no manager exists (live: %d)" % FakeManager.live_count)
	check(TranslationServer.get_locale().begins_with("en"), "the locale is forced before the branch: %s" % TranslationServer.get_locale())
	TranslationServer.set_locale(previous)
	return true

## R-P3-24: the shell loads GDBLE first thing, before it parses the command line, so its record is
## the state at startup and the headless run (and the UI) find the classes. No manager is made.
func test_gdble_is_loaded_before_the_headless_branch() -> bool:
	var saved = GdbleLoader.loaded_at_start()
	GdbleLoader.reset_record()
	var shell = Shell.instantiate()
	var seen := []
	shell.cli_args = PackedStringArray(["--checks=T00"])
	shell.run_headless = func(_shell_tree: SceneTree, _options: Dictionary):
		seen.append([GdbleLoader.loaded_at_start(), ClassDB.class_exists(&"BluetoothManager"), ClassDB.class_exists(&"BleDevice")])
	shell.mode_factory = func(mode_name: StringName):
		built.append(mode_name)
		return FakeChecksMode.new()
	tree.root.add_child(shell)
	check(seen.size() == 1 and seen[0][0] is bool and seen[0][1] and seen[0][2],
		"the loader had recorded the startup state and both classes existed when the headless run began: %s" % [seen])
	check(built.is_empty() and FakeManager.live_count == 0, "no mode and no manager were made: %s" % [built])
	GdbleLoader.reset_record(saved)
	return true

## The default factory builds the real Checks and Results modes. Neither makes a manager before a
## run, so building them touches no Bluetooth.
func test_default_factory_builds_checks_and_results() -> bool:
	var shell = Shell.instantiate()
	var checks_mode = shell.mode_factory.call(&"checks")
	var results_mode = shell.mode_factory.call(&"results")
	check(checks_mode is ChecksMode and results_mode is ResultsMode, "checks and results build their own modes")
	check(checks_mode.manager == null and results_mode.manager == null and FakeManager.live_count == 0, "no manager was made")
	checks_mode.free()
	results_mode.free()
	shell.free()
	return true

## iOS safe area and content scale (P2 readiness item 8): the math, pinned without a device.
func test_safe_insets_in_layout_units() -> bool:
	# An iPhone 15 portrait: 1179 x 2556 px at scale 3, a 59 pt notch band, a 34 pt home indicator.
	var insets: Vector4 = ShellScript.safe_insets(Rect2i(0, 177, 1179, 2277), Vector2i(1179, 2556), 3.0)
	check(insets == Vector4(0, 59, 0, 34), "portrait insets: %s" % insets)
	# Landscape: the notch side bands move to the left and right edges, the indicator stays at the bottom.
	insets = ShellScript.safe_insets(Rect2i(177, 0, 2202, 1179 - 63), Vector2i(2556, 1179), 3.0)
	check(insets == Vector4(59, 0, 59, 21), "landscape insets: %s" % insets)
	check(ShellScript.safe_insets(Rect2i(), Vector2i(1179, 2556), 3.0) == Vector4.ZERO, "an empty safe area gives no inset")
	check(ShellScript.safe_insets(Rect2i(0, 0, 100, 100), Vector2i.ZERO, 1.0) == Vector4.ZERO, "no screen, no inset")
	check(ShellScript.safe_insets(Rect2i(0, 0, 1179, 2556), Vector2i(1179, 2556), 3.0) == Vector4.ZERO, "a full-screen safe area gives no inset")
	check(ShellScript.safe_insets(Rect2i(-5, -5, 1200, 2600), Vector2i(1179, 2556), 1.0) == Vector4.ZERO, "a safe area past the screen gives no inset")
	return true

func test_shell_applies_scale_and_safe_area() -> bool:
	var window := tree.root
	var before := window.content_scale_factor
	var shell = Shell.instantiate()
	var state := {"scale": 3.0, "safe": Rect2i(0, 177, 1179, 2277)}
	shell.scale_provider = func() -> float: return state.scale
	shell.safe_area_provider = func() -> Dictionary: return {"safe": state.safe, "screen": Vector2i(1179, 2556)}
	shell.mode_factory = func(_mode_name: StringName):
		return FakeChecksMode.new()
	tree.root.add_child(shell)
	check(shell.content_scale == 3.0 and is_equal_approx(window.content_scale_factor, 3.0), "the window scale is 3 (%s)" % window.content_scale_factor)
	check(shell.insets == Vector4(0, 59, 0, 34), "insets: %s" % shell.insets)
	var frame: MarginContainer = shell._frame
	check(frame.get_theme_constant("margin_top") == 59 and frame.get_theme_constant("margin_bottom") == 34
		and frame.get_theme_constant("margin_left") == 0, "the frame keeps the tab bar and the modes inside the safe area")
	check(shell.tabs.get_parent().get_parent() == frame, "the tab bar is inside the frame")
	# A rotation: the window's size changes and the providers answer differently.
	state.safe = Rect2i(177, 0, 2277, 1116)
	shell.apply_layout()
	check(shell.insets.x == 59 and shell.insets.y == 0 and frame.get_theme_constant("margin_left") == 59, "the layout follows a new safe area: %s" % shell.insets)
	state.scale = 1.0
	state.safe = Rect2i()
	shell.apply_layout()
	check(is_equal_approx(window.content_scale_factor, 1.0) and shell.insets == Vector4.ZERO, "back to scale 1 and no inset")
	shell.queue_free()
	await tree.process_frame
	window.content_scale_factor = before
	return true

## Carries item 3: the shell switches into the real ChecksMode, which runs a check that swaps its
## BLE manager, and out to Explore (and back) in the middle of a swap, with a blocking free. The
## FakeManager + FakeBle sum, sampled per frame and per node added, never passes 1.
func test_switching_through_the_real_checks_mode_keeps_one_manager() -> bool:
	check(FakeManager.live_count == 0 and FakeBle.Manager.live_count == 0, "a manager from an earlier test is still alive")
	var clock := VirtualClock.new()
	clock.time_scale = 50.0
	var peripherals := [FakeBle.Peripheral.new(ProfileGen.NAME, ADDRESS, clock)]
	var swapper := SwappingCheck.new()
	var made_ble := [0]
	var ble_factory := func() -> Node:
		made_ble[0] += 1
		var fake := FakeBle.Manager.new(clock, peripherals)
		fake.free_delay_ms = 120
		return fake
	var shell = Shell.instantiate()
	shell.mode_factory = func(mode_name: StringName):
		if mode_name == &"checks":
			var checks_mode := ChecksMode.new(ble_factory, clock, [swapper])
			checks_mode.results_path = CHECKS_RESULTS
			checks_mode.settings_path = CHECKS_SETTINGS
			return checks_mode
		return ExploreMode.new(FakeManager.new())
	var samples := []
	var on_frame := func(): samples.append(FakeManager.live_count + FakeBle.Manager.live_count)
	var on_node := func(_node): samples.append(FakeManager.live_count + FakeBle.Manager.live_count)
	tree.process_frame.connect(on_frame)
	tree.node_added.connect(on_node)
	tree.root.add_child(shell)
	for offset in [0, 5]:
		await shell.switch_to(&"checks")
		check(shell.current is ChecksMode, "offset %d: the real Checks mode is current" % offset)
		check(shell.current.results_path == CHECKS_RESULTS and shell.current.settings_path == CHECKS_SETTINGS,
			"offset %d: it keeps its results and settings in the test's folder, not the user's (FW-9): %s, %s" % [
			offset, shell.current.results_path, shell.current.settings_path])
		swapper.started = false
		shell.current.run_all()
		for _frame in 600:
			if swapper.started:
				break
			await tree.process_frame
		check(swapper.started, "offset %d: the swapping check began" % offset)
		for _frame in offset:
			await tree.process_frame
		await shell.switch_to(&"explore")
		check(shell.current is ExploreMode, "offset %d: back in Explore" % offset)
		check(FakeBle.Manager.live_count == 0 and FakeManager.live_count == 1,
			"offset %d: only Explore's manager is left (FakeBle %d, FakeManager %d)" % [offset, FakeBle.Manager.live_count, FakeManager.live_count])
		var made_then: int = made_ble[0]
		for _frame in 20:
			await tree.process_frame
		check(made_ble[0] == made_then, "offset %d: the freed Checks mode made no manager afterwards" % offset)
	tree.process_frame.disconnect(on_frame)
	tree.node_added.disconnect(on_node)
	check(not samples.is_empty() and samples.max() <= 1, "managers alive at once, per sample: %s" % [samples.max() if not samples.is_empty() else 0])
	check(swapper.swaps >= 1, "the check swapped at least once (%d)" % swapper.swaps)
	shell.queue_free()
	for _frame in 60:
		if FakeManager.live_count == 0 and FakeBle.Manager.live_count == 0:
			break
		await tree.process_frame
	check(FakeManager.live_count == 0 and FakeBle.Manager.live_count == 0, "no manager outlived the shell")
	for path in [CHECKS_RESULTS, CHECKS_SETTINGS]:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)
	if DirAccess.dir_exists_absolute(FOLDER):
		DirAccess.remove_absolute(FOLDER)
	return true

func test_desktop_shell_leaves_the_window_alone() -> bool:
	var window := tree.root
	var before := window.content_scale_factor
	var shell = _start_shell()
	check(shell.content_scale == 1.0 and is_equal_approx(window.content_scale_factor, before), "no content scale change by default")
	check(shell.insets == Vector4.ZERO, "no inset by default: %s" % shell.insets)
	return true

## Starts the shell from main.tscn. Explore gets a fresh FakeManager, passed to `setup` first,
## unless `explore` builds the mode instead; every other mode is a FakeChecksMode.
func _start_shell(setup := Callable(), explore := Callable()):
	check(FakeManager.live_count == 0, "a manager from an earlier test is still alive")
	var shell = Shell.instantiate()
	shell.mode_factory = func(mode_name: StringName):
		built.append(mode_name)
		if mode_name != &"explore":
			return FakeChecksMode.new()
		if explore.is_valid():
			return explore.call()
		var fake = FakeManager.new()
		if setup.is_valid():
			setup.call(fake)
		return ExploreMode.new(fake)
	tree.root.add_child(shell)
	return shell
