class_name ResultsWriter
extends RefCounted
## Appends results as JSON Lines (spec 7.7): one object per result, with exactly the keys of
## Global Constraints (KEYS). The file is opened for each line, so a run that dies keeps every
## line written before it.
##
## `detail` is made plain JSON first, the same on every engine: packed byte arrays become lowercase
## hex strings, other packed arrays arrays, StringNames strings, dictionary keys strings, and NaN
## or infinite floats null (Godot 4.2.2 would write invalid JSON for those).
##
## Every line's detail.session names the invocation it belongs to (R-P3-47): the start time and
## random hex, unique per invocation. The runner gives each run() a new one, and a writer starts with
## one of its own, so ChecksMode's writer per manual-check Record makes each manual line its own
## session. Lines of two invocations never share it, so the collector's exact-text dedupe keeps both
## even when everything else matches, and the summaries judge the pass bar per invocation.

const CheckResult = preload("res://checks/check_result.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")
const _ResultsWriter = preload("res://checks/results_writer.gd")

const KEYS: Array[String] = ["check", "run", "pass", "skipped", "ms", "error_code", "detail", "addon", "godot",
	"os", "arch", "device", "peripheral", "app_commit", "ts"]
const BUILD_INFO_PATH := "res://addons/gdble/BUILD_INFO.json"
const PIN_PATH := "res://app/pin.json"
## Written by the build stamp (git rev-parse --short HEAD) before an export or a results run.
const BUILD_COMMIT_PATH := "res://app/build_commit.txt"
const RESULTS_DIR := "user://results"
## app_commit without a build stamp.
const DEV_COMMIT := "dev"
## The default file name's commit when pin.json names none, as for a --path install.
const NO_COMMIT := "unknown"

## Where lines go: an absolute path, or one under user:// or res://.
var path := ""
## The keys every line shares: addon, godot, os, arch, device, peripheral and app_commit.
var meta := {}
## The generation whose results are written, or -1 for any. The runner sets it to each step's
## generation, so a write from a step it has abandoned is refused (R-P3-17).
var generation := -1
## Writes refused for a stale generation.
var refused := 0
## Lines that could not be written, and the last reason.
var failed := 0
var last_error := ""
## detail.session of the lines written from now on: new_session() at first, a new one per run().
var session := new_session()

## `results_path` may be relative to the working directory (the project under --path).
func _init(results_path: String, results_meta: Dictionary) -> void:
	path = results_path
	if path.is_relative_path():
		path = DirAccess.open(".").get_current_dir().path_join(path).simplify_path()
	meta = results_meta

## Appends one line for `result`, run `run` of `check_id`. A write from `from_generation` that is
## not the current generation is refused; leave it out (manual checks) to write regardless.
func write(check_id: String, run: int, result: CheckResult, from_generation := -1) -> void:
	if from_generation != -1 and generation != -1 and from_generation != generation:
		refused += 1
		return
	var detail: Dictionary = _plain(result.detail)
	detail["session"] = session
	var line := {
		"check": check_id, "run": run, "pass": result.passed, "skipped": result.skipped, "ms": result.ms,
		"error_code": result.error_code, "detail": detail,
	}
	for key in ["addon", "godot", "os", "arch", "device", "peripheral", "app_commit"]:
		line[key] = meta.get(key)
	line["ts"] = Time.get_datetime_string_from_system(true) + "Z"
	_append(JSON.stringify(line, "", false))

## Records the peripheral that discovery found, for the lines written from now on.
func set_peripheral(peripheral_info: Dictionary) -> void:
	meta["peripheral"] = _ResultsWriter.peripheral_meta(peripheral_info)

## The shared keys of a run's lines:
## - addon: version and source_sha256 from the installed BUILD_INFO.json; source_commit (the
##   addon's commit), pinned and source (commit, artifact or path) from pin.json, which
##   tools/fetch_addon.py writes. A --path install has pinned false and no commit.
## - godot, os, arch and device: Engine.get_version_info().string, OS.get_name(),
##   Engine.get_architecture_name() and OS.get_model_name().
## - peripheral: peripheral_meta(peripheral_info).
## - app_commit: the build stamp, or "dev" without one.
## The file paths are parameters for tests.
static func build_meta(peripheral_info: Dictionary, pin_path := PIN_PATH, build_info_path := BUILD_INFO_PATH,
		build_commit_path := BUILD_COMMIT_PATH) -> Dictionary:
	var build_info := _read_json(build_info_path)
	var pin := _read_json(pin_path)
	return {
		"addon": {
			"version": build_info.get("version"),
			"source_commit": pin.get("commit"),
			"source_sha256": build_info.get("source_sha256", pin.get("source_sha256")),
			"pinned": pin.get("pinned") == true,
			"source": pin.get("source"),
		},
		"godot": Engine.get_version_info().string,
		"os": OS.get_name(),
		"arch": Engine.get_architecture_name(),
		"device": OS.get_model_name(),
		"peripheral": peripheral_meta(peripheral_info),
		"app_commit": _app_commit(build_commit_path),
	}

## {name, fw, board} from a context's peripheral_info: the name defaults to ProfileGen.NAME, and
## an unread revision is null.
static func peripheral_meta(peripheral_info: Dictionary) -> Dictionary:
	return {
		"name": peripheral_info.get("name", ProfileGen.NAME),
		"fw": peripheral_info.get("fw"),
		"board": peripheral_info.get("board"),
	}

## A new invocation id: the UTC time and 32 random bits, as 20261128T041500Z-1a2b3c4d. Godot seeds
## randi() at startup, so two processes started in the same second still differ.
static func new_session() -> String:
	var now := Time.get_datetime_string_from_system(true).replace("-", "").replace(":", "")
	return "%sZ-%08x" % [now, randi()]

## <os>-<arch>, lowercase: macos-arm64, linux-x86_64.
static func default_label() -> String:
	return ("%s-%s" % [OS.get_name(), Engine.get_architecture_name()]).to_lower()

## user://results/<label>-<YYYY-MM-DD>-<addon commit, 7 characters>.jsonl, with NO_COMMIT for an
## addon without a commit.
static func default_path(results_meta: Dictionary, label: String) -> String:
	var commit = results_meta.get("addon", {}).get("source_commit")
	var short := NO_COMMIT
	if commit is String and not commit.is_empty():
		short = commit.substr(0, 7)
	return "%s/%s-%s-%s.jsonl" % [RESULTS_DIR, label, Time.get_date_string_from_system(), short]

func _append(text: String) -> void:
	var folder := path.get_base_dir()
	if not DirAccess.dir_exists_absolute(folder):
		DirAccess.make_dir_recursive_absolute(folder)
	var file: FileAccess
	if FileAccess.file_exists(path):
		file = FileAccess.open(path, FileAccess.READ_WRITE)
	else:
		file = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		failed += 1
		last_error = "cannot open %s: %s" % [path, error_string(FileAccess.get_open_error())]
		push_error("ResultsWriter: " + last_error)
		return
	file.seek_end()
	file.store_line(text)
	file.close()

static func _read_json(json_path: String) -> Dictionary:
	if not FileAccess.file_exists(json_path):
		return {}
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(json_path))
	return parsed if parsed is Dictionary else {}

static func _app_commit(build_commit_path: String) -> String:
	if not FileAccess.file_exists(build_commit_path):
		return DEV_COMMIT
	var stamp := FileAccess.get_file_as_string(build_commit_path).strip_edges()
	return DEV_COMMIT if stamp.is_empty() else stamp

## `value` as plain JSON values (see the script's doc).
func _plain(value):
	match typeof(value):
		TYPE_DICTIONARY:
			var plain := {}
			for key in value:
				plain[str(key)] = _plain(value[key])
			return plain
		TYPE_ARRAY:
			return value.map(func(item): return _plain(item))
		TYPE_PACKED_BYTE_ARRAY:
			return value.hex_encode()
		TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY, TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY, TYPE_PACKED_STRING_ARRAY:
			return Array(value).map(func(item): return _plain(item))
		TYPE_FLOAT:
			return null if is_nan(value) or is_inf(value) else value
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING:
			return value
	return str(value)
