extends Label
## Step counter: just the current step number, top right of the screen.
## Display only: never changes step rules.

## Stepping node, read for the current step.
@export var stepping_path: NodePath

var _stepping: Node
var _shown := -1

func _ready() -> void:
	_stepping = get_node_or_null(stepping_path)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_refresh()

func _process(_delta: float) -> void:
	_refresh()

## Current step shown (0 at the bottom).
func get_step() -> int:
	if _stepping and _stepping.has_method("get_step_count"):
		return int(_stepping.call("get_step_count"))
	return 0

func _refresh() -> void:
	var step := get_step()
	if step != _shown:
		_shown = step
		text = str(step)
