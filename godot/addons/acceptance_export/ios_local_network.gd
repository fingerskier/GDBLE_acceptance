@tool
extends EditorExportPlugin
## Adds NSLocalNetworkUsageDescription to iOS exports (R-P3-39). iOS 14+ asks before an app
## talks to a LAN address, which Send to the LAN collector does; without the key the prompt has no
## text and the connection is refused. It never uses the preset's additional_plist_content, which
## C01 needs empty so that NSBluetoothAlwaysUsageDescription is shown to come from GDBLE.
## The decisions live in plist_entry.gd, which tests can load: Godot instantiates an
## EditorExportPlugin only inside the editor.

const PlistEntry = preload("res://addons/acceptance_export/plist_entry.gd")

func _get_name() -> String:
	return "acceptance_ios_local_network"

func _export_begin(features: PackedStringArray, _is_debug: bool, _path: String, _flags: int) -> void:
	if not PlistEntry.applies_to(features):
		return
	call(PlistEntry.method_for(self), PlistEntry.entry())
