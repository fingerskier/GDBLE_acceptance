class_name AppShell
extends Control
## The app's main scene: a tab bar over exactly one AppMode. A switch shuts the current mode
## down and waits until it is freed before it builds the next one, so at most one mode, and so
## one BluetoothManager, is alive at a time. Both waits are bounded by teardown_limit_s.

signal mode_changed(name: StringName)
signal _settled

const AppMode = preload("res://app/app_mode.gd")
const ExploreMode = preload("res://app/explore_mode.gd")
const PlaceholderMode = preload("res://app/placeholder_mode.gd")
const Locale = preload("res://app/locale.gd")
const MODES: Array[StringName] = [&"explore", &"checks", &"results"]
const TITLES: Array[String] = ["Explore", "Checks", "Results"]

## The running mode, or null while a switch is in progress.
var current: AppMode
## func(mode_name: StringName) -> AppMode. Replace it before the shell enters the tree to use
## other modes (tests inject fakes).
var mode_factory: Callable
## Seconds the shell waits for a mode's shutdown(), and then for its free, before it logs an
## error and moves on. AppMode.shutdown() ends within 3 s, so only a broken override reaches it.
var teardown_limit_s := 5.0
var tabs: TabBar
var _content: Control
var _current_name: StringName = &""
var _switching := false
var _pending: StringName = &""

func _init() -> void:
	mode_factory = _build_mode

func _ready() -> void:
	Locale.force_english()
	_build_ui()
	switch_to(&"explore")

## Shows the named mode and returns once the shell is idle again. A request made while a switch
## is running replaces any earlier pending one, and the shell then goes straight to the latest:
## the last request wins.
func switch_to(mode_name: StringName) -> void:
	if not MODES.has(mode_name):
		push_error("Unknown mode: %s" % mode_name)
		return
	_pending = mode_name
	_select_tab(mode_name)
	if _switching:
		# A waiter that resumes before this one may start a new switch at once, so check again.
		while _switching:
			await _settled
		return
	_switching = true
	while _pending != &"":
		var target := _pending
		_pending = &""
		if current != null and target == _current_name:
			continue
		await _stop_current()
		# A newer request arrived during the teardown: skip this target and go to it instead.
		if _pending == &"":
			_start(target)
	_switching = false
	_settled.emit()

func _stop_current() -> void:
	if current == null:
		return
	var old := current
	var title: String = TITLES[MODES.find(_current_name)]
	current = null
	_current_name = &""
	var stopped := AppMode.Countdown.new(1)
	get_tree().create_timer(teardown_limit_s).timeout.connect(stopped.expire)
	_race_shutdown(old, stopped)
	if not stopped.done:
		await stopped.finished
	if stopped.expired:
		push_error("%s mode did not shut down within %s s; freeing it anyway." % [title, teardown_limit_s])
	old.queue_free()
	# Wait for the free itself, not just one frame: a frame can begin before the deletion queue
	# is flushed, and the old manager must be gone before the next mode creates its own.
	var deadline := Time.get_ticks_msec() + int(teardown_limit_s * 1000.0)
	while is_instance_valid(old):
		if Time.get_ticks_msec() >= deadline:
			push_error("%s mode was not freed within %s s; starting the next mode anyway." % [title, teardown_limit_s])
			return
		await get_tree().process_frame

## Starts the mode's shutdown() and counts it into `stopped` when it returns. It doesn't await
## the call, so a shutdown that never returns leaves nothing behind once its mode is freed.
func _race_shutdown(mode: AppMode, stopped: AppMode.Countdown) -> void:
	var pending = mode.call(&"shutdown")
	# A coroutine that is still running hands back its state, which reports `completed`.
	if pending is Object and pending.has_signal(&"completed"):
		pending.completed.connect(stopped.arrive.unbind(1), CONNECT_ONE_SHOT)
	else:
		stopped.arrive()

func _start(mode_name: StringName) -> void:
	var mode = mode_factory.call(mode_name)
	if not (mode is AppMode):
		push_error("mode_factory returned no AppMode for %s" % mode_name)
		return
	mode.name = TITLES[MODES.find(mode_name)]
	mode.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_content.add_child(mode)
	current = mode
	_current_name = mode_name
	mode_changed.emit(mode_name)

func _build_mode(mode_name: StringName) -> AppMode:
	if mode_name == &"explore":
		return ExploreMode.new()
	return PlaceholderMode.new(TITLES[MODES.find(mode_name)])

func _build_ui() -> void:
	var layout := VBoxContainer.new()
	layout.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layout.add_theme_constant_override("separation", 0)
	add_child(layout)
	tabs = TabBar.new()
	tabs.custom_minimum_size.y = 44 # Touch-sized, like the explorer's own tabs.
	for title in TITLES:
		tabs.add_tab(title)
	tabs.tab_changed.connect(_on_tab_changed)
	layout.add_child(tabs)
	_content = Control.new()
	_content.size_flags_vertical = Control.SIZE_EXPAND_FILL
	layout.add_child(_content)

func _on_tab_changed(index: int) -> void:
	switch_to(MODES[index])

## Keeps the tab bar on the requested mode without re-entering switch_to().
func _select_tab(mode_name: StringName) -> void:
	var index := MODES.find(mode_name)
	if tabs.current_tab != index:
		tabs.set_block_signals(true)
		tabs.current_tab = index
		tabs.set_block_signals(false)
