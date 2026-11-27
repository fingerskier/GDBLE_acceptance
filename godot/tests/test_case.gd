class_name TestCase
extends RefCounted
## Base class for res://tests/test_*.gd. run_tests.gd awaits every test_* method on a fresh
## instance. A test passes when it records no failures and ends with `return true`: a script
## error part-way through a test makes it return false, so the runner fails it instead of
## passing it silently. Declare tests `func test_name() -> bool:`.

## Seconds a test may run when timeout_s() is not overridden.
const DEFAULT_TIMEOUT_S := 20.0

var failures := PackedStringArray()
var tree: SceneTree = Engine.get_main_loop() as SceneTree

func check(cond: bool, msg: String) -> void:
	if not cond:
		failures.append(msg)

## Seconds the test `method` may run before the runner fails it by name. Override it to give a
## whole test file, or single tests (match on `method`), another limit.
func timeout_s(_method: String) -> float:
	return DEFAULT_TIMEOUT_S
