class_name Stamina
extends Node
## Stamina model for the stepping prototype.
##
## Only successful steps spend stamina. Fast repeated steps cost more, and
## waiting starts regeneration after a short delay. Hitting zero starts a
## forced catch-breath during which main.gd refuses step input.
##
## main.gd reads get_step_time_scale()/get_heaviness() to make low-stamina
## steps slower and heavier, and listens to the exhausted signal for the
## camera sag. Upgrades multiply the effective maximum and regeneration rate.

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

@export_group("Reading")
## Regeneration multiplier while a note is open. 0 = stopped; set >0 to slow it.
@export_range(0.0, 1.0, 0.01) var reading_regen_scale := 0.0
## Breath audio pitch while reading.
@export_range(0.25, 1.0, 0.01) var reading_audio_pitch := 0.72
## Breath audio volume offset while reading.
@export_range(-24.0, 0.0, 0.5) var reading_audio_db := -5.0

@export_group("Breathing audio")
## Assign a looping breath sound here, or directly on the BreathPlayer node.
@export var breath_stream: AudioStream
@export var breath_player_path: NodePath
@export_range(-80.0, 0.0, 0.5) var breath_max_db := -6.0
@export_range(-80.0, 0.0, 0.5) var breath_quiet_db := -60.0

@export_group("Debug UI")
@export var stamina_bar_path: NodePath
## The debug widgets only need refreshing while the debug panel is on screen.
@export var debug_panel_path: NodePath

var _stamina := 100.0
var _time_since_step := 999.0
var _exhausted := false
var _exhaust_timer := 0.0
var _max_stamina_multiplier := 1.0
var _regen_multiplier := 1.0
var _stamina_bar: ProgressBar
var _debug_panel: Control
var _breath_player: AudioStreamPlayer
var _reading := false
var _reading_regen_scale := 0.0
var _reading_audio_pitch := 0.72
var _reading_audio_db := -5.0

func _ready() -> void:
	_stamina = get_effective_max_stamina()
	_stamina_bar = get_node_or_null(stamina_bar_path) as ProgressBar
	_debug_panel = get_node_or_null(debug_panel_path) as Control
	if _debug_panel:
		_debug_panel.visibility_changed.connect(_update_debug_bar)
	_breath_player = get_node_or_null(breath_player_path) as AudioStreamPlayer
	if _breath_player and breath_stream and _breath_player.stream == null:
		_breath_player.stream = breath_stream
	_update_debug_bar()
	_update_breathing()

func _process(delta: float) -> void:
	if not Features.stamina:
		_stamina = get_effective_max_stamina()
		_exhausted = false
		_exhaust_timer = 0.0
		_update_debug_bar()
		_update_breathing()
		return
	_time_since_step += delta

	# Forced catch-breath timer. Regeneration below continues during it.
	if _exhausted:
		_exhaust_timer -= delta
		if _exhaust_timer <= 0.0:
			_exhausted = false
			recovered.emit()

	# Standing still (no new step) regenerates after the delay.
	if _time_since_step >= regen_delay:
		var reading_scale := _reading_regen_scale if _reading else 1.0
		_stamina = minf(get_effective_max_stamina(), _stamina \
			+ regen_rate * _regen_multiplier * reading_scale * delta)

	_update_debug_bar()
	_update_breathing()

# --- Public API used by main.gd and upgrades.gd ---------------------------

func can_step() -> bool:
	return not _exhausted

func get_effective_max_stamina() -> float:
	return max_stamina * _max_stamina_multiplier

func get_stamina_value() -> float:
	return _stamina

func get_time_since_step() -> float:
	return _time_since_step

## Item hook: Deep Lungs and Iron Shell multiply the 0-100 base max.
func set_max_stamina_multiplier(value: float) -> void:
	_max_stamina_multiplier = maxf(0.1, value)
	_stamina = minf(_stamina, get_effective_max_stamina())
	_update_debug_bar()
	_update_breathing()

## Item hook: Second Wind multiplies regeneration speed.
func set_regen_multiplier(value: float) -> void:
	_regen_multiplier = maxf(0.0, value)

## Reading hook: stop (or slow) regeneration and muffle/slow the breath audio.
func set_reading_mode(enabled: bool, regen_scale: float,
		audio_pitch: float) -> void:
	_reading = enabled
	_reading_regen_scale = clampf(regen_scale, 0.0, 1.0)
	_reading_audio_pitch = clampf(audio_pitch, 0.25, 1.0)
	_reading_audio_db = reading_audio_db if enabled else 0.0
	_update_breathing()

func is_reading_mode() -> bool:
	return _reading

func get_effective_regen_rate() -> float:
	var scale := _reading_regen_scale if _reading else 1.0
	return regen_rate * _regen_multiplier * scale

## 1.0 at normal stamina, up to low_step_time_scale at zero.
func get_step_time_scale() -> float:
	if not Features.stamina:
		return 1.0
	var limit := _low_limit()
	if limit <= 0.0 or _stamina >= limit:
		return 1.0
	var low := 1.0 - clampf(_stamina / limit, 0.0, 1.0)
	return lerpf(1.0, low_step_time_scale, low)

## 0.0 at/above the threshold, up to 1.0 at zero stamina.
func get_heaviness() -> float:
	if not Features.stamina:
		return 0.0
	var limit := _low_limit()
	if limit <= 0.0:
		return 0.0
	return 1.0 - clampf(_stamina / limit, 0.0, 1.0)

## Cost of the next normal step at the current quick/normal cadence.
func get_step_cost(multiplier: float = 1.0) -> float:
	if not Features.stamina:
		return 0.0
	var quick := _time_since_step < quick_step_interval
	var cost := quick_step_cost if quick else base_step_cost
	return cost * maxf(0.0, multiplier)

## Used by the big-step check: a big step is not attempted if the 2.5x cost
## would not fit in the current stamina bar.
func can_afford_step(multiplier: float = 1.0) -> bool:
	return not _exhausted and _stamina + 0.0001 >= get_step_cost(multiplier)

## Spend stamina for one successful step. Starts the catch-breath at zero.
## `multiplier` lets the controller charge 2.5x for a big step.
func consume_step(multiplier: float = 1.0) -> void:
	if not Features.stamina:
		_stamina = get_effective_max_stamina()
		_update_debug_bar()
		_update_breathing()
		return
	var cost := get_step_cost(multiplier)
	_stamina = clampf(_stamina - cost, 0.0, get_effective_max_stamina())
	_time_since_step = 0.0
	_check_exhaustion()
	_update_debug_bar()
	_update_breathing()

## Obstacle / trap penalty. Also restarts the regeneration delay.
func drain(amount: float) -> void:
	if not Features.stamina:
		return
	var loss := maxf(0.0, amount)
	if loss > 0.0:
		_stamina = maxf(0.0, _stamina - loss)
		_time_since_step = 0.0
		_check_exhaustion()
	_update_debug_bar()
	_update_breathing()

func reset_stamina() -> void:
	_stamina = get_effective_max_stamina()
	_time_since_step = 999.0
	_exhausted = false
	_exhaust_timer = 0.0
	_update_debug_bar()
	_update_breathing()

# --- Internals ------------------------------------------------------------

func _low_limit() -> float:
	# The authored 30/100 etc. scales with item-based max stamina changes.
	return low_threshold * _max_stamina_multiplier

func _check_exhaustion() -> void:
	if _stamina <= 0.0 and not _exhausted:
		_exhausted = true
		_exhaust_timer = catch_breath_time
		exhausted.emit()

func _update_debug_bar() -> void:
	if _stamina_bar == null:
		return
	# Nothing is on screen while the debug panel is hidden.
	if _debug_panel and not _debug_panel.visible:
		return
	_stamina_bar.max_value = get_effective_max_stamina()
	_stamina_bar.value = _stamina

func _update_breathing() -> void:
	if _breath_player == null:
		return

	var limit := _low_limit()
	var loud := 0.0
	if limit > 0.0 and _stamina < limit:
		loud = 1.0 - clampf(_stamina / limit, 0.0, 1.0)

	# Volume follows how close the player is to empty.
	_breath_player.volume_db = lerpf(breath_quiet_db, breath_max_db, loud) \
		+ _reading_audio_db
	_breath_player.pitch_scale = _reading_audio_pitch if _reading else 1.0
	if _breath_player.stream == null:
		return
	if loud > 0.01 and not _breath_player.playing:
		_breath_player.play()
	elif loud <= 0.01 and _breath_player.playing:
		_breath_player.stop()
