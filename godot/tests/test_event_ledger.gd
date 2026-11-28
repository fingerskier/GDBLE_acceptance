extends "res://tests/test_case.gd"
## EventLedger holds GDBLE to its request contract (docs/API_CONTRACT.md): every positive
## operation ID gets exactly one terminal event.

const EventLedger = preload("res://checks/event_ledger.gd")
const SOURCE := "device aa:bb:cc:dd:ee:01"

func test_single_terminal_ok() -> bool:
	var ledger := EventLedger.new()
	ledger.register(3, &"read", SOURCE)
	ledger.record(_event(3, &"read", &"started", false), SOURCE)
	ledger.record(_event(3, &"read", &"succeeded", true), SOURCE)
	# Unsolicited events (ID 0) are never terminal and belong to no request.
	ledger.record(_event(0, &"notification", &"received", false), "manager")
	check(ledger.violations().is_empty(), "one terminal event per ID is not a violation: %s" % [ledger.violations()])
	return true

func test_double_and_missing_terminal_are_violations() -> bool:
	var ledger := EventLedger.new()
	ledger.register(7, &"read", SOURCE)
	ledger.register(8, &"write", SOURCE)
	ledger.record(_event(7, &"read", &"succeeded", true), SOURCE)
	ledger.record(_event(7, &"read", &"succeeded", true), SOURCE)
	var lines := ledger.violations()
	check(lines.size() == 2, "expected one line for ID 7 and one for ID 8, got %s" % [lines])
	check(lines.has("id 7 (read, %s): 2 terminal events" % SOURCE), "ID 7's double terminal is named: %s" % [lines])
	check(lines.has("id 8 (write, %s): 0 terminal events" % SOURCE), "ID 8's missing terminal is named: %s" % [lines])
	return true

func test_unregistered_terminal_is_a_violation() -> bool:
	var ledger := EventLedger.new()
	ledger.record(_event(9, &"connect", &"failed", true), SOURCE)
	var lines := ledger.violations()
	check(lines.size() == 1 and lines[0].begins_with("id 9 (connect, %s): 1 terminal events" % SOURCE),
		"a terminal event for an ID nobody registered is named: %s" % [lines])
	# Registering it afterwards makes it an ordinary request: the ledger only counts, so the
	# order of register() and record() doesn't matter.
	ledger.register(9, &"connect", SOURCE)
	check(ledger.violations().is_empty(), "ID 9, once registered, has its one terminal: %s" % [ledger.violations()])
	return true

## R-P3-50: an abandoned client's ledger exempts only the requests that got no terminal event; a
## doubled terminal, and a terminal for an ID nobody asked for, stay violations.
func test_exempt_unfinished_spares_only_requests_without_a_terminal() -> bool:
	var ledger := EventLedger.new()
	ledger.register(7, &"read", SOURCE)
	ledger.record(_event(7, &"read", &"succeeded", true), SOURCE)
	ledger.record(_event(7, &"read", &"succeeded", true), SOURCE)
	ledger.register(8, &"write", SOURCE) # In flight when the client was abandoned.
	ledger.register(9, &"read", SOURCE)
	ledger.record(_event(9, &"read", &"succeeded", true), SOURCE)
	ledger.record(_event(10, &"connect", &"failed", true), SOURCE) # Never registered.
	check(ledger.violations().size() == 3, "unexempted, IDs 7, 8 and 10 are violations: %s" % [ledger.violations()])
	var exempt := ledger.violations(true)
	check(exempt == PackedStringArray(["id 7 (read, %s): 2 terminal events" % SOURCE,
		"id 10 (connect, %s): 1 terminal events, but no request returned that ID" % SOURCE]),
		"exempted, only ID 8's missing terminal is spared: %s" % [exempt])
	return true

## T20 records how many requests it audited: the registered IDs, not the events.
func test_request_count_counts_registered_ids() -> bool:
	var ledger := EventLedger.new()
	check(ledger.request_count() == 0, "a new ledger has none: %d" % ledger.request_count())
	ledger.register(4, &"read", SOURCE)
	ledger.register(4, &"read", SOURCE)
	ledger.register(5, &"write", SOURCE)
	ledger.register(0, &"scan", "manager") # Not a request.
	ledger.record(_event(4, &"read", &"succeeded", true), SOURCE)
	ledger.record(_event(6, &"connect", &"failed", true), SOURCE) # Never registered.
	check(ledger.request_count() == 2, "IDs 4 and 5: %d" % ledger.request_count())
	return true

## R3: a Checks tab session's client outlives a run, so its ledger starts each run afresh
## (begin_run()). What it recorded before, a late terminal event of an earlier request included,
## stays out of violations() and request_count(); the reconnect counts go on.
func test_begin_run_leaves_earlier_runs_out() -> bool:
	var ledger := EventLedger.new()
	ledger.register(7, &"read", SOURCE)
	ledger.record(_event(7, &"read", &"succeeded", true), SOURCE)
	ledger.record(_event(7, &"read", &"succeeded", true), SOURCE)
	ledger.register(8, &"write", SOURCE) # Its terminal event comes during the next run.
	ledger.record(_event(9, &"connect", &"failed", true), SOURCE) # Never registered.
	ledger.note_reconnect_without_sighting(SOURCE.trim_prefix("device "))
	check(ledger.violations().size() == 3 and ledger.request_count() == 2,
		"the first run has IDs 7, 8 and 9 against it: %s, %d requests" % [ledger.violations(), ledger.request_count()])
	ledger.begin_run()
	check(ledger.violations().is_empty() and ledger.request_count() == 0,
		"the next run starts clean: %s, %d requests" % [ledger.violations(), ledger.request_count()])
	ledger.record(_event(8, &"write", &"succeeded", true), SOURCE)
	ledger.record(_event(7, &"read", &"succeeded", true), SOURCE)
	check(ledger.violations().is_empty(), "late terminal events of the first run's requests stay with it: %s" % [ledger.violations()])
	ledger.register(10, &"read", SOURCE)
	ledger.record(_event(10, &"read", &"succeeded", true), SOURCE)
	ledger.record(_event(10, &"read", &"succeeded", true), SOURCE)
	ledger.register(11, &"write", SOURCE)
	ledger.record(_event(12, &"connect", &"failed", true), SOURCE) # Never registered.
	check(ledger.violations() == PackedStringArray(["id 10 (read, %s): 2 terminal events" % SOURCE,
		"id 11 (write, %s): 0 terminal events" % SOURCE,
		"id 12 (connect, %s): 1 terminal events, but no request returned that ID" % SOURCE]),
		"the run's own violations are named: %s" % [ledger.violations()])
	check(ledger.violations(true).size() == 2, "and an abandoned client's exemption still applies: %s" % [ledger.violations(true)])
	check(ledger.request_count() == 2, "IDs 10 and 11: %d" % ledger.request_count())
	check(ledger.reconnects_without_sighting == 1, "the reconnect count goes on: %d" % ledger.reconnects_without_sighting)
	return true

## An event with GDBLE's ble_event shape.
func _event(id: int, operation: StringName, phase: StringName, terminal: bool) -> Dictionary:
	return {
		"operation": operation, "phase": phase, "operation_id": id, "terminal": terminal,
		"device_address": SOURCE.trim_prefix("device "), "service_uuid": "", "characteristic_uuid": "",
		"data": null, "error": {"code": "", "message": "", "retryable": false, "details": {}},
	}
