class_name VirtualClock
extends RefCounted
## The checks' time: `time_scale` virtual seconds pass per real second. Hardware runs use 1.0;
## tests run a FakeBle session at 50, so a 30 s check takes 0.6 s.
##
## Its resolution is the frame. A SceneTree timer fires on a frame, and a headless run frames
## every ~7 ms, which is ~350 virtual ms at time_scale 50: a wait can end that much late, never
## early (see sleep()).

# Declared before time_scale, whose setter uses them.
## Virtual microseconds at _real_us.
var _origin_us := 0.0
var _real_us := Time.get_ticks_usec()

## Virtual seconds per real second; must be positive. Changing it keeps now_ms() continuous.
var time_scale := 1.0:
	set(value):
		if not value > 0.0: # NaN fails this too
			push_error("VirtualClock.time_scale must be positive, not %s" % value)
			return
		_origin_us = _virtual_us()
		_real_us = Time.get_ticks_usec()
		time_scale = value

## Virtual milliseconds since this clock was created.
func now_ms() -> int:
	return int(_virtual_us() / 1000.0)

## Waits `seconds` of virtual time on a SceneTree timer of `seconds / time_scale`. A timer may
## fire up to a frame early, so this waits again until now_ms() has advanced by `seconds`.
func sleep(seconds: float) -> void:
	var deadline := now_ms() + ceili(maxf(seconds, 0.0) * 1000.0)
	await create_timer(seconds).timeout
	while now_ms() < deadline:
		await create_timer((deadline - now_ms()) / 1000.0).timeout

## A SceneTree timer for `seconds` of virtual time, as sleep() uses. An object that may be freed
## before it fires connects its timeout to a method instead of awaiting it: the connection goes
## with the object, where a suspended coroutine would resume into a freed instance.
func create_timer(seconds: float) -> SceneTreeTimer:
	var tree := Engine.get_main_loop() as SceneTree
	return tree.create_timer(maxf(seconds, 0.0) / time_scale)

func _virtual_us() -> float:
	return _origin_us + (Time.get_ticks_usec() - _real_us) * time_scale
