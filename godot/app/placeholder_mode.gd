class_name PlaceholderMode
extends "res://app/app_mode.gd"
## Stands in for a mode that is not built yet (Checks and Results arrive in P3). Owns no
## BluetoothManager.

var title := ""

func _init(mode_title: String = "") -> void:
	title = mode_title

func _ready() -> void:
	var label := Label.new()
	label.text = "%s is not available in this build yet." % title
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(label)
