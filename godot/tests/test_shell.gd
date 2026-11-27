extends "res://tests/test_case.gd"
## The shell keeps exactly one mode, and so one BluetoothManager, alive at a time.

const Shell = preload("res://app/main.tscn")
const ExploreMode = preload("res://app/explore_mode.gd")
const FakeManager = preload("res://tests/fakes/fake_manager.gd")
const ADDRESS := "AA:BB:CC:DD:EE:01"

## Stands in for Checks and Results: owns a FakeManager, as the real Checks mode will own a
## BluetoothManager.
class FakeChecksMode extends "res://app/app_mode.gd":
	func _ready() -> void:
		manager = FakeManager.new()
		add_child(manager)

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
	check(elapsed < 3500, "the switch took %d ms; the bound is 3.5 s" % elapsed)
	check(elapsed >= 2900, "the switch took %d ms; it should wait about 3 s for the device" % elapsed)
	check(logs[0].has("disconnect " + ADDRESS), "teardown asked the stuck device to disconnect: %s" % [logs[0]])
	check(not is_instance_valid(manager), "the stuck manager was freed")
	check(shell.current is FakeChecksMode, "current is the Checks mode")
	check(FakeManager.live_count == 1, "one manager is alive after the switch (live: %d)" % FakeManager.live_count)
	return true

func test_teardown_disconnects_devices() -> bool:
	var fakes := []
	var shell = _start_shell(func(fake):
		fakes.append(fake)
		fake.add_connected_device(ADDRESS))
	var calls: Array = fakes[0].calls
	var device = fakes[0].get_connected_devices()[0]
	var started := Time.get_ticks_msec()
	await shell.switch_to(&"checks")
	var elapsed := Time.get_ticks_msec() - started
	check(not device.connected, "the connected device was disconnected")
	check(elapsed < 1000, "the switch took %d ms; it should end once the device reports disconnected" % elapsed)
	var stopped := calls.find("stop_scan")
	var dropped := calls.find("disconnect " + ADDRESS)
	check(stopped != -1 and dropped != -1 and stopped < dropped, "teardown stops the scan, then disconnects: %s" % [calls])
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

## Starts the shell from main.tscn. Explore gets a fresh FakeManager, passed to `setup` first;
## every other mode is a FakeChecksMode.
func _start_shell(setup := Callable()):
	check(FakeManager.live_count == 0, "a manager from an earlier test is still alive")
	var shell = Shell.instantiate()
	shell.mode_factory = func(mode_name: StringName):
		built.append(mode_name)
		if mode_name != &"explore":
			return FakeChecksMode.new()
		var fake = FakeManager.new()
		if setup.is_valid():
			setup.call(fake)
		return ExploreMode.new(fake)
	tree.root.add_child(shell)
	return shell
