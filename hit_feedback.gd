class_name HitFeedback
extends Node
## "Knowing what hit you".
##
## After every hit this node:
## - shows a short name tag for what hit you ("BOULDER", "ROCK", "WIND"...),
## - flashes the screen-edge arc on the side the hit came from (left, right or
##   top/ahead; hits from below such as a breaking step or a gap get no arc),
## - makes the impact physical: a short hit-stop (the game slows for a moment)
##   and a quick blink, as if the character fell (Stepping slides the body back
##   down the stairs while the legs buckle),
## and it remembers recent hits, stumbles and slips so the caught screen can
## say what caused the catch ("The darkness caught you after a boulder hit").
##
## Obstacles report their name and source position through Stepping.apply_hit,
## which emits GameEvents.hit_reported before the knockback moves the player.

@export_node_path("Node") var refs_path: NodePath
@export_node_path("Node") var stepping_path: NodePath

@export_group("Hit tag")
## How long the name tag stays fully visible, then how long it fades.
@export_range(0.1, 5.0, 0.05) var tag_hold_time := 1.1
@export_range(0.05, 3.0, 0.05) var tag_fade_time := 0.5
@export var tag_color := Color(1.0, 0.82, 0.62, 1.0)
@export_range(8, 120, 1) var tag_font_size := 40

@export_group("Hit direction")
## How long the edge arc on the hit side stays up after a hit.
@export_range(0.1, 5.0, 0.05) var arc_time := 1.4
## A source this far (m) to the side of the view counts as a side hit.
@export_range(0.0, 2.0, 0.05) var side_threshold := 0.3

@export_group("Impact")
## Hit-stop: the whole game runs at this speed for hit_stop_time real seconds.
@export_range(0.0, 1.0, 0.01) var hit_stop_scale := 0.2
@export_range(0.0, 0.5, 0.01) var hit_stop_time := 0.09
## Blink: the screen goes this dark, then opens again.
@export_range(0.0, 1.0, 0.01) var blink_alpha := 0.85
@export_range(0.0, 0.5, 0.01) var blink_close_time := 0.06
@export_range(0.0, 0.5, 0.01) var blink_hold_time := 0.05
@export_range(0.0, 1.0, 0.01) var blink_open_time := 0.2

@export_group("Caught cause")
## A hit, stumble or slip this recent (s) counts as the cause of a catch.
@export_range(0.5, 20.0, 0.5) var recent_hit_window := 6.0
@export_range(0.5, 20.0, 0.5) var recent_slip_window := 4.0
@export_range(0.5, 20.0, 0.5) var recent_stumble_window := 2.5
## Standing this long without a step counts as "stood still too long".
@export_range(0.5, 10.0, 0.1) var standing_still_time := 1.8
## Stamina below this share of its maximum counts as "out of stamina".
@export_range(0.0, 1.0, 0.01) var low_stamina_share := 0.25

var _refs: GameRefs
var _stepping: Stepping
var _tag: Label
var _tag_tween: Tween
var _blink: ColorRect
var _blink_tween: Tween
var _hit_stop_serial := 0
var _cause_label: Label
var _time := 0.0
var _last_hit_kind := ""
var _last_hit_time := -999.0
var _last_hit_blocked := false
var _last_stumble_time := -999.0
var _last_slip_time := -999.0
var _last_cause := ""

func _ready() -> void:
	_refs = get_node_or_null(refs_path) as GameRefs
	_stepping = get_node_or_null(stepping_path) as Stepping
	if _refs == null or _refs.events == null:
		push_warning("[HitFeedback] missing GameRefs/GameEvents")
		return
	_refs.events.hit_reported.connect(_on_hit_reported)
	_refs.events.stumbled.connect(_on_stumbled)
	_refs.events.slipped.connect(_on_slipped)
	# Listen to the darkness itself: Main's own caught handler cancels any hold
	# (clearing the over-hold state) before GameEvents.caught goes out.
	if _refs.darkness:
		_refs.darkness.caught.connect(_on_caught)
	_refs.events.restarted.connect(_on_restarted)
	# The HUD and caught screen may not be ready yet: build after the frame.
	_build_tag.call_deferred()
	_build_blink.call_deferred()
	_build_cause_label.call_deferred()

func _exit_tree() -> void:
	Engine.time_scale = 1.0

func _process(delta: float) -> void:
	_time += delta

# --- Public ---------------------------------------------------------------

## The text shown under CAUGHT on the last catch ("" before any catch).
func get_last_cause() -> String:
	return _last_cause

## Name of the last thing that hit the player ("" if none since restart).
func get_last_hit_kind() -> String:
	return _last_hit_kind

## Which screen edge a hit from source_world shows on: "left", "right", "top"
## (ahead or above) or "" (from below/behind: no arc).
func side_for_source(source_world: Vector3) -> String:
	if not source_world.is_finite():
		return ""
	var camera := _camera()
	if camera == null:
		return ""
	var local := camera.global_transform.affine_inverse() * source_world
	if absf(local.x) >= side_threshold and absf(local.x) >= absf(local.y) * 0.5:
		return "left" if local.x < 0.0 else "right"
	if local.z < 0.0 or local.y > 0.5:
		return "top"
	return ""

# --- Events ---------------------------------------------------------------

func _on_hit_reported(kind: String, source_world: Vector3, steps_back: int,
		blocked: bool) -> void:
	_last_hit_kind = kind
	_last_hit_time = _time
	_last_hit_blocked = blocked
	# Iron Shell blocked it: no knockback, so no fall and no blink.
	if not blocked and steps_back > 0:
		_hit_stop()
		_play_blink()
	if not kind.is_empty():
		_show_tag(kind)
	var side := side_for_source(source_world)
	var curves := _refs.warning_curves if _refs else null
	if curves and not side.is_empty():
		curves.flash(side, arc_time)

func _on_stumbled() -> void:
	_last_stumble_time = _time

func _on_slipped() -> void:
	_last_slip_time = _time

func _on_caught() -> void:
	_last_cause = _cause_text()
	if _cause_label:
		var text := _last_cause
		if _stepping:
			text += "\nReached step %d of %d" % [_stepping.get_step_count(),
				Stairs.STEP_COUNT]
		_cause_label.text = text
		_cause_label.visible = not _last_cause.is_empty()

func _on_restarted(_from_checkpoint: bool, _checkpoint_step: int) -> void:
	_end_hit_stop()
	if _blink_tween and _blink_tween.is_valid():
		_blink_tween.kill()
	if _blink:
		_blink.color.a = 0.0
		_blink.visible = false
	_last_hit_kind = ""
	_last_hit_time = -999.0
	_last_stumble_time = -999.0
	_last_slip_time = -999.0
	if _cause_label:
		_cause_label.visible = false
	_hide_tag_now()

# --- Caught cause ---------------------------------------------------------

func _cause_text() -> String:
	var text := _main_cause()
	# Low stamina often sits behind a stumble or a slow climb: say so too.
	if _stamina_low() and text.findn("stamina") < 0:
		text += " (your stamina was low)"
	return text

func _main_cause() -> String:
	var darkness := _refs.darkness if _refs else null
	if _time - _last_hit_time <= recent_hit_window and not _last_hit_kind.is_empty():
		return "The darkness caught you " + _hit_phrase(_last_hit_kind)
	if _time - _last_slip_time <= recent_slip_window:
		return "The darkness caught you after you slipped on a wet step"
	if _time - _last_stumble_time <= recent_stumble_window:
		return "The darkness caught you after you stumbled"
	if darkness and darkness.is_reading_mode():
		return "The darkness caught you while you were reading"
	if darkness and darkness.is_overholding():
		return "You held the big step too long"
	if darkness and darkness.get_time_since_step() >= standing_still_time:
		var host := get_parent()
		if host and host.has_method("is_bracing") and bool(host.call("is_bracing")):
			return "You braced too long without climbing"
		return "You stood still too long"
	if _stamina_low():
		return "You ran out of stamina and slowed down"
	return "You climbed too slowly"

func _stamina_low() -> bool:
	var stamina := _refs.stamina if _refs else null
	if stamina == null or not Features.stamina \
			or stamina.get_effective_max_stamina() <= 0.0:
		return false
	return stamina.get_stamina_value() / stamina.get_effective_max_stamina() \
		< low_stamina_share

## How each hit reads on the caught screen, after "The darkness caught you ".
func _hit_phrase(kind: String) -> String:
	match kind:
		"BOULDER":
			return "after a boulder hit you"
		"ROCK":
			return "after a falling rock hit you"
		"SLIDING ROCK":
			return "after a sliding rock hit you"
		"WIND":
			return "after the wind knocked you back"
		"BREAKING STEP":
			return "after a step broke under you"
		"COLLAPSE":
			return "after the stairs collapsed under you"
		"GAP":
			return "after you fell through a gap"
	return "after %s hit you" % kind.to_lower()

# --- Impact ---------------------------------------------------------------

func _hit_stop() -> void:
	if hit_stop_time <= 0.0 or hit_stop_scale >= 1.0:
		return
	_hit_stop_serial += 1
	var serial := _hit_stop_serial
	Engine.time_scale = hit_stop_scale
	# Real-time timer (ignores the time scale it is undoing).
	await get_tree().create_timer(hit_stop_time, true, false, true).timeout
	if serial == _hit_stop_serial:
		_end_hit_stop()

func _end_hit_stop() -> void:
	_hit_stop_serial += 1
	Engine.time_scale = 1.0

func is_hit_stop_active() -> bool:
	return not is_equal_approx(Engine.time_scale, 1.0)

func _build_blink() -> void:
	var ui := _refs.warning_curves.get_parent() if _refs and _refs.warning_curves \
		else null
	if ui == null:
		return
	_blink = ColorRect.new()
	_blink.name = "HitBlink"
	_blink.anchor_right = 1.0
	_blink.anchor_bottom = 1.0
	_blink.color = Color(0, 0, 0, 0)
	_blink.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_blink.visible = false
	ui.add_child(_blink)

func _play_blink() -> void:
	if _blink == null or blink_alpha <= 0.0:
		return
	if _blink_tween and _blink_tween.is_valid():
		_blink_tween.kill()
	_blink.visible = true
	_blink.color = Color(0, 0, 0, 0)
	_blink_tween = create_tween()
	_blink_tween.set_ignore_time_scale(true)
	_blink_tween.tween_property(_blink, "color:a", blink_alpha, blink_close_time)
	_blink_tween.tween_interval(blink_hold_time)
	_blink_tween.tween_property(_blink, "color:a", 0.0, blink_open_time)
	_blink_tween.tween_callback(func(): _blink.visible = false)

func is_blinking() -> bool:
	return _blink != null and _blink.visible

# --- Name tag -------------------------------------------------------------

func _build_tag() -> void:
	var ui := _refs.warning_curves.get_parent() if _refs and _refs.warning_curves \
		else null
	if ui == null:
		return
	_tag = Label.new()
	_tag.name = "HitTag"
	_tag.anchor_left = 0.0
	_tag.anchor_right = 1.0
	_tag.anchor_top = 0.2
	_tag.anchor_bottom = 0.28
	_tag.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_tag.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_tag.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tag.add_theme_color_override("font_color", tag_color)
	_tag.add_theme_color_override("font_outline_color", Color(0, 0, 0, 1))
	_tag.add_theme_constant_override("outline_size", 10)
	_tag.add_theme_font_size_override("font_size", tag_font_size)
	_tag.visible = false
	ui.add_child(_tag)

func _show_tag(kind: String) -> void:
	if _tag == null:
		return
	if _tag_tween and _tag_tween.is_valid():
		_tag_tween.kill()
	_tag.text = kind
	_tag.visible = true
	_tag.modulate = Color(1, 1, 1, 1)
	_tag.scale = Vector2.ONE
	_tag_tween = create_tween()
	_tag_tween.tween_interval(tag_hold_time)
	_tag_tween.tween_property(_tag, "modulate:a", 0.0, tag_fade_time)
	_tag_tween.tween_callback(func(): _tag.visible = false)

func _hide_tag_now() -> void:
	if _tag_tween and _tag_tween.is_valid():
		_tag_tween.kill()
	if _tag:
		_tag.visible = false

func is_tag_visible() -> bool:
	return _tag != null and _tag.visible

func get_tag_text() -> String:
	return _tag.text if _tag else ""

# --- Caught screen --------------------------------------------------------

func _build_cause_label() -> void:
	var caught_ui := _refs.darkness.caught_ui if _refs and _refs.darkness else null
	if caught_ui == null:
		return
	_cause_label = Label.new()
	_cause_label.name = "CaughtCause"
	_cause_label.anchor_left = 0.05
	_cause_label.anchor_right = 0.95
	_cause_label.anchor_top = 0.5
	_cause_label.anchor_bottom = 0.6
	_cause_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_cause_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_cause_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_cause_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_cause_label.add_theme_color_override("font_color", Color(1.0, 0.78, 0.62, 1))
	_cause_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 1))
	_cause_label.add_theme_constant_override("outline_size", 6)
	_cause_label.add_theme_font_size_override("font_size", 26)
	_cause_label.visible = false
	caught_ui.add_child(_cause_label)
	# Make room: the restart hint moves down below the cause line.
	var hint := caught_ui.get_node_or_null("CaughtHint") as Control
	if hint:
		hint.anchor_top = 0.62
		hint.anchor_bottom = 0.68

func _camera() -> Camera3D:
	if _refs and _refs.camera:
		return _refs.camera
	return get_viewport().get_camera_3d()
