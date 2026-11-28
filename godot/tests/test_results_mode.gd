extends "res://tests/test_case.gd"
## The Results tab (P3 Task 7): the files it lists, the summary of the selected one, Copy, and Send
## against a collector that is not there and against a stub collector. It owns no manager.

const ResultsMode = preload("res://app/results_mode.gd")
const Settings = preload("res://app/settings.gd")

const FOLDER := "user://test_results_mode"
const RESULTS := FOLDER + "/results"
const SETTINGS := FOLDER + "/settings.cfg"
const FIRST_PORT := 18950

var _mode: ResultsMode

func test_lists_files_and_summary() -> bool:
	_clear()
	var older := _line("T05", true)
	_write("a-older.jsonl", [older])
	var lines := []
	for run in 10:
		lines.append(_line("T05", run < 8, run + 1))
	lines.append(_line("T21", true, 1, {"cycles_passed": 48}))
	lines.append(_line("M04", null))
	lines.append(_line("T22", false, 1, {}, true, "SKIPPED_REQUIREMENT"))
	lines.append(_line("T06", false, 1, {}, true, "PERIPHERAL_NOT_FOUND"))
	_write("b-newer.jsonl", lines)
	_start()
	check(_mode.file_list.item_count == 2, "two files are listed (%d)" % _mode.file_list.item_count)
	check(_mode.paths.size() == 2 and _mode.paths[0].ends_with("b-newer.jsonl"),
		"the newest file is first (the same second sorts by name, descending): %s" % [_mode.paths])
	check(_mode.selected_path().ends_with("b-newer.jsonl"), "the first file is selected: %s" % _mode.selected_path())
	var rows := _summary_rows()
	check(rows.has("T05  8/10  (skipped 0)  bar met: no"), "T05 shows 8/10, below the bar: %s" % [rows])
	check(rows.has("T21  48/50  (skipped 0)  bar met: yes"), "T21 shows its cycles: %s" % [rows])
	check(rows.has("T22  0/0  (skipped 1)  bar met: skipped"), "a SKIPPED_REQUIREMENT skip is not a run: %s" % [rows])
	check(rows.has("T06  0/1  (skipped 1)  bar met: no"), "another skip is a failed run: %s" % [rows])
	check(not rows.any(func(row: String) -> bool: return row.begins_with("M04")), "the M04 observation is not a run: %s" % [rows])
	_mode.file_list.select(1)
	_mode.file_list.item_selected.emit(1)
	check(_summary_rows() == ["T05  1/1  (skipped 0)  bar met: yes"], "selecting the other file summarizes it: %s" % [_summary_rows()])
	_mode.known_failing = {"T05": "https://example.invalid/issue/1"}
	_mode.refresh()
	check(_summary_rows().has("T05  8/10  (skipped 0)  bar met: known-failing"), "a known-failing check says so: %s" % [_summary_rows()])
	_finish()
	return true

func test_summarize_counts() -> bool:
	_clear()
	var counts := ResultsMode.summarize([_line("T05", true), _line("T05", false), _line("M04", null),
		_line("T21", true, 1, {"cycles_passed": 50}), _line("T21", false, 1, {"cycles_passed": 40})])
	check(counts.T05 == {"passes": 1, "runs": 2, "skipped": 0, "bar_met": false}, "T05: %s" % [counts.T05])
	check(counts.T21 == {"passes": 90, "runs": 100, "skipped": 0, "bar_met": false}, "T21: %s" % [counts.T21])
	check(not counts.has("M04"), "no M04")
	return true

## FW-4 (Codex CX6, R-P3-47): the bar is judged per invocation, by detail.session. One session's
## 2/3 of T19 fails it, though the four sessions add up to 11/12; lines without a session are one.
func test_summary_bar_is_judged_per_session() -> bool:
	var lines := []
	for session in ["s1", "s2", "s3", "s4"]:
		for run in 3:
			lines.append(_line("T19", session != "s1" or run < 2, run + 1, {"session": session}))
	var counts := ResultsMode.summarize(lines)
	check(counts.T19 == {"passes": 11, "runs": 12, "skipped": 0, "bar_met": false}, "T19: %s" % [counts.T19])
	check(ResultsMode.summarize(lines.slice(3)).T19.bar_met == true, "three sessions of 3/3 meet it")
	var legacy := []
	for run in 10:
		legacy.append(_line("T05", run < 9, run + 1))
	check(ResultsMode.summarize(legacy).T05 == {"passes": 9, "runs": 10, "skipped": 0, "bar_met": true},
		"lines without a session are one session, the file's: %s" % [ResultsMode.summarize(legacy).T05])
	return true

## FW-4: ResultsMode and tools/summarize.py agree on one mixed file: sessions, lines from before
## sessions, manual lines, T21's cycles and every kind of skip. The file and its summary are
## tools/tests/fixtures/results_mixed*.{jsonl,json}, which tools/tests/test_summarize.py checks too.
func test_summary_matches_the_shared_fixture() -> bool:
	var fixtures := ProjectSettings.globalize_path("res://").path_join("../tools/tests/fixtures").simplify_path()
	var lines := []
	for text in FileAccess.get_file_as_string(fixtures.path_join("results_mixed.jsonl")).split("\n", false):
		lines.append(JSON.parse_string(text))
	var expected = JSON.parse_string(FileAccess.get_file_as_string(fixtures.path_join("results_mixed_summary.json")))
	check(lines.size() == 42 and expected is Dictionary, "the fixture: %d lines, summary %s" % [lines.size(), expected])
	if not (expected is Dictionary):
		return true
	var counts := ResultsMode.summarize(lines)
	check(counts.keys().size() == expected.keys().size(), "the same checks: %s, %s" % [counts.keys(), expected.keys()])
	for check_id in expected:
		var want: Dictionary = expected[check_id]
		var got: Dictionary = counts.get(check_id, {})
		var bar = got.get("bar_met", "missing")
		var same: bool = got.get("passes") == int(want.passes) and got.get("runs") == int(want.runs) \
			and got.get("skipped") == int(want.skipped) and typeof(bar) == typeof(want.bar_met) and bar == want.bar_met
		check(same, "%s: ResultsMode %s, tools/summarize.py %s" % [check_id, got, want])
	return true

func test_send_failure_keeps_file() -> bool:
	_clear()
	_write("run.jsonl", [_line("T05", true)])
	_start()
	_mode.url_edit.text = "http://127.0.0.1:9"
	var path := _mode.selected_path()
	var sent: bool = await _mode.send()
	check(not sent, "send reports failure")
	check(_mode.status.text.begins_with("Send failed:"), "the status line says why: %s" % _mode.status.text)
	check(FileAccess.file_exists(path), "the file is still there")
	_finish()
	return true

func test_send_needs_a_url_and_a_file() -> bool:
	_clear()
	_start()
	var sent: bool = await _mode.send()
	check(not sent and _mode.status.text.begins_with("Send failed:"), "no file: %s" % _mode.status.text)
	_write("run.jsonl", [_line("T05", true)])
	_mode.refresh()
	_mode.url_edit.text = ""
	sent = await _mode.send()
	check(not sent and _mode.status.text.begins_with("Send failed:"), "no URL: %s" % _mode.status.text)
	_finish()
	return true

## Posts to a stub collector that answers 201, and checks what it was sent.
func test_send_posts_the_file_with_its_label() -> bool:
	_clear()
	_write("run.jsonl", [_line("T05", true), _line("T06", false)])
	var stub = _listen()
	check(stub != null, "a port for the stub collector")
	if stub == null:
		return true
	_start()
	_mode.url_edit.text = "http://127.0.0.1:%d/" % stub.port
	_mode.label_edit.text = "iOS Test!"
	var served := {"request": ""}
	_serve(stub.server, served, 201, '{"lines": 2}')
	var sent: bool = await _mode.send()
	var request: String = served.request
	check(sent, "the collector accepted the file: %s" % _mode.status.text)
	check(request.begins_with("POST /results HTTP/1.1"), "it posted to /results: %s" % request.get_slice("\r\n", 0))
	check(request.to_lower().contains("x-platform-label: ios-test-\r\n"), "the label went in the header, normalized: %s" % request)
	check(request.contains('"check":"T05"') and request.contains('"check":"T06"'), "both lines were sent")
	check(_mode.status.text.begins_with("Sent "), "the status line says so: %s" % _mode.status.text)
	stub.server.stop()
	# A refusal is a failure, and the file stays.
	var refusal = _listen()
	var refused := {"request": ""}
	_serve(refusal.server, refused, 400, '{"error": "line 1 is not JSON"}')
	_mode.url_edit.text = "http://127.0.0.1:%d" % refusal.port
	sent = await _mode.send()
	check(not sent and _mode.status.text.begins_with("Send failed: HTTP 400"), "a 400 is a failure: %s" % _mode.status.text)
	check(FileAccess.file_exists(RESULTS + "/run.jsonl"), "the file stays")
	refusal.server.stop()
	_finish()
	return true

func test_settings_persist() -> bool:
	_clear()
	_start()
	_mode.url_edit.text_changed.emit("http://192.168.1.20:8787 ")
	_mode.label_edit.text_changed.emit("ios-arm64")
	check(Settings.collector_url(SETTINGS) == "http://192.168.1.20:8787", "the URL is saved: %s" % Settings.collector_url(SETTINGS))
	check(Settings.platform_label(SETTINGS) == "ios-arm64", "the label is saved")
	_mode.free()
	_start()
	check(_mode.url_edit.text == "http://192.168.1.20:8787" and _mode.label_edit.text == "ios-arm64", "a new tab restores both")
	_finish()
	return true

func test_owns_no_manager() -> bool:
	_clear()
	_start()
	check(_mode.manager == null, "Results has no manager")
	_mode.shutdown()
	_finish()
	return true

func _start() -> void:
	_mode = ResultsMode.new()
	_mode.results_dir = RESULTS
	_mode.settings_path = SETTINGS
	tree.root.add_child(_mode)

func _finish() -> void:
	_mode.queue_free()
	_mode = null
	_clear()

func _summary_rows() -> Array:
	var rows := []
	for index in _mode.summary_list.item_count:
		rows.append(_mode.summary_list.get_item_text(index))
	return rows

func _line(check_id: String, passed, run := 1, detail := {}, skipped := false, code := "") -> Dictionary:
	return {"check": check_id, "run": run, "pass": passed, "skipped": skipped, "ms": 5, "error_code": code,
		"detail": detail, "addon": {"source_commit": "0123456"}}

## Writes one results file named `file_name` into the test folder.
func _write(file_name: String, lines: Array) -> void:
	DirAccess.make_dir_recursive_absolute(RESULTS)
	var file := FileAccess.open(RESULTS + "/" + file_name, FileAccess.WRITE)
	for line in lines:
		file.store_line(JSON.stringify(line))
	file.close()

func _clear() -> void:
	for folder in [RESULTS, FOLDER]:
		if not DirAccess.dir_exists_absolute(folder):
			continue
		for file in DirAccess.get_files_at(folder):
			DirAccess.remove_absolute(folder.path_join(file))
		DirAccess.remove_absolute(folder)

## {server, port} for a TCPServer on a free port from FIRST_PORT, or null.
func _listen():
	for port in range(FIRST_PORT, FIRST_PORT + 20):
		var server := TCPServer.new()
		if server.listen(port, "127.0.0.1") == OK:
			return {"server": server, "port": port}
	return null

## Answers the first connection with `status` and `body` once its request has arrived whole,
## storing the request's text in served.request. Polls on every frame.
func _serve(server: TCPServer, served: Dictionary, status: int, body: String) -> void:
	var connection: StreamPeerTCP = null
	var text := ""
	for _frame in 600:
		await tree.process_frame
		if connection == null:
			if not server.is_listening():
				return
			if server.is_connection_available():
				connection = server.take_connection()
			continue
		connection.poll()
		var available := connection.get_available_bytes()
		if available > 0:
			text += connection.get_utf8_string(available)
		var split := text.find("\r\n\r\n")
		if split == -1:
			continue
		var length := 0
		for header in text.substr(0, split).split("\r\n"):
			if header.to_lower().begins_with("content-length:"):
				length = header.get_slice(":", 1).strip_edges().to_int()
		if text.length() - split - 4 < length:
			continue
		served.request = text
		var reply := "HTTP/1.1 %d X\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s" % [
			status, body.to_utf8_buffer().size(), body]
		connection.put_data(reply.to_utf8_buffer())
		return
