extends Control
## Keep-or-take choice for a trinket found while one is already carried.
## Looks and behaves like the shrine choice: the choices unlock after
## `lock_time` seconds (and once both step buttons are released), then the
## left foot keeps the carried trinket and the right foot takes the new one.

signal chosen(take_new: bool)

## Same unlock time as the shrine choice.
@export var lock_time := 1.5
## How long the KEPT / TOOK line stays before the choice closes.
@export var confirmation_time := 1.1

var _active := false
var _locked := false
var _done := false
var _lock_left := 0.0
var _confirm_left := 0.0
var _take := false
var _title: Label
var _left_name: Label
var _left_desc: Label
var _right_name: Label
var _right_desc: Label
var _confirmation: Label
var _choices_root: Control

func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_preset(Control.PRESET_FULL_RECT)
	_build()

func is_active() -> bool:
	return _active

func is_locked() -> bool:
	return _locked

func get_title_text() -> String:
	return _title.text if _title else ""

func get_confirmation_text() -> String:
	return _confirmation.text if _confirmation and _confirmation.visible else ""

## Show the choice. `keep_*` = the carried trinket, `take_*` = the new one.
func open(keep_name: String, keep_text: String, take_name: String,
		take_text: String) -> void:
	_active = true
	_locked = true
	_done = false
	_lock_left = lock_time
	_left_name.text = "Keep %s" % keep_name
	_left_desc.text = keep_text
	_right_name.text = "Take %s" % take_name
	_right_desc.text = take_text
	_choices_root.visible = true
	_confirmation.visible = false
	_set_brightness(false)
	_set_countdown(str(ceili(lock_time)))
	visible = true

## 0 = keep the carried trinket, 1 = take the new one.
func choose(side: int) -> void:
	if not _active or _locked or _done or side < 0 or side > 1:
		return
	_done = true
	_take = side == 1
	_choices_root.visible = false
	_confirmation.visible = true
	var name_label := _right_name if _take else _left_name
	_confirmation.text = ("TOOK: " if _take else "KEPT: ") \
		+ name_label.text.trim_prefix("Take ").trim_prefix("Keep ")
	_confirm_left = confirmation_time

## Close without a choice (caught, restart): the carried trinket stays.
func cancel() -> void:
	_active = false
	_locked = false
	_done = false
	visible = false

func _process(delta: float) -> void:
	if not _active:
		return
	if _done:
		_confirm_left -= delta
		if _confirm_left <= 0.0:
			_active = false
			visible = false
			chosen.emit(_take)
		return
	if not _locked:
		return
	_lock_left = maxf(0.0, _lock_left - delta)
	var holding := Input.is_action_pressed("step_left") \
		or Input.is_action_pressed("step_right")
	if _lock_left > 0.0:
		_set_countdown(str(ceili(_lock_left)))
	elif holding:
		_set_countdown("RELEASE BOTH")
	else:
		_locked = false
		_title.text = "TRINKET - CHOOSE ONE"
		_set_brightness(true)

func _set_countdown(text: String) -> void:
	_title.text = "TRINKET - UNLOCKING IN %s" % text if text.is_valid_int() \
		else "TRINKET - %s" % text

func _set_brightness(active: bool) -> void:
	var modulation := Color(1, 1, 1, 1) if active else Color(0.4, 0.4, 0.4, 0.55)
	for label in [_left_name, _left_desc, _right_name, _right_desc]:
		label.modulate = modulation

# --- Layout (matches the shrine panel) --------------------------------------

func _build() -> void:
	var panel := ColorRect.new()
	panel.name = "Panel"
	panel.color = Color(0.02, 0.02, 0.035, 0.94)
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.anchor_left = 0.5
	panel.anchor_right = 0.5
	panel.anchor_top = 0.55
	panel.anchor_bottom = 0.93
	panel.offset_left = -480.0
	panel.offset_right = 480.0
	add_child(panel)
	_choices_root = Control.new()
	_choices_root.name = "Choices"
	_choices_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_choices_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	panel.add_child(_choices_root)
	_title = _label(_choices_root, "Title", 22, Color(1, 0.82, 0.55),
		Rect2(0, 0, 1, 0.16))
	for side in 2:
		var x0 := 0.5 * side
		var hint := _label(_choices_root, "Hint%d" % side, 15,
			Color(0.9, 0.65, 0.4), Rect2(x0, 0.18, 0.5, 0.12))
		hint.text = "LEFT CLICK / A / L1" if side == 0 else "RIGHT CLICK / D / R1"
		var name_label := _label(_choices_root, "Name%d" % side, 26,
			Color(1, 1, 1), Rect2(x0, 0.3, 0.5, 0.14))
		var desc := _label(_choices_root, "Desc%d" % side, 14,
			Color(0.82, 0.82, 0.8), Rect2(x0, 0.45, 0.5, 0.41))
		desc.offset_left = 24.0
		desc.offset_right = -12.0
		desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		if side == 0:
			_left_name = name_label
			_left_desc = desc
		else:
			_right_name = name_label
			_right_desc = desc
	_confirmation = _label(panel, "Confirmation", 22, Color(1, 0.86, 0.6),
		Rect2(0, 0, 1, 1))
	_confirmation.visible = false

func _label(parent: Control, label_name: String, size: int, color: Color,
		anchors: Rect2) -> Label:
	var label := Label.new()
	label.name = label_name
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.anchor_left = anchors.position.x
	label.anchor_top = anchors.position.y
	label.anchor_right = anchors.position.x + anchors.size.x
	label.anchor_bottom = anchors.position.y + anchors.size.y
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_color_override("font_color", color)
	label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 1))
	label.add_theme_constant_override("outline_size", 4)
	label.add_theme_font_size_override("font_size", size)
	parent.add_child(label)
	return label
