class_name MeterBars
extends Control
## Player-facing stamina/darkness meters and the step counter (STEP row: the
## current step, with a bar for how far up the stairs you are). Drawing only:
## this node never changes stamina, darkness or step rules.

@export_group("Layout")
@export var bar_size := Vector2(240.0, 16.0)
## Bottom-right corner inset. The panel grows left/up from this point.
@export var panel_offset := Vector2(-20.0, -20.0)
@export var row_gap := 10.0
@export var label_width := 78.0
@export var value_width := 44.0
@export var font_size := 13
## Show the STEP row (step counter) under the two meters.
@export var show_step_row := true

@export_group("Colors")
@export var stamina_color := Color(0.96, 0.58, 0.22)
@export var stamina_low_color := Color(0.98, 0.28, 0.12)
@export var stamina_flash_color := Color(1.0, 0.94, 0.7)
@export var darkness_color := Color(0.18, 0.035, 0.24)
@export var darkness_glow_color := Color(0.5, 0.12, 0.7, 0.4)
@export var bar_background_color := Color(0.025, 0.02, 0.025, 0.85)
@export var panel_background_color := Color(0.02, 0.02, 0.03, 0.55)
@export var text_color := Color(0.9, 0.89, 0.85)
@export var step_color := Color(0.62, 0.55, 0.46)

@export_group("Animation")
@export var fill_smoothing := 9.0
@export var flash_time := 0.28
@export var pulse_threshold := 0.7
@export var pulse_speed := 5.0

@export_group("References")
@export_node_path("Node") var events_path: NodePath
@export var stamina_path: NodePath
@export var darkness_path: NodePath
## Stepping node, read for the step counter.
@export var stepping_path: NodePath

var _events: GameEvents
var _stamina: Stamina
var _darkness: Darkness
var _stepping: Node
var _step := 0
var _stamina_target := 0.0
var _stamina_display := 0.0
var _darkness_target := 0.0
var _darkness_display := 0.0
var _stamina_flash := 0.0
var _pulse_time := 0.0
var _was_stamina_positive := true
var _initialized := false

func _ready() -> void:
	anchor_left = 1.0
	anchor_top = 1.0
	anchor_right = 1.0
	anchor_bottom = 1.0
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_events = get_node_or_null(events_path) as GameEvents
	_stamina = get_node_or_null(stamina_path) as Stamina
	_darkness = get_node_or_null(darkness_path) as Darkness
	_stepping = get_node_or_null(stepping_path)
	if _events:
		_events.big_step_unaffordable.connect(_on_big_step_unaffordable)
	_stamina_target = _read_stamina()
	_darkness_target = _read_darkness()
	_stamina_display = _stamina_target
	_darkness_display = _darkness_target
	_was_stamina_positive = _stamina_target > 0.001
	_initialized = true
	visible = Features.hud_meters
	_apply_layout()

func _apply_layout() -> void:
	var pad := 10.0
	var width := pad * 2.0 + label_width + bar_size.x + value_width
	var rows := 3.0 if show_step_row else 2.0
	var height := pad * 2.0 + bar_size.y * rows + row_gap * (rows - 1.0)
	custom_minimum_size = Vector2(width, height)
	offset_left = panel_offset.x - width
	offset_top = panel_offset.y - height
	offset_right = panel_offset.x
	offset_bottom = panel_offset.y
	queue_redraw()

func _process(delta: float) -> void:
	if not _initialized:
		return
	if visible != Features.hud_meters:
		visible = Features.hud_meters
	if not Features.hud_meters:
		return
	_stamina_target = _read_stamina()
	_darkness_target = _read_darkness()
	_step = get_step()
	var blend := 1.0 - exp(-maxf(0.1, fill_smoothing) * delta)
	_stamina_display = lerpf(_stamina_display, _stamina_target, blend)
	_darkness_display = lerpf(_darkness_display, _darkness_target, blend)
	if _stamina_target <= 0.001 and _was_stamina_positive:
		_stamina_flash = flash_time
	_was_stamina_positive = _stamina_target > 0.001
	_stamina_flash = maxf(0.0, _stamina_flash - delta)
	_pulse_time += delta
	queue_redraw()

## Current step for the counter (0 at the bottom).
func get_step() -> int:
	if _stepping and _stepping.has_method("get_step_count"):
		return int(_stepping.call("get_step_count"))
	return 0

func _read_stamina() -> float:
	if _stamina == null:
		return 0.0
	var maximum := _stamina.get_effective_max_stamina()
	if maximum <= 0.0:
		return 0.0
	return clampf(_stamina.get_stamina_value() / maximum, 0.0, 1.0)

func _read_darkness() -> float:
	if _darkness == null:
		return 0.0
	var threshold := _darkness.catch_threshold
	if threshold <= 0.0:
		return 0.0
	return clampf(_darkness.get_darkness_level() / threshold, 0.0, 1.0)

func _on_big_step_unaffordable() -> void:
	_stamina_flash = flash_time

func _draw() -> void:
	var pad := 10.0
	var bar_x := pad + label_width
	var y := pad
	draw_rect(Rect2(Vector2.ZERO, size), panel_background_color)
	_draw_row(bar_x, y, _stamina_display, true)
	_draw_row(bar_x, y + bar_size.y + row_gap, _darkness_display, false)
	var font := ThemeDB.fallback_font
	var baseline := y + bar_size.y - 3.0
	draw_string(font, Vector2(pad, baseline), "STAMINA",
		HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size, text_color)
	draw_string(font, Vector2(bar_x + bar_size.x + 8.0, baseline),
		"%d%%" % roundi(_stamina_display * 100.0),
		HORIZONTAL_ALIGNMENT_RIGHT, value_width, font_size, text_color)
	var second_baseline := y + bar_size.y + row_gap + bar_size.y - 3.0
	draw_string(font, Vector2(pad, second_baseline), "DARKNESS",
		HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size, text_color)
	draw_string(font, Vector2(bar_x + bar_size.x + 8.0, second_baseline),
		"%d%%" % roundi(_darkness_display * 100.0),
		HORIZONTAL_ALIGNMENT_RIGHT, value_width, font_size, text_color)
	if show_step_row:
		var row_y := y + (bar_size.y + row_gap) * 2.0
		var bar := Rect2(bar_x, row_y, bar_size.x, bar_size.y)
		draw_rect(bar, bar_background_color)
		var progress := clampf(float(_step) / maxf(1.0, float(Stairs.STEP_COUNT)),
			0.0, 1.0)
		if progress > 0.0:
			draw_rect(Rect2(bar.position, Vector2(bar.size.x * progress,
				bar.size.y)), step_color)
		draw_rect(bar, Color(0.6, 0.55, 0.5, 0.3), false, 1.0)
		var third_baseline := row_y + bar_size.y - 3.0
		draw_string(font, Vector2(pad, third_baseline), "STEP",
			HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size, text_color)
		draw_string(font, Vector2(bar_x + bar_size.x + 8.0, third_baseline),
			str(_step), HORIZONTAL_ALIGNMENT_RIGHT, value_width, font_size,
			text_color)

func _draw_row(x: float, y: float, ratio: float, is_stamina: bool) -> void:
	var bar := Rect2(x, y, bar_size.x, bar_size.y)
	if not is_stamina:
		var glow_alpha := 0.14
		if ratio > pulse_threshold:
			glow_alpha += 0.08 + 0.08 * sin(_pulse_time * pulse_speed)
		var glow_color := darkness_glow_color
		glow_color.a = clampf(glow_alpha, 0.0, 0.5)
		draw_rect(Rect2(bar.position - Vector2(3.0, 3.0),
			bar.size + Vector2(6.0, 6.0)), glow_color)
	draw_rect(bar, bar_background_color)
	var width := bar.size.x * clampf(ratio, 0.0, 1.0)
	if width > 0.0:
		var fill := stamina_color
		if is_stamina and ratio < 0.22:
			fill = stamina_low_color
		if not is_stamina:
			fill = darkness_color
		draw_rect(Rect2(bar.position, Vector2(width, bar.size.y)), fill)
		if not is_stamina:
			draw_rect(Rect2(bar.position, Vector2(width, 2.0)),
				darkness_color.lightened(0.18))
	if is_stamina and _stamina_flash > 0.0:
		var flash := stamina_flash_color
		flash.a = 0.75 * (_stamina_flash / maxf(0.01, flash_time))
		draw_rect(bar, flash)
	draw_rect(bar, Color(0.6, 0.55, 0.5, 0.3), false, 1.0)
