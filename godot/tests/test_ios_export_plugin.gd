extends "res://tests/test_case.gd"
## The iOS local-network export plugin's decisions (R-P3-39). The plugin itself is an
## EditorExportPlugin, which Godot instantiates only in the editor, so a --script run can't
## create it: a real iOS export checks the plugin (C01 in CI). Here its helper is pinned: which exports get the entry, and which
## engine method receives it.

const PlistEntry = preload("res://addons/acceptance_export/plist_entry.gd")

class Newer:
	extends RefCounted
	func add_apple_embedded_platform_plist_content(_text: String) -> void:
		pass
	func add_ios_plist_content(_text: String) -> void:
		pass

class Older:
	extends RefCounted
	func add_ios_plist_content(_text: String) -> void:
		pass

func test_only_ios_exports_get_the_entry() -> bool:
	check(PlistEntry.applies_to(PackedStringArray(["ios", "mobile", "arm64"])), "iOS")
	for features in [["macos", "universal"], ["linux", "x86_64"], ["windows"], []]:
		check(not PlistEntry.applies_to(PackedStringArray(features)), "no entry for %s" % [features])
	return true

func test_dispatch_prefers_the_apple_embedded_name_and_falls_back() -> bool:
	check(PlistEntry.method_for(Newer.new()) == "add_apple_embedded_platform_plist_content", "4.5+ name")
	check(PlistEntry.method_for(Older.new()) == "add_ios_plist_content", "pre-4.5 name")
	return true

func test_the_entry_is_one_key_with_text() -> bool:
	check(PlistEntry.entry() == "<key>NSLocalNetworkUsageDescription</key><string>%s</string>" % PlistEntry.USAGE_TEXT,
		"entry: %s" % PlistEntry.entry())
	check(not PlistEntry.USAGE_TEXT.is_empty() and "<" not in PlistEntry.USAGE_TEXT and "&" not in PlistEntry.USAGE_TEXT,
		"the text is non-empty and needs no XML escaping")
	return true
