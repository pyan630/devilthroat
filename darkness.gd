class_name Darkness
extends CanvasLayer
## "Darkness chasing the player" system.
##
## After a grace period without a successful step, darkness rises. Each step
## knocks it back, so continuous climbing pushes it away. The ColorRect above
## runs the vignette shader; when darkness reaches catch_threshold (0.9 by
## default, i.e. 90%) the screen goes black, the CAUGHT text appears, and
## main.gd restarts the climb when a step button is pressed.
##
## The DreadPlayer is an audio hook: assign a looping stream either here or on
## the node, and its volume follows the darkness automatically.

signal caught

@export_group("Darkness")
## Darkness level (0-1) at which the player is caught. 0.9 = 90%.
@export_range(0.1, 1.0, 0.01) var catch_threshold := 0.9
@export_range(0.0, 10.0, 0.1) var grace_time := 0.8
@export_range(0.0, 2.0, 0.005) var rise_speed := 0.12
@export_range(0.0, 1.0, 0.005) var step_recovery := 0.06

@export_group("Vignette")
@export_range(0.0, 1.0, 0.01) var max_desaturation := 0.55
@export_range(0.0, 5.0, 0.05) var pulse_speed := 1.1
@export_range(0.0, 1.0, 0.01) var pulse_strength := 0.35
@export_range(0.0, 1.0, 0.01) var pulse_threshold := 0.55

@export_group("Corruption")
## Darkness at which the corrupted veins start creeping in from the edges
## (0.45 = the darkness bar at 50%, since the bar is full at the catch).
@export_range(0.0, 1.0, 0.01) var corruption_start := 0.45
## How far the veins reach at the catch (0-1).
@export_range(0.0, 1.0, 0.01) var corruption_max := 0.95

@export_group("Stumble / hit pulse")
@export_range(0.05, 2.0, 0.01) var stumble_pulse_time := 0.35
@export_range(0.0, 1.0, 0.01) var stumble_pulse_strength := 0.8

@export_group("Over-hold")
## Once a big step is fully charged, holding it raises darkness this much
## faster than normal standing still.
@export_range(1.0, 3.0, 0.05) var overhold_rise_multiplier := 1.5

@export_group("Dread audio")
## Assign a looping low drone here, or directly on the DreadPlayer node.
@export var dread_stream: AudioStream
@export var dread_player_path: NodePath
@export_range(-80.0, 0.0, 0.5) var dread_max_db := -6.0
@export_range(-80.0, 0.0, 0.5) var dread_quiet_db := -60.0

@export_group("Reading")
## Darkness rise and vignette-pulse scales while a note is open.
@export_range(0.0, 1.0, 0.01) var reading_rise_scale := 0.15
@export_range(0.0, 1.0, 0.01) var reading_pulse_scale := 0.3
@export_range(0.25, 1.0, 0.01) var reading_audio_pitch := 0.72
@export_range(-24.0, 0.0, 0.5) var reading_audio_db := -5.0

@export_group("Debug UI")
@export var debug_label_path: NodePath
## The debug widgets only need refreshing while the debug panel is on screen.
@export var debug_panel_path: NodePath
## Kept on its own CanvasLayer above the HUD dim overlay.
@export var caught_ui_path: NodePath

@onready var vignette: ColorRect = $Vignette
var caught_ui: Control

var _darkness := 0.0
var _time_since_step := 0.0
var _time := 0.0
var _caught := false
var _paused := false
var _rise_speed_multiplier := 1.0
var _height_speed_multiplier := 1.0
var _trinket_rise_speed_multiplier := 1.0
var _stumble_pulse := 0.0
var _overhold_active := false
var _fade_tween: Tween
var _material: ShaderMaterial
var _debug_label: Label
var _debug_panel: Control
var _dread_player: AudioStreamPlayer
var _reading := false
## While reading, darkness at or above this level does not rise at all.
var _reading_freeze_level := 1.1
## Seconds left in which the darkness does not rise (after a note closes).
var _hold_left := 0.0
var _reading_rise_scale := 0.15
var _reading_pulse_scale := 0.3
var _reading_audio_pitch := 0.72
var _reading_audio_db := -5.0

func _ready() -> void:
	_material = vignette.material as ShaderMaterial
	caught_ui = get_node_or_null(caught_ui_path) as Control
	if caught_ui == null:
		caught_ui = get_node_or_null("CaughtUI") as Control
	_debug_label = get_node_or_null(debug_label_path) as Label
	_debug_panel = get_node_or_null(debug_panel_path) as Control
	if _debug_panel:
		_debug_panel.visibility_changed.connect(_update_debug_label)
	_dread_player = get_node_or_null(dread_player_path) as AudioStreamPlayer
	if _dread_player and dread_stream and _dread_player.stream == null:
		_dread_player.stream = dread_stream
	caught_ui.visible = false
	_apply_visuals()
	_update_debug_label()
	_update_dread_audio()

func _process(delta: float) -> void:
	if not Features.darkness:
		_caught = false
		_darkness = 0.0
		_stumble_pulse = 0.0
		if caught_ui:
			caught_ui.visible = false
		_apply_visuals()
		_update_debug_label()
		_update_dread_audio()
		return
	_time += delta * (_reading_pulse_scale if _reading else 1.0)
	if _stumble_pulse > 0.0:
		_stumble_pulse = maxf(0.0, _stumble_pulse - delta / maxf(0.01, stumble_pulse_time))
	if _caught or _paused:
		return

	_time_since_step += delta
	if _hold_left > 0.0:
		_hold_left = maxf(0.0, _hold_left - delta)
	var frozen := _hold_left > 0.0 \
		or (_reading and _darkness >= _reading_freeze_level)
	if _time_since_step >= grace_time and not frozen:
		var rise := rise_speed * _rise_speed_multiplier \
			* _height_speed_multiplier * _trinket_rise_speed_multiplier
		if _reading:
			rise *= _reading_rise_scale
		if _overhold_active:
			rise *= overhold_rise_multiplier
		_darkness = minf(catch_threshold, _darkness + rise * delta)

	_apply_visuals()
	_update_debug_label()
	_update_dread_audio()

	if _darkness >= catch_threshold:
		_set_caught()

# --- Public API used by main.gd ------------------------------------------

## Call whenever a successful step is taken.
func on_step_taken() -> void:
	_time_since_step = 0.0
	if not _caught:
		_darkness = maxf(0.0, _darkness - step_recovery)
	_apply_visuals()
	_update_debug_label()
	_update_dread_audio()

func is_caught() -> bool:
	return _caught

## Instant darkness gain + short vignette pulse, used on a stumble.
func add_stumble_penalty(amount: float) -> void:
	_add_instant_penalty(amount)

## Instant darkness gain + the same short vignette pulse, used on every
## unblocked obstacle hit.
func add_hit_penalty(amount: float) -> void:
	_add_instant_penalty(amount)

func _add_instant_penalty(amount: float) -> void:
	if _caught or not Features.darkness:
		return
	_darkness = minf(catch_threshold, _darkness + maxf(0.0, amount))
	_stumble_pulse = 1.0
	_apply_visuals()
	_update_debug_label()
	_update_dread_audio()
	if _darkness >= catch_threshold:
		_set_caught()

## Holding a fully charged big step raises darkness faster. Bracing clears it.
func set_overhold(value: bool) -> void:
	if _overhold_active == value:
		return
	_overhold_active = value
	_update_debug_label()

func is_overholding() -> bool:
	return _overhold_active

## Time since the last successful step, including time spent holding.
func get_time_since_step() -> float:
	return _time_since_step

## main.gd pauses darkness once the summit is reached.
func set_paused(value: bool) -> void:
	_paused = value

## Item hook: Deep Lungs makes darkness creep faster.
func set_rise_speed_multiplier(value: float) -> void:
	_rise_speed_multiplier = maxf(0.0, value)

## Height difficulty hook, set by the spawner per section.
func set_height_speed_multiplier(value: float) -> void:
	_height_speed_multiplier = maxf(0.0, value)

## Trinket hook. Kept separate from the shrine-item multiplier so cleansing or
## cracking only changes the trinket part.
func set_trinket_rise_speed_multiplier(value: float) -> void:
	_trinket_rise_speed_multiplier = maxf(0.0, value)

## Reading hook: darkness creeps at `rise_scale`, the vignette pulse slows, and
## the dread drone drops in pitch. The world clock is otherwise untouched.
func set_reading_mode(enabled: bool, rise_scale: float, pulse_scale: float,
		audio_pitch: float) -> void:
	_reading = enabled
	_reading_rise_scale = clampf(rise_scale, 0.0, 1.0)
	_reading_pulse_scale = clampf(pulse_scale, 0.0, 1.0)
	_reading_audio_pitch = clampf(audio_pitch, 0.25, 1.0)
	_reading_audio_db = reading_audio_db if enabled else 0.0
	_update_dread_audio()

## Reading: darkness at or above `level` stops rising (1.1 = never freezes).
func set_reading_freeze_level(level: float) -> void:
	_reading_freeze_level = level

## Keep the darkness from rising for `seconds` (after a note closes).
func hold_rise(seconds: float) -> void:
	_hold_left = maxf(_hold_left, seconds)

func get_hold_left() -> float:
	return _hold_left

func is_reading_mode() -> bool:
	return _reading

func get_reading_pulse_scale() -> float:
	return _reading_pulse_scale if _reading else 1.0

func get_effective_rise_speed() -> float:
	if not Features.darkness:
		return 0.0
	var reading := _reading_rise_scale if _reading else 1.0
	return get_base_rise_speed() * reading

## Rise speed from items/height/trinket, without the reading multiplier.
func get_base_rise_speed() -> float:
	return rise_speed * _rise_speed_multiplier * _height_speed_multiplier \
		* _trinket_rise_speed_multiplier

## Current darkness level, used by Adrenaline's threshold trigger.
func get_darkness_level() -> float:
	return _darkness

## Shrine hook: pause the chase and fade the vignette back to zero.
func fade_to_zero(duration: float) -> void:
	if _caught:
		return
	_paused = true
	if _fade_tween and _fade_tween.is_valid():
		_fade_tween.kill()
	_fade_tween = create_tween()
	_fade_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_fade_tween.tween_method(_set_darkness_value, _darkness, 0.0, maxf(0.01, duration))

## Restart support: clear darkness and hide the caught screen.
func reset_darkness() -> void:
	_caught = false
	_paused = false
	_darkness = 0.0
	_time_since_step = 0.0
	_stumble_pulse = 0.0
	_overhold_active = false
	_hold_left = 0.0
	if _fade_tween and _fade_tween.is_valid():
		_fade_tween.kill()
	_fade_tween = null
	caught_ui.visible = false
	_apply_visuals()
	_update_debug_label()
	_update_dread_audio()

# --- Internals ------------------------------------------------------------

func _set_darkness_value(value: float) -> void:
	_darkness = clampf(value, 0.0, catch_threshold)
	_apply_visuals()
	_update_debug_label()
	_update_dread_audio()

func _set_caught() -> void:
	if not Features.darkness:
		return
	_caught = true
	_darkness = catch_threshold
	caught_ui.visible = true
	_apply_visuals()
	_update_debug_label()
	_update_dread_audio()
	caught.emit()

func _apply_visuals() -> void:
	if _material == null:
		return

	# The edge heartbeat only appears once darkness is high.
	var pulse := 0.0
	if _darkness > pulse_threshold:
		var t := clampf(
			(_darkness - pulse_threshold) / maxf(0.0001, catch_threshold - pulse_threshold),
			0.0, 1.0)
		pulse = (0.5 + 0.5 * sin(_time * TAU * pulse_speed)) * pulse_strength * t

	# At the catch threshold the shader is forced to full black; before that it
	# uses the actual darkness value so the vignette closes in gradually.
	var visual_darkness := 1.0 if _caught else _darkness
	_material.set_shader_parameter("darkness", visual_darkness)
	_material.set_shader_parameter("desaturation", max_desaturation * visual_darkness)
	_material.set_shader_parameter("pulse", pulse)
	_material.set_shader_parameter("stumble_pulse",
		clampf(_stumble_pulse * stumble_pulse_strength, 0.0, 1.0))
	_material.set_shader_parameter("corruption", get_corruption_level())
	_material.set_shader_parameter("corruption_time", _time)

## Corrupted-vein strength: 0 below corruption_start, corruption_max at the
## catch threshold. 0 on the caught screen (the screen is black there).
func get_corruption_level() -> float:
	if _caught or not Features.darkness:
		return 0.0
	var span := maxf(0.0001, catch_threshold - corruption_start)
	var t := clampf((_darkness - corruption_start) / span, 0.0, 1.0)
	return t * corruption_max

func _update_debug_label() -> void:
	if _debug_label == null:
		return
	# Nothing is on screen while the debug panel is hidden.
	if _debug_panel and not _debug_panel.visible:
		return
	var text := "Darkness: %.2f" % _darkness
	if _overhold_active:
		text += "   OVERHOLD"
	if _caught:
		text += "   CAUGHT"
	_debug_label.text = text

func _update_dread_audio() -> void:
	if _dread_player == null:
		return

	_dread_player.volume_db = lerpf(dread_quiet_db, dread_max_db, _darkness) \
		+ _reading_audio_db
	_dread_player.pitch_scale = _reading_audio_pitch if _reading else 1.0
	if _dread_player.stream == null:
		return
	if _darkness > 0.01 and not _dread_player.playing:
		_dread_player.play()
	elif _darkness <= 0.01 and _dread_player.playing:
		_dread_player.stop()
