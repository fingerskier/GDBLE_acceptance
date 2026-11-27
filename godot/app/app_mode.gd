class_name AppMode
extends Control
## One tab of the shell. A mode owns at most one GDBLE BluetoothManager, and the shell awaits
## shutdown() before it frees the mode, so two modes never drive the radio at once.

## The mode's own BluetoothManager, or null.
var manager: Node

## Stops scanning, asks every connected device to disconnect, then waits until each one reports
## `disconnected` or until `timeout_s` passes, whichever comes first. Call it while the mode is
## in the tree, since the manager only delivers events there. Overrides must stay bounded by
## `timeout_s`: the shell waits for this before it starts the next mode.
func shutdown(timeout_s: float = 3.0) -> void:
	if not is_instance_valid(manager):
		return
	manager.stop_scan()
	var devices: Array = manager.get_connected_devices()
	if devices.is_empty():
		return
	var wait := Countdown.new(devices.size())
	get_tree().create_timer(timeout_s).timeout.connect(wait.expire)
	for device in devices:
		# Connect before disconnect(), as GDBLE's API contract requires: a request can report
		# before it returns. Deferred, so this mode never resumes inside the manager's own
		# event dispatch.
		device.disconnected.connect(wait.arrive, CONNECT_DEFERRED | CONNECT_ONE_SHOT)
		device.disconnect()
	if not wait.done:
		await wait.finished


## Finishes once `count` arrivals have happened, or when expire() is called first. The shell
## uses it too, to race a mode's shutdown() against its own limit.
class Countdown extends RefCounted:
	signal finished

	var done := false
	## True when expire() finished it before every arrival.
	var expired := false
	var _remaining: int

	func _init(count: int) -> void:
		_remaining = count

	func arrive() -> void:
		_remaining -= 1
		if _remaining <= 0:
			_finish(false)

	func expire() -> void:
		_finish(true)

	func _finish(by_expiry: bool) -> void:
		if done:
			return
		done = true
		expired = by_expiry
		finished.emit()
