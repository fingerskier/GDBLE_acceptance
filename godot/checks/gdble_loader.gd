class_name GdbleLoader
extends RefCounted
## Loads the GDBLE extension once per process when Godot hasn't (R-P3-24). An export, or a project
## the editor has scanned, loads it at startup from its extension list; a project run from a fresh
## checkout has no .godot/extension_list.cfg, so nothing loads it. The shell calls ensure_loaded()
## first thing in _ready(), before the headless branch, so the CLI's manager factory, T00 and the
## UI's modes all find the classes, and loaded_at_start() keeps the state the shell found: whether
## the extension was loaded at startup. Loading makes no BluetoothManager and touches no adapter.

const EXTENSION := "res://addons/gdble/gdble.gdextension"
const CLASSES: Array[StringName] = [&"BluetoothManager", &"BleDevice"]

## Whether BluetoothManager was registered at the first ensure_loaded() call, or null before it.
static var _loaded_at_first_call: Variant = null

## Loads EXTENSION through GDExtensionManager unless BluetoothManager is registered already, and
## returns whether BluetoothManager and BleDevice exist afterwards. Calling it again changes
## nothing once they exist. The first call records the state it found (loaded_at_start()).
static func ensure_loaded() -> bool:
	var loaded := ClassDB.class_exists(CLASSES[0])
	if _loaded_at_first_call == null:
		_loaded_at_first_call = loaded
	if not loaded and FileAccess.file_exists(EXTENSION):
		GDExtensionManager.load_extension(EXTENSION)
	return CLASSES.all(func(each: StringName) -> bool: return ClassDB.class_exists(each))

## Whether the extension was loaded when ensure_loaded() was first called, which is at startup once
## the shell has run; null before that first call.
static func loaded_at_start() -> Variant:
	return _loaded_at_first_call

## Test seam: replaces the record of the first call; null, the default, is as before that call.
static func reset_record(state: Variant = null) -> void:
	_loaded_at_first_call = state
