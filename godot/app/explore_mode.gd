class_name ExploreMode
extends "res://app/app_mode.gd"
## The vendored GDBLE debugger, unmodified. Pass a manager to inject a test double; without one,
## the debugger creates its own controller and BluetoothManager.

const Controller = preload("res://debugger/controller.gd")
const ExplorerScene = preload("res://node_2d.tscn")

## The debugger's root node (res://node_2d.tscn).
var view: Control
var _injected_manager: Node

func _init(injected_manager: Node = null) -> void:
	_injected_manager = injected_manager

func _ready() -> void:
	view = ExplorerScene.instantiate()
	if _injected_manager != null:
		# configure() and the debugger's _ready() only parent the nodes they create, so this
		# mode parents the injected manager and its controller itself.
		add_child(_injected_manager)
		var controller = Controller.new()
		add_child(controller)
		controller.configure(_injected_manager, false, func(device): return device)
		view.controller = controller
	add_child(view)
	manager = view.controller.manager
