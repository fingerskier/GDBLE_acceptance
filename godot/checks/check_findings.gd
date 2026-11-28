class_name CheckFindings
extends RefCounted
## One run's verdict while a check works it out: the problems found, the error code they carry and
## the detail to record. result() makes the run's CheckResult:
## - ok(detail) when there is no problem;
## - otherwise fail() with the first error code a failed call reported (GDBLE's, unchanged, or the
##   harness's), or CheckResult.MISMATCH when no call failed but what GDBLE reported did not match
##   the spec. detail.problems then lists every problem, and detail.errors holds each failed call's
##   error dictionary by stage.
## A check makes one per run, so nothing carries over between repeats.

const CheckAnalysis = preload("res://checks/analysis.gd")
const CheckResult = preload("res://checks/check_result.gd")

var detail := {}
var problems := PackedStringArray()
## The first error code a problem carried, or "".
var code := ""

## Notes `problem`, and `error_code` as the run's code if no problem carried one before.
func note(problem: String, error_code := "") -> void:
	problems.append(problem)
	if code.is_empty():
		code = error_code

## Notes `problem` unless `condition` holds. Returns `condition`.
func expect(condition: bool, problem: String) -> bool:
	if not condition:
		note(problem)
	return condition

## Whether `outcome`, a call's result ({ok, error, ...}, as BleClient and CheckContext return), is a
## success; a failure is noted for `stage`, with its code.
func succeeded(outcome: Dictionary, stage: String) -> bool:
	if outcome.get("ok", false):
		return true
	_note_error(outcome, stage, "")
	return false

## Whether `outcome` failed with `expected`, as the spec wants of `stage`. A success is a mismatch,
## and a failure with another code is noted with that code.
func failed_with(outcome: Dictionary, expected: String, stage: String) -> bool:
	if outcome.get("ok", false):
		note("%s succeeded; expected %s" % [stage, expected])
		return false
	var error: Dictionary = outcome.get("error", {})
	if error.get("code", "") == expected:
		return true
	_note_error(outcome, stage, ", not %s" % expected)
	return false

## Whether `outcome` succeeded with `value`, as the spec wants of `stage`: null, a reason such as
## "already_subscribed", or the bytes a read must give. A failure is noted as succeeded() notes
## it, and another value as a mismatch.
func succeeded_with(outcome: Dictionary, value: Variant, stage: String) -> bool:
	if not succeeded(outcome, stage):
		return false
	var got: Variant = outcome.get("value")
	return expect(CheckAnalysis.same_value(got, value), "%s gave %s, not %s" % [stage, _shown(got), _shown(value)])

## Whether `outcome` succeeded with bytes, as a read must. A failure is noted as succeeded() notes
## it, and any other value as a mismatch.
func succeeded_with_bytes(outcome: Dictionary, stage: String) -> bool:
	if not succeeded(outcome, stage):
		return false
	var got: Variant = outcome.get("value")
	return expect(got is PackedByteArray, "%s gave %s, not bytes" % [stage, _shown(got)])

func result() -> CheckResult:
	if problems.is_empty():
		return CheckResult.ok(detail)
	detail["problems"] = problems
	return CheckResult.fail(CheckResult.MISMATCH if code.is_empty() else code, detail)

## `value` for a problem line: bytes in hex, anything else as GDScript writes it.
func _shown(value: Variant) -> String:
	if value is PackedByteArray:
		return "no bytes" if value.is_empty() else value.hex_encode()
	return var_to_str(value)

func _note_error(outcome: Dictionary, stage: String, expectation: String) -> void:
	var error: Dictionary = outcome.get("error", {})
	var error_code: String = error.get("code", "")
	if not detail.has("errors"):
		detail["errors"] = {}
	detail.errors[stage] = error
	note("%s failed with %s%s: %s" % [stage, error_code, expectation, error.get("message", "")], error_code)
