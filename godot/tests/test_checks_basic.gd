extends "res://tests/test_case.gd"
## Checks T00–T05 (plan Task 4) against FakeBle at time_scale 50, each run by CheckRunner as a
## session runs it (tests/check_rig.gd): a pass test per check, and fail tests for T02
## (advertisements without manufacturer data) and T05 (a characteristic missing from discovery).
## Also the registry, the GDBLE loader and its record of startup (R-P3-24), T00's platform matching,
## T02 following --name (R-P3-25), and the helpers the checks share (SignalLog, CheckFindings). Every rig is freed at the end, and no FakeBle manager outlives a test or ever has
## company (R-P3-7).

const AcceptanceCheck = preload("res://checks/acceptance_check.gd")
const CheckCli = preload("res://checks/check_cli.gd")
const CheckFindings = preload("res://checks/check_findings.gd")
const CheckRegistry = preload("res://checks/check_registry.gd")
const CheckResult = preload("res://checks/check_result.gd")
const CheckRig = preload("res://tests/check_rig.gd")
const GdbleLoader = preload("res://checks/gdble_loader.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")
const SignalLog = preload("res://checks/signal_log.gd")
const VirtualClock = preload("res://checks/virtual_clock.gd")
const FakeBle = preload("res://tests/fakes/fake_ble.gd")
const T00 = preload("res://checks/t/t00_load.gd")
const T01 = preload("res://checks/t/t01_adapter.gd")
const T02 = preload("res://checks/t/t02_scan.gd")
const T03 = preload("res://checks/t/t03_scan_busy.gd")
const T04 = preload("res://checks/t/t04_connect.gd")
const T05 = preload("res://checks/t/t05_discover.gd")

## Repeats per check in the pass tests: a second repeat shows the first left the session fit.
const REPEATS := 2


## A FakeBle Manager whose adapter info is `reported`, as an addon that reports the host adapter's
## address would; GDBLE ecae959 reports null (src/backend.rs:299).
class AddressedManager extends FakeBle.Manager:
	var reported := {}

	func _init(virtual_clock: VirtualClock = null, nearby: Array = []) -> void:
		super(virtual_clock, nearby)

	func _adapter() -> Dictionary:
		return reported.duplicate()


var rig: CheckRig

## The registry starts with T00–T05, in order; later tasks append the checks after them.
func test_registry_lists_t00_to_t05() -> bool:
	var checks := CheckRegistry.all().slice(0, 6)
	check(_ids(checks) == ["T00", "T01", "T02", "T03", "T04", "T05"], "the registry starts with T00–T05, in order: %s" % [_ids(checks)])
	var shapes := {}
	for each in checks:
		shapes[each.id] = [Array(each.requires), each.start_state, each.repeat, each.title.is_empty()]
	var peripheral := ["peripheral"]
	check(shapes == {
		"T00": [[], &"connected", AcceptanceCheck.DEFAULT_REPEAT, false],
		"T01": [[], &"connected", AcceptanceCheck.DEFAULT_REPEAT, false],
		"T02": [peripheral, &"disconnected", AcceptanceCheck.DEFAULT_REPEAT, false],
		"T03": [peripheral, &"disconnected", AcceptanceCheck.DEFAULT_REPEAT, false],
		"T04": [peripheral, &"disconnected", AcceptanceCheck.DEFAULT_REPEAT, false],
		"T05": [peripheral, &"connected", AcceptanceCheck.DEFAULT_REPEAT, false],
	}, "requirements, start states, repeats and titles (T02–T04 start disconnected): %s" % [shapes])
	return true

## R-P3-24: ensure_loaded() makes the GDBLE classes exist, loads the extension at most once, and
## records the state it found at its first call only. (In a plain run this is the process's first
## call, from a project without an editor extension list, so it loads the extension itself.)
func test_gdble_loader_is_idempotent() -> bool:
	var saved = GdbleLoader.loaded_at_start()
	GdbleLoader.reset_record()
	var was_loaded := ClassDB.class_exists(&"BluetoothManager")
	check(GdbleLoader.ensure_loaded(), "the GDBLE classes exist after ensure_loaded()")
	check(ClassDB.class_exists(&"BluetoothManager") and ClassDB.class_exists(&"BleDevice"), "BluetoothManager and BleDevice are registered")
	check(GdbleLoader.loaded_at_start() == was_loaded, "the first call records the state it found: %s, not %s" % [GdbleLoader.loaded_at_start(), was_loaded])
	check(GdbleLoader.ensure_loaded() and GdbleLoader.loaded_at_start() == was_loaded, "a second call changes nothing")
	var listed := Array(GDExtensionManager.get_loaded_extensions()).count(GdbleLoader.EXTENSION)
	check(listed == 1, "%s is loaded once: listed %d times" % [GdbleLoader.EXTENSION, listed])
	GdbleLoader.reset_record(not was_loaded)
	GdbleLoader.ensure_loaded()
	check(GdbleLoader.loaded_at_start() == (not was_loaded), "a later call leaves the record alone")
	GdbleLoader.reset_record(saved)
	return true

## R-P3-24, white-box: the CLI's native manager factory goes through the loader. A plain Node stands
## in for BluetoothManager, so no real manager is made.
func test_cli_native_factory_goes_through_the_loader() -> bool:
	var saved = GdbleLoader.loaded_at_start()
	GdbleLoader.reset_record()
	var factory: Callable = CheckCli._native_manager_factory(&"Node")
	check(GdbleLoader.loaded_at_start() == null, "making the factory loads nothing yet")
	var made = factory.call()
	check(GdbleLoader.loaded_at_start() is bool, "calling the factory went through GdbleLoader.ensure_loaded()")
	check(made is Node and not made.is_class("BluetoothManager"), "it made the stand-in, not a BluetoothManager: %s" % [made])
	if made is Node:
		made.free()
	GdbleLoader.reset_record(saved)
	return true

## R-P3-14: once T00 is registered, --suite=ci runs it, then the C02 initialize rule, and exits 0.
func test_ci_suite_finds_t00() -> bool:
	rig = CheckRig.new("ci_suite")
	var out := "%s/ci_suite_cli.jsonl" % CheckRig.RESULTS_DIR
	var said := []
	var opts := CheckCli.parse(PackedStringArray(["--suite=ci", "--out=" + out]))
	opts["manager_factory"] = rig.make_manager
	opts["clock"] = rig.clock
	opts["log"] = func(line: String): said.append(line)
	var code: int = await CheckCli.execute(opts, rig.host)
	check(code == 0, "--suite=ci exits 0 with T00 registered and an adapter: %d\n%s" % [code, "\n".join(said)])
	var lines := rig.lines(out)
	var t00 := lines.filter(func(line: Dictionary) -> bool: return line.check == "T00")
	check(t00.size() == AcceptanceCheck.DEFAULT_REPEAT and t00.all(func(line: Dictionary) -> bool: return line.pass == true),
		"T00 ran its repeats and passed: %s" % [t00.map(func(line: Dictionary): return [line.pass, line.detail.get("problems")])])
	var c02 := lines.filter(func(line: Dictionary) -> bool: return line.check == CheckCli.CI_CHECK)
	check(c02.size() == 1 and c02[0].pass == true, "the C02 line follows and passes: %s" % [c02])
	check(rig.managers.size() == 1, "only the C02 rule made a manager; T00 makes none: %d" % rig.managers.size())
	rig.remove(out)
	await _finish()
	return true

## T00 passes on the installed addon and stays BLE-free. Every repeat reports the loader's record of
## the startup state as loaded_before (R-P3-24): false for a project without an editor extension
## list, true after an editor scan.
func test_t00_passes_without_ble() -> bool:
	rig = CheckRig.new("t00")
	var summary: Dictionary = await rig.run([T00.new()], REPEATS)
	check(summary == {"T00": _entry(REPEATS, REPEATS, 0, "")}, "T00 passed every repeat: %s\n%s" % [summary, _problems()])
	var lines := rig.lines()
	check(lines.size() == REPEATS, "one line per repeat: %d" % lines.size())
	if not lines.is_empty():
		var detail: Dictionary = lines[0].detail
		var triple: String = T00.new().target_triple(OS.get_name(), Engine.get_architecture_name())
		check(not triple.is_empty() and detail.get("triple") == triple and detail.get("build", {}).get("target") == triple,
			"the library that loaded was built for this platform's triple %s: %s" % [triple, detail])
		check(detail.get("godot") == Engine.get_version_info().string and detail.get("os") == OS.get_name()
			and detail.get("arch") == Engine.get_architecture_name(), "it records the engine and the host: %s" % [detail])
		check(detail.get("classes") == {"BluetoothManager": true, "BleDevice": true}, "both classes exist: %s" % [detail.get("classes")])
		var library: Dictionary = detail.get("library", {})
		check(library.get("exists") == true and String(library.get("path", "")).begins_with("res://addons/gdble/"),
			"the library exists in an editor build: %s" % [library])
		check(detail.get("build_info", {}).get("version") is String, "it records the addon's BUILD_INFO: %s" % [detail])
		var record = GdbleLoader.loaded_at_start()
		check(record is bool and lines.all(func(line: Dictionary) -> bool: return line.detail.get("loaded_before") == record),
			"every repeat reports the loader's startup record, %s: %s" % [record, lines.map(func(line: Dictionary): return line.detail.get("loaded_before"))])
	check(rig.managers.is_empty(), "T00 made no BLE manager")
	await _finish()
	return true

## T00's platform rules, apart from the installed addon: the triple, Godot's choice of library
## (every tag present, most tags win, the first among equals), and BUILD_INFO artifacts at a
## library's path or under it, as an iOS xcframework holds its framework (P5).
func test_t00_finds_the_library_for_the_platform() -> bool:
	var t00 = T00.new()
	var triples := {["macOS", "arm64"]: "aarch64-apple-darwin", ["macOS", "x86_64"]: "x86_64-apple-darwin",
		["Linux", "arm64"]: "aarch64-unknown-linux-gnu", ["Linux", "x86_64"]: "x86_64-unknown-linux-gnu",
		["iOS", "arm64"]: "aarch64-apple-ios", ["Windows", "x86_64"]: "x86_64-pc-windows-msvc",
		["Android", "arm64"]: "aarch64-linux-android", ["Web", "wasm32"]: ""}
	for host_pair: Array in triples:
		check(t00.target_triple(host_pair[0], host_pair[1]) == triples[host_pair], "%s/%s -> %s, not %s" % [
			host_pair[0], host_pair[1], triples[host_pair], t00.target_triple(host_pair[0], host_pair[1])])
	# The baseline addon's [libraries], in its order.
	var config := ConfigFile.new()
	for row in [["linux.debug.x86_64", "res://addons/gdble/libgdble.linux.x86_64.so"],
			["linux.release.x86_64", "res://addons/gdble/libgdble.linux.x86_64.so"],
			["macos.debug", "res://addons/gdble/libgdble.macos.x86_64.dylib"],
			["macos.release", "res://addons/gdble/libgdble.macos.x86_64.dylib"],
			["macos.debug.arm64", "res://addons/gdble/libgdble.macos.arm64.dylib"],
			["macos.release.arm64", "res://addons/gdble/libgdble.macos.arm64.dylib"],
			["android.release.arm64", "res://addons/gdble/libgdble.so"]]:
		config.set_value("libraries", row[0], row[1])
	check(t00.library_for(config, _features(["macos", "debug", "arm64", "64", "pc"])) ==
		{"key": "macos.debug.arm64", "path": "res://addons/gdble/libgdble.macos.arm64.dylib"},
		"on an arm64 Mac the arm64 key beats macos.debug, which also matches")
	check(t00.library_for(config, _features(["macos", "release", "x86_64"])) ==
		{"key": "macos.release", "path": "res://addons/gdble/libgdble.macos.x86_64.dylib"}, "an Intel Mac release build")
	check(t00.library_for(config, _features(["linux", "debug", "x86_64"])).get("key") == "linux.debug.x86_64", "Linux x86_64")
	check(t00.library_for(config, _features(["ios", "release", "arm64"])).is_empty(), "the baseline has no iOS library")
	var tied := ConfigFile.new()
	tied.set_value("libraries", "macos.arm64", "res://addons/gdble/first.dylib")
	tied.set_value("libraries", "macos.debug", "res://addons/gdble/second.dylib")
	tied.set_value("libraries", "ios.debug", "libgdble.ios.xcframework")
	check(t00.library_for(tied, _features(["macos", "debug", "arm64"])).get("key") == "macos.arm64", "the first of equals wins")
	check(t00.library_for(tied, _features(["ios", "debug", "arm64"])) ==
		{"key": "ios.debug", "path": "res://addons/gdble/libgdble.ios.xcframework"}, "a relative path is the extension folder's")
	var build := {"target": "aarch64-apple-ios"}
	var ios_info := {"artifacts": {
		"libgdble.ios.xcframework/ios-arm64/libgdble.framework/libgdble": {"builds": {"aarch64-apple-ios": build}},
		"libgdble.ios.xcframework/Info.plist": {"builds": {}},
		"libgdble.ios.xcframework-old/ios-arm64/libgdble": {"builds": {"aarch64-apple-ios": {}}},
		"libgdble.macos.arm64.dylib": {"builds": {"aarch64-apple-darwin": {}}},
	}}
	check(t00.builds_under(ios_info, "libgdble.ios.xcframework") == {
		"libgdble.ios.xcframework/ios-arm64/libgdble.framework/libgdble": {"aarch64-apple-ios": build},
		"libgdble.ios.xcframework/Info.plist": {},
	}, "the artifacts under an xcframework, and not a sibling that shares its prefix: %s" % [t00.builds_under(ios_info, "libgdble.ios.xcframework")])
	check(t00.builds_under(ios_info, "libgdble.macos.arm64.dylib") == {"libgdble.macos.arm64.dylib": {"aarch64-apple-darwin": {}}},
		"a file library is its own artifact")
	check(t00.builds_under(ios_info, "libgdble.so").is_empty(), "no artifact at or under libgdble.so")
	return true

## R-P3-24: T00 reports the loader's record of the startup state. An editor or headless run passes
## either way, since the shell loads GDBLE when nothing did; an export (feature template) fails when
## the extension wasn't loaded at startup. A simulated export swaps T00's feature test.
func test_t00_reports_the_startup_record() -> bool:
	var saved = GdbleLoader.loaded_at_start()
	GdbleLoader.ensure_loaded()
	for record: bool in [true, false]:
		GdbleLoader.reset_record(record)
		var editor_run: CheckResult = T00.new().run(null)
		check(editor_run.passed == true and editor_run.detail.get("loaded_before") == record,
			"an editor run reports the record (%s) and passes: %s" % [record, editor_run.detail])
	var exported = T00.new()
	exported.has_feature = func(tag: String) -> bool: return tag == "template" or (tag != "editor" and OS.has_feature(tag))
	GdbleLoader.reset_record(false)
	var unloaded: CheckResult = exported.run(null)
	var problems: PackedStringArray = unloaded.detail.get("problems", PackedStringArray())
	check(unloaded.passed == false and unloaded.error_code == CheckResult.MISMATCH
		and problems == PackedStringArray(["the GDBLE extension was not loaded at startup"]),
		"an export that didn't load the extension at startup fails, for that alone: %s" % [unloaded.detail])
	check(not unloaded.detail.get("library", {}).has("exists"), "an export doesn't look for the library file, which stays outside the PCK")
	GdbleLoader.reset_record(true)
	var loaded: CheckResult = exported.run(null)
	check(loaded.passed == true and loaded.detail.get("loaded_before") == true, "an export that loaded it at startup passes: %s" % [loaded.detail])
	GdbleLoader.reset_record(saved)
	return true

## T01: on a fresh manager per repeat, initialize() succeeds and a second one in progress is BUSY.
func test_t01_initializes_once_and_refuses_a_second() -> bool:
	rig = CheckRig.new("t01")
	var debug_before: bool = FakeBle.Manager._debug_mode
	var summary: Dictionary = await rig.run([T01.new()], REPEATS)
	check(summary == {"T01": _entry(REPEATS, REPEATS, 0, "")}, "T01 passed every repeat: %s\n%s" % [summary, _problems()])
	check(rig.managers.size() == REPEATS and rig.live_at_creation == [0, 0],
		"each repeat made its own manager, once the last was gone: live counts %s" % [rig.live_at_creation])
	check(rig.managers.all(func(made) -> bool: return not is_instance_valid(made)), "each repeat freed its manager")
	check(FakeBle.Manager._debug_mode == debug_before, "the process-wide debug flag ends as it began")
	var lines := rig.lines()
	var summary_of_fake := {"name": FakeBle.ADAPTER_NAME, "address_present": true, "address_null": true}
	if not lines.is_empty():
		check(lines[0].detail.get("adapter_info") == summary_of_fake and lines[0].detail.get("adapter") == summary_of_fake,
			"it records each adapter info's name, and that its address key is there and null: %s" % [lines[0].detail])
	await _finish()
	return true

## FW-5 (R-P3-26 as corrected by R-P3-46): an addon that reports the host adapter's address (GDBLE
## ecae959 never does) never gets it into a results line: not into detail.adapter or
## detail.adapter_info, nor into a problem when another key is missing. Presence stays the pass
## condition, so the address's form doesn't matter.
func test_t01_never_records_the_adapter_address() -> bool:
	var address := "11:22:33:44:55:66"
	var cases := {
		"named": {"reported": {"name": "hci0", "address": address}, "passes": 1, "name": "hci0"},
		"nameless": {"reported": {"address": address}, "passes": 0, "name": null},
	}
	for label in cases:
		rig = CheckRig.new("t01_%s" % label)
		# The factory takes the rig's parts, not the rig: the rig holds the factory, so a factory
		# that held the rig would keep both alive until exit.
		var clock := rig.clock
		var peripherals := rig.peripherals
		var faults := rig.faults
		var reported: Dictionary = cases[label].reported
		rig.ctx.manager_factory = func() -> Node:
			var made := AddressedManager.new(clock, peripherals)
			made.faults = faults
			made.reported = reported
			return made
		var summary: Dictionary = await rig.run([T01.new()], 1)
		check(summary.get("T01", {}).get("passes") == cases[label].passes, "%s: T01 %s: %s" % [label,
			"passed" if cases[label].passes == 1 else "failed on the missing name", summary])
		var text := FileAccess.get_file_as_string(rig.writer.path) if FileAccess.file_exists(rig.writer.path) else ""
		check(not text.is_empty() and not text.to_lower().contains(address.to_lower()), "%s: the address is nowhere in the line: %s" % [label, text])
		var shown := {"name": cases[label].name, "address_present": true, "address_null": false}
		var detail: Dictionary = rig.lines()[0].detail if not rig.lines().is_empty() else {}
		check(detail.get("adapter") == shown and detail.get("adapter_info") == shown, "%s: only the name and the key's presence: %s" % [label, detail])
		await _finish()
	return true

## T02: each repeat discovers the peripheral afresh on a fresh manager, then stops and times a scan.
func test_t02_scans_on_a_fresh_manager_each_repeat() -> bool:
	rig = CheckRig.new("t02")
	var summary: Dictionary = await rig.run([T02.new()], REPEATS)
	check(summary == {"T02": _entry(REPEATS, REPEATS, 0, "")}, "T02 passed every repeat: %s\n%s" % [summary, _problems()])
	var kinds := rig.lines().map(func(line: Dictionary): return line.detail.get("sighting_kind"))
	check(kinds == ["discovered", "discovered"], "each repeat's fresh manager reported a first discovery: %s" % [kinds])
	# Discovery's manager serves repeat 1's preparation; each repeat then makes a fresh one, and each
	# later preparation one more, every one once the last was gone.
	check(rig.managers.size() == 2 * REPEATS and rig.live_at_creation.all(func(count: int) -> bool: return count == 0),
		"managers made: %d, live counts at each creation %s" % [rig.managers.size(), rig.live_at_creation])
	check(rig.ctx.client == null, "T02 freed its client and manager at the end")
	await _finish()
	return true

func test_t02_fails_without_manufacturer_data() -> bool:
	rig = CheckRig.new("t02_fail")
	rig.faults["advert_missing_manufacturer"] = true
	var summary: Dictionary = await rig.run([T02.new()], 1)
	check(summary == {"T02": _entry(0, 1, 0, CheckResult.MISMATCH)}, "T02 failed: %s" % [summary])
	var problems := _problems()
	check(problems.any(func(problem: String) -> bool: return problem.contains("manufacturer data for company 0xFFFF is missing")),
		"it names the missing manufacturer data: %s" % [problems])
	await _finish()
	return true

## R-P3-25: with --name set to another unit's name (ctx.name, as CheckCli sets it), T02 expects that
## name in the advertisement, as discovery and T04 do; every other field is still the profile's.
func test_t02_follows_the_name_option() -> bool:
	rig = CheckRig.new("t02_name")
	rig.peripherals[0].name = ProfileGen.SECOND_NAME
	rig.ctx.name = ProfileGen.SECOND_NAME
	var summary: Dictionary = await rig.run([T02.new()], 1)
	check(summary == {"T02": _entry(1, 1, 0, "")}, "T02 passed against a unit named %s: %s\n%s" % [ProfileGen.SECOND_NAME, summary, _problems()])
	var lines := rig.lines()
	check(not lines.is_empty() and lines[0].detail.get("advertisement", {}).get("name") == ProfileGen.SECOND_NAME,
		"it judged that unit's advertisement: %s" % [lines])
	await _finish()
	return true

## T03: a start_scan() during a scan is BUSY, and stop_scan() names and stops the running scan.
func test_t03_second_scan_is_busy() -> bool:
	rig = CheckRig.new("t03")
	var summary: Dictionary = await rig.run([T03.new()], REPEATS)
	check(summary == {"T03": _entry(REPEATS, REPEATS, 0, "")}, "T03 passed every repeat: %s\n%s" % [summary, _problems()])
	for line in rig.lines():
		var ids: Dictionary = line.detail.get("scan_ids", {})
		check(ids.get("stop_scan") == ids.get("first") and ids.get("second", 0) > ids.get("first", 0),
			"stop_scan() returned the first scan's ID: %s" % [ids])
	await _finish()
	return true

## T04: connecting from disconnected emits the three connect signals; again is "already_connected".
func test_t04_connect_emits_its_signals() -> bool:
	rig = CheckRig.new("t04")
	var summary: Dictionary = await rig.run([T04.new()], REPEATS)
	check(summary == {"T04": _entry(REPEATS, REPEATS, 0, "")}, "T04 passed every repeat: %s\n%s" % [summary, _problems()])
	for line in rig.lines():
		check(line.detail.get("connect_signals") == ["device_connecting", "connected", "device_connected"],
			"the connect's signals, in order: %s" % [line.detail.get("connect_signals")])
	await _finish()
	return true

## T05: discovery matches the profile, and the detail records services_detail() (R-P3-13).
func test_t05_discovers_the_profile() -> bool:
	rig = CheckRig.new("t05")
	var summary: Dictionary = await rig.run([T05.new()], REPEATS)
	check(summary == {"T05": _entry(REPEATS, REPEATS, 0, "")}, "T05 passed every repeat: %s\n%s" % [summary, _problems()])
	for line in rig.lines():
		var detail: Dictionary = line.detail
		check(detail.get("secondary_present") == true and detail.get("ignored") == [] and detail.get("standard_extras") == {},
			"it records what compare_services() tolerated: %s" % [detail])
	await _finish()
	return true

func test_t05_fails_on_a_missing_characteristic() -> bool:
	rig = CheckRig.new("t05_fail")
	rig.faults["omit_chars"] = ["rw/write_log"]
	var summary: Dictionary = await rig.run([T05.new()], 1)
	check(summary == {"T05": _entry(0, 1, 0, CheckResult.MISMATCH)}, "T05 failed: %s" % [summary])
	var problems := _problems()
	check(problems.any(func(problem: String) -> bool: return problem.contains("rw/write_log")), "it names rw/write_log: %s" % [problems])
	var lines := rig.lines()
	check(not lines.is_empty() and lines[0].detail.has("secondary_present"), "a failure records services_detail() too")
	await _finish()
	return true

func test_signal_log_records_and_lets_go() -> bool:
	var clock := VirtualClock.new()
	var device := FakeBle.Device.new()
	var connections_before := Signal(device, &"connected").get_connections().size()
	var signals := SignalLog.new(clock)
	signals.listen(device, [&"connected", &"connection_failed", &"characteristic_read"])
	device.connected.emit()
	device.characteristic_read.emit("00000201-b5a3-f393-e0a9-e50e24dcca9e", PackedByteArray([1, 2]))
	device.connection_failed.emit("refused")
	check(signals.names() == [&"connected", &"characteristic_read", &"connection_failed"], "emissions in order: %s" % [signals.names()])
	check(signals.args_of(&"connected") == [[]] and signals.args_of(&"connection_failed") == [["refused"]]
		and signals.args_of(&"characteristic_read") == [["00000201-b5a3-f393-e0a9-e50e24dcca9e", PackedByteArray([1, 2])]],
		"each emission's arguments: %s" % [signals.entries])
	check(signals.entries.all(func(entry: Dictionary) -> bool: return entry.t_ms is int and entry.t_ms >= 0), "each has its time")
	check(Signal(device, &"connected").get_connections().size() == connections_before + 1, "the log connected once per signal")
	signals = null
	check(Signal(device, &"connected").get_connections().size() == connections_before, "freeing the log dropped its connections")
	device.connected.emit()
	return true

## SignalLog.count(): the emissions of a signal whose first argument is a given value, such as a
## characteristic UUID, or the operation that operation_failed names. A first argument of another
## type is not that value.
func test_signal_log_counts_by_first_argument() -> bool:
	var device := FakeBle.Device.new()
	var signals := SignalLog.new(VirtualClock.new())
	signals.listen(device, [&"characteristic_read", &"operation_failed", &"connected"])
	var uuid := "00000201-b5a3-f393-e0a9-e50e24dcca9e"
	device.characteristic_read.emit(uuid, PackedByteArray([1]))
	device.characteristic_read.emit("00000202-b5a3-f393-e0a9-e50e24dcca9e", PackedByteArray([2]))
	device.characteristic_read.emit(uuid, PackedByteArray([3]))
	device.operation_failed.emit("read_characteristic", "读取特征值失败: ATT error 0x80")
	device.connected.emit()
	check(signals.count(&"characteristic_read", uuid) == 2, "two reads of %s: %d" % [uuid, signals.count(&"characteristic_read", uuid)])
	check(signals.count(&"operation_failed", "read_characteristic") == 1 and signals.count(&"operation_failed", "subscribe_characteristic") == 0,
		"operation_failed by the operation it names")
	check(signals.count(&"characteristic_read", PackedByteArray([1])) == 0, "a value of another type matches nothing")
	check(signals.count(&"connected", null) == 0, "a signal without arguments has no first one")
	check(signals.count(&"characteristic_written", uuid) == 0, "nor has a signal it doesn't listen to")
	return true

## CheckFindings.succeeded_with(): a success with the value the spec wants, such as null, a reason
## or the bytes a read must give. succeeded_with_bytes(): a success with bytes, as every read has.
func test_findings_check_values() -> bool:
	var found := CheckFindings.new()
	check(found.succeeded_with(_success(null), null, "a subscribe"), "a clean subscribe")
	check(found.succeeded_with(_success("already_subscribed"), "already_subscribed", "subscribing again"), "the reason the spec wants")
	check(found.succeeded_with(_success(PackedByteArray([1, 2])), PackedByteArray([1, 2]), "a read"), "the bytes the spec wants")
	check(found.succeeded_with_bytes(_success(PackedByteArray()), "an empty read"), "no bytes are still bytes")
	check(found.problems.is_empty() and found.result().passed == true, "none of them is a problem: %s" % [found.problems])
	var off := CheckFindings.new()
	check(not off.succeeded_with(_success("already_subscribed"), null, "the first subscribe"), "a reason where none was wanted")
	check(not off.succeeded_with(_success(PackedByteArray([1, 2])), "already_subscribed", "subscribing"), "bytes where a reason was wanted")
	check(not off.succeeded_with(_success(PackedByteArray([1, 3])), PackedByteArray([1, 2]), "reading"), "other bytes")
	check(not off.succeeded_with(_success(PackedByteArray()), PackedByteArray([1]), "reading again"), "no bytes")
	check(not off.succeeded_with_bytes(_success("text"), "a read"), "a read whose value isn't bytes")
	var verdict := off.result()
	check(verdict.error_code == CheckResult.MISMATCH and verdict.detail.get("problems") == PackedStringArray([
		"the first subscribe gave \"already_subscribed\", not null",
		"subscribing gave 0102, not \"already_subscribed\"",
		"reading gave 0103, not 0102",
		"reading again gave no bytes, not 01",
		"a read gave \"text\", not bytes",
	]), "each is a mismatch, with both values: %s" % [verdict.detail])
	var failing := CheckFindings.new()
	check(not failing.succeeded_with(_failure("NOT_CONNECTED", "Device is not connected"), null, "unsubscribing"), "a failure")
	check(not failing.succeeded_with_bytes(_failure("READ_FAILED", "Read failed: ATT error 0x80"), "reading"), "a failed read")
	verdict = failing.result()
	check(verdict.error_code == "NOT_CONNECTED" and verdict.detail.get("problems", []).size() == 2
		and verdict.detail.get("errors", {}).has("reading"), "each failure is noted with its code: %s" % [verdict.detail])
	return true

func test_findings_make_the_verdict() -> bool:
	var clean := CheckFindings.new()
	clean.detail["seen"] = 1
	var verdict := clean.result()
	check(verdict.passed == true and verdict.error_code == "" and verdict.detail == {"seen": 1}, "no problems: ok(detail)")
	var mismatch := CheckFindings.new()
	check(mismatch.expect(true, "unseen") and not mismatch.expect(false, "a difference"), "expect() returns its condition")
	verdict = mismatch.result()
	check(verdict.passed == false and verdict.error_code == CheckResult.MISMATCH
		and verdict.detail.get("problems") == PackedStringArray(["a difference"]), "no failed call: MISMATCH: %s" % [verdict.detail])
	var failing := CheckFindings.new()
	failing.note("noted first, without a code")
	check(not failing.succeeded(_failure("TIMEOUT", "connect"), "connecting"), "a failed call")
	check(not failing.succeeded(_failure("NOT_CONNECTED", ""), "reading") and failing.succeeded({"ok": true}, "writing"), "and another")
	verdict = failing.result()
	check(verdict.error_code == "TIMEOUT", "the first code a failed call reported is the run's: %s" % verdict.error_code)
	check(verdict.detail.get("problems", []).size() == 3 and verdict.detail.get("errors", {}).get("connecting", {}).get("code") == "TIMEOUT",
		"every problem is listed, and each failed call's error by stage: %s" % [verdict.detail])
	var expecting := CheckFindings.new()
	check(expecting.failed_with(_failure("BUSY", ""), "BUSY", "a second scan"), "the code the spec wants")
	check(not expecting.failed_with({"ok": true}, "BUSY", "a third scan"), "a success where a failure was wanted")
	check(not expecting.failed_with(_failure("SCAN_FAILED", "radio"), "BUSY", "a fourth scan"), "another code")
	verdict = expecting.result()
	check(verdict.error_code == "SCAN_FAILED" and verdict.detail.get("problems", []).size() == 2,
		"another code passes through: %s" % [verdict.detail])
	return true

func _failure(code: String, message: String) -> Dictionary:
	return {"ok": false, "id": 1, "phase": &"failed", "value": null, "event": {},
		"error": {"code": code, "message": message, "retryable": false, "details": {}}}

func _success(value) -> Dictionary:
	return {"ok": true, "id": 1, "phase": &"succeeded", "value": value, "event": {},
		"error": {"code": "", "message": "", "retryable": false, "details": {}}}

## A has_feature stand-in that has exactly `tags`.
func _features(tags: Array) -> Callable:
	return func(tag: String) -> bool: return tags.has(tag)

## Every problem the session's results lines record.
func _problems() -> Array:
	var problems := []
	for line in rig.lines():
		problems.append_array(line.detail.get("problems", []))
	return problems

func _finish() -> void:
	for problem in await rig.finish():
		check(false, problem)

func _entry(passes: int, runs: int, skipped: int, last_error: String) -> Dictionary:
	return {"passes": passes, "runs": runs, "skipped": skipped, "last_error": last_error}

func _ids(checks: Array) -> Array:
	return checks.map(func(each) -> String: return each.id)
