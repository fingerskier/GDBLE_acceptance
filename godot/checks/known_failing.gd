class_name KnownFailing
extends RefCounted
## The checks that also fail on the macOS baseline because of a confirmed pre-existing defect
## (spec 7.8, R-P3-34). godot/checks/known_failing.json is the one machine-readable list: a JSON
## object mapping a check id to its issue link or reason, {} by default. They are left out of the
## pass bar and the exit code but stay listed (results/README.md documents each with its link).
## tools/summarize.py reads the same file.

const PATH := "res://checks/known_failing.json"

## {check id: issue link or reason}. A missing file is {}; a file that is not a JSON object is {}
## too, with an error, so a broken list never hides a failing check by accident.
static func entries(path := PATH) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var parser := JSON.new()
	if parser.parse(FileAccess.get_file_as_string(path)) != OK or not (parser.data is Dictionary):
		push_error("KnownFailing: %s is not a JSON object of check id to reason" % path)
		return {}
	var clean := {}
	for key in parser.data:
		clean[str(key)] = str(parser.data[key])
	return clean

## The ids of entries(), for CheckRunner.exit_code().
static func ids(path := PATH) -> PackedStringArray:
	return PackedStringArray(entries(path).keys())
