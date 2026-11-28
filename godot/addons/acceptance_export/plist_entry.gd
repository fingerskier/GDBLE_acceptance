@tool
extends RefCounted
## What the iOS export plugin adds to Info.plist, and how it hands it to the engine.

const USAGE_KEY := "NSLocalNetworkUsageDescription"
const USAGE_TEXT := "GDBLE Acceptance sends its results to the collector on your local network."
## Godot 4.5 renamed add_ios_plist_content; GDBLE's own export plugin chooses the same way.
const APPLE_EMBEDDED_METHOD := "add_apple_embedded_platform_plist_content"
const IOS_METHOD := "add_ios_plist_content"

## Godot calls _export_begin for every platform, so the platform's feature tag keeps the key
## iOS-only.
static func applies_to(features: PackedStringArray) -> bool:
	return "ios" in features

## The plist method `plugin` has: the 4.5+ name when it exists, else the older one.
static func method_for(plugin: Object) -> String:
	return APPLE_EMBEDDED_METHOD if plugin.has_method(APPLE_EMBEDDED_METHOD) else IOS_METHOD

static func entry() -> String:
	return "<key>%s</key><string>%s</string>" % [USAGE_KEY, USAGE_TEXT]
