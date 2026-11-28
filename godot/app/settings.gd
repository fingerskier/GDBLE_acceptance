class_name Settings
extends RefCounted
## The app's few persisted settings, in user://settings.cfg: the collector's URL and the platform
## label that Send posts under. Static, over a ConfigFile; every function takes the file's path
## as a last parameter so tests use a file of their own.

const ResultsWriter = preload("res://checks/results_writer.gd")

const PATH := "user://settings.cfg"
const SECTION := "app"
const COLLECTOR_URL := "collector_url"
const PLATFORM_LABEL := "platform_label"
## The collector's label rule (tools/collect.py).
const LABEL_PATTERN := "^[a-z0-9][a-z0-9._-]{0,63}$"
const LABEL_MAX := 64

static func get_value(key: String, default: Variant, path := PATH) -> Variant:
	var file := ConfigFile.new()
	if file.load(path) != OK:
		return default
	return file.get_value(SECTION, key, default)

## Saves `value` under `key`, keeping the other keys. Returns the save's error.
static func set_value(key: String, value: Variant, path := PATH) -> Error:
	var file := ConfigFile.new()
	file.load(path) # A missing file starts an empty one.
	file.set_value(SECTION, key, value)
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	return file.save(path)

## The collector's base URL, "" until one is saved.
static func collector_url(path := PATH) -> String:
	return str(get_value(COLLECTOR_URL, "", path))

## The saved platform label, else default_label().
static func platform_label(path := PATH) -> String:
	var saved := normalize_label(str(get_value(PLATFORM_LABEL, "", path)))
	return saved if not saved.is_empty() else default_label()

## <os>-<arch>, built from the values ResultsWriter records, as the collector's label: macos-arm64.
static func default_label() -> String:
	var label := normalize_label(ResultsWriter.default_label())
	return label if not label.is_empty() else "unknown"

## `raw` as a label the collector accepts: lowercase, every other character a "-", no leading
## "." or "-" or "_", at most LABEL_MAX characters. "" when nothing is left.
static func normalize_label(raw: String) -> String:
	var lowered := raw.strip_edges().to_lower()
	var out := ""
	for index in lowered.length():
		var character := lowered[index]
		var allowed := (character >= "a" and character <= "z") or (character >= "0" and character <= "9") \
			or character == "." or character == "_" or character == "-"
		out += character if allowed else "-"
	while not out.is_empty() and not _is_alphanumeric(out[0]):
		out = out.substr(1)
	return out.substr(0, LABEL_MAX)

static func _is_alphanumeric(character: String) -> bool:
	return (character >= "a" and character <= "z") or (character >= "0" and character <= "9")
