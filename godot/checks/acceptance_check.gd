class_name AcceptanceCheck
extends RefCounted
## One automated check (spec 7.4, 7.5). A check file `extends "res://checks/acceptance_check.gd"`,
## sets its fields in _init() and overrides run().
##
## The contract of run() (R-P3-17):
## - It talks to BLE only through ctx.client and the ctx helpers.
## - It waits only through ctx.clock.sleep() and those calls.
## - It never keeps ctx.client or ctx.device across a wait: read them from ctx after each one.
## - It awaits every call it starts before it returns.
## When the runner abandons a run (a timeout or cancel()), those waits never end, so the abandoned
## coroutine can't act. (ctx.clock.create_timer() ends with the run too, but use sleep().) A raw
## timer, a frame or another object's signal would let it resume, against a context that offers no
## client, device or session data any more; a client kept from before is frozen, and a kept device
## still reaches the hardware while its manager lives.
## The next repeat's preparation ends any subscription a run leaves (R-P3-20), so a check needs to
## unsubscribe only where its spec flow says to.

const CheckContext = preload("res://checks/check_context.gd")
const CheckResult = preload("res://checks/check_result.gd")

## The repeat count that the runner's repeat override replaces. A check that sets its own count
## (T19's 3, T20's and T21's 1) keeps it.
const DEFAULT_REPEAT := 10

var id := ""
var title := ""
## A subset of "peripheral", "second_peripheral" and "manual"; empty (or "none") needs nothing.
## The runner skips a check whose requirement is missing: PERIPHERAL_NOT_FOUND for the
## peripheral, SKIPPED_REQUIREMENT for the others.
var requires := PackedStringArray()
var repeat := DEFAULT_REPEAT
## Virtual seconds one run may take before the runner records HARNESS_TIMEOUT.
var timeout_s := 90.0
## The peripheral's link when run() starts: &"connected" (reset and discovered) or
## &"disconnected" (reset, then disconnected for a second so it advertises again).
var start_state := &"connected"

## One repeat of the check.
func run(_ctx: CheckContext) -> CheckResult:
	return CheckResult.fail(CheckResult.HARNESS_ERROR, {"reason": "%s does not implement run()" % id})
