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

## The reconnects BleClient.reconnect_device() made without a reported sighting (R-P3-30). It is
## kept here, beside the requests, so it survives the client's retirement in
## CheckContext.retired_ledgers; the runner records each run's share in its results.
var reconnects_without_sighting := 0

## Per ID: {operation, source, registered, terminals}.
var _entries := {}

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

## How many request IDs were registered.
func request_count() -> int:
	return _entries.values().filter(func(entry: Dictionary) -> bool: return entry.registered).size()

## One line per registered ID whose terminal count isn't one, and per terminal event of an ID
## that was never registered, in ID order.
func violations() -> PackedStringArray:
	var lines := PackedStringArray()
	var ids := _entries.keys()
	ids.sort()
	for id in ids:
		var entry: Dictionary = _entries[id]
		var line := "id %d (%s, %s): %d terminal events" % [id, entry.operation, entry.source, entry.terminals]
		if not entry.registered:
			lines.append(line + ", but no request returned that ID")
		elif entry.terminals != 1:
			lines.append(line)
	return lines

func _entry(id: int, operation: StringName, source: String) -> Dictionary:
	if not _entries.has(id):
		_entries[id] = {"operation": operation, "source": source, "registered": false, "terminals": 0}
	return _entries[id]
