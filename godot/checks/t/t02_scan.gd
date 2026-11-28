extends "res://checks/acceptance_check.gd"
## T02, scan and advertising (spec 7.5). Discovery is deduplicated per manager, so each repeat scans
## on a fresh client and manager, initialized here, and frees both at the end on every path.
## 1. A scan sights ctx.name within DISCOVERY_WINDOW_S: scan_started, then device_discovered for the
##    peripheral. It goes on for UPDATE_WINDOW_S, which brings device_updated.
## 2. get_discovered_devices() includes the peripheral, and CheckAnalysis.match_advert() finds
##    nothing wrong with its advertisement: the name ctx.name (--name, as discovery and T04 use;
##    R-P3-25), then the profile's control service, manufacturer data for company 0xFFFF and RSSI.
##    That is GDBLE's latest view, merged per field, as a scan response comes later.
## 3. stop_scan() ends the scan with scan/succeeded "stopped", and scan_stopped.
## 4. start_scan(TIMED_SCAN_S) ends by itself with scan/succeeded "timeout" within
##    TIMED_SCAN_LIMIT_S.
## The scan runs until stop_scan(), rather than for a fixed 10 s, so step 1's extra window can't
## outlast it and turn step 3's "stopped" into "timeout".

const CheckAnalysis = preload("res://checks/analysis.gd")
const CheckFindings = preload("res://checks/check_findings.gd")
const SignalLog = preload("res://checks/signal_log.gd")

## Spec 7.5: device_discovered for the peripheral within 10 s.
const DISCOVERY_WINDOW_S := 10.0
## How long the scan goes on after the sighting, for device_updated.
const UPDATE_WINDOW_S := 3.0
const TIMED_SCAN_S := 2.0
const TIMED_SCAN_LIMIT_S := 4.0

func _init() -> void:
	id = "T02"
	title = "Scan and advertising"
	requires = PackedStringArray(["peripheral"])
	start_state = &"disconnected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	# fresh_client(false) and initialize() here, so a failed initialize reports its own code.
	await ctx.fresh_client(false)
	if ctx.client == null:
		found.note("manager_factory made no BLE manager; is the GDBLE extension loaded?", "NOT_INITIALIZED")
		return found.result()
	if found.succeeded(await ctx.client.initialize(), "initialize()"):
		await _scan(ctx, found)
	await ctx.free_client(ctx.client)
	return found.result()

func _scan(ctx: CheckContext, found: CheckFindings) -> void:
	var signals := SignalLog.new(ctx.clock)
	signals.listen(ctx.client.manager, [&"scan_started", &"scan_stopped", &"device_discovered", &"device_updated"])
	var wanted := ctx.name
	var sighting: Dictionary = await ctx.client.scan_until(func(info: Dictionary) -> bool: return info.get("name") == wanted,
		DISCOVERY_WINDOW_S, 0.0, true)
	if not sighting.ok:
		if sighting.error.code in [CheckResult.HARNESS_TIMEOUT, CheckResult.PERIPHERAL_NOT_FOUND]:
			found.note("no sighting of %s within %s s" % [wanted, DISCOVERY_WINDOW_S], CheckResult.PERIPHERAL_NOT_FOUND)
		else:
			found.succeeded(sighting, "the scan")
		return
	var address: String = sighting.value.get("address", "")
	found.detail["sighting_kind"] = sighting.value.get("kind")
	await ctx.clock.sleep(UPDATE_WINDOW_S)
	found.expect(not signals.args_of(&"scan_started").is_empty(), "scan_started was not emitted")
	found.expect(_count_about(signals, &"device_discovered", address) > 0, "device_discovered was not emitted for %s" % address)
	var updates := _count_about(signals, &"device_updated", address)
	found.detail["updates"] = updates
	found.expect(updates > 0, "device_updated was not emitted for %s in the %s s after the sighting" % [address, UPDATE_WINDOW_S])
	_judge_advertisement(ctx, found, address)
	var stopped: Dictionary = await ctx.client.stop_scan()
	if found.succeeded(stopped, "stop_scan()"):
		found.expect(stopped.value == "stopped", "stop_scan() ended the scan with %s, not \"stopped\"" % [stopped.value])
	found.expect(not signals.args_of(&"scan_stopped").is_empty(), "scan_stopped was not emitted")
	var timed_id: int = ctx.client.manager.start_scan(TIMED_SCAN_S)
	var timed: Dictionary = await ctx.client.await_request(timed_id, &"scan", null, TIMED_SCAN_LIMIT_S)
	if found.succeeded(timed, "a %s s scan" % TIMED_SCAN_S):
		found.expect(timed.value == "timeout", "a %s s scan ended with %s, not \"timeout\"" % [TIMED_SCAN_S, timed.value])

## get_discovered_devices() includes `address`, and its advertisement matches the profile.
func _judge_advertisement(ctx: CheckContext, found: CheckFindings, address: String) -> void:
	var latest := {}
	for info in ctx.client.manager.get_discovered_devices():
		if info is Dictionary and _same_address(info.get("address", ""), address):
			latest = info
	if not found.expect(not latest.is_empty(), "get_discovered_devices() does not include %s" % address):
		return
	found.detail["advertisement"] = latest
	for problem in CheckAnalysis.match_advert(latest, false, ctx.name):
		found.note(problem)

## How many emissions of `signal_name` carried the DeviceInfo of `address`.
func _count_about(signals: SignalLog, signal_name: StringName, address: String) -> int:
	var count := 0
	for args: Array in signals.args_of(signal_name):
		if not args.is_empty() and args[0] is Dictionary and _same_address(args[0].get("address", ""), address):
			count += 1
	return count

## GDBLE keeps device identities trimmed and lowercase; display addresses may keep their case.
func _same_address(one, other: String) -> bool:
	return str(one).strip_edges().to_lower() == other.strip_edges().to_lower()
