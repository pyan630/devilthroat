class_name BiomeComplete
extends CanvasLayer
## Warm-light end screen shown when the first biome is finished.

signal play_again_requested
signal quit_requested

const WARM_LIGHT := Color(1.0, 0.72, 0.42, 1.0)
const INPUT_DELAY := 1.0

var _fade: ColorRect
var _content: Control
var _title: Label
var _summary: Label
var _play_hint: Label
var _quit_hint: Label
var _fade_tween: Tween
var _elapsed := 0.0
var _ready_for_input := false

func _ready() -> void:
	layer = 3
	visible = false
	_fade = ColorRect.new()
	_fade.color = Color(WARM_LIGHT, 0.0)
	_fade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_fade)

	var root := Control.new()
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_content = root
	add_child(root)

	var center := CenterContainer.new()
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.add_child(center)

	var box := VBoxContainer.new()
	box.custom_minimum_size = Vector2(900.0, 0.0)
	box.add_theme_constant_override("separation", 14)
	center.add_child(box)

	_title = _label("You climbed out of the first biome!", 40,
		Color(0.16, 0.07, 0.02))
	box.add_child(_title)
	_summary = _label("", 24, Color(0.20, 0.10, 0.04))
	box.add_child(_summary)
	box.add_child(_spacer(10.0))
	_play_hint = _label("Left click / A / L1 — Play again", 22,
		Color(0.16, 0.07, 0.02))
	box.add_child(_play_hint)
	_quit_hint = _label("Right click / D / R1 — Quit", 22,
		Color(0.16, 0.07, 0.02))
	_quit_hint.visible = not OS.has_feature("web")
	box.add_child(_quit_hint)

func _label(text: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.add_theme_constant_override("outline_size", 0)
	return label

func _spacer(height: float) -> Control:
	var spacer := Control.new()
	spacer.custom_minimum_size = Vector2(0.0, height)
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return spacer

func _process(delta: float) -> void:
	if not visible or _ready_for_input:
		return
	_elapsed += delta
	if _elapsed >= INPUT_DELAY:
		_ready_for_input = true
		_play_hint.modulate.a = 1.0
		_quit_hint.modulate.a = 1.0

func show_summary(summary: String) -> void:
	_summary.text = summary
	_play_hint.modulate.a = 0.35
	_quit_hint.modulate.a = 0.35
	_elapsed = 0.0
	_ready_for_input = false
	visible = true
	_fade.color.a = 0.0
	_content.modulate.a = 0.0
	if _fade_tween and _fade_tween.is_valid():
		_fade_tween.kill()
	_fade_tween = create_tween()
	_fade_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_fade_tween.tween_property(_fade, "color:a", WARM_LIGHT.a, 1.2)
	_fade_tween.parallel().tween_property(_content, "modulate:a", 1.0, 1.2)

func hide_summary() -> void:
	if _fade_tween and _fade_tween.is_valid():
		_fade_tween.kill()
	_fade_tween = null
	visible = false
	_ready_for_input = false
	_elapsed = 0.0
	_content.modulate.a = 1.0

func is_ready_for_input() -> bool:
	return _ready_for_input

func get_title_text() -> String:
	return _title.text if _title else ""

func get_summary_text() -> String:
	return _summary.text if _summary else ""

func get_play_hint_text() -> String:
	return _play_hint.text if _play_hint else ""

func get_quit_hint_text() -> String:
	return _quit_hint.text if _quit_hint else ""

func get_quit_visible() -> bool:
	return _quit_hint.visible if _quit_hint else false
