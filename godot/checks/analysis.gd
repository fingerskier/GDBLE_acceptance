class_name CheckAnalysis
extends RefCounted
## Pure, static helpers the acceptance checks judge a peripheral with: comparing values and
## addresses, advertisement matching, GATT comparison against the profile, and the decoding of the
## write log and notify stream. Every UUID, value and flag comes from ProfileGen; nothing here
## depends on a device or a clock.

const ProfileGen = preload("res://checks/profile_gen.gd")

const GAP_SERVICE := "00001800-0000-1000-8000-00805f9b34fb"
const GATT_SERVICE := "00001801-0000-1000-8000-00805f9b34fb"
const PROPERTY_FLAGS: Array[String] = ["read", "write", "write_without_response", "notify", "indicate"]

static var _uuid_pattern: RegEx

## Whether two values GDBLE reported are equal. `==` is a script error between types it can't
## compare (a PackedByteArray and a String, say), so values of different types are unequal; a
## String and a StringName of the same text are equal.
static func same_value(one: Variant, other: Variant) -> bool:
	var texts := (one is String or one is StringName) and (other is String or other is StringName)
	return (texts or typeof(one) == typeof(other)) and one == other

## Whether two addresses name the same device: GDBLE keeps device identities trimmed and
## lowercase, while display addresses may keep their case.
static func same_address(one: Variant, other: Variant) -> bool:
	return str(one).strip_edges().to_lower() == str(other).strip_edges().to_lower()

## The first index at which `one` and `other` differ, or -1 when they are equal. Where one is the
## other's start, that is where the shorter ends.
static func first_difference(one: PackedByteArray, other: PackedByteArray) -> int:
	var shorter := mini(one.size(), other.size())
	for index in shorter:
		if one[index] != other[index]:
			return index
	return -1 if one.size() == other.size() else shorter

## The little-endian u32 at `offset`, or 0 if the data is too short.
static func u32_le(data: PackedByteArray, offset := 0) -> int:
	if offset < 0 or data.size() < offset + 4:
		return 0
	return data.decode_u32(offset)

## The rw/write_log value [count_lo, count_hi, last_seq, out_of_order].
static func parse_write_log(data: PackedByteArray) -> Dictionary:
	if data.size() < 4:
		return {"count": 0, "last_seq": 0, "out_of_order": 0}
	return {"count": data[0] | (data[1] << 8), "last_seq": data[2], "out_of_order": data[3]}

## One problem line per mismatch between a scan's DeviceInfo and the profile's advertisement.
## Inclusion-only: GDBLE merges advertisement updates per field (src/core/lifecycle.rs), so on
## CoreBluetooth a field of the other set can linger. The default set must list the control
## service and the alternate set must carry its service data; neither requires the other's
## field to be absent. The name must be `expected_name`: the profile's, unless a run's --name
## targets a unit with another (R-P3-25). Every other field is the profile's.
static func match_advert(info: Dictionary, expect_alternate := false, expected_name := ProfileGen.NAME) -> PackedStringArray:
	var problems := PackedStringArray()
	var adv: Dictionary = ProfileGen.ADV
	var control: String = adv.scan_response_service
	if info.get("name", null) != expected_name:
		problems.append("name is %s, expected %s" % [var_to_str(info.get("name", null)), expected_name])
	var manufacturer: Dictionary = info.get("manufacturer_data", {})
	if not manufacturer.has(adv.manufacturer_id):
		problems.append("manufacturer data for company 0x%04X is missing" % int(adv.manufacturer_id))
	elif manufacturer[adv.manufacturer_id] != adv.manufacturer_data:
		problems.append("manufacturer data for company 0x%04X is %s, expected %s" % [int(adv.manufacturer_id), manufacturer[adv.manufacturer_id], adv.manufacturer_data])
	if expect_alternate:
		var service_data: Dictionary = info.get("service_data", {})
		if not service_data.has(control):
			problems.append("alternate set: service data for %s is missing" % control)
		elif service_data[control] != adv.alt_service_data:
			problems.append("alternate set: service data for %s is %s, expected %s" % [control, service_data[control], adv.alt_service_data])
	else:
		var services: Array = info.get("services", [])
		if not services.has(control):
			problems.append("default set: services do not list %s" % control)
	var rssi: Variant = info.get("rssi", null)
	if not (rssi is int) or rssi >= 0:
		problems.append("rssi is %s, expected a negative integer" % var_to_str(rssi))
	return problems

## One problem line per difference between discovered services and the profile. GAP and GATT
## are ignored. Every primary profile service is required; the secondary one is optional (see
## services_detail). A custom service must match the profile exactly: the same characteristics
## with the same five property flags. A standard service (SERVICE_ORIGIN "standard", such as the
## Device Information Service) may serve more than the profile lists, so there every listed
## characteristic must be present with equal flags and extras are allowed. UUIDs must be
## lowercase 8-4-4-4-12 hex, else a "malformed uuid" line. A service outside the profile that
## is not GAP/GATT is an "unexpected service".
static func compare_services(services: Array) -> PackedStringArray:
	var problems := PackedStringArray()
	var by_uuid := {}
	for service: Dictionary in services:
		var uuid: String = service.get("uuid", "")
		if not _is_uuid(uuid):
			problems.append("malformed uuid %s" % uuid)
		by_uuid[uuid.to_lower()] = service
	for service_name: String in ProfileGen.SERVICES:
		var uuid: String = ProfileGen.SERVICES[service_name]
		if not by_uuid.has(uuid):
			if ProfileGen.SERVICE_PRIMARY[service_name]:
				problems.append("primary service %s (%s) is missing" % [service_name, uuid])
			continue
		_compare_service(service_name, by_uuid[uuid], problems)
	var known := {GAP_SERVICE: true, GATT_SERVICE: true}
	for service_name: String in ProfileGen.SERVICES:
		known[ProfileGen.SERVICES[service_name]] = true
	for uuid: String in by_uuid:
		if not known.has(uuid):
			problems.append("unexpected service %s" % uuid)
	return problems

## What compare_services tolerates, for a check to record: {secondary_present, ignored (the
## GAP/GATT services seen), standard_extras (characteristics beyond the profile's, by service
## name)}.
static func services_detail(services: Array) -> Dictionary:
	var secondary_present := false
	var ignored := PackedStringArray()
	var standard_extras := {}
	for service: Dictionary in services:
		var uuid: String = String(service.get("uuid", "")).to_lower()
		if uuid == GAP_SERVICE or uuid == GATT_SERVICE:
			ignored.append(uuid)
		for service_name: String in ProfileGen.SERVICES:
			if ProfileGen.SERVICES[service_name] != uuid:
				continue
			if not ProfileGen.SERVICE_PRIMARY[service_name]:
				secondary_present = true
			if ProfileGen.SERVICE_ORIGIN[service_name] == "standard":
				var extras := PackedStringArray()
				var listed := _listed_uuids(uuid)
				for characteristic: Dictionary in service.get("characteristics", []):
					if not listed.has(String(characteristic.get("uuid", "")).to_lower()):
						extras.append(characteristic.get("uuid", ""))
				if not extras.is_empty():
					standard_extras[service_name] = extras
	return {"secondary_present": secondary_present, "ignored": ignored, "standard_extras": standard_extras}

## Compares one discovered service with the profile's, appending a line per difference.
static func _compare_service(service_name: String, service: Dictionary, problems: PackedStringArray) -> void:
	var exact: bool = ProfileGen.SERVICE_ORIGIN[service_name] != "standard"
	var found := {}
	for characteristic: Dictionary in service.get("characteristics", []):
		var uuid: String = characteristic.get("uuid", "")
		if not _is_uuid(uuid):
			problems.append("malformed uuid %s" % uuid)
		found[uuid.to_lower()] = characteristic
	var listed := {}
	for key: String in ProfileGen.CHARS:
		var expected: Dictionary = ProfileGen.CHARS[key]
		if expected.service != ProfileGen.SERVICES[service_name]:
			continue
		listed[expected.uuid] = true
		if not found.has(expected.uuid):
			problems.append("%s: characteristic %s (%s) is missing" % [service_name, key, expected.uuid])
			continue
		var properties: Dictionary = found[expected.uuid].get("properties", {})
		for flag in PROPERTY_FLAGS:
			var want: bool = expected.properties.has(flag)
			if bool(properties.get(flag, false)) != want:
				problems.append("%s: characteristic %s (%s) flag %s is %s, expected %s" % [service_name, key, expected.uuid, flag, not want, want])
	if exact:
		for uuid: String in found:
			if not listed.has(uuid):
				problems.append("%s: unexpected characteristic %s" % [service_name, uuid])

static func _is_uuid(uuid: String) -> bool:
	if _uuid_pattern == null:
		_uuid_pattern = RegEx.create_from_string("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
	return _uuid_pattern.search(uuid) != null

static func _listed_uuids(service_uuid: String) -> Dictionary:
	var listed := {}
	for key: String in ProfileGen.CHARS:
		if ProfileGen.CHARS[key].service == service_uuid:
			listed[ProfileGen.CHARS[key].uuid] = true
	return listed

## Judges a notify stream collected for `window_s` seconds, `samples` being BleClient.collect()'s
## [{t_ms, data}] in arrival order, each payload starting with a little-endian u32 sequence number.
## Counted separately, so each fault shows once:
## - gaps: sequence numbers missing from the observed range (lowest to highest), counted as
##   missing numbers, not missing runs; a number that arrives late is not missing;
## - duplicates: samples repeating a sequence number already seen;
## - reordered: samples that are new but lower than the highest seen so far;
## - wrong_length: samples whose payload is not `length` bytes, when a length is given (a stream
##   another unit sent, R-P3-49), recorded beside `length`; with the default 0 any length is fine
##   and neither key is present.
## rate_hz comes from the first and last samples' times, so it judges the stream's pace while it
## flowed, not how much of the window it filled. Coverage judges that: `expected` is the samples a
## window of window_s holds at expected_hz, `coverage` the share of them that came, and a stream
## that started late, stalled, or came in a burst has too few. ok needs no fault, a rate within
## expected_hz * tolerance, and at least expected * (1 - tolerance) samples (min_count()).
static func analyze_stream(samples: Array, expected_hz: float, tolerance: float, window_s: float, length := 0) -> Dictionary:
	var expected := roundi(window_s * expected_hz)
	var result := {"count": samples.size(), "expected": expected, "coverage": 0.0, "first_seq": -1, "last_seq": -1, "gaps": 0,
		"duplicates": 0, "reordered": 0, "rate_hz": 0.0, "ok": false}
	if length > 0:
		result["length"] = length
		result["wrong_length"] = samples.filter(func(sample: Dictionary) -> bool: return sample.data.size() != length).size()
	if expected > 0:
		result.coverage = snappedf(float(samples.size()) / expected, 0.001)
	if samples.is_empty():
		return result
	var seen := {}
	var highest := -1
	var lowest := -1
	for sample: Dictionary in samples:
		var seq := u32_le(sample.data)
		if seen.has(seq):
			result.duplicates += 1
			continue
		if seq < highest:
			result.reordered += 1
		seen[seq] = true
		highest = maxi(highest, seq)
		lowest = seq if lowest < 0 else mini(lowest, seq)
	result.first_seq = u32_le(samples[0].data)
	result.last_seq = u32_le(samples[samples.size() - 1].data)
	result.gaps = (highest - lowest + 1) - seen.size()
	var span_ms: int = samples[samples.size() - 1].t_ms - samples[0].t_ms
	if samples.size() > 1 and span_ms > 0:
		result.rate_hz = (samples.size() - 1) * 1000.0 / span_ms
	result.ok = result.gaps == 0 and result.duplicates == 0 and result.reordered == 0 \
		and absf(result.rate_hz - expected_hz) <= expected_hz * tolerance \
		and samples.size() >= min_count(expected, tolerance) and result.get("wrong_length", 0) == 0
	return result

## The fewest samples analyze_stream() accepts of a window that holds `expected` of them: all but
## the `tolerance` share, the rate's own tolerance. 540 of 600 for T09, 80 of 100 for T22.
static func min_count(expected: int, tolerance: float) -> int:
	return ceili(expected * (1.0 - tolerance) - 0.000001)

## One line saying how a stream analyze_stream() judged compares with what was wanted, for a
## check's problem: its coverage, faults and rate, and its wrong lengths when it has the key.
static func describe_stream(analysis: Dictionary, expected_hz: float, tolerance: float) -> String:
	var text := "%d of the %d samples the window holds (at least %d wanted), %d gaps, %d duplicates and %d reordered, at %.2f Hz (%.1f Hz ± %d%% wanted)" % [
		analysis.count, analysis.expected, min_count(analysis.expected, tolerance), analysis.gaps, analysis.duplicates,
		analysis.reordered, analysis.rate_hz, expected_hz, roundi(tolerance * 100.0)]
	if analysis.has("wrong_length"):
		text += ", and %d samples not %d bytes long, as its own are" % [analysis.wrong_length, analysis.length]
	return text
