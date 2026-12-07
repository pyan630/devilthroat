class_name TrinketUI
extends Control
## Diamond trinket slots above the stamina panel. Drawing only; every slot
## reads its trinket and crack state from TrinketManager. The panel is built as
## a row so more biome slots can be added later.

const DIAMOND_SIZE := 54.0
const SLOT_GAP := 10.0
const RIGHT_INSET := 20.0
const BOTTOM_INSET := 96.0
const PULSE_REDRAW_INTERVAL := 0.08
const ITEM_SIZE := 44.0
const ITEM_GAP := 8.0

@export_node_path("Node") var trinkets_path: NodePath
@export_node_path("Node") var effect_label_path: NodePath
@export_node_path("Node") var upgrades_path: NodePath

@export_group("Visibility")
## Short fade-in when the trinket diamond or the item boxes first appear.
@export var fade_in_time := 0.25

var _manager: TrinketManager
var _effect_label: Label
var _upgrades: Upgrades
var _item_flash: Array[float] = [0.0, 0.0, 0.0]
var _flash_time := 0.0
var _shake_time := 0.0
var _shatter_time := 0.0
var _animated_slot := -1
var _pulse := 0.0
var _pulse_accum := 0.0
var _needs_redraw := true
var _trinket_visible := false
var _items_visible := false
var _fade_tween: Tween
var _effect_tween: Tween
## Probe/debug counter: queue_redraw is only called when something changed.
var redraw_count := 0

func _ready() -> void:
	anchor_left = 1.0
	anchor_top = 1.0
	anchor_right = 1.0
	anchor_bottom = 1.0
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_manager = get_node_or_null(trinkets_path) as TrinketManager
	_effect_label = get_node_or_null(effect_label_path) as Label
	_upgrades = get_node_or_null(upgrades_path) as Upgrades
	if _manager:
		_manager.slots_changed.connect(_on_slots_changed)
		_manager.state_changed.connect(_on_state_changed)
	if _upgrades:
		_upgrades.items_changed.connect(_on_items_changed)
		_upgrades.item_replaced.connect(_on_item_replaced)
	visible = false
	modulate.a = 0.0
	if _effect_label:
		_effect_label.visible = false
	_apply_layout()
	_refresh_visibility()
	_needs_redraw = true

func _apply_layout() -> void:
	var slots := 1
	if _manager:
		slots = maxi(1, _manager.get_slot_count())
	var item_slots := 3
	if _upgrades:
		item_slots = maxi(0, _upgrades.max_item_slots)
	var diamond_width := slots * DIAMOND_SIZE + (slots - 1) * SLOT_GAP
	var item_width := item_slots * ITEM_SIZE + maxi(0, item_slots - 1) * ITEM_GAP
	var width := diamond_width + SLOT_GAP + item_width
	var height := maxf(DIAMOND_SIZE + 12.0, ITEM_SIZE + 26.0)
	custom_minimum_size = Vector2(width, height)
	offset_left = -RIGHT_INSET - width
	offset_right = -RIGHT_INSET
	offset_top = -BOTTOM_INSET - height
	offset_bottom = -BOTTOM_INSET

func _process(delta: float) -> void:
	_refresh_visibility()
	for i in _item_flash.size():
		if _item_flash[i] > 0.0:
			_item_flash[i] = maxf(0.0, _item_flash[i] - delta)
			_needs_redraw = true
	var animating := _flash_time > 0.0 or _shake_time > 0.0 \
		or _shatter_time > 0.0
	if animating:
		_flash_time = maxf(0.0, _flash_time - delta)
		_shake_time = maxf(0.0, _shake_time - delta)
		_shatter_time = maxf(0.0, _shatter_time - delta)
		_needs_redraw = true

	if _pulse_is_active():
		_pulse_accum += delta
		if _pulse_accum >= PULSE_REDRAW_INTERVAL:
			_pulse += _pulse_accum
			_pulse_accum = 0.0
			_needs_redraw = true
	else:
		_pulse_accum = 0.0

	if _needs_redraw:
		_needs_redraw = false
		redraw_count += 1
		queue_redraw()

func _pulse_is_active() -> bool:
	if _manager == null or not _manager.has_trinket():
		return false
	var state := _manager.get_active_state()
	return state == TrinketManager.State.INTACT \
		or state == TrinketManager.State.VERY_CRACKED

func _on_slots_changed() -> void:
	_apply_layout()
	_refresh_visibility()
	_update_effect_label()
	_needs_redraw = true

func _on_state_changed(slot: int, old_state: int, new_state: int) -> void:
	_animated_slot = slot
	if new_state == TrinketManager.State.BROKEN:
		_shatter_time = 0.65
		_shake_time = 0.45
	else:
		_shake_time = 0.28
		_flash_time = 0.32
	_update_effect_label()
	_needs_redraw = true

func _refresh_visibility() -> void:
	var show_trinket := _manager != null and _manager.has_trinket()
	var show_items := false
	if _upgrades:
		for slot in _upgrades.get_item_slots():
			if slot.get("item") != null:
				show_items = true
				break
	if show_trinket == _trinket_visible and show_items == _items_visible:
		return
	var appeared := (show_trinket and not _trinket_visible) \
		or (show_items and not _items_visible)
	_trinket_visible = show_trinket
	_items_visible = show_items
	var any_visible := _trinket_visible or _items_visible
	if not any_visible:
		if _fade_tween and _fade_tween.is_valid():
			_fade_tween.kill()
		visible = false
		modulate.a = 0.0
		if _effect_label:
			_effect_label.visible = false
		_needs_redraw = true
		return
	visible = true
	_update_effect_label()
	if appeared:
		_fade_in()
	_needs_redraw = true

func _fade_in() -> void:
	if _fade_tween and _fade_tween.is_valid():
		_fade_tween.kill()
	modulate.a = 0.0
	_fade_tween = create_tween()
	_fade_tween.tween_property(self, "modulate:a", 1.0,
		maxf(0.01, fade_in_time))
	if _effect_label and _effect_label.visible:
		if _effect_tween and _effect_tween.is_valid():
			_effect_tween.kill()
		_effect_label.modulate.a = 0.0
		_effect_tween = create_tween()
		_effect_tween.tween_property(_effect_label, "modulate:a", 1.0,
			maxf(0.01, fade_in_time))

func is_trinket_visible() -> bool:
	return _trinket_visible

func is_item_slots_visible() -> bool:
	return _items_visible

func _update_effect_label() -> void:
	if _effect_label == null:
		return
	if _manager == null or not _manager.has_trinket():
		_effect_label.text = ""
		_effect_label.visible = false
		return
	_effect_label.visible = _trinket_visible
	var trinket := _manager.get_active_trinket()
	var state := _manager.get_active_state()
	_effect_label.text = trinket.get_effect_text(state)
	_effect_label.modulate = _effect_color(state)

func _effect_color(state: int) -> Color:
	match state:
		TrinketManager.State.INTACT:
			return Color(0.7, 0.9, 1.0, 0.9)
		TrinketManager.State.SLIGHTLY_CRACKED:
			return Color(0.72, 0.82, 0.86, 0.85)
		TrinketManager.State.CRACKED:
			return Color(0.68, 0.68, 0.66, 0.8)
		TrinketManager.State.VERY_CRACKED:
			return Color(0.82, 0.46, 1.0, 0.9)
		_:
			return Color(1.0, 0.34, 0.28, 0.9)

func _on_items_changed() -> void:
	_apply_layout()
	_refresh_visibility()
	_needs_redraw = true

func _on_item_replaced(slot_index: int, _lost: ItemData, _gained: ItemData) -> void:
	while _item_flash.size() <= slot_index:
		_item_flash.append(0.0)
	_item_flash[slot_index] = 0.8
	_on_items_changed()

func get_item_slot_count() -> int:
	return maxi(0, _upgrades.max_item_slots) if _upgrades else 3

func _draw() -> void:
	if _items_visible:
		_draw_item_slots()
	if not _trinket_visible:
		return
	var slots := 1
	if _manager:
		slots = maxi(1, _manager.get_slot_count())
	var step := DIAMOND_SIZE + SLOT_GAP
	for i in slots:
		var center := Vector2(
			size.x - DIAMOND_SIZE * 0.5 - i * step,
			DIAMOND_SIZE * 0.5 + 6.0)
		var trinket: TrinketData = _manager.get_trinket(i) if _manager else null
		var state := _manager.get_state(i) if _manager else TrinketManager.State.INTACT
		if trinket == null:
			_draw_empty(center)
		else:
			_draw_slot(i, center, trinket, state)

func _draw_item_slots() -> void:
	if _upgrades == null:
		return
	var slots: Array[Dictionary] = _upgrades.get_item_slots()
	var center_y := DIAMOND_SIZE * 0.5 + 6.0
	var font := ThemeDB.fallback_font
	for i in slots.size():
		var center := Vector2(
			ITEM_SIZE * 0.5 + i * (ITEM_SIZE + ITEM_GAP), center_y)
		var rect := Rect2(center - Vector2.ONE * ITEM_SIZE * 0.5,
			Vector2.ONE * ITEM_SIZE)
		var slot: Dictionary = slots[i]
		var item := slot.get("item") as ItemData
		if item == null:
			draw_rect(rect, Color(0.62, 0.6, 0.55, 0.12), true)
			draw_rect(rect, Color(0.62, 0.6, 0.55, 0.28), false, 1.5)
			continue
		draw_rect(rect, Color(0.46, 0.35, 0.2, 0.82), true)
		draw_rect(rect, Color(0.9, 0.72, 0.4, 0.65), false, 1.5)
		if i < _item_flash.size() and _item_flash[i] > 0.0:
			var alpha := clampf(_item_flash[i] / 0.8, 0.0, 1.0) * 0.7
			draw_rect(rect, Color(1.0, 0.92, 0.7, alpha), true)
		var count := int(slot.get("count", 1))
		var caption := item.display_name
		if count > 1:
			caption += " x%d" % count
		draw_string(font, Vector2(rect.position.x,
			rect.position.y + ITEM_SIZE + 11.0), caption,
			HORIZONTAL_ALIGNMENT_CENTER, ITEM_SIZE, 9,
			Color(0.95, 0.88, 0.72, 0.85))

func _draw_empty(center: Vector2) -> void:
	var points := _diamond(center, DIAMOND_SIZE * 0.43)
	var outline := Color(0.62, 0.6, 0.55, 0.28)
	draw_polyline(_closed(points), outline, 1.5, true)
	draw_circle(center, 2.0, Color(0.7, 0.68, 0.6, 0.16))

func _draw_slot(slot: int, center: Vector2, trinket: TrinketData,
		state: int) -> void:
	var offset := Vector2.ZERO
	if slot == _animated_slot and _shake_time > 0.0:
		offset.x = sin(_shake_time * 95.0) * 4.5 * (_shake_time / 0.28)
	center += offset

	var broken := state == TrinketManager.State.BROKEN
	var shatter := 0.0
	if broken and slot == _animated_slot and _shatter_time > 0.0:
		shatter = 1.0 - (_shatter_time / 0.65)
	var base := _state_color(state)
	var glow := base
	glow.a = 0.16 if state == TrinketManager.State.INTACT else 0.1
	if state == TrinketManager.State.VERY_CRACKED:
		glow = Color(0.55, 0.2, 0.85, 0.16 + 0.06 * sin(_pulse * 6.0))
	if broken:
		glow = Color(0.35, 0.1, 0.45, 0.05)
	draw_colored_polygon(_diamond(center, DIAMOND_SIZE * 0.62), glow)

	var points := _diamond(center, DIAMOND_SIZE * 0.42)
	if broken:
		_draw_broken(center, base, shatter)
		return

	draw_colored_polygon(points, base)
	var edge := base.lightened(0.32)
	draw_polyline(_closed(points), edge, 1.6, true)

	if state == TrinketManager.State.VERY_CRACKED:
		_draw_smoke(center, base)
		_draw_cracks(center, 5, Color(0.42, 0.12, 0.58, 0.9))
	elif state == TrinketManager.State.CRACKED:
		_draw_cracks(center, 3, Color(0.1, 0.075, 0.09, 0.95))
	elif state == TrinketManager.State.SLIGHTLY_CRACKED:
		_draw_cracks(center, 1, Color(0.12, 0.1, 0.11, 0.85))

	if state == TrinketManager.State.INTACT:
		var sparkle := center + Vector2(-7.0, -9.0)
		draw_circle(sparkle, 2.0 + sin(_pulse * 3.0) * 0.4,
			Color(1.0, 0.95, 0.75, 0.75))
		draw_circle(sparkle, 4.5, Color(1.0, 0.88, 0.55, 0.1))

	if slot == _animated_slot and _flash_time > 0.0:
		var flash := Color(1.0, 0.92, 0.75, 0.7 * (_flash_time / 0.32))
		draw_colored_polygon(points, flash)
		draw_polyline(_closed(_diamond(center, DIAMOND_SIZE * 0.55)),
			Color(1.0, 0.8, 0.5, 0.45 * (_flash_time / 0.32)), 2.0, true)

func _draw_cracks(center: Vector2, count: int, color: Color) -> void:
	var start := center + Vector2(-10.0, -12.0)
	var middle := center + Vector2(1.0, -1.0)
	draw_line(start, middle, color, 1.6, true)
	for i in count:
		var angle := -2.5 + i * 0.85
		var length := 9.0 + i * 2.0
		var from := middle
		var to := middle + Vector2(cos(angle), sin(angle)) * length
		draw_line(from, to, color, 1.4, true)
		if i == 0:
			draw_line(to, to + Vector2(5.0, 4.0), color, 1.1, true)
	draw_line(center + Vector2(8.0, 10.0),
		center + Vector2(2.0, 3.0), color, 1.2, true)

func _draw_smoke(center: Vector2, base: Color) -> void:
	for i in 4:
		var t := _pulse * 2.2 + i * 1.7
		var rise := fmod(t, 2.4) / 2.4
		var position := center + Vector2(
			sin(t * 2.1 + i) * (5.0 + i * 2.0),
			-14.0 - rise * 25.0)
		var alpha := (1.0 - rise) * (0.16 + 0.05 * sin(t * 4.0))
		draw_circle(position, 4.0 + rise * 5.0,
			Color(0.55, 0.16, 0.85, maxf(0.0, alpha)))
	draw_line(center + Vector2(-7.0, 9.0), center + Vector2(-3.0, 19.0),
		Color(0.55, 0.15, 0.8, 0.45), 2.0, true)
	draw_circle(center + Vector2(-2.0, 20.0), 2.2,
		Color(0.55, 0.15, 0.8, 0.25))

func _draw_broken(center: Vector2, base: Color, shatter: float) -> void:
	var pieces := [
		PackedVector2Array([
			center + Vector2(-15.0, -12.0),
			center + Vector2(-24.0, -2.0),
			center + Vector2(-11.0, 4.0),
			center + Vector2(-8.0, -9.0),
		]),
		PackedVector2Array([
			center + Vector2(-3.0, -14.0),
			center + Vector2(11.0, -15.0),
			center + Vector2(15.0, -4.0),
			center + Vector2(2.0, -5.0),
		]),
		PackedVector2Array([
			center + Vector2(-6.0, 7.0),
			center + Vector2(8.0, 5.0),
			center + Vector2(17.0, 18.0),
			center + Vector2(1.0, 16.0),
		]),
		PackedVector2Array([
			center + Vector2(-23.0, 9.0),
			center + Vector2(-10.0, 13.0),
			center + Vector2(-19.0, 23.0),
		]),
	]
	var directions := [
		Vector2(-1.0, -0.5), Vector2(0.6, -1.0),
		Vector2(0.7, 1.0), Vector2(-0.9, 0.7),
	]
	for i in pieces.size():
		var piece: PackedVector2Array = pieces[i]
		var push: Vector2 = directions[i] * shatter * 18.0
		for j in piece.size():
			piece[j] += push
		draw_colored_polygon(piece, base.darkened(0.15 + i * 0.04))
		draw_polyline(_closed(piece),
			Color(0.5, 0.32, 0.52, 0.55), 1.0, true)
	draw_circle(center + Vector2(0.0, 18.0), 2.0,
		Color(0.55, 0.16, 0.8, 0.3))

func _state_color(state: int) -> Color:
	match state:
		TrinketManager.State.INTACT:
			return Color(0.62, 0.9, 0.98)
		TrinketManager.State.SLIGHTLY_CRACKED:
			return Color(0.62, 0.78, 0.82)
		TrinketManager.State.CRACKED:
			return Color(0.46, 0.53, 0.56)
		TrinketManager.State.VERY_CRACKED:
			return Color(0.38, 0.2, 0.46)
		_:
			return Color(0.2, 0.14, 0.19)

func _diamond(center: Vector2, radius: float) -> PackedVector2Array:
	return PackedVector2Array([
		center + Vector2(0.0, -radius),
		center + Vector2(radius * 0.82, 0.0),
		center + Vector2(0.0, radius),
		center + Vector2(-radius * 0.82, 0.0),
	])

func _closed(points: PackedVector2Array) -> PackedVector2Array:
	var copy := points.duplicate()
	copy.append(points[0])
	return copy
