extends Node
## Stamina model for the stepping prototype.
##
## Only successful steps spend stamina. Fast repeated steps cost more, and
## waiting starts regeneration after a short delay. Hitting zero starts a
## forced catch-breath during which main.gd refuses step input.
##
## main.gd reads get_step_time_scale()/get_heaviness() to make low-stamina
## steps slower and heavier, and listens to the exhausted signal for the
## camera sag. Assign a looping breath stream if you want audio; otherwise the
## BreathPlayer below is simply an audio hook.

signal exhausted
signal recovered

@export_group("Stamina")
@export_range(1.0, 100.0, 1.0) var max_stamina := 100.0
@export_range(0.0, 50.0, 0.1) var base_step_cost := 4.0
@export_range(0.0, 50.0, 0.1) var quick_step_cost := 11.0
@export_range(0.1, 2.0, 0.01) var quick_step_interval := 0.4
@export_range(0.0, 100.0, 0.1) var regen_rate := 16.0
@export_range(0.0, 5.0, 0.01) var regen_delay := 0.5
@export_range(0.0, 100.0, 0.5) var low_threshold := 30.0
@export_range(1.0, 3.0, 0.05) var low_step_time_scale := 1.5
@export_range(0.0, 0.5, 0.01) var low_camera_dip := 0.12
@export_range(0.0, 5.0, 0.05) var catch_breath_time := 1.5
@export_range(0.0, 1.0, 0.01) var exhausted_camera_sag := 0.2

@export_group("Breathing audio")
## Assign a looping breath sound here, or directly on the BreathPlayer node.
@export var breath_stream: AudioStream
@export var breath_player_path: NodePath
@export_range(-80.0, 0.0, 0.5) var breath_max_db := -6.0
@export_range(-80.0, 0.0, 0.5) var breath_quiet_db := -60.0

@export_group("Debug UI")
@export var stamina_bar_path: NodePath

var _stamina := 100.0
var _time_since_step := 999.0
var _exhausted := false
var _exhaust_timer := 0.0
var _stamina_bar: ProgressBar
var _breath_player: AudioStreamPlayer

func _ready() -> void:
	_stamina = max_stamina
	_stamina_bar = get_node_or_null(stamina_bar_path) as ProgressBar
	_breath_player = get_node_or_null(breath_player_path) as AudioStreamPlayer
	if _breath_player and breath_stream and _breath_player.stream == null:
		_breath_player.stream = breath_stream
	_update_debug_bar()
	_update_breathing()

func _process(delta: float) -> void:
	_time_since_step += delta

	# Forced catch-breath timer. Regeneration below continues during it.
	if _exhausted:
		_exhaust_timer -= delta
		if _exhaust_timer <= 0.0:
			_exhausted = false
			recovered.emit()

	# Standing still (no new step) regenerates after the delay.
	if _time_since_step >= regen_delay:
		_stamina = minf(max_stamina, _stamina + regen_rate * delta)

	_update_debug_bar()
	_update_breathing()

# --- Public API used by main.gd ------------------------------------------

func can_step() -> bool:
	return not _exhausted

## 1.0 at normal stamina, up to low_step_time_scale at zero.
func get_step_time_scale() -> float:
	if low_threshold <= 0.0 or _stamina >= low_threshold:
		return 1.0
	var low := 1.0 - clampf(_stamina / low_threshold, 0.0, 1.0)
	return lerpf(1.0, low_step_time_scale, low)

## 0.0 at/above the threshold, up to 1.0 at zero stamina.
func get_heaviness() -> float:
	if low_threshold <= 0.0:
		return 0.0
	return 1.0 - clampf(_stamina / low_threshold, 0.0, 1.0)

## Spend stamina for one successful step. Starts the catch-breath at zero.
func consume_step() -> void:
	var quick := _time_since_step < quick_step_interval
	var cost := quick_step_cost if quick else base_step_cost
	_stamina = clampf(_stamina - cost, 0.0, max_stamina)
	_time_since_step = 0.0

	if _stamina <= 0.0 and not _exhausted:
		_exhausted = true
		_exhaust_timer = catch_breath_time
		exhausted.emit()

	_update_debug_bar()
	_update_breathing()

func reset_stamina() -> void:
	_stamina = max_stamina
	_time_since_step = 999.0
	_exhausted = false
	_exhaust_timer = 0.0
	_update_debug_bar()
	_update_breathing()

# --- Internals ------------------------------------------------------------

func _update_debug_bar() -> void:
	if _stamina_bar == null:
		return
	_stamina_bar.max_value = max_stamina
	_stamina_bar.value = _stamina

func _update_breathing() -> void:
	if _breath_player == null:
		return

	var loud := 0.0
	if low_threshold > 0.0 and _stamina < low_threshold:
		loud = 1.0 - clampf(_stamina / low_threshold, 0.0, 1.0)

	# Volume follows how close the player is to empty.
	_breath_player.volume_db = lerpf(breath_quiet_db, breath_max_db, loud)
	if _breath_player.stream == null:
		return
	if loud > 0.01 and not _breath_player.playing:
		_breath_player.play()
	elif loud <= 0.01 and _breath_player.playing:
		_breath_player.stop()
