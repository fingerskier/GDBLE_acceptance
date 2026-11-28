extends "res://checks/acceptance_check.gd"
## T05, discover (spec 7.5). discover_services() emits services_discovered, and the services its
## event reports match the profile: CheckAnalysis.compare_services() finds nothing. It compares the
## profile's services only, as some platforms hide GAP and GATT, with lowercase hyphenated UUIDs
## and each characteristic's read, write, write-without-response, notify and indicate flags.
## get_services() and the services_discovered signal then hold the same UUIDs as the event. The
## detail records CheckAnalysis.services_detail() (R-P3-13): whether the secondary service showed,
## the GAP and GATT services ignored, and a standard service's characteristics beyond the profile.

const CheckAnalysis = preload("res://checks/analysis.gd")
const CheckFindings = preload("res://checks/check_findings.gd")
const SignalLog = preload("res://checks/signal_log.gd")

func _init() -> void:
	id = "T05"
	title = "Discover"
	requires = PackedStringArray(["peripheral"])
	start_state = &"connected"

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	if not found.succeeded(await ctx.ensure_connected(), "connecting"):
		return found.result()
	var signals := SignalLog.new(ctx.clock)
	signals.listen(ctx.device, [&"services_discovered"])
	var discovered: Dictionary = await ctx.client.discover(ctx.device)
	if not found.succeeded(discovered, "discover_services()"):
		return found.result()
	if not found.expect(discovered.value is Array, "discover_services() reported %s, not an Array of services" % [discovered.value]):
		return found.result()
	var services: Array = discovered.value
	found.detail.merge(CheckAnalysis.services_detail(services))
	for problem in CheckAnalysis.compare_services(services):
		found.note(problem)
	var reported := _uuids(services)
	found.expect(_uuids(ctx.device.get_services()) == reported, "get_services() holds other UUIDs than discover_services() reported")
	var emitted := signals.args_of(&"services_discovered")
	found.expect(emitted.size() == 1 and _uuids(emitted[0][0]) == reported,
		"services_discovered was emitted %d times, or with other UUIDs than the event" % emitted.size())
	return found.result()

## [the service UUIDs, the "service/characteristic" UUID pairs], each sorted, of `services`.
func _uuids(services: Array) -> Array:
	var service_uuids := {}
	var pairs := {}
	for service in services:
		if not (service is Dictionary):
			continue
		var uuid := str(service.get("uuid", ""))
		service_uuids[uuid] = true
		for characteristic in service.get("characteristics", []):
			if characteristic is Dictionary:
				pairs["%s/%s" % [uuid, str(characteristic.get("uuid", ""))]] = true
	var sorted_services := service_uuids.keys()
	sorted_services.sort()
	var sorted_pairs := pairs.keys()
	sorted_pairs.sort()
	return [sorted_services, sorted_pairs]
