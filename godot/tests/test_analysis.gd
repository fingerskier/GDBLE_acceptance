extends "res://tests/test_case.gd"
## CheckAnalysis: the pure helpers the acceptance checks judge a peripheral with.

const CheckAnalysis = preload("res://checks/analysis.gd")
const ProfileGen = preload("res://checks/profile_gen.gd")

const GAP_UUID := "00001800-0000-1000-8000-00805f9b34fb"
const GATT_UUID := "00001801-0000-1000-8000-00805f9b34fb"

func test_write_log() -> bool:
	check(CheckAnalysis.u32_le(PackedByteArray([1, 2, 3, 4])) == 0x04030201, "u32_le is little-endian")
	check(CheckAnalysis.u32_le(PackedByteArray([9, 1, 0, 0, 0]), 1) == 1, "u32_le honours the offset")
	var log := CheckAnalysis.parse_write_log(PackedByteArray([0x34, 0x01, 7, 2]))
	check(log == {"count": 0x134, "last_seq": 7, "out_of_order": 2}, "write log decodes: %s" % [log])
	return true

## The checks hold what GDBLE reported against what the spec wants. `==` is a script error between
## types it can't compare, so same_value() finds them unequal instead. same_address() compares
## device identities as GDBLE keeps them. (M4-5: shared, not copied into each check.)
func test_same_value_and_address() -> bool:
	check(CheckAnalysis.same_value(PackedByteArray([1, 2]), PackedByteArray([1, 2])), "equal bytes")
	check(not CheckAnalysis.same_value(PackedByteArray([1, 2]), PackedByteArray([1, 3])), "other bytes")
	check(not CheckAnalysis.same_value(PackedByteArray([1, 2]), "already_subscribed"), "bytes are not a reason")
	check(not CheckAnalysis.same_value({"a": 1}, "a") and not CheckAnalysis.same_value(3, "3"), "values of other types are unequal")
	check(CheckAnalysis.same_value(null, null) and not CheckAnalysis.same_value(null, "already_subscribed")
		and not CheckAnalysis.same_value("already_subscribed", null), "null equals only null")
	check(CheckAnalysis.same_value("already_subscribed", &"already_subscribed"), "a String and a StringName of the same text")
	check(CheckAnalysis.same_value([1, "x"], [1, "x"]) and CheckAnalysis.same_value({"k": 1}, {"k": 1}), "arrays and dictionaries by value")
	check(CheckAnalysis.same_address("AA:BB:CC:DD:EE:01", " aa:bb:cc:dd:ee:01 "), "an address in another case, with spaces")
	check(not CheckAnalysis.same_address("AA:BB:CC:DD:EE:01", "AA:BB:CC:DD:EE:02"), "another device")
	return true

## first_difference() says where a long value or payload first went wrong (T13, T14), where
## printing both would fill a results line with a kilobyte of hex.
func test_first_difference() -> bool:
	var written := PackedByteArray([0, 1, 2, 3])
	check(CheckAnalysis.first_difference(written, PackedByteArray([0, 1, 2, 3])) == -1, "equal bytes have none")
	check(CheckAnalysis.first_difference(written, PackedByteArray([0, 1, 9, 3])) == 2, "the first byte that differs")
	check(CheckAnalysis.first_difference(written, PackedByteArray([0, 1])) == 2
		and CheckAnalysis.first_difference(PackedByteArray([0, 1]), written) == 2, "a prefix differs where it ends")
	check(CheckAnalysis.first_difference(PackedByteArray(), written) == 0, "no bytes differ at once")
	return true

func test_advert_default_and_alternate() -> bool:
	check(CheckAnalysis.match_advert(_advert()).is_empty(), "the default set matches: %s" % [CheckAnalysis.match_advert(_advert())])
	var alternate := _advert(true)
	check(CheckAnalysis.match_advert(alternate, true).is_empty(), "the alternate set matches: %s" % [CheckAnalysis.match_advert(alternate, true)])
	check(not CheckAnalysis.match_advert(alternate).is_empty(), "the alternate set is not the default set")
	check(not CheckAnalysis.match_advert(_advert(), true).is_empty(), "the default set is not the alternate set")
	# Per-field merging (CoreBluetooth) leaves stale fields: matching is inclusion-only.
	var stale_services := _advert(true)
	stale_services.services = [ProfileGen.SERVICES.control]
	check(CheckAnalysis.match_advert(stale_services, true).is_empty(), "a lingering service list does not fail the alternate set")
	var stale_data := _advert()
	stale_data.service_data = {ProfileGen.ADV.scan_response_service: ProfileGen.ADV.alt_service_data}
	check(CheckAnalysis.match_advert(stale_data).is_empty(), "lingering service data does not fail the default set")
	var wrong_name := _advert()
	wrong_name.name = "other"
	check(CheckAnalysis.match_advert(wrong_name).size() == 1, "a wrong name is one problem")
	var bad_rssi := _advert()
	bad_rssi.rssi = 0
	check(CheckAnalysis.match_advert(bad_rssi).size() == 1, "RSSI must be negative")
	return true

## R-P3-25: the expected name is a parameter, as a run with --name sets it, ProfileGen.NAME by
## default; every other field still comes from the profile.
func test_advert_expected_name() -> bool:
	var renamed := _advert()
	renamed.name = ProfileGen.SECOND_NAME
	check(CheckAnalysis.match_advert(renamed, false, ProfileGen.SECOND_NAME).is_empty(),
		"a unit advertising the expected name matches: %s" % [CheckAnalysis.match_advert(renamed, false, ProfileGen.SECOND_NAME)])
	var problems := CheckAnalysis.match_advert(_advert(), false, ProfileGen.SECOND_NAME)
	check(problems.size() == 1 and ProfileGen.SECOND_NAME in problems[0], "the profile's name is wrong when another is expected: %s" % [problems])
	check(CheckAnalysis.match_advert(renamed).size() == 1, "by default the expected name is ProfileGen.NAME")
	var alternate := _advert(true)
	alternate.name = ProfileGen.SECOND_NAME
	check(CheckAnalysis.match_advert(alternate, true, ProfileGen.SECOND_NAME).is_empty(), "the alternate set takes the name too")
	renamed.manufacturer_data = {}
	check(CheckAnalysis.match_advert(renamed, false, ProfileGen.SECOND_NAME).size() == 1, "the other fields still come from the profile")
	return true

func test_advert_missing_manufacturer() -> bool:
	var info := _advert()
	info.manufacturer_data = {}
	var problems := CheckAnalysis.match_advert(info)
	check(problems.size() == 1 and "manufacturer" in problems[0], "missing manufacturer data is one named problem: %s" % [problems])
	info.manufacturer_data = {ProfileGen.ADV.manufacturer_id: PackedByteArray([1])}
	check(CheckAnalysis.match_advert(info).size() == 1, "wrong manufacturer data is one problem")
	return true

func test_services_equal_ignoring_gap_gatt() -> bool:
	var services := _services()
	check(CheckAnalysis.compare_services(services).is_empty(), "the profile matches itself: %s" % [CheckAnalysis.compare_services(services)])
	services.append({"uuid": GAP_UUID, "characteristics": [{"uuid": "00002a00-0000-1000-8000-00805f9b34fb", "properties": _flags(["read"])}]})
	services.append({"uuid": GATT_UUID, "characteristics": []})
	check(CheckAnalysis.compare_services(services).is_empty(), "GAP and GATT are ignored")
	# A standard service may carry more characteristics than the profile lists (R-P3-1).
	for service in services:
		if service.uuid == ProfileGen.SERVICES.dis:
			service.characteristics.append({"uuid": "00002a29-0000-1000-8000-00805f9b34fb", "properties": _flags(["read"])})
	check(CheckAnalysis.compare_services(services).is_empty(), "extra DIS characteristics are allowed")
	var detail := CheckAnalysis.services_detail(services)
	check(detail.secondary_present == true, "the detail records the secondary service: %s" % [detail])
	return true

func test_services_missing_char_and_flag() -> bool:
	var services := _services()
	var control := _service(services, "control")
	control.characteristics.remove_at(0)
	var problems := CheckAnalysis.compare_services(services)
	check(problems.size() == 1 and ProfileGen.CHARS["control/control_point"].uuid in problems[0], "a missing characteristic is one named problem: %s" % [problems])
	services = _services()
	_service(services, "rw").characteristics[0].properties.write = true
	problems = CheckAnalysis.compare_services(services)
	check(problems.size() == 1 and ProfileGen.CHARS["rw/static_read"].uuid in problems[0], "a wrong property flag is one named problem: %s" % [problems])
	services = _services()
	_service(services, "rw").characteristics.append({"uuid": "000002ff-b5a3-f393-e0a9-e50e24dcca9e", "properties": _flags(["read"])})
	check(CheckAnalysis.compare_services(services).size() == 1, "an extra characteristic of a custom service is a problem")
	services = _services()
	services.remove_at(services.find(_service(services, "notify")))
	problems = CheckAnalysis.compare_services(services)
	check(problems.size() == 1 and ProfileGen.SERVICES.notify in problems[0], "a missing primary service is one named problem: %s" % [problems])
	services = _services()
	_service(services, "dis").characteristics.remove_at(0)
	check(CheckAnalysis.compare_services(services).size() == 1, "a missing DIS characteristic is a problem despite subset matching")
	services = _services()
	_service(services, "control").uuid = _service(services, "control").uuid.to_upper()
	check(not CheckAnalysis.compare_services(services).is_empty(), "an upper-case UUID is a problem")
	return true

func test_unexpected_service_and_malformed_uuids() -> bool:
	var services := _services()
	services.append({"uuid": "0000beef-0000-1000-8000-00805f9b34fb", "characteristics": []})
	var problems := CheckAnalysis.compare_services(services)
	check(problems.size() == 1 and problems[0] == "unexpected service 0000beef-0000-1000-8000-00805f9b34fb", "an extra service is one problem: %s" % [problems])
	# A malformed UUID is named, never silently treated as absent (here the optional service).
	services = _services()
	var included := _service(services, "included")
	included.uuid = String(included.uuid).replace("-", "")
	problems = CheckAnalysis.compare_services(services)
	check(problems.has("malformed uuid " + included.uuid), "a non-hyphenated service UUID is named: %s" % [problems])
	services = _services()
	_service(services, "rw").characteristics[0].uuid = String(ProfileGen.CHARS["rw/static_read"].uuid).replace("-", "")
	problems = CheckAnalysis.compare_services(services)
	check(problems.has("malformed uuid " + String(ProfileGen.CHARS["rw/static_read"].uuid).replace("-", "")), "a non-hyphenated characteristic UUID is named: %s" % [problems])
	services = _services()
	var control := _service(services, "control")
	control.uuid = String(control.uuid).to_upper()
	problems = CheckAnalysis.compare_services(services)
	check(problems.has("malformed uuid " + control.uuid), "an upper-case service UUID is named: %s" % [problems])
	return true

func test_secondary_optional() -> bool:
	var services := _services()
	check(CheckAnalysis.services_detail(services).secondary_present == true, "the secondary service is present")
	services.remove_at(services.find(_service(services, "included")))
	check(CheckAnalysis.compare_services(services).is_empty(), "the secondary service may be absent: %s" % [CheckAnalysis.compare_services(services)])
	var detail := CheckAnalysis.services_detail(services)
	check(detail.secondary_present == false, "its absence is recorded: %s" % [detail])
	return true

func test_stream_clean_20hz() -> bool:
	var result := CheckAnalysis.analyze_stream(_samples([0, 1, 2, 3, 4, 5], 50), 20.0, 0.1, 0.3)
	check(result.ok, "a clean 20 Hz stream passes: %s" % [result])
	check(result.count == 6 and result.first_seq == 0 and result.last_seq == 5, "count and sequence bounds: %s" % [result])
	check(is_equal_approx(result.rate_hz, 20.0), "rate_hz is 20: %s" % [result])
	check(result.expected == 6 and is_equal_approx(result.coverage, 1.0), "the 0.3 s window holds 6, and all came: %s" % [result])
	check(not result.has("wrong_length") and not result.has("length"), "no length was asked for: %s" % [result])
	return true

func test_stream_reorder_vs_gap_vs_duplicate() -> bool:
	var gap := CheckAnalysis.analyze_stream(_samples([0, 1, 3, 4], 50), 20.0, 0.1, 0.2)
	check(gap.gaps == 1 and gap.duplicates == 0 and gap.reordered == 0 and not gap.ok, "[0,1,3,4] is one gap: %s" % [gap])
	var duplicate := CheckAnalysis.analyze_stream(_samples([0, 1, 1, 2], 50), 20.0, 0.1, 0.2)
	check(duplicate.gaps == 0 and duplicate.duplicates == 1 and duplicate.reordered == 0 and not duplicate.ok, "[0,1,1,2] is one duplicate: %s" % [duplicate])
	var reorder := CheckAnalysis.analyze_stream(_samples([0, 2, 1, 3], 50), 20.0, 0.1, 0.2)
	check(reorder.gaps == 0 and reorder.duplicates == 0 and reorder.reordered == 1 and not reorder.ok, "[0,2,1,3] is one reorder: %s" % [reorder])
	var empty := CheckAnalysis.analyze_stream([], 20.0, 0.1, 30.0)
	check(empty.count == 0 and not empty.ok and empty.expected == 600 and empty.coverage == 0.0, "no samples is not ok: %s" % [empty])
	return true

func test_stream_rate_out_of_tolerance() -> bool:
	var slow := CheckAnalysis.analyze_stream(_samples([0, 1, 2, 3, 4, 5], 100), 20.0, 0.1, 0.3)
	check(is_equal_approx(slow.rate_hz, 10.0) and not slow.ok, "10 Hz fails a 20 Hz expectation: %s" % [slow])
	check(slow.gaps == 0 and slow.duplicates == 0 and slow.reordered == 0, "the sequence itself is clean: %s" % [slow])
	var edge := CheckAnalysis.analyze_stream(_samples([0, 1, 2, 3, 4, 5], 50), 20.0, 0.1, 0.3)
	check(edge.ok, "within tolerance passes")
	return true

## FW-1 (final review I-1, Codex CX1): the rate between the first and last samples that came says
## nothing about the rest of the window. Coverage does: a window of 30 s at 20 Hz holds 600, and
## fewer than 540 fail however clean and fast they came.
func test_stream_coverage_judges_the_window() -> bool:
	var burst := CheckAnalysis.analyze_stream(_samples(range(20), 50), 20.0, 0.1, 30.0)
	check(not burst.ok and burst.expected == 600 and is_equal_approx(burst.coverage, 0.033),
		"20 samples in 1 s, then silence, fail a 30 s window: %s" % [burst])
	check(burst.gaps == 0 and burst.duplicates == 0 and burst.reordered == 0 and is_equal_approx(burst.rate_hz, 20.0),
		"though the samples that came are clean and at 20 Hz: %s" % [burst])
	var full := CheckAnalysis.analyze_stream(_samples(range(600), 50), 20.0, 0.1, 30.0)
	check(full.ok and full.coverage == 1.0, "600 in 30 s pass: %s" % [full])
	var late := CheckAnalysis.analyze_stream(_samples(range(61, 600), 50), 20.0, 0.1, 30.0)
	check(not late.ok and late.count == 539 and late.gaps == 0, "the first 61 lost (a late start, 539 left) fail: %s" % [late])
	var bar := CheckAnalysis.analyze_stream(_samples(range(540), 50), 20.0, 0.1, 30.0)
	check(bar.ok, "540 of 600, the bar, pass: %s" % [bar])
	var two_units := CheckAnalysis.analyze_stream(_samples(range(79), 50), 20.0, 0.2, 5.0)
	check(not two_units.ok and two_units.expected == 100, "T22's 5 s at 20 Hz: 79 of 100 fail: %s" % [two_units])
	check(CheckAnalysis.analyze_stream(_samples(range(80), 50), 20.0, 0.2, 5.0).ok, "80 of 100 pass")
	return true

func test_stream_min_count_is_the_rate_tolerance_of_the_window() -> bool:
	check(CheckAnalysis.min_count(600, 0.1) == 540, "T09: 540 of 600")
	check(CheckAnalysis.min_count(100, 0.2) == 80, "T22: 80 of 100")
	check(CheckAnalysis.min_count(20, 0.5) == 10, "T11: 10 of 20")
	check(CheckAnalysis.min_count(0, 0.1) == 0, "an empty window wants none")
	return true

## FW-2 (R-P3-49): with a length, every sample must be that long; another unit's samples are not.
func test_stream_length_names_samples_of_another_length() -> bool:
	var own := CheckAnalysis.analyze_stream(_samples(range(100), 50, 12), 20.0, 0.2, 5.0, 12)
	check(own.ok and own.length == 12 and own.wrong_length == 0, "a unit's own 12-byte samples pass: %s" % [own])
	var other := CheckAnalysis.analyze_stream(_samples(range(100), 50, 20), 20.0, 0.2, 5.0, 12)
	check(not other.ok and other.wrong_length == 100 and other.gaps == 0 and is_equal_approx(other.rate_hz, 20.0),
		"a clean stream of 20-byte samples fails where 12 are wanted: %s" % [other])
	var mixed := _samples(range(100), 50, 12)
	mixed[40].data = _samples([40], 50, 20)[0].data
	check(CheckAnalysis.analyze_stream(mixed, 20.0, 0.2, 5.0, 12).wrong_length == 1, "one foreign sample is counted")
	check(CheckAnalysis.describe_stream(other, 20.0, 0.2).ends_with(", and 100 samples not 12 bytes long, as its own are"),
		"the description says so: %s" % CheckAnalysis.describe_stream(other, 20.0, 0.2))
	check(CheckAnalysis.describe_stream(_burst_analysis(), 20.0, 0.1).begins_with("20 of the 600 samples the window holds (at least 540 wanted)"),
		"and states the coverage first: %s" % CheckAnalysis.describe_stream(_burst_analysis(), 20.0, 0.1))
	return true

# --- builders ---

func _advert(alternate := false) -> Dictionary:
	var adv: Dictionary = ProfileGen.ADV
	var info := {
		"address": "aa:bb:cc:dd:ee:01", "name": ProfileGen.NAME, "rssi": -55, "services": [],
		"manufacturer_data": {adv.manufacturer_id: adv.manufacturer_data}, "service_data": {}, "tx_power_level": null,
	}
	if alternate:
		info.service_data = {adv.scan_response_service: adv.alt_service_data}
	else:
		info.services = [adv.scan_response_service]
		info.tx_power_level = adv.tx_power
	return info

func _flags(names: Array) -> Dictionary:
	return {
		"read": names.has("read"), "write": names.has("write"),
		"write_without_response": names.has("write_without_response"),
		"notify": names.has("notify"), "indicate": names.has("indicate"),
	}

## The profile as discover() reports it.
func _services() -> Array:
	var result: Array = []
	for service_name in ProfileGen.SERVICES:
		var characteristics: Array = []
		for key in ProfileGen.CHARS:
			if key.get_slice("/", 0) == service_name:
				characteristics.append({"uuid": ProfileGen.CHARS[key].uuid, "properties": _flags(Array(ProfileGen.CHARS[key].properties))})
		result.append({"uuid": ProfileGen.SERVICES[service_name], "characteristics": characteristics})
	return result

func _service(services: Array, service_name: String) -> Dictionary:
	for service in services:
		if service.uuid == ProfileGen.SERVICES[service_name]:
			return service
	return {}

## Samples with these sequence numbers, `interval_ms` apart, each `length` bytes (the sequence
## number, then filler).
func _samples(sequence: Array, interval_ms: int, length := 5) -> Array:
	var samples: Array = []
	for index in sequence.size():
		var data := PackedByteArray()
		data.resize(length)
		data.fill(0xAA)
		data.encode_u32(0, sequence[index])
		samples.append({"t_ms": 1000 + index * interval_ms, "data": data})
	return samples

func _burst_analysis() -> Dictionary:
	return CheckAnalysis.analyze_stream(_samples(range(20), 50), 20.0, 0.1, 30.0)
