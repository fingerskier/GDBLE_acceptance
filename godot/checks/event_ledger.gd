class_name EventLedger
extends RefCounted
## Holds GDBLE to its request contract (docs/API_CONTRACT.md): "each positive ID has one
## terminal event while the Manager remains alive and drains events." Register each request's ID
## when its method returns it and record every event delivered; violations() then names each ID
## whose terminal count is not one.
##
## IDs are unique only within their owning Manager, so one ledger covers one Manager's requests.
## `source` says where a request was submitted or an event consumed (the Manager or a device);
## it labels the lines and plays no part in matching. The ledger only counts, so register() and
## record() may come in either order.
##
## A client can outlive a run (the Checks tab's session does), so the ledger keeps runs apart:
## begin_run() starts the next, and request_count() and violations() judge only the run in
## progress (R3).

## The reconnects BleClient.reconnect_device() made without a reported sighting (R-P3-30), in all
## and per normalized address, so T22's two units can be told apart (FW-8). They are kept here,
## beside the requests, so they survive the client's retirement in CheckContext.retired_ledgers; the
## runner records each run's share in its results.
var reconnects_without_sighting := 0
var reconnects_by_address := {}

## Counts one reconnect to `address` without a reported sighting.
func note_reconnect_without_sighting(address: String) -> void:
	reconnects_without_sighting += 1
	reconnects_by_address[address] = reconnects_by_address.get(address, 0) + 1

## Per ID: {operation, source, registered, terminals, run}.
var _entries := {}
## The run in progress, which begin_run() advances; each entry keeps the run it began in.
var _run := 0

## Starts the ledger's next run (R3). The requests and events recorded so far belong to earlier
## runs: request_count() and violations() leave them out from now on, with any terminal event of
## theirs that comes later. The reconnect counts go on; the runner reads each run's share of them
## as a difference.
func begin_run() -> void:
	_run += 1

## Notes that a request returned `id`. Non-positive IDs aren't requests and are ignored.
func register(id: int, operation: StringName, source: String) -> void:
	if id <= 0:
		return
	var entry := _entry(id, operation, source)
	entry.registered = true
	entry.operation = operation
	entry.source = source

## Counts `event` if it is terminal and has a positive ID. Unsolicited events (ID 0) are never
## terminal and belong to no request.
func record(event: Dictionary, source: String) -> void:
	var id: int = event.get("operation_id", 0)
	if id <= 0 or not event.get("terminal", false):
		return
	_entry(id, event.get("operation", &""), source).terminals += 1

## How many request IDs the run in progress registered.
func request_count() -> int:
	var count := 0
	for entry: Dictionary in _entries.values():
		if entry.registered and entry.run == _run:
			count += 1
	return count

## One line per registered ID whose terminal count isn't one, and per terminal event of an ID
## that was never registered, in ID order, for the run in progress. With `exempt_unfinished`, a
## registered ID that got no terminal event is no violation: a client the runner abandoned (a
## timeout or Stop) leaves the requests it had in flight so by design (R-P3-17), while more than
## one terminal event, or one nobody asked for, is still evidence against GDBLE (R-P3-50).
func violations(exempt_unfinished := false) -> PackedStringArray:
	var lines := PackedStringArray()
	var ids := _entries.keys()
	ids.sort()
	for id in ids:
		var entry: Dictionary = _entries[id]
		if entry.run != _run:
			continue
		var line := "id %d (%s, %s): %d terminal events" % [id, entry.operation, entry.source, entry.terminals]
		if not entry.registered:
			lines.append(line + ", but no request returned that ID")
		elif entry.terminals > 1 or (entry.terminals == 0 and not exempt_unfinished):
			lines.append(line)
	return lines

func _entry(id: int, operation: StringName, source: String) -> Dictionary:
	if not _entries.has(id):
		_entries[id] = {"operation": operation, "source": source, "registered": false, "terminals": 0, "run": _run}
	return _entries[id]
