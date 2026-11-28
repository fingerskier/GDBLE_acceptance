class_name CheckResult
extends RefCounted
## One run of a check: passed, failed with an error code, or skipped with a reason code.
## GDBLE's error codes pass through unchanged; the harness adds its own, below.

const _CheckResult = preload("res://checks/check_result.gd")

## The harness's own codes (Global Constraints).
const HARNESS_TIMEOUT := "HARNESS_TIMEOUT"
const PERIPHERAL_NOT_FOUND := "PERIPHERAL_NOT_FOUND"
const SKIPPED_REQUIREMENT := "SKIPPED_REQUIREMENT"
## A check's run() returned something other than a CheckResult, as a script error inside it makes
## it do. Not a GDBLE code, and not one of the three above: it means the check itself is broken.
const HARNESS_ERROR := "HARNESS_ERROR"
## A check's expectation failed although no call it made reported an error: what GDBLE reported
## (a value, a signal, an ID) did not match the spec or the profile. detail.problems says how.
const MISMATCH := "MISMATCH"
## The harness's own codes, as against GDBLE's, which pass through unchanged.
const HARNESS_CODES: Array[String] = [HARNESS_TIMEOUT, PERIPHERAL_NOT_FOUND, SKIPPED_REQUIREMENT, HARNESS_ERROR, MISMATCH]

## true or false; null marks an observation that is neither (a manual check such as M04).
var passed: Variant = false
var skipped := false
var error_code := ""
var detail := {}
## Virtual milliseconds the run took. The runner sets it.
var ms := 0

static func ok(result_detail := {}) -> _CheckResult:
	return _make(true, false, "", result_detail)

static func fail(code: String, result_detail := {}) -> _CheckResult:
	return _make(false, false, code, result_detail)

static func skip(code: String, result_detail := {}) -> _CheckResult:
	return _make(false, true, code, result_detail)

static func _make(did_pass: bool, was_skipped: bool, code: String, result_detail: Dictionary) -> _CheckResult:
	var result := _CheckResult.new()
	result.passed = did_pass
	result.skipped = was_skipped
	result.error_code = code
	result.detail = result_detail
	return result
