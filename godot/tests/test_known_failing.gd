extends "res://tests/test_case.gd"
## KnownFailing (R-P3-34): the one machine-readable list of known-failing checks.

const KnownFailing = preload("res://checks/known_failing.gd")

const FOLDER := "user://test_known_failing"

func test_known_failing_list() -> bool:
	var parser := JSON.new()
	check(FileAccess.file_exists(KnownFailing.PATH) and parser.parse(FileAccess.get_file_as_string(KnownFailing.PATH)) == OK
		and parser.data is Dictionary, "the shipped list is a JSON object")
	var path := _fresh("known.json")
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string('{"T09": "https://example.invalid/issues/1", "T12": "differs on CoreBluetooth"}')
	file.close()
	check(KnownFailing.entries(path) == {"T09": "https://example.invalid/issues/1", "T12": "differs on CoreBluetooth"}, "entries: %s" % [KnownFailing.entries(path)])
	check(Array(KnownFailing.ids(path)) == ["T09", "T12"], "ids: %s" % [KnownFailing.ids(path)])
	check(KnownFailing.entries(FOLDER + "/missing.json") == {}, "a missing file is an empty list")
	file = FileAccess.open(path, FileAccess.WRITE)
	file.store_string("[1, 2]")
	file.close()
	Engine.print_error_messages = false # The error about a list that is not an object is expected.
	check(KnownFailing.entries(path) == {}, "a list that is not an object is empty")
	Engine.print_error_messages = true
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
