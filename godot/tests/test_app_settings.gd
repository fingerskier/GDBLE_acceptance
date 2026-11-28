extends "res://tests/test_case.gd"
## Settings (user://settings.cfg: collector URL and platform label).

const ResultsWriter = preload("res://checks/results_writer.gd")
const Settings = preload("res://app/settings.gd")

const FOLDER := "user://test_app_settings"

func test_labels_are_normalized_for_the_collector() -> bool:
	var pattern := RegEx.create_from_string(Settings.LABEL_PATTERN)
	var cases := {"macOS-arm64": "macos-arm64", "iOS Test!": "ios-test-", "..x": "x", "  Pi_5.arm64 ": "pi_5.arm64",
		"": "", "---": "", "../../etc": "etc", "A".repeat(70): "a".repeat(64)}
	for raw in cases:
		var got := Settings.normalize_label(raw)
		check(got == cases[raw], "'%s' became '%s', not '%s'" % [raw, got, cases[raw]])
		check(got.is_empty() or pattern.search(got) != null, "'%s' is a label the collector accepts" % got)
	return true

func test_default_label_is_os_and_arch() -> bool:
	var expected := ("%s-%s" % [OS.get_name(), Engine.get_architecture_name()]).to_lower()
	check(Settings.default_label() == expected, "the default label is %s, not %s" % [expected, Settings.default_label()])
	check(RegEx.create_from_string(Settings.LABEL_PATTERN).search(Settings.default_label()) != null, "and the collector accepts it")
	check(ResultsWriter.default_label() == expected, "it comes from the values ResultsWriter records")
	return true

func test_values_persist_and_default() -> bool:
	var path := _fresh("settings.cfg")
	check(Settings.collector_url(path) == "", "no URL before one is saved")
	check(Settings.platform_label(path) == Settings.default_label(), "the label defaults")
	check(Settings.set_value(Settings.COLLECTOR_URL, "http://10.0.0.5:8787", path) == OK, "the URL saved")
	check(Settings.set_value(Settings.PLATFORM_LABEL, "iOS-arm64", path) == OK, "the label saved")
	check(Settings.collector_url(path) == "http://10.0.0.5:8787", "the URL came back, with the label saved after it")
	check(Settings.platform_label(path) == "ios-arm64", "the label comes back normalized")
	Settings.set_value(Settings.PLATFORM_LABEL, "!!!", path)
	check(Settings.platform_label(path) == Settings.default_label(), "a label with nothing usable falls back to the default")
	_clean()
	return true

func _fresh(file_name: String) -> String:
	_clean()
	DirAccess.make_dir_recursive_absolute(FOLDER)
	return FOLDER + "/" + file_name

func _clean() -> void:
	if not DirAccess.dir_exists_absolute(FOLDER):
		return
	for file in DirAccess.get_files_at(FOLDER):
		DirAccess.remove_absolute(FOLDER + "/" + file)
	DirAccess.remove_absolute(FOLDER)
