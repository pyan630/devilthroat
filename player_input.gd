class_name PlayerInput
extends Node
## Raw step-button, hold, brace, roll and mouse-capture input.
##
## This node owns the button state machine. Stepping owns what a press means;
## Lanes owns look state. Main routes events here after debug and shrine modal
## input have had their turn.

enum Foot { LEFT, RIGHT }

@export_group("Input assist")
## A click this long into a normal step finishes it immediately and starts the
## next step. Earlier clicks are mashed and dropped.
@export_range(0.0, 1.0, 0.01) var interrupt_after := 0.1
## A second mash inside this window becomes a real stumble.
@export_range(0.0, 5.0, 0.05) var mash_repeat_window := 1.0
## Both buttons held while the first is released inside this window is a roll,
## not a brace.
@export_range(0.0, 0.5, 0.01) var roll_window := 0.12

@export_group("Brace")
## Normal brace wind-up before the brace counts as active. Anchor Boots skip it.
@export_range(0.0, 0.5, 0.01) var brace_windup := 0.12

@export_group("References")
@export_node_path("Node") var refs_path: NodePath
@export_node_path("Node") var main_path: NodePath
@export_node_path("Node") var lanes_path: NodePath
@export_node_path("Node") var camera_fx_path: NodePath

var _refs: GameRefs
var _main: GameHost
var _lanes: Lanes
var _camera_fx: CameraFx

var _left_held := false
var _right_held := false
var _hold_active := false
var _hold_foot := -1
var _hold_time := 0.0
var _brace_active := false
var _brace_pending := false
var _brace_windup_done := false
var _brace_windup_left := 0.0
var _skip_mouse_motion := false # ignore the warp event when capturing
var _clock := 0.0

## A normal click made while a step is playing.
var _step_click_foot := -1
var _step_click_time := 0.0
var _step_click_step := -1

## Roll second button: held or released after the first button's step starts.
var _step_press_foot := -1
var _step_press_time := 0.0
var _step_press_held := false
var _step_press_roll_second := false

var _roll_pending := false
var _roll_first := -1
var _roll_second := -1
var _roll_left := 0.0

var _mash_last_time := -100.0
var _mash_warning_count := 0
var _mash_stumble_count := 0
var _scuff_player: AudioStreamPlayer

var _base_interrupt_after := 0.1
var _base_mash_repeat_window := 1.0
var _base_roll_window := 0.12
var _last_input_assist := true

func _ready() -> void:
	_base_interrupt_after = interrupt_after
	_base_mash_repeat_window = mash_repeat_window
	_base_roll_window = roll_window
	_refs = get_node_or_null(refs_path) as GameRefs
	_main = get_node_or_null(main_path) as GameHost
	_lanes = get_node_or_null(lanes_path) as Lanes
	_camera_fx = get_node_or_null(camera_fx_path) as CameraFx
	_make_scuff_player()
	_sync_input_assist()

# --- Frame update ---------------------------------------------------------

func update(delta: float) -> void:
	_sync_input_assist()
	_clock += delta
	if _roll_pending:
		if _left_held and _right_held:
			_roll_left = maxf(0.0, _roll_left - delta)
			if _roll_left <= 0.0:
				_roll_pending = false
				_cancel_hold_for_brace()
				_maybe_activate_brace()
		else:
			_roll_pending = false
	if _brace_pending and not _brace_active:
		if _brace_windup_left > 0.0:
			_brace_windup_left = maxf(0.0, _brace_windup_left - delta)
			if _brace_windup_left <= 0.0:
				_brace_windup_done = true
				_maybe_activate_brace()
	if _hold_active:
		_hold_time += delta
		_main.update_hold_charge(_hold_foot, _hold_time)
	_resolve_step_edges()

func get_effective_interrupt_after() -> float:
	return interrupt_after if Features.input_assist else 0.0

func get_effective_mash_repeat_window() -> float:
	return mash_repeat_window if Features.input_assist else 0.0

func get_effective_roll_window() -> float:
	return roll_window if Features.input_assist else 0.0

func get_mash_warning_count() -> int:
	return _mash_warning_count

func get_mash_stumble_count() -> int:
	return _mash_stumble_count

func _sync_input_assist() -> void:
	if Features.input_assist == _last_input_assist:
		return
	_last_input_assist = Features.input_assist
	if _last_input_assist:
		interrupt_after = _base_interrupt_after
		mash_repeat_window = _base_mash_repeat_window
		roll_window = _base_roll_window
	else:
		interrupt_after = 0.0
		mash_repeat_window = 0.0
		roll_window = 0.0

# --- Public state ---------------------------------------------------------

func is_holding() -> bool:
	return _hold_active

func is_bracing() -> bool:
	return _brace_active

func is_left_held() -> bool:
	return _left_held

func is_right_held() -> bool:
	return _right_held

func get_hold_foot() -> int:
	return _hold_foot

# --- Event routing --------------------------------------------------------

## Returns true when the event was consumed.
func handle_event(event: InputEvent) -> bool:
	# Mouse look only while the cursor is captured.
	if event is InputEventMouseMotion and Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED:
		# Capturing warps the cursor to the window centre and can emit one
		# large motion event. Skip it so the view does not snap.
		if _skip_mouse_motion:
			_skip_mouse_motion = false
		else:
			_lanes.look(event.relative)
		return true

	# Esc releases the mouse so the window can be used normally.
	if event.is_action_pressed("ui_cancel"):
		release_mouse()
		return true

	# While caught, any step button restarts even if the mouse is currently free.
	if _main.is_caught() and (event.is_action_pressed("step_left")
			or event.is_action_pressed("step_right")):
		_main.restart_after_caught()
		return true

	# Clicking a released window captures the mouse again without taking a step.
	if event is InputEventMouseButton and event.pressed \
			and Input.get_mouse_mode() != Input.MOUSE_MODE_CAPTURED:
		capture_mouse()
		return true

	# Left mouse / L1 = left foot, right mouse / R1 = right foot.
	# Press starts a charge; release performs the step. Holding both is reserved
	# for bracing and must never become a big step.
	if event.is_action_pressed("step_left"):
		if _main.is_caught():
			_main.restart_after_caught()
		else:
			press_foot(Foot.LEFT)
		return true
	if event.is_action_pressed("step_right"):
		if _main.is_caught():
			_main.restart_after_caught()
		else:
			press_foot(Foot.RIGHT)
		return true
	if event.is_action_released("step_left"):
		release_foot(Foot.LEFT)
		return true
	if event.is_action_released("step_right"):
		release_foot(Foot.RIGHT)
		return true
	return false

# --- Mouse capture --------------------------------------------------------

func capture_mouse() -> void:
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	_skip_mouse_motion = true

func release_mouse() -> void:
	# Releasing the cursor always abandons a held stride/foot charge.
	cancel_hold()
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)

# --- Press / release ------------------------------------------------------

func press_foot(foot: int) -> void:
	if foot == Foot.LEFT:
		if _left_held:
			return
		_left_held = true
	else:
		if _right_held:
			return
		_right_held = true

	# Both buttons: a quick first-button release is a roll; holding both past
	# the roll window is a brace. Wind the brace immediately so it can become
	# active at max(roll_window, brace_windup), not after the roll window.
	if _left_held and _right_held:
		_roll_first = Foot.RIGHT if foot == Foot.LEFT else Foot.LEFT
		_roll_second = foot
		_roll_left = get_effective_roll_window()
		_start_brace_pending()
		if _roll_left <= 0.0:
			_roll_pending = false
			_cancel_hold_for_brace()
			_maybe_activate_brace()
		else:
			_roll_pending = true
		return

	if _main.is_caught() or _main.is_shrine_active() \
			or _main.get_step_count() >= Stairs.STEP_COUNT:
		return

	if _main.get_state() == 2: # STUMBLING
		return
	if _main.get_state() == 1: # STEPPING
		if not Features.input_assist:
			return
		# Remember the click until release; it is never played after this step.
		_step_click_foot = foot
		_step_click_time = _clock
		_step_click_step = _main.get_step_count()
		return
	if _hold_active:
		return
	_start_hold(foot)

func release_foot(foot: int) -> void:
	if foot == Foot.LEFT:
		_left_held = false
	else:
		_right_held = false

	if _roll_pending:
		if foot == _roll_first:
			_roll_pending = false
			_roll_left = 0.0
			_cancel_brace_for_roll()
			_release_roll_first()
			return
		if foot == _roll_second:
			# The second button was released first: no roll and no brace.
			_roll_pending = false
			_roll_left = 0.0
			_cancel_brace_for_roll()
			_refs.events.debug_refresh_requested.emit()
			return

	# After a brace, releasing one or both buttons must not turn into a step.
	if _brace_active or _brace_pending or _brace_windup_left > 0.0:
		if not _left_held and not _right_held:
			_brace_active = false
			_brace_pending = false
			_brace_windup_done = false
			_brace_windup_left = 0.0
		elif _brace_pending or _brace_windup_left > 0.0:
			# A pending brace needs both buttons; a release before activation
			# cancels it rather than letting one held button brace alone.
			_brace_active = false
			_brace_pending = false
			_brace_windup_done = false
			_brace_windup_left = 0.0
		_refs.events.debug_refresh_requested.emit()
		return

	# The roll's second button is a held continuation of the first step.
	if _step_press_foot == foot:
		var roll_second := _step_press_roll_second
		_step_press_foot = -1
		_step_press_held = false
		_step_press_roll_second = false
		if roll_second and Features.input_assist:
			if _main.get_state() == 1 and _main.interrupt_step_now():
				_main.request_step(foot, false)
			elif _main.get_state() == 0:
				_main.request_step(foot, false)
		return

	# A click made while a normal step is playing.
	if _step_click_foot == foot:
		var step_number := _step_click_step
		_step_click_foot = -1
		_step_click_step = -1
		if not Features.input_assist or _main.get_state() != 1 \
				or _main.get_step_count() != step_number:
			return
		if _main.is_big_step() \
				or _main.get_step_elapsed() < get_effective_interrupt_after():
			_mash(foot)
			return
		if _main.interrupt_step_now():
			_main.request_step(foot, false)
		return

	if not _hold_active or _hold_foot != foot:
		return

	var held_for := _hold_time
	var hold_needed := _main.get_hold_needed()
	_hold_active = false
	_hold_foot = -1
	_hold_time = 0.0
	_main.end_hold_cue(false)
	_refs.events.debug_refresh_requested.emit()

	if _main.is_caught() or _main.is_shrine_active():
		_refs.feet.cancel_charge()
		return
	if _main.get_state() != 0 or _main.get_step_count() >= Stairs.STEP_COUNT:
		_refs.feet.cancel_charge()
		return
	_main.request_step(foot, held_for >= hold_needed)

# --- Brace / roll helpers -------------------------------------------------

func _start_brace_pending() -> void:
	_brace_pending = true
	_brace_windup_done = false
	_brace_active = false
	if _refs.upgrades.has_instant_brace():
		_brace_active = true
		_brace_pending = false
		_brace_windup_done = true
		_brace_windup_left = 0.0
	else:
		_brace_windup_left = brace_windup
		if _brace_windup_left <= 0.0:
			_brace_windup_done = true
	_refs.events.debug_refresh_requested.emit()

func _maybe_activate_brace() -> void:
	if not _brace_pending or _brace_active:
		return
	if _brace_windup_done and not _roll_pending:
		_brace_active = true
		_brace_pending = false
		_refs.events.debug_refresh_requested.emit()

func _cancel_hold_for_brace() -> void:
	if not _hold_active:
		return
	_hold_active = false
	_hold_foot = -1
	_hold_time = 0.0
	_main.end_hold_cue(false)

func _cancel_brace_for_roll() -> void:
	_brace_active = false
	_brace_pending = false
	_brace_windup_done = false
	_brace_windup_left = 0.0

func _release_roll_first() -> void:
	var first := _roll_first
	var second := _roll_second
	_roll_first = -1
	_roll_second = -1
	if _hold_active and _hold_foot == first:
		var held_for := _hold_time
		var hold_needed := _main.get_hold_needed()
		_hold_active = false
		_hold_foot = -1
		_hold_time = 0.0
		_main.end_hold_cue(false)
		if _main.get_state() == 0 and not _main.is_caught() \
				and not _main.is_shrine_active() \
				and _main.get_step_count() < Stairs.STEP_COUNT:
			_main.request_step(first, held_for >= hold_needed)
	# The second button remains a normal hold/step after the roll.
	if second >= 0 and (_left_held if second == Foot.LEFT else _right_held):
		if _main.get_state() == 1:
			_step_press_foot = second
			_step_press_time = _clock
			_step_press_held = true
			_step_press_roll_second = true
		elif _main.get_state() == 0:
			_start_hold(second)
	_refs.events.debug_refresh_requested.emit()

# --- Step edges / mash ----------------------------------------------------

func _start_hold(foot: int) -> void:
	if _hold_active or _main.get_state() != 0:
		return
	if _brace_active or _brace_pending or _brace_windup_left > 0.0 \
			or _roll_pending:
		return
	if _main.is_caught() or _main.is_shrine_active() \
			or _main.get_step_count() >= Stairs.STEP_COUNT:
		return
	if not _main.can_step():
		return
	_hold_active = true
	_hold_foot = foot
	_hold_time = 0.0
	_main.begin_hold_cue(foot)
	_refs.events.debug_refresh_requested.emit()

func _resolve_step_edges() -> void:
	var state := _main.get_state()
	if _step_click_foot >= 0 and state != 1:
		# The click was not released before the step ended. Never save it.
		_step_click_foot = -1
		_step_click_step = -1
	if _step_press_held:
		if state == 2 or _main.is_caught() or _main.is_shrine_active() \
				or _main.get_step_count() >= Stairs.STEP_COUNT:
			_step_press_held = false
			_step_press_foot = -1
			_step_press_roll_second = false
		elif state == 0 and not (_brace_active or _brace_pending
				or _brace_windup_left > 0.0 or _roll_pending):
			var foot := _step_press_foot
			_step_press_held = false
			_step_press_foot = -1
			_step_press_roll_second = false
			_start_hold(foot)

func _mash(foot: int) -> void:
	if mash_repeat_window > 0.0 and _mash_last_time >= 0.0 \
			and _clock - _mash_last_time <= mash_repeat_window:
		_mash_last_time = -100.0
		_mash_stumble_count += 1
		_main.force_stumble(foot)
		_refs.events.debug_refresh_requested.emit()
		return
	_mash_last_time = _clock
	_mash_warning_count += 1
	# Drop the click, warn with a light wobble/scuff, and let the next step use
	# either foot without turning into a same-foot stumble.
	_main.allow_any_foot_once()
	if _camera_fx:
		_camera_fx.play_stumble_wobble(foot, 0.3)
	_play_scuff()
	_refs.events.debug_refresh_requested.emit()

# --- Scuff audio ----------------------------------------------------------

func _play_scuff() -> void:
	if _scuff_player:
		_scuff_player.play()

func _make_scuff_player() -> void:
	_scuff_player = AudioStreamPlayer.new()
	_scuff_player.name = "InputScuff"
	_scuff_player.volume_db = -18.0
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = 22050
	wav.stereo = false
	var frames := int(wav.mix_rate * 0.09)
	var data := PackedByteArray()
	data.resize(frames * 2)
	var rng := RandomNumberGenerator.new()
	rng.seed = 0x5C0FF
	for i in frames:
		var t := float(i) / float(frames)
		var envelope := pow(1.0 - t, 2.5)
		var sample := rng.randf_range(-1.0, 1.0) * envelope * 0.22
		data.encode_s16(i * 2, int(clampf(sample, -1.0, 1.0) * 32767.0))
	wav.data = data
	_scuff_player.stream = wav
	add_child(_scuff_player)

# --- Cancel ---------------------------------------------------------------

func cancel_hold() -> void:
	_lanes.cancel_recenter()
	_hold_active = false
	_hold_foot = -1
	_hold_time = 0.0
	_left_held = false
	_right_held = false
	_brace_active = false
	_brace_pending = false
	_brace_windup_done = false
	_brace_windup_left = 0.0
	_step_click_foot = -1
	_step_click_step = -1
	_step_press_foot = -1
	_step_press_held = false
	_step_press_roll_second = false
	_roll_pending = false
	_roll_left = 0.0
	_mash_last_time = -100.0
	_main.end_hold_cue()
