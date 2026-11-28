extends "res://checks/acceptance_check.gd"
## T20, operation-ID contract (spec 7.4, 7.5): across the whole run, every positive request ID got
## exactly one terminal event. It audits every client's ledger, numbered in this order:
## - "retired": each client freed in good order during the run (ctx.retired_ledgers, oldest first);
## - "abandoned": each client the runner abandoned at a timeout or Stop (ctx.abandoned_ledgers,
##   oldest first). Its requests in flight never got a terminal event, by design (R-P3-17), so a
##   request with none is exempt there; more than one, a reused ID, or one for an ID nobody asked
##   for, is still a violation (R-P3-50);
## - "session": the session's client, if there is one (T02 and T01 leave none).
## Each violation is a line of detail.violations, naming the client by number and origin, the ID,
## the operation and the number of terminal events this run counted: `client N (origin): id X
## (operation, source): k terminal events`, then what else is wrong, if anything: a reused ID, an
## ID no request returned, or a late duplicate of an earlier run's request (see
## EventLedger.violations()). detail.clients and detail.requests say how much was audited, and
## detail.abandoned how many of the clients were abandoned ones, when any were.
## The runner runs T20 after every other selected check, whatever the id order
## (CheckRunner.LAST), and gives it no preparation, so it sees the run as the others left it. It
## judges exactly the evidence that arrived during that run (R-P3-56): the runner starts each run's
## audit afresh (CheckContext.begin_run()), so in the Checks tab, whose session outlives its runs,
## the clients earlier runs freed or abandoned are left out, and so is what arrived only in earlier
## runs, while a reused ID or a late duplicate terminal event counts against the run it arrives in
## (R3, R3b).

const CheckFindings = preload("res://checks/check_findings.gd")

func _init() -> void:
	id = "T20"
	title = "Operation-ID contract"
	requires = PackedStringArray(["peripheral"])
	repeat = 1

func run(ctx: CheckContext) -> CheckResult:
	var found := CheckFindings.new()
	# [origin, ledger], in audit order.
	var audited := []
	for ledger in ctx.retired_ledgers:
		audited.append(["retired", ledger])
	for ledger in ctx.abandoned_ledgers:
		audited.append(["abandoned", ledger])
	if is_instance_valid(ctx.client):
		audited.append(["session", ctx.client.ledger])
	var violations := PackedStringArray()
	var requests := 0
	for index in audited.size():
		var origin: String = audited[index][0]
		var ledger = audited[index][1]
		requests += ledger.request_count()
		for line in ledger.violations(origin == "abandoned"):
			violations.append("client %d (%s): %s" % [index + 1, origin, line])
	found.detail["clients"] = audited.size()
	found.detail["requests"] = requests
	if not ctx.abandoned_ledgers.is_empty():
		found.detail["abandoned"] = ctx.abandoned_ledgers.size()
	if not violations.is_empty():
		found.detail["violations"] = violations
		found.note("%d IDs broke the operation-ID contract" % violations.size())
	return found.result()
