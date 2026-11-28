class_name SignalLog
extends RefCounted
## Records the signals a check watches: GDBLE's 0.5.x-style Manager and BleDevice signals, which
## spec 7.5 checks beside each call's ble_event result.
## - It only records. A check never awaits these signals, so they can't resume a run the runner
##   has abandoned (R-P3-17).
## - Its connections are direct, not deferred. GDBLE emits a call's signals in the same pass as
##   its terminal ble_event, and BleClient takes that event deferred, so they are recorded before
##   the call returns.
## - The connections last as long as the log: freeing it drops them. It connects through Signal,
##   so a BleDevice's own disconnect() and is_connected() methods don't get in the way.

const CheckAnalysis = preload("res://checks/analysis.gd")
const VirtualClock = preload("res://checks/virtual_clock.gd")

## Every emission recorded, in order: {name: StringName, args: Array, t_ms: int}, with args copied.
var entries: Array = []
var _clock: VirtualClock

## `clock` gives each emission its time.
func _init(clock: VirtualClock) -> void:
	_clock = clock

## Records each emission of the `signal_names` of `source` from now on. A signal may carry up to two
## arguments, as every GDBLE signal does.
func listen(source: Object, signal_names: Array) -> void:
	var recorders: Array[Callable] = [_record_0, _record_1, _record_2]
	for each in signal_names:
		var signal_name := StringName(each)
		var arity := _arity(source, signal_name)
		if arity < 0 or arity >= recorders.size():
			push_error("SignalLog: %s has no signal %s with up to two arguments" % [source, signal_name])
			continue
		Signal(source, signal_name).connect(recorders[arity].bind(signal_name))

## The names of the emissions, in order.
func names() -> Array:
	return entries.map(func(entry: Dictionary) -> StringName: return entry.name)

## The arguments of each emission of `signal_name`, in order.
func args_of(signal_name: StringName) -> Array:
	var found := []
	for entry: Dictionary in entries:
		if entry.name == signal_name:
			found.append(entry.args)
	return found

## How many emissions of `signal_name` had `first` as their first argument, such as the
## characteristic UUID of characteristic_read, or the operation operation_failed names.
func count(signal_name: StringName, first: Variant) -> int:
	var total := 0
	for args: Array in args_of(signal_name):
		if not args.is_empty() and CheckAnalysis.same_value(args[0], first):
			total += 1
	return total

## The number of arguments `source`'s signal takes, or -1 if it has no such signal.
func _arity(source: Object, signal_name: StringName) -> int:
	for info: Dictionary in source.get_signal_list():
		if info.name == signal_name:
			return info.args.size()
	return -1

func _record_0(signal_name: StringName) -> void:
	_add(signal_name, [])

func _record_1(first, signal_name: StringName) -> void:
	_add(signal_name, [first])

func _record_2(first, second, signal_name: StringName) -> void:
	_add(signal_name, [first, second])

func _add(signal_name: StringName, args: Array) -> void:
	var copies := args.map(func(value): return value.duplicate(true) if value is Dictionary or value is Array else value)
	entries.append({"name": signal_name, "args": copies, "t_ms": _clock.now_ms()})
