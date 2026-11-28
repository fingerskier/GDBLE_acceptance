class_name CheckRegistry
extends RefCounted
## The automated checks, in run order (R-P3-14): ONE table of [id, script path]. Tasks 4–6 append
## their rows (T00…T23). select() and missing() pick from all(), or from any list of checks a
## caller passes, so tests inject fake checks without touching the table.

const AcceptanceCheck = preload("res://checks/acceptance_check.gd")

const TABLE: Array = [
	["T00", "res://checks/t/t00_load.gd"],
	["T01", "res://checks/t/t01_adapter.gd"],
	["T02", "res://checks/t/t02_scan.gd"],
	["T03", "res://checks/t/t03_scan_busy.gd"],
	["T04", "res://checks/t/t04_connect.gd"],
	["T05", "res://checks/t/t05_discover.gd"],
	["T06", "res://checks/t/t06_read.gd"],
	["T07", "res://checks/t/t07_write.gd"],
	["T08", "res://checks/t/t08_write_without_response.gd"],
	["T09", "res://checks/t/t09_notify_stream.gd"],
	["T10", "res://checks/t/t10_indicate.gd"],
	["T11", "res://checks/t/t11_unsubscribe.gd"],
	["T12", "res://checks/t/t12_refused_subscribe.gd"],
	["T13", "res://checks/t/t13_long_value.gd"],
	["T14", "res://checks/t/t14_mtu_notification.gd"],
	["T15", "res://checks/t/t15_error_paths.gd"],
	["T16", "res://checks/t/t16_ambiguous.gd"],
	["T17", "res://checks/t/t17_peripheral_disconnect.gd"],
	["T18", "res://checks/t/t18_local_disconnect.gd"],
	["T19", "res://checks/t/t19_connection_failure.gd"],
	["T20", "res://checks/t/t20_operation_ids.gd"],
	["T21", "res://checks/t/t21_soak.gd"],
	["T22", "res://checks/t/t22_multi_device.gd"],
	["T23", "res://checks/t/t23_adv_change.gd"],
]

## A new instance of every check in TABLE, in table order.
static func all() -> Array:
	var checks := []
	for row in TABLE:
		var script = load(row[1])
		var made = script.new() if script is Script else null
		if not (made is AcceptanceCheck) or made.id != row[0]:
			push_error("CheckRegistry: %s does not load an AcceptanceCheck with id %s" % [row[1], row[0]])
			continue
		checks.append(made)
	return checks

## The checks of `from` (all() by default) that `spec` names, in their order: `all`, an id glob
## such as `T0*` (`*` and `?`, case-insensitive), or a comma list of ids and globs. A check named
## twice is picked once.
static func select(spec: String, from = null) -> Array:
	var source: Array = all() if from == null else from
	var terms := _terms(spec)
	return source.filter(func(check) -> bool:
		return terms.any(func(term: String) -> bool: return _matches(check.id, term)))

## The terms of `spec` that name no check of `from` (all() by default), as given.
static func missing(spec: String, from = null) -> PackedStringArray:
	var source: Array = all() if from == null else from
	var gaps := PackedStringArray()
	for term in _terms(spec):
		if not source.any(func(check) -> bool: return _matches(check.id, term)):
			gaps.append(term)
	return gaps

static func _terms(spec: String) -> Array:
	var terms := []
	for term in spec.split(",", false):
		if not term.strip_edges().is_empty():
			terms.append(term.strip_edges())
	return terms

static func _matches(check_id: String, term: String) -> bool:
	return term.to_lower() == "all" or check_id.matchn(term)
