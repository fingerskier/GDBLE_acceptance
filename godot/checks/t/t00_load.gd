extends "res://checks/acceptance_check.gd"
## T00, load and identity (spec 7.5, R-P3-2). It passes when:
## - the GDBLE extension is loaded, and BluetoothManager and BleDevice exist;
## - the library that loaded is this platform's: the [libraries] key of gdble.gdextension that
##   Godot picks for this build's feature tags names a path where BUILD_INFO lists an artifact,
##   at that path or under it (as an iOS xcframework holds its framework), built for the target
##   triple of OS.get_name() and Engine.get_architecture_name();
## - in an editor or headless run, that library exists. An export keeps it outside the PCK.
## On Android the AAR carries the library, so T00 records "aar" and needs only the extension.
## The detail records the Godot version, OS, architecture, triple, library and BUILD_INFO build.
##
## T00 makes no manager and touches no adapter, so CI can fall back to it alone where Bluetooth
## can't be used (spec 7.9). GdbleLoader loads the extension (R-P3-24): the shell calls it at
## startup, since a project run from a fresh checkout has no editor extension list. loaded_before
## is the loader's record of whether the extension was loaded at startup. An editor or headless run
## passes either way; an export (feature template) fails unless it was.

const CheckFindings = preload("res://checks/check_findings.gd")
const GdbleLoader = preload("res://checks/gdble_loader.gd")

const EXTENSION := GdbleLoader.EXTENSION
const BUILD_INFO := "res://addons/gdble/BUILD_INFO.json"
const CLASSES: Array[StringName] = GdbleLoader.CLASSES
## The addon folder whose AARs carry the library on Android.
const ANDROID_AARS := "android"
## Rust target triples, by "<OS.get_name()>/<Engine.get_architecture_name()>".
const TRIPLES := {
	"macOS/arm64": "aarch64-apple-darwin",
	"macOS/x86_64": "x86_64-apple-darwin",
	"iOS/arm64": "aarch64-apple-ios",
	"Linux/arm64": "aarch64-unknown-linux-gnu",
	"Linux/x86_64": "x86_64-unknown-linux-gnu",
	"Windows/arm64": "aarch64-pc-windows-msvc",
	"Windows/x86_64": "x86_64-pc-windows-msvc",
	"Android/arm64": "aarch64-linux-android",
	"Android/x86_64": "x86_64-linux-android",
}

## func(tag: String) -> bool, the build's feature tags: OS.has_feature, which a test replaces to
## simulate an export.
var has_feature: Callable = Callable(OS, &"has_feature")

func _init() -> void:
	id = "T00"
	title = "Load and identity"
	start_state = &"connected" # Unused: T00 needs no peripheral, so the runner prepares nothing.

func run(_ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	var os_name := OS.get_name()
	var arch := Engine.get_architecture_name()
	var triple := target_triple(os_name, arch)
	found.detail = {"godot": Engine.get_version_info().string, "os": os_name, "arch": arch, "triple": triple}
	found.expect(not triple.is_empty(), "no target triple is known for %s/%s" % [os_name, arch])
	_check_loaded(found)
	var android := os_name == "Android"
	var build_info := _read_build_info(found, not android)
	if android:
		found.detail["library"] = {"path": "aar"}
		_check_build(found, build_info, ANDROID_AARS, triple, false)
	else:
		_check_library(found, build_info, triple)
	return found.result()

## The Rust target triple for `os_name` (OS.get_name()) and `arch` (Engine.get_architecture_name()),
## or "" for a platform GDBLE doesn't build for.
func target_triple(os_name: String, arch: String) -> String:
	return TRIPLES.get("%s/%s" % [os_name, arch], "")

## The library that Godot loads from `config` (a .gdextension) on a build whose feature tags pass
## `feature_test` (func(tag: String) -> bool), picked as GDExtension's find_extension_library does: of
## the [libraries] keys whose dot-separated tags are all present, the one with the most tags, the
## first among equals. Returns {key, path}, a relative path resolved against the extension's
## folder, or {} when no key matches.
func library_for(config: ConfigFile, feature_test: Callable) -> Dictionary:
	if not config.has_section("libraries"):
		return {}
	var best := {}
	var best_tags := 0
	for key: String in config.get_section_keys("libraries"):
		var tags := Array(key.split("."))
		if tags.size() <= best_tags or not tags.all(func(tag: String) -> bool: return feature_test.call(tag.strip_edges())):
			continue
		var path := String(config.get_value("libraries", key))
		if path.is_relative_path():
			path = EXTENSION.get_base_dir().path_join(path)
		best = {"key": key, "path": path}
		best_tags = tags.size()
	return best

## The builds that `build_info` (BUILD_INFO.json) lists for its artifacts at `library`, a path
## relative to the addon folder, or under it: {artifact path: {triple: build}}.
func builds_under(build_info: Dictionary, library: String) -> Dictionary:
	var builds := {}
	var artifacts = build_info.get("artifacts", {})
	if not (artifacts is Dictionary):
		return builds
	for path: String in artifacts:
		var entry = artifacts[path]
		if (path == library or path.begins_with(library + "/")) and entry is Dictionary and entry.get("builds") is Dictionary:
			builds[path] = entry.builds
	return builds

## Both classes exist, and an export had loaded the extension at startup, by GdbleLoader's record.
func _check_loaded(found: CheckFindings) -> void:
	GdbleLoader.ensure_loaded() # A no-op once the shell has called it at startup.
	var loaded_before: bool = GdbleLoader.loaded_at_start()
	found.detail["loaded_before"] = loaded_before
	if not loaded_before and has_feature.call("template"):
		found.note("the GDBLE extension was not loaded at startup")
	var classes := {}
	for each in CLASSES:
		classes[each] = ClassDB.class_exists(each)
		found.expect(classes[each], "the class %s does not exist" % each)
	found.detail["classes"] = classes

## BUILD_INFO.json as a Dictionary, or {} when it can't be read; that is a problem when `required`.
func _read_build_info(found: CheckFindings, required: bool) -> Dictionary:
	var parsed = null
	if FileAccess.file_exists(BUILD_INFO):
		parsed = JSON.parse_string(FileAccess.get_file_as_string(BUILD_INFO))
	if not (parsed is Dictionary and parsed.get("artifacts") is Dictionary):
		if required:
			found.note("%s is missing or is not a BUILD_INFO manifest" % BUILD_INFO)
		return {}
	found.detail["build_info"] = {"version": parsed.get("version"), "source_sha256": parsed.get("source_sha256")}
	return parsed

## The library Godot picks for this build exists in an editor build, and BUILD_INFO lists it,
## built for `triple`.
func _check_library(found: CheckFindings, build_info: Dictionary, triple: String) -> void:
	var config := ConfigFile.new()
	if config.load(EXTENSION) != OK:
		found.note("%s can't be read" % EXTENSION)
		return
	var library := library_for(config, has_feature)
	if library.is_empty():
		found.note("%s names no library for this build's feature tags" % EXTENSION)
		return
	found.detail["library"] = library
	var path: String = library.path
	if has_feature.call("editor"):
		library["exists"] = FileAccess.file_exists(path) or DirAccess.dir_exists_absolute(path)
		found.expect(library.exists, "the library %s does not exist" % path)
	_check_build(found, build_info, path.trim_prefix(EXTENSION.get_base_dir() + "/"), triple, true)

## Records the BUILD_INFO artifact at or under `library` that was built for `triple`, and its
## build. Finding none is a problem when `required`.
func _check_build(found: CheckFindings, build_info: Dictionary, library: String, triple: String, required: bool) -> void:
	var builds := builds_under(build_info, library)
	var paths := builds.keys()
	paths.sort()
	var built_for := []
	for path: String in paths:
		if builds[path].has(triple):
			found.detail["artifact"] = path
			found.detail["build"] = builds[path][triple]
			return
		built_for.append_array(builds[path].keys())
	if required:
		found.note("BUILD_INFO lists no artifact at or under %s built for %s; those it lists are built for %s" % [library, triple, built_for])
