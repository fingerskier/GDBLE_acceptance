extends "res://checks/acceptance_check.gd"
## T20, operation-ID contract (spec 7.4, 7.5): across the whole run, every positive request ID got
## exactly one terminal event. It audits the ledger of every client freed in good order during
## the run (ctx.retired_ledgers, oldest first), then the session client's, if there is one: T02
## and T01 leave none. Each violation is a line of detail.violations, naming the client (counted
## in that order), the ID, the operation and the number of terminal events; detail.clients and
## detail.requests say how much was audited.
## The runner runs T20 after every other selected check, whatever the id order
## (CheckRunner.LAST), and gives it no preparation, so it sees the run as the others left it. It
## doesn't see a client abandoned after a timeout: that client's requests in flight never get a
## terminal event, by design (R-P3-17), so its ledger is dropped.

const CheckFindings = preload("res://checks/check_findings.gd")

func _init() -> void:
	id = "T20"
	title = "Operation-ID contract"
	requires = PackedStringArray(["peripheral"])
	repeat = 1

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	var ledgers: Array = ctx.retired_ledgers.duplicate()
	if is_instance_valid(ctx.client):
		ledgers.append(ctx.client.ledger)
	var violations := PackedStringArray()
	var requests := 0
	for index in ledgers.size():
		requests += ledgers[index].request_count()
		for line in ledgers[index].violations():
			violations.append("client %d: %s" % [index + 1, line])
	found.detail["clients"] = ledgers.size()
	found.detail["requests"] = requests
	if not violations.is_empty():
		found.detail["violations"] = violations
		found.note("%d IDs did not get exactly one terminal event" % violations.size())
	return found.result()
