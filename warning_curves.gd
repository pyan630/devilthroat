class_name WarningCurves
extends Control
## Edge arcs. After a hit, the arc on the side the hit came from flashes
## (flash(), called by HitFeedback). Obstacles can still report incoming
## warnings, but those are only shown when show_incoming_warnings is on
## (off by default: the warning beeps still play).

const TOP_TEXTURE := preload("res://ui/warning_top.png")
const LEFT_TEXTURE := preload("res://ui/warning_left.png")
const RIGHT_TEXTURE := preload("res://ui/warning_right.png")

@export_group("Warning curves")
@export_range(0.0, 1.0, 0.01) var min_opacity := 0.45
@export_range(0.0, 1.0, 0.01) var max_opacity := 1.0
@export var pulse_speed_min := 2.5
@export var pulse_speed_max := 8.0
## Pixels inward from the screen edge.
@export var edge_offset := 0.0
@export var fade_in_time := 0.12
@export var fade_out_time := 0.5
## Source image proportions used for resolution scaling.
@export var reference_size := Vector2(700.0, 500.0)
## Show the arcs before a hit, as a warning of incoming danger. Off: arcs only
## flash after a hit, pointing to where it came from.
@export var show_incoming_warnings := false
## Opacity of the after-hit flash at its start (it fades over its time).
@export_range(0.0, 1.0, 0.01) var flash_opacity := 1.0

var _top_curve: TextureRect
var _left_curve: TextureRect
var _right_curve: TextureRect
var _active := {"top": false, "left": false, "right": false}
var _urgency := {"top": 0.0, "left": 0.0, "right": 0.0}
var _envelope := {"top": 0.0, "left": 0.0, "right": 0.0}
var _owners := {"top": 0, "left": 0, "right": 0}
var _flash_left := {"top": 0.0, "left": 0.0, "right": 0.0}
var _flash_time := {"top": 1.0, "left": 1.0, "right": 1.0}
var _time := 0.0

func _ready() -> void:
	anchor_left = 0.0
	anchor_top = 0.0
	anchor_right = 1.0
	anchor_bottom = 1.0
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_top_curve = _make_curve(TOP_TEXTURE)
	_left_curve = _make_curve(LEFT_TEXTURE)
	_right_curve = _make_curve(RIGHT_TEXTURE)
	get_viewport().size_changed.connect(_layout)
	_layout()

func _make_curve(texture: Texture2D) -> TextureRect:
	var rect := TextureRect.new()
	rect.texture = texture
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_SCALE
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.visible = false
	add_child(rect)
	return rect

func _layout() -> void:
	var viewport_size := get_viewport_rect().size
	var factor := minf(viewport_size.x / maxf(1.0, reference_size.x),
		viewport_size.y / maxf(1.0, reference_size.y))
	var top_size := TOP_TEXTURE.get_size() * factor
	var left_size := LEFT_TEXTURE.get_size() * factor
	var right_size := RIGHT_TEXTURE.get_size() * factor
	_top_curve.size = top_size
	_top_curve.position = Vector2(
		(viewport_size.x - top_size.x) * 0.5, edge_offset)
	_left_curve.size = left_size
	_left_curve.position = Vector2(edge_offset,
		(viewport_size.y - left_size.y) * 0.5)
	_right_curve.size = right_size
	_right_curve.position = Vector2(
		viewport_size.x - right_size.x - edge_offset,
		(viewport_size.y - right_size.y) * 0.5)

## Flash the arc on one side ("top", "left" or "right") for `seconds`, then
## fade it out. Used after a hit to show where it came from.
func flash(side: String, seconds: float) -> void:
	if not _flash_left.has(side):
		return
	_flash_left[side] = maxf(0.05, seconds)
	_flash_time[side] = maxf(0.05, seconds)

func is_flashing(side: String) -> bool:
	return float(_flash_left.get(side, 0.0)) > 0.0

func set_top_warning(active: bool, urgency: float = 0.0,
		owner_id: int = 0) -> void:
	if active and not show_incoming_warnings:
		return
	if active:
		_active["top"] = true
		_urgency["top"] = clampf(urgency, 0.0, 1.0)
		_owners["top"] = owner_id
	elif owner_id == 0 or int(_owners["top"]) == owner_id:
		_active["top"] = false
		_owners["top"] = 0

func set_side_warning(side: String, active: bool, urgency: float = 0.0,
		owner_id: int = 0) -> void:
	if not _active.has(side):
		return
	if active and not show_incoming_warnings:
		return
	if active:
		_active[side] = true
		_urgency[side] = clampf(urgency, 0.0, 1.0)
		_owners[side] = owner_id
	elif owner_id == 0 or int(_owners[side]) == owner_id:
		_active[side] = false
		_owners[side] = 0

func _process(delta: float) -> void:
	_time += delta
	_update_curve("top", _top_curve, delta)
	_update_curve("left", _left_curve, delta)
	_update_curve("right", _right_curve, delta)

func _update_curve(key: String, rect: TextureRect, delta: float) -> void:
	var active: bool = _active[key]
	if active:
		_envelope[key] = minf(1.0,
			float(_envelope[key]) + delta / maxf(0.01, fade_in_time))
	else:
		_envelope[key] = maxf(0.0,
			float(_envelope[key]) - delta / maxf(0.01, fade_out_time))
	var envelope := float(_envelope[key])
	var flash_left := float(_flash_left[key])
	if flash_left > 0.0:
		_flash_left[key] = maxf(0.0, flash_left - delta)
	# After-hit flash: full at first, fading out over its time, with a fast
	# pulse. It wins over any (optional) incoming warning on the same side.
	var flash_alpha := 0.0
	if flash_left > 0.0:
		var t := flash_left / maxf(0.01, float(_flash_time[key]))
		var pulse := 0.5 + 0.5 * sin(_time * pulse_speed_max)
		flash_alpha = flash_opacity * smoothstep(0.0, 0.6, t) \
			* (0.75 + 0.25 * pulse)
	rect.visible = envelope > 0.001 or flash_alpha > 0.001
	if not rect.visible:
		return
	if flash_alpha > 0.001 and envelope <= 0.001:
		rect.modulate = Color(1.0, 1.0, 1.0, flash_alpha)
		return
	var urgency := float(_urgency[key])
	var speed := lerpf(pulse_speed_min, pulse_speed_max, urgency)
	var pulse := 0.5 + 0.5 * sin(_time * maxf(0.01, speed))
	var base := lerpf(min_opacity, max_opacity, urgency)
	rect.modulate = Color(1.0, 1.0, 1.0, maxf(flash_alpha,
		base * envelope * (0.72 + 0.28 * pulse)))
