class_name StartScreen
extends CanvasLayer
## Launch title screen and in-game pause menu.

const START_DELAY := 0.5
const PAUSE_DELAY := 0.25
const DARK_START := Color(0.015, 0.018, 0.025, 0.92)
const DARK_PAUSE := Color(0.015, 0.018, 0.025, 0.72)

var _fade: ColorRect
var _content: Control
var _title: Label
var _primary: Label
var _secondary: Label
var _fade_tween: Tween
var _elapsed := 0.0
var _delay := START_DELAY
var _ready_for_input := false
var _selection_locked := false
var _mode := ""

func _ready() -> void:
	layer = 4
	visible = false
	_fade = ColorRect.new()
	_fade.color = DARK_START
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
	box.custom_minimum_size = Vector2(1000.0, 0.0)
	box.add_theme_constant_override("separation", 16)
	center.add_child(box)

	_title = _label("", 44, Color(0.95, 0.88, 0.76))
	box.add_child(_title)
	box.add_child(_spacer(24.0))
	_primary = _label("", 24, Color(0.92, 0.84, 0.70))
	box.add_child(_primary)
	_secondary = _label("", 24, Color(0.85, 0.78, 0.68))
	box.add_child(_secondary)

func _label(text: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	return label

func _spacer(height: float) -> Control:
	var spacer := Control.new()
	spacer.custom_minimum_size = Vector2(0.0, height)
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return spacer

func _process(delta: float) -> void:
	if not visible or _ready_for_input or _selection_locked:
		return
	_elapsed += delta
	if _elapsed < _delay:
		return
	# A button used to focus the window must be released before it can start.
	if Input.is_action_pressed("step_left") \
			or Input.is_action_pressed("step_right"):
		return
	_ready_for_input = true
	_primary.modulate.a = 1.0
	_secondary.modulate.a = 1.0

func show_start() -> void:
	_mode = "start"
	_title.text = "Climbing Through Devil's Throat"
	_primary.text = "Left click / A / L1 — Start"
	_secondary.text = "Right click / D / R1 — Quit"
	_secondary.visible = not OS.has_feature("web")
	_show(DARK_START, START_DELAY)

func show_pause() -> void:
	_mode = "pause"
	_title.text = "PAUSED"
	_primary.text = "Left click / A — Resume"
	_secondary.text = "Right click / D — Back to start screen"
	_secondary.visible = true
	_show(DARK_PAUSE, PAUSE_DELAY)

## Called as soon as the player commits to one menu action. The other hint is
## removed and the screen cannot become input-ready again during its fade.
func lock_selection(choice: String) -> void:
	_selection_locked = true
	_ready_for_input = false
	if choice == "primary":
		_secondary.visible = false
	elif choice == "secondary":
		_primary.visible = false

func is_selection_locked() -> bool:
	return _selection_locked

func _show(background: Color, delay: float) -> void:
	_fade.color = background
	_content.modulate.a = 1.0
	_primary.visible = true
	_secondary.visible = not OS.has_feature("web") if _mode == "start" else true
	_primary.modulate.a = 0.35
	_secondary.modulate.a = 0.35
	_elapsed = 0.0
	_delay = delay
	_ready_for_input = false
	_selection_locked = false
	visible = true
	if _fade_tween and _fade_tween.is_valid():
		_fade_tween.kill()
	_fade_tween = null

## Fade the title screen away, then hide it. The world stays frozen until the
## caller resumes it after this completes.
func fade_out(duration: float) -> void:
	_ready_for_input = false
	_selection_locked = true
	if _fade_tween and _fade_tween.is_valid():
		_fade_tween.kill()
	_fade_tween = create_tween()
	_fade_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_fade_tween.tween_property(_fade, "color:a", 0.0, duration)
	_fade_tween.parallel().tween_property(_content, "modulate:a", 0.0, duration)
	await _fade_tween.finished
	visible = false

func hide_menu() -> void:
	if _fade_tween and _fade_tween.is_valid():
		_fade_tween.kill()
	_fade_tween = null
	visible = false
	_ready_for_input = false
	_selection_locked = false
	_elapsed = 0.0
	_content.modulate.a = 1.0

func is_ready_for_input() -> bool:
	return _ready_for_input

func get_mode() -> String:
	return _mode

func get_title_text() -> String:
	return _title.text if _title else ""

func get_primary_text() -> String:
	return _primary.text if _primary else ""

func get_secondary_text() -> String:
	return _secondary.text if _secondary else ""

func get_quit_visible() -> bool:
	return _secondary.visible if _secondary else false
