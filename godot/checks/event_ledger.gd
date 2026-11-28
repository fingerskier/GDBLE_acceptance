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
## begin_run() starts the next. request_count() and violations() then judge exactly the evidence
## that arrived during the run in progress, and evidence that arrived only in earlier runs is never
## reported again (R-P3-56). For one ID, in the run in progress:
## - a request of this run returned it: it is judged on the terminal events this run counted, and if
##   an earlier run's request returned it too, that reuse is a violation of its own (IDs are unique
##   within a Manager);
## - no request on this ledger ever returned it: each terminal event is a violation, as ever;
## - an earlier run's request returned it: a terminal event in this run is a violation once that
##   request had its one, so a late duplicate counts against the run it arrives in, while the late
##   first terminal event of a request its own run already judged is not.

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

## Per ID: {operation, source, registered, terminals, earlier_request, earlier_terminals}:
## - registered: a request of the run in progress returned the ID;
## - terminals: the terminal events counted in the run in progress;
## - earlier_request: a request of an earlier run returned it;
## - earlier_terminals: the terminal events the latest such request had before this run, from its
##   own run on.
var _entries := {}

## Starts the ledger's next run (R3, R-P3-56): what the run in progress counted becomes earlier
## runs' evidence, kept only as far as a later run needs it (earlier_request, earlier_terminals).
## The terminal events of a run that registered the ID belong to that run's request, whichever came
## first. The reconnect counts go on; the runner reads each run's share of them as a difference.
func begin_run() -> void:
	for entry: Dictionary in _entries.values():
		if entry.registered:
			entry.earlier_request = true
			entry.earlier_terminals = entry.terminals
		else:
			entry.earlier_terminals += entry.terminals
		entry.registered = false
		entry.terminals = 0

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

## How many request IDs the run in progress registered, reused ones included.
func request_count() -> int:
	var count := 0
	for entry: Dictionary in _entries.values():
		if entry.registered:
			count += 1
	return count

## One line per ID the run in progress has evidence against, in ID order (R-P3-56), each starting
## `id X (operation, source): k terminal events`, k being this run's count:
## - a request of this run whose count isn't one, as is;
## - a request of this run whose ID an earlier run's request returned too, whatever its count:
##   `, and an earlier run's request returned that ID too`;
## - terminal events for an ID no request ever returned: `, but no request returned that ID`;
## - terminal events for an earlier run's request beyond its one:
##   `, for an earlier run's request that had j before this run`.
## With `exempt_unfinished`, a request of this run that got no terminal event is no violation by
## that alone: a client the runner abandoned (a timeout or Stop) leaves the requests it had in
## flight so by design (R-P3-17), while more than one terminal event, a reused ID, or a terminal
## event nobody asked for is still evidence against GDBLE (R-P3-50).
func violations(exempt_unfinished := false) -> PackedStringArray:
	var lines := PackedStringArray()
	var ids := _entries.keys()
	ids.sort()
	for id in ids:
		var entry: Dictionary = _entries[id]
		var line := "id %d (%s, %s): %d terminal events" % [id, entry.operation, entry.source, entry.terminals]
		if entry.registered:
			if entry.earlier_request:
				lines.append(line + ", and an earlier run's request returned that ID too")
			elif entry.terminals > 1 or (entry.terminals == 0 and not exempt_unfinished):
				lines.append(line)
		elif entry.terminals > 0:
			if not entry.earlier_request:
				lines.append(line + ", but no request returned that ID")
			elif entry.earlier_terminals + entry.terminals > 1:
				lines.append(line + ", for an earlier run's request that had %d before this run" % entry.earlier_terminals)
	return lines

func _entry(id: int, operation: StringName, source: String) -> Dictionary:
	if not _entries.has(id):
		_entries[id] = {"operation": operation, "source": source, "registered": false, "terminals": 0,
			"earlier_request": false, "earlier_terminals": 0}
	return _entries[id]
