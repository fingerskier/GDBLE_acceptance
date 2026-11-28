class_name ManualChecks
extends VBoxContainer
## The manual checks M01 to M04 (spec 7.5), recorded from the phone through the same ResultsWriter
## as the automated ones. M01 to M03 take Pass or Fail and a note. M04 is an observation, not a
## pass or fail, so it takes a note only and records `pass: null` (CheckResult.passed null).
## A line is written with run = 1, without a generation: a manual check is not a runner step.
##
## Each recorded line is a session of its own (detail.session, R-P3-47): record() gives the writer a
## new session before it writes. A manual check has no repeat count, so one recording is the
## invocation whose bar the summaries judge, and two recordings, say the same check recorded twice
## within a second, never collapse into one in the collector.

const CheckResult = preload("res://checks/check_result.gd")
const ResultsWriter = preload("res://checks/results_writer.gd")

## The rows, from the spec's manual-check table.
const ROWS: Array[Dictionary] = [
	{"id": "M01", "observation": false, "platforms": "iOS (Android if baselined)",
		"text": "Permission denied -> structured error, no crash"},
	{"id": "M02", "observation": false, "platforms": "iOS, Pi, Android",
		"text": "Bluetooth switched off mid-session -> adapter event; recovers when switched back on"},
	{"id": "M03", "observation": false, "platforms": "iOS",
		"text": "App backgrounded for 30 s while subscribed -> recovers, or fails in a documented way"},
	{"id": "M04", "observation": true, "platforms": "iOS",
		"text": "Device ID behavior: record whether the ID survives a relaunch and whether it changes after a reinstall. Apple doesn't guarantee identifier lifetime and GDBLE adds no identity management. This is an observation, not pass/fail: write what you saw in the note."},
]

## A line was written: the check id and its `pass` (true, false or null).
signal recorded(check_id: String, passed: Variant)

## func() -> ResultsWriter: the writer for the line about to be written; ChecksMode supplies it.
var writer_provider: Callable

var _pass_buttons := {}
var _fail_buttons := {}
var _notes := {}
var _statuses := {}

func _ready() -> void:
	add_theme_constant_override("separation", 12)
	for row in ROWS:
		add_child(_build_row(row))

## Writes one line for `check_id` (M01 to M04) with `passed` (true, false, or null for M04) and the
## note in detail.note. Returns whether the line was written.
func record(check_id: String, passed: Variant, note: String) -> bool:
	if not ROWS.any(func(row: Dictionary) -> bool: return row.id == check_id):
		push_error("ManualChecks: unknown check %s" % check_id)
		return false
	if not writer_provider.is_valid():
		return false
	var writer = writer_provider.call()
	if not (writer is ResultsWriter):
		return false
	var failed_before: int = writer.failed
	var result := CheckResult.ok({"note": note})
	result.passed = passed
	writer.session = ResultsWriter.new_session()
	writer.write(check_id, 1, result)
	if writer.failed > failed_before:
		return false
	recorded.emit(check_id, passed)
	return true

## The status text under a row, for tests and the screen.
func status_text(check_id: String) -> String:
	return _statuses[check_id].text if _statuses.has(check_id) else ""

func _build_row(row: Dictionary) -> Control:
	var box := VBoxContainer.new()
	var heading := Label.new()
	heading.text = "%s  %s  [%s]" % [row.id, row.text, row.platforms]
	heading.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	heading.custom_minimum_size.x = 200
	box.add_child(heading)
	var controls := HBoxContainer.new()
	box.add_child(controls)
	if row.observation:
		var tag := Label.new()
		tag.text = "Observation, not pass/fail"
		controls.add_child(tag)
	else:
		var group := ButtonGroup.new()
		for outcome in ["Pass", "Fail"]:
			var button := Button.new()
			button.text = outcome
			button.toggle_mode = true
			button.button_group = group
			button.custom_minimum_size = Vector2(72, 44)
			controls.add_child(button)
			(_pass_buttons if outcome == "Pass" else _fail_buttons)[row.id] = button
	var note := LineEdit.new()
	note.placeholder_text = "Note"
	note.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	note.custom_minimum_size = Vector2(120, 44)
	controls.add_child(note)
	_notes[row.id] = note
	var record_button := Button.new()
	record_button.text = "Record"
	record_button.custom_minimum_size = Vector2(88, 44)
	record_button.pressed.connect(_on_record_pressed.bind(row.id))
	controls.add_child(record_button)
	var status := Label.new()
	box.add_child(status)
	_statuses[row.id] = status
	return box

func _on_record_pressed(check_id: String) -> void:
	var passed: Variant = null
	if _pass_buttons.has(check_id):
		if _pass_buttons[check_id].button_pressed:
			passed = true
		elif _fail_buttons[check_id].button_pressed:
			passed = false
		else:
			_statuses[check_id].text = "Choose Pass or Fail first."
			return
	var note: String = _notes[check_id].text
	if record(check_id, passed, note):
		var word := "observation" if passed == null else ("pass" if passed else "fail")
		_statuses[check_id].text = "Recorded %s at %s." % [word, Time.get_time_string_from_system()]
	else:
		_statuses[check_id].text = "Could not write the results file."
