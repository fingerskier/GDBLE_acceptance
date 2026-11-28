class_name AppShell
extends Control
## The app's main scene: a tab bar over exactly one AppMode. A switch shuts the current mode
## down and waits until it is freed before it builds the next one, so at most one mode, and so
## one BluetoothManager, is alive at a time. The whole teardown is bounded by teardown_limit_s.
##
## Freeing a real GDBLE BluetoothManager joins its core worker thread, on the main thread, inside
## the engine's free: the UI stalls until the join returns, up to NATIVE_FREE_S, and no timer can
## cut it short.

signal mode_changed(name: StringName)
signal _settled

const AppMode = preload("res://app/app_mode.gd")
const _AppShell = preload("res://app/shell.gd")
const ExploreMode = preload("res://app/explore_mode.gd")
const ChecksMode = preload("res://app/checks_mode.gd")
const ResultsMode = preload("res://app/results_mode.gd")
const Locale = preload("res://app/locale.gd")
const CheckCli = preload("res://checks/check_cli.gd")
const GdbleLoader = preload("res://checks/gdble_loader.gd")
const MODES: Array[StringName] = [&"explore", &"checks", &"results"]
const TITLES: Array[String] = ["Explore", "Checks", "Results"]
## The longest that freeing a mode's BluetoothManager can block, in seconds. GDBLE (fork source
## at ecae959) bounds the worker join that its PREDELETE runs: 2 s for the core's cleanup
## (CoreOptions.shutdown_timeout, src/core.rs) and 0.1 s to stop its async runtime
## (src/core/client.rs). An idle manager frees in about 0.1 ms.
const NATIVE_FREE_S := 2.1

## The running mode, or null while a switch is in progress.
var current: AppMode
## func(mode_name: StringName) -> AppMode. Replace it before the shell enters the tree to use
## other modes (tests inject fakes).
var mode_factory: Callable
## The command line's user arguments, which _ready() parses: with --checks or --suite the shell
## runs the headless CLI instead of its UI. Tests replace this and run_headless before the shell
## enters the tree.
var cli_args := OS.get_cmdline_user_args()
## func(tree: SceneTree, options: Dictionary): the headless run, which quits with its exit code.
var run_headless := Callable(CheckCli, &"run_headless")
## The budget for one teardown, in seconds: the old mode's shutdown(), then its free. The default
## covers a real mode's worst case, 5.1 s, with margin: AppMode.shutdown() waits up to 3 s for its
## devices to disconnect, then the free may block for NATIVE_FREE_S. shutdown() may use all of it
## but NATIVE_FREE_S, which stays reserved for the free, so a broken override that never returns
## still leaves the free its time. A mode that overruns its share is logged and the switch goes
## on. Keep it at least 3 s + NATIVE_FREE_S, or the shell cuts AppMode's own wait short.
var teardown_limit_s := 6.0
## func() -> float: the content scale factor to apply (1.0 leaves the window as it is). The default
## is the screen's scale on iOS, where the window is in physical pixels, and 1.0 elsewhere (the
## vendored debugger scales Android itself). Tests replace it.
var scale_provider: Callable
## func() -> Dictionary {safe: Rect2i, screen: Vector2i}: the display's safe area and size in
## physical pixels. The default reports the whole screen, so no inset, except on a mobile platform,
## where it reports the system's safe area (the notch, the home indicator). Tests replace it.
var safe_area_provider: Callable
## The content scale factor the shell last applied, and the safe-area insets in layout units
## (left, top, right, bottom) that its frame last used.
var content_scale := 1.0
var insets := Vector4.ZERO
var tabs: TabBar
var _frame: MarginContainer
var _content: Control
var _scaled := false
var _current_name: StringName = &""
var _switching := false
var _pending: StringName = &""

func _init() -> void:
	mode_factory = _build_mode
	scale_provider = _native_scale
	safe_area_provider = _native_safe_area

func _ready() -> void:
	Locale.force_english()
	# Before anything else that uses GDBLE: a run from a fresh checkout has no editor extension
	# list, so this loads the extension, once, and records whether it was loaded at startup
	# (R-P3-24).
	GdbleLoader.ensure_loaded()
	# Branch before any UI exists: Explore would start its own BluetoothManager beside the checks'
	# (spec 7.3).
	var options := CheckCli.parse(cli_args)
	if options.mode != "ui":
		run_headless.call(get_tree(), options)
		return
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
	var deadline := Time.get_ticks_msec() + int(teardown_limit_s * 1000.0)
	var shutdown_limit_s := maxf(teardown_limit_s - NATIVE_FREE_S, 0.0)
	var stopped := AppMode.Countdown.new(1)
	get_tree().create_timer(shutdown_limit_s).timeout.connect(stopped.expire)
	_race_shutdown(old, stopped)
	if not stopped.done:
		await stopped.finished
	if stopped.expired:
		push_error("%s mode did not shut down within %s s; freeing it anyway." % [title, shutdown_limit_s])
	old.queue_free()
	# Wait for the free itself, not just one frame: a frame can begin before the deletion queue
	# is flushed, and the old manager must be gone before the next mode creates its own. A
	# native manager's worker join happens inside that free, so this loop resumes after it.
	while is_instance_valid(old):
		if Time.get_ticks_msec() >= deadline:
			push_error("%s mode was not freed within the %s s teardown limit; starting the next mode anyway." % [title, teardown_limit_s])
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
	match mode_name:
		&"explore":
			return ExploreMode.new()
		&"checks":
			return ChecksMode.new()
	return ResultsMode.new()

func _build_ui() -> void:
	# The frame keeps everything inside the safe area; apply_layout() sets its margins.
	_frame = MarginContainer.new()
	_frame.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_frame)
	var layout := VBoxContainer.new()
	layout.add_theme_constant_override("separation", 0)
	_frame.add_child(layout)
	tabs = TabBar.new()
	tabs.custom_minimum_size.y = 44 # Touch-sized, like the explorer's own tabs.
	for title in TITLES:
		tabs.add_tab(title)
	tabs.tab_changed.connect(_on_tab_changed)
	layout.add_child(tabs)
	_content = Control.new()
	_content.size_flags_vertical = Control.SIZE_EXPAND_FILL
	layout.add_child(_content)
	apply_layout()
	get_window().size_changed.connect(apply_layout)

func _exit_tree() -> void:
	var window := get_window()
	if window != null and window.size_changed.is_connected(apply_layout):
		window.size_changed.disconnect(apply_layout)

## Applies the content scale and the safe-area insets from their providers. Called when the UI is
## built and whenever the window's size changes (a rotation moves the notch).
func apply_layout() -> void:
	var factor: float = scale_provider.call()
	content_scale = factor if factor > 0.0 else 1.0
	# A shell that never scaled leaves the window's factor alone.
	if content_scale != 1.0 or _scaled:
		get_window().content_scale_factor = content_scale
		_scaled = true
	var area: Dictionary = safe_area_provider.call()
	insets = _AppShell.safe_insets(area.get("safe", Rect2i()), area.get("screen", Vector2i.ZERO), content_scale)
	_frame.add_theme_constant_override("margin_left", ceili(insets.x))
	_frame.add_theme_constant_override("margin_top", ceili(insets.y))
	_frame.add_theme_constant_override("margin_right", ceili(insets.z))
	_frame.add_theme_constant_override("margin_bottom", ceili(insets.w))

## The gaps between the screen's edges and its safe area, in layout units (physical pixels divided
## by `factor`), as (left, top, right, bottom). A safe area that is empty or outside the screen gives
## no inset.
static func safe_insets(safe: Rect2i, screen: Vector2i, factor: float) -> Vector4:
	if safe.size.x <= 0 or safe.size.y <= 0 or screen.x <= 0 or screen.y <= 0 or factor <= 0.0:
		return Vector4.ZERO
	return Vector4(
		maxf(0.0, safe.position.x) / factor,
		maxf(0.0, safe.position.y) / factor,
		maxf(0.0, screen.x - safe.end.x) / factor,
		maxf(0.0, screen.y - safe.end.y) / factor)

func _native_scale() -> float:
	if OS.get_name() == "iOS":
		return maxf(1.0, DisplayServer.screen_get_scale())
	return 1.0

func _native_safe_area() -> Dictionary:
	if not OS.has_feature("mobile"):
		return {}
	return {"safe": DisplayServer.get_display_safe_area(), "screen": DisplayServer.screen_get_size()}

func _on_tab_changed(index: int) -> void:
	switch_to(MODES[index])

## Keeps the tab bar on the requested mode without re-entering switch_to().
func _select_tab(mode_name: StringName) -> void:
	var index := MODES.find(mode_name)
	if tabs.current_tab != index:
		tabs.set_block_signals(true)
		tabs.current_tab = index
		tabs.set_block_signals(false)
