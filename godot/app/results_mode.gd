class_name ResultsMode
extends "res://app/app_mode.gd"
## The Results tab (spec 7.7): lists the results files under user://results/, newest first, with
## the passes/runs per check of the selected one and whether it met the pass bar, judged per
## invocation (summarize()). Copy puts the file's text on the clipboard. Send
## POSTs it to `<collector URL>/results` (tools/collect.py) with the header
## `X-Platform-Label: <label>`; on a failure the file stays where it is and the status line reads
## `Send failed: <reason>`. The collector URL and the label persist in Settings. Owns no
## BluetoothManager.

const _ResultsMode = preload("res://app/results_mode.gd")
const Settings = preload("res://app/settings.gd")
const CheckResult = preload("res://checks/check_result.gd")
const KnownFailing = preload("res://checks/known_failing.gd")
const ResultsWriter = preload("res://checks/results_writer.gd")

## The counts of T21 (one run of this many cycles), as tools/summarize.py counts them.
const SOAK_CHECK := "T21"
const SOAK_CYCLES := 50

## The folder to list; tests use a folder of their own.
var results_dir := ResultsWriter.RESULTS_DIR
## Where the settings are kept.
var settings_path := Settings.PATH
## The ids whose bar shows "known-failing" (KnownFailing.entries()), as tools/summarize.py shows them.
var known_failing := {}
var url_edit: LineEdit
var label_edit: LineEdit
var file_list: ItemList
var summary_list: ItemList
var status: Label
var copy_button: Button
var send_button: Button
## The full paths of file_list's rows.
var paths: Array[String] = []

var _http: HTTPRequest
var _sending := false

func _ready() -> void:
	known_failing = KnownFailing.entries()
	var layout := VBoxContainer.new()
	layout.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layout.add_theme_constant_override("separation", 8)
	add_child(layout)
	url_edit = LineEdit.new()
	url_edit.placeholder_text = "Collector URL, e.g. http://192.168.1.20:8787"
	url_edit.text = Settings.collector_url(settings_path)
	url_edit.custom_minimum_size.y = 44
	url_edit.text_changed.connect(_on_url_changed)
	layout.add_child(url_edit)
	label_edit = LineEdit.new()
	label_edit.placeholder_text = "Platform label"
	label_edit.text = Settings.platform_label(settings_path)
	label_edit.custom_minimum_size.y = 44
	label_edit.text_changed.connect(_on_label_changed)
	layout.add_child(label_edit)
	file_list = ItemList.new()
	file_list.custom_minimum_size.y = 160
	file_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	file_list.item_selected.connect(_on_file_selected)
	layout.add_child(file_list)
	var buttons := HBoxContainer.new()
	layout.add_child(buttons)
	for entry in [["Refresh", "refresh"], ["Copy", "copy"], ["Send", "send"]]:
		var button := Button.new()
		button.text = entry[0]
		button.custom_minimum_size = Vector2(88, 44)
		button.pressed.connect(Callable(self, entry[1]))
		buttons.add_child(button)
		match entry[1]:
			"copy":
				copy_button = button
			"send":
				send_button = button
	status = Label.new()
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	layout.add_child(status)
	summary_list = ItemList.new()
	summary_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	summary_list.custom_minimum_size.y = 160
	summary_list.select_mode = ItemList.SELECT_SINGLE
	layout.add_child(summary_list)
	_http = HTTPRequest.new()
	_http.timeout = 20.0
	add_child(_http)
	refresh()

## Lists the results files again, newest first, and selects the first one.
func refresh() -> void:
	paths.clear()
	file_list.clear()
	for path in _ResultsMode.list_files(results_dir):
		paths.append(path)
		file_list.add_item(path.get_file())
	if not paths.is_empty():
		file_list.select(0)
	_show_summary()

## The *.jsonl files of `folder`, newest first: by modified time, then by name.
static func list_files(folder: String) -> Array[String]:
	var found: Array[Dictionary] = []
	# Before the first run there is no folder.
	for file in (DirAccess.get_files_at(folder) if DirAccess.dir_exists_absolute(folder) else PackedStringArray()):
		if file.ends_with(".jsonl"):
			var path := folder.path_join(file)
			found.append({"path": path, "time": FileAccess.get_modified_time(path)})
	found.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a.time != b.time:
			return a.time > b.time
		return a.path > b.path)
	var sorted: Array[String] = []
	for entry in found:
		sorted.append(entry.path)
	return sorted

## The path of the selected file, or "".
func selected_path() -> String:
	var chosen := file_list.get_selected_items()
	if chosen.is_empty() or chosen[0] >= paths.size():
		return ""
	return paths[chosen[0]]

## Puts the selected file's text on the clipboard.
func copy() -> void:
	var path := selected_path()
	if path.is_empty():
		status.text = "Copy failed: no file selected."
		return
	DisplayServer.clipboard_set(FileAccess.get_file_as_string(path))
	status.text = "Copied %s." % path.get_file()

## POSTs the selected file to the collector. The file always stays; the status line says how it
## went. Returns whether the collector accepted it.
func send() -> bool:
	if _sending:
		return false
	var path := selected_path()
	if path.is_empty():
		return _send_failed("no file selected")
	var base := url_edit.text.strip_edges().rstrip("/")
	if not (base.begins_with("http://") or base.begins_with("https://")):
		return _send_failed("set the collector URL first, starting with http://")
	var label := Settings.normalize_label(label_edit.text)
	if label.is_empty():
		return _send_failed("the platform label has no usable characters")
	var body := FileAccess.get_file_as_string(path)
	if body.strip_edges().is_empty():
		return _send_failed("%s is empty" % path.get_file())
	_sending = true
	status.text = "Sending %s ..." % path.get_file()
	var started := _http.request(base + "/results", PackedStringArray(
		["X-Platform-Label: " + label, "Content-Type: application/x-ndjson"]), HTTPClient.METHOD_POST, body)
	if started != OK:
		_sending = false
		return _send_failed(error_string(started))
	var reply: Array = await _http.request_completed
	_sending = false
	if reply[0] != HTTPRequest.RESULT_SUCCESS:
		return _send_failed(_transport_reason(reply[0]))
	if reply[1] != 201:
		return _send_failed("HTTP %d %s" % [reply[1], (reply[3] as PackedByteArray).get_string_from_utf8().strip_edges()])
	status.text = "Sent %s: %s" % [path.get_file(), (reply[3] as PackedByteArray).get_string_from_utf8().strip_edges()]
	return true

func shutdown(_timeout_s: float = 3.0) -> void:
	if is_instance_valid(_http):
		_http.cancel_request()

## Per check, {passes, runs, skipped, bar_met} of results `lines` (parsed JSON objects, one file's),
## counted as tools/summarize.py counts them (R-P3-15, R-P3-47):
## - a line with `pass: null` is an observation, not a run;
## - a SKIPPED_REQUIREMENT skip counts as skipped, not as a run;
## - every other skip is a run that did not pass;
## - T21 is one run of SOAK_CYCLES cycles: its passes are detail.cycles_passed;
## - passes, runs and skipped add up every line, but the bar is judged per invocation: a line's
##   session is its detail.session, and the lines without one (from before sessions) are one
##   session, the file's. A session met the bar when passes * 10 >= runs * 9 (T21: every T21 line of
##   it passed, the check applying its own 48/50), and bar_met is whether every session that ran
##   the check met it: null when none did.
static func summarize(lines: Array) -> Dictionary:
	var checks := {}
	## Per check, per session: {passes, runs, all_passed}.
	var sessions := {}
	for line in lines:
		if not (line is Dictionary) or not line.has("check") or line.get("pass", false) == null:
			continue
		var entry: Dictionary = checks.get(line.check, {"passes": 0, "runs": 0, "skipped": 0})
		checks[line.check] = entry
		var skipped: bool = line.get("skipped", false) == true
		if skipped:
			entry.skipped += 1
			if line.get("error_code", "") == CheckResult.SKIPPED_REQUIREMENT:
				continue
		if not sessions.has(line.check):
			sessions[line.check] = {}
		var session := _session_of(line)
		var tally: Dictionary = sessions[line.check].get(session, {"passes": 0, "runs": 0, "all_passed": true})
		sessions[line.check][session] = tally
		var passes := 0
		var runs := 1
		if line.check == SOAK_CHECK:
			var detail = line.get("detail", {})
			passes = int(detail.get("cycles_passed", 0)) if detail is Dictionary else 0
			runs = SOAK_CYCLES
		elif line.get("pass", false) == true and not skipped:
			passes = 1
		entry.passes += passes
		entry.runs += runs
		tally.passes += passes
		tally.runs += runs
		tally.all_passed = tally.all_passed and line.get("pass", false) == true and not skipped
	for check_id in checks:
		var judged: Array = sessions.get(check_id, {}).values()
		var met = null
		if not judged.is_empty():
			met = judged.all(func(tally: Dictionary) -> bool: return _session_met(check_id, tally))
		checks[check_id]["bar_met"] = met
	return checks

## Whether one session's tally of `check_id` met the bar.
static func _session_met(check_id: String, tally: Dictionary) -> bool:
	if check_id == SOAK_CHECK:
		return tally.all_passed
	return tally.passes * 10 >= tally.runs * 9

## How summarize() shows a check's bar, as tools/summarize.py does: known-failing for a listed id,
## else skipped (no session ran it), yes or no.
static func bar_text(check_id: String, entry: Dictionary, known: Dictionary) -> String:
	if known.has(check_id):
		return "known-failing"
	if entry.get("bar_met") == null:
		return "skipped"
	return "yes" if entry.bar_met else "no"

## A line's detail.session, or "" for a line from before sessions.
static func _session_of(line: Dictionary) -> String:
	var detail = line.get("detail", {})
	var session = detail.get("session", "") if detail is Dictionary else ""
	return session if session is String else ""

func _show_summary() -> void:
	summary_list.clear()
	var path := selected_path()
	if path.is_empty():
		status.text = "No results files yet."
		return
	var lines := []
	for text in FileAccess.get_file_as_string(path).split("\n", false):
		var parsed = JSON.parse_string(text)
		if parsed is Dictionary:
			lines.append(parsed)
	var counts := _ResultsMode.summarize(lines)
	var ids := counts.keys()
	ids.sort()
	for check_id in ids:
		var entry: Dictionary = counts[check_id]
		summary_list.add_item("%s  %d/%d  (skipped %d)  bar met: %s" % [check_id, entry.passes, entry.runs, entry.skipped,
			_ResultsMode.bar_text(check_id, entry, known_failing)])
	status.text = "%d lines, %d checks." % [lines.size(), ids.size()]

func _send_failed(reason: String) -> bool:
	status.text = "Send failed: %s" % reason
	return false

func _on_file_selected(_index: int) -> void:
	_show_summary()

func _on_url_changed(text: String) -> void:
	Settings.set_value(Settings.COLLECTOR_URL, text.strip_edges(), settings_path)

func _on_label_changed(text: String) -> void:
	Settings.set_value(Settings.PLATFORM_LABEL, text.strip_edges(), settings_path)

## What HTTPRequest's transport result means.
func _transport_reason(result: int) -> String:
	match result:
		HTTPRequest.RESULT_CANT_CONNECT:
			return "cannot connect to the collector"
		HTTPRequest.RESULT_CANT_RESOLVE:
			return "cannot resolve the collector's host"
		HTTPRequest.RESULT_CONNECTION_ERROR:
			return "connection error"
		HTTPRequest.RESULT_TIMEOUT:
			return "timed out"
		HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR:
			return "TLS handshake failed"
	return "request failed (result %d)" % result
