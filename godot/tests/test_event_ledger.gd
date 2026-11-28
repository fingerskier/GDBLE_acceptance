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

## An event with GDBLE's ble_event shape.
func _event(id: int, operation: StringName, phase: StringName, terminal: bool) -> Dictionary:
	return {
		"operation": operation, "phase": phase, "operation_id": id, "terminal": terminal,
		"device_address": SOURCE.trim_prefix("device "), "service_uuid": "", "characteristic_uuid": "",
		"data": null, "error": {"code": "", "message": "", "retryable": false, "details": {}},
	}
