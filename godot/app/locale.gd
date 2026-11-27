class_name Locale
extends RefCounted
## The acceptance app's UI language. The vendored explorer falls back to Chinese
## (locale/fallback="zh"), so the app forces English at startup.

static func force_english() -> void:
	TranslationServer.set_locale("en")
