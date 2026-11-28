@tool
extends EditorPlugin
## Registers the iOS export plugin while the editor (or a headless export) runs.

const ExportPlugin = preload("res://addons/acceptance_export/ios_local_network.gd")

var _export_plugin: EditorExportPlugin

func _enter_tree() -> void:
	_export_plugin = ExportPlugin.new()
	add_export_plugin(_export_plugin)

func _exit_tree() -> void:
	remove_export_plugin(_export_plugin)
	_export_plugin = null
