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
## (begin_run()). Evidence that arrived only in an earlier run is never reported again (R-P3-56):
## the first run's violations don't follow it, request_count() counts this run's requests, and the
## reconnect counts go on.
func test_begin_run_leaves_earlier_runs_out() -> bool:
	var ledger := EventLedger.new()
	ledger.register(7, &"read", SOURCE)
	ledger.record(_event(7, &"read", &"succeeded", true), SOURCE)
	ledger.record(_event(7, &"read", &"succeeded", true), SOURCE)
	ledger.register(8, &"write", SOURCE)
	ledger.record(_event(9, &"connect", &"failed", true), SOURCE) # Never registered.
	ledger.note_reconnect_without_sighting(SOURCE.trim_prefix("device "))
	check(ledger.violations().size() == 3 and ledger.request_count() == 2,
		"the first run has IDs 7, 8 and 9 against it: %s, %d requests" % [ledger.violations(), ledger.request_count()])
	ledger.begin_run()
	check(ledger.violations().is_empty() and ledger.request_count() == 0,
		"the next run starts clean: %s, %d requests" % [ledger.violations(), ledger.request_count()])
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

## R3b (Codex, R-P3-56 (a) and (d)): a request of this run is judged on the terminal events this
## run counted for it, even when an earlier run's request returned the same ID, and that reuse is
## a violation itself, since IDs are unique within a Manager. Codex's case: ID 7 again, with two
## terminal events. An abandoned client's ledger names it too (R-P3-50).
func test_a_reused_id_is_judged_on_this_run() -> bool:
	var ledger := _answered_in_an_earlier_run(7)
	ledger.register(7, &"read", SOURCE)
	ledger.record(_event(7, &"read", &"succeeded", true), SOURCE)
	ledger.record(_event(7, &"read", &"succeeded", true), SOURCE)
	var reused := PackedStringArray(["id 7 (read, %s): 2 terminal events, and an earlier run's request returned that ID too" % SOURCE])
	check(ledger.violations() == reused, "the reuse and its two terminal events are named: %s" % [ledger.violations()])
	check(ledger.violations(true) == reused, "on an abandoned client's ledger too: %s" % [ledger.violations(true)])
	check(ledger.request_count() == 1, "the run's request is counted: %d" % ledger.request_count())
	return true

## R-P3-56 (d): the reuse is a violation even when the request got its one terminal event, or none
## before its client was abandoned (whose missing terminal event alone would be exempt).
func test_a_reused_id_is_a_violation() -> bool:
	var answered := _answered_in_an_earlier_run(7)
	answered.register(7, &"read", SOURCE)
	answered.record(_event(7, &"read", &"succeeded", true), SOURCE)
	check(answered.violations() == PackedStringArray(["id 7 (read, %s): 1 terminal events, and an earlier run's request returned that ID too" % SOURCE]),
		"a reuse with its one terminal event is named: %s" % [answered.violations()])
	check(answered.request_count() == 1, "and counted: %d" % answered.request_count())
	var in_flight := _answered_in_an_earlier_run(7)
	in_flight.register(7, &"read", SOURCE)
	check(in_flight.violations(true) == PackedStringArray(["id 7 (read, %s): 0 terminal events, and an earlier run's request returned that ID too" % SOURCE]),
		"a reuse still in flight when its client was abandoned is named: %s" % [in_flight.violations(true)])
	return true

## R-P3-56: register() and record() may come in either order. A terminal event recorded in this run
## just before a reused ID's register() counts for this run's request.
func test_a_reused_ids_terminal_event_may_come_first() -> bool:
	var ledger := _answered_in_an_earlier_run(7)
	ledger.record(_event(7, &"read", &"succeeded", true), SOURCE)
	ledger.register(7, &"read", SOURCE)
	check(ledger.violations() == PackedStringArray(["id 7 (read, %s): 1 terminal events, and an earlier run's request returned that ID too" % SOURCE]),
		"this run counts one terminal event for its request, and names the reuse: %s" % [ledger.violations()])
	check(ledger.request_count() == 1, "the run's request is counted: %d" % ledger.request_count())
	return true

## R-P3-56 (b): a terminal event for an ID that no request on this ledger ever returned is a
## violation in the run it comes in, also when an earlier run had one for that ID.
func test_an_unknown_id_is_named_in_each_run_it_comes() -> bool:
	var ledger := _answered_in_an_earlier_run(7)
	var unknown := PackedStringArray(["id 9 (connect, %s): 1 terminal events, but no request returned that ID" % SOURCE])
	ledger.record(_event(9, &"connect", &"failed", true), SOURCE)
	check(ledger.violations() == unknown, "a later run names an unknown ID: %s" % [ledger.violations()])
	ledger.begin_run()
	check(ledger.violations().is_empty(), "the run after that starts clean: %s" % [ledger.violations()])
	ledger.record(_event(9, &"connect", &"failed", true), SOURCE)
	check(ledger.violations() == unknown, "and names ID 9 again when another terminal event comes for it: %s" % [ledger.violations()])
	return true

## R-P3-56 (c): a terminal event in this run for an earlier run's request that already had its
## terminal event is a violation, and this run names it. An earlier request that had none gets a
## late first one without a violation now: its own run judged it.
func test_a_late_terminal_event_counts_in_the_run_it_comes() -> bool:
	var ledger := EventLedger.new()
	ledger.register(5, &"read", SOURCE)
	ledger.record(_event(5, &"read", &"succeeded", true), SOURCE)
	ledger.register(6, &"write", SOURCE)
	check(ledger.violations() == PackedStringArray(["id 6 (write, %s): 0 terminal events" % SOURCE]),
		"the first run fails on ID 6's missing terminal event: %s" % [ledger.violations()])
	ledger.begin_run()
	ledger.record(_event(5, &"read", &"succeeded", true), SOURCE)
	ledger.record(_event(6, &"write", &"succeeded", true), SOURCE)
	check(ledger.violations() == PackedStringArray(["id 5 (read, %s): 1 terminal events, for an earlier run's request that had 1 before this run" % SOURCE]),
		"the second run names ID 5's late duplicate, and not ID 6's late first terminal event: %s" % [ledger.violations()])
	check(ledger.request_count() == 0, "neither is a request of the second run: %d" % ledger.request_count())
	ledger.begin_run()
	ledger.record(_event(6, &"write", &"succeeded", true), SOURCE)
	check(ledger.violations() == PackedStringArray(["id 6 (write, %s): 1 terminal events, for an earlier run's request that had 1 before this run" % SOURCE]),
		"a third run names ID 6's second terminal event: %s" % [ledger.violations()])
	return true

## A ledger whose first run registered `id` and counted its one terminal event, now in its next run.
func _answered_in_an_earlier_run(id: int) -> EventLedger:
	var ledger := EventLedger.new()
	ledger.register(id, &"read", SOURCE)
	ledger.record(_event(id, &"read", &"succeeded", true), SOURCE)
	ledger.begin_run()
	return ledger

## An event with GDBLE's ble_event shape.
func _event(id: int, operation: StringName, phase: StringName, terminal: bool) -> Dictionary:
	return {
		"operation": operation, "phase": phase, "operation_id": id, "terminal": terminal,
		"device_address": SOURCE.trim_prefix("device "), "service_uuid": "", "characteristic_uuid": "",
		"data": null, "error": {"code": "", "message": "", "retryable": false, "details": {}},
	}
