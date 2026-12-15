extends Label
## Step counter: the current step number, top right of the screen.
## When a climb reaches your best step, the number bounces once and turns
## yellow for the rest of that climb. Display only: never changes step rules.

## Stepping node, read for the current step.
@export var stepping_path: NodePath
## Progress store: the best step, saved between sessions.
@export var progress_path: NodePath
@export var refs_path: NodePath
## Colour once the climb has reached the best step.
@export var record_color := Color(1.0, 0.84, 0.25, 1.0)
@export var bounce_scale := 1.45
@export_range(0.05, 2.0, 0.01) var bounce_time := 0.4

var _stepping: Node
var _progress: Node
var _refs: GameRefs
var _shown := -1
## The best step at the start of this climb: the number to reach.
var _target := 0
var _reached := false
var _normal_color := Color(0.9, 0.89, 0.85, 1)
var _tween: Tween

func _ready() -> void:
	_stepping = get_node_or_null(stepping_path)
	_progress = get_node_or_null(progress_path)
	_refs = get_node_or_null(refs_path) as GameRefs
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	if has_theme_color_override("font_color"):
		_normal_color = get_theme_color("font_color")
	if _refs and _refs.events:
		_refs.events.step_taken.connect(_on_step_taken)
		_refs.events.restarted.connect(_on_restarted)
		_refs.events.caught.connect(_save)
	resized.connect(_update_pivot)
	_update_pivot()
	_begin_climb()
	_refresh()

func _process(_delta: float) -> void:
	_refresh()

## Current step shown (0 at the bottom).
func get_step() -> int:
	if _stepping and _stepping.has_method("get_step_count"):
		return int(_stepping.call("get_step_count"))
	return 0

## The best step this climb is chasing (0 = no best yet).
func get_target() -> int:
	return _target

## True once this climb has reached the best step (the number is yellow).
func is_record() -> bool:
	return _reached

func _refresh() -> void:
	var step := get_step()
	if step != _shown:
		_shown = step
		text = str(step)

func _begin_climb() -> void:
	_target = int(_progress.call("get_best_step")) if _progress else 0
	_reached = false
	if _tween and _tween.is_valid():
		_tween.kill()
	scale = Vector2.ONE
	add_theme_color_override("font_color", _normal_color)

func _on_restarted(from_checkpoint: bool, _step: int) -> void:
	_save()
	# A fresh climb from the bottom is a real climb again after a teleport.
	if not from_checkpoint and _progress:
		_progress.call("clear_debug_climb")
	_begin_climb()

func _on_step_taken(step_count: int) -> void:
	if _progress:
		_progress.call("report_step", step_count)
	if _reached or _target <= 0 or step_count < _target:
		return
	if _progress and bool(_progress.call("is_debug_climb")):
		return
	_reached = true
	_bounce()

func _bounce() -> void:
	if _tween and _tween.is_valid():
		_tween.kill()
	_tween = create_tween()
	_tween.tween_property(self, "scale", Vector2.ONE * bounce_scale,
		bounce_time * 0.35).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	_tween.parallel().tween_method(_set_color, _normal_color, record_color,
		bounce_time * 0.35)
	_tween.tween_property(self, "scale", Vector2.ONE, bounce_time * 0.65) \
		.set_trans(Tween.TRANS_BOUNCE).set_ease(Tween.EASE_OUT)

func _set_color(color: Color) -> void:
	add_theme_color_override("font_color", color)

func _update_pivot() -> void:
	# Grow from the number's right edge, where the digits sit.
	pivot_offset = Vector2(size.x, size.y * 0.5)

func _save() -> void:
	if _progress:
		_progress.call("save_progress")
