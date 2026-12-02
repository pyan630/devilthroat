extends Node3D
## Stepping prototype controller.
##
## The player never walks freely: every input climbs exactly one stair with the
## left or right foot, and the feet must alternate. Using the same foot twice in
## a row makes the player stumble and locks input for a moment.
##
## Stamina and darkness are separate systems (stamina.gd, darkness.gd); this
## script only wires their step hooks and the caught/restart flow.

# Shared stair dimensions (defined in stairs.gd so both scripts stay in sync).
const Stairs := preload("res://stairs.gd")

# --- Tuning ---------------------------------------------------------------
const STEP_TIME := 0.25           # seconds for one step animation
const STUMBLE_LOCKOUT := 0.6      # seconds of ignored input after a stumble
const STEP_LIFT := 0.06           # camera bob lift during a step (metres)
const STEP_TILT_DEG := 3.0        # camera roll toward the stepping foot
const STUMBLE_WOBBLE_DEG := 8.0   # camera roll during a stumble
const MOUSE_SENSITIVITY := 0.0025 # radians per pixel of mouse movement
const YAW_LIMIT := deg_to_rad(80.0)   # cannot spin fully around
const PITCH_LIMIT := deg_to_rad(70.0) # cannot flip over

enum Foot { LEFT, RIGHT }
enum State { IDLE, STEPPING, STUMBLING }

# Node references (filled in by @onready).
@onready var player: Node3D = $Player
@onready var head: Node3D = $Player/Head
@onready var camera_bob: Node3D = $Player/Head/CameraBob
@onready var feet: Node = $Player/Feet
@onready var stamina: Node = $Stamina
@onready var darkness: Node = $DarknessLayer
@onready var debug_label: Label = $UI/DebugLabel

# Runtime state.
var _step_count := 0
var _last_foot := -1               # -1 = no step taken yet
var _state := State.IDLE
var _yaw := 0.0
var _pitch := 0.0
var _start_position := Vector3.ZERO
var _skip_mouse_motion := false    # ignore the warp event when capturing
var _caught := false
var _head_base_position := Vector3.ZERO
var _step_tween: Tween
var _bob_tween: Tween
var _sag_tween: Tween

# --- Lifecycle ------------------------------------------------------------

func _ready() -> void:
	_start_position = player.position
	_head_base_position = head.position
	stamina.connect("exhausted", _on_stamina_exhausted)
	darkness.connect("caught", _on_darkness_caught)
	_capture_mouse()
	_update_debug_label()

func _unhandled_input(event: InputEvent) -> void:
	# Mouse look only while the cursor is captured.
	if event is InputEventMouseMotion and Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED:
		# Capturing warps the cursor to the window centre and can emit one
		# large motion event. Skip it so the view does not snap.
		if _skip_mouse_motion:
			_skip_mouse_motion = false
		else:
			_look(event.relative)
		return

	# Esc releases the mouse so the window can be used normally.
	if event.is_action_pressed("ui_cancel"):
		_release_mouse()
		return

	# While caught, any step button restarts even if the mouse is currently free.
	if _caught and (event.is_action_pressed("step_left") or event.is_action_pressed("step_right")):
		_restart_from_bottom()
		return

	# Clicking a released window captures the mouse again without taking a step.
	if event is InputEventMouseButton and event.pressed and Input.get_mouse_mode() != Input.MOUSE_MODE_CAPTURED:
		_capture_mouse()
		return

	# Left mouse / L1 = left foot, right mouse / L2 = right foot.
	# While caught, the same buttons restart the climb.
	if event.is_action_pressed("step_left"):
		if _caught:
			_restart_from_bottom()
		else:
			_request_step(Foot.LEFT)
	elif event.is_action_pressed("step_right"):
		if _caught:
			_restart_from_bottom()
		else:
			_request_step(Foot.RIGHT)

# --- Mouse look -----------------------------------------------------------

func _capture_mouse() -> void:
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	_skip_mouse_motion = true

func _release_mouse() -> void:
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)

func _look(relative: Vector2) -> void:
	_yaw -= relative.x * MOUSE_SENSITIVITY
	_pitch -= relative.y * MOUSE_SENSITIVITY
	_apply_look()

func _apply_look() -> void:
	# Clamp so the player can look around but never spin or flip fully.
	_yaw = clampf(_yaw, -YAW_LIMIT, YAW_LIMIT)
	_pitch = clampf(_pitch, -PITCH_LIMIT, PITCH_LIMIT)
	player.rotation.y = _yaw
	head.rotation.x = _pitch

# --- Stepping -------------------------------------------------------------

func _request_step(foot: int) -> void:
	# Ignore everything while stepping, stumbling, caught, exhausted, or at the top.
	if _caught:
		return
	if _state != State.IDLE or _step_count >= Stairs.STEP_COUNT:
		return
	if not bool(stamina.call("can_step")):
		return

	# Same foot twice in a row: stumble instead of climbing.
	if foot == _last_foot:
		_stumble(foot)
		return

	_perform_step(foot)

func _perform_step(foot: int) -> void:
	_state = State.STEPPING
	_step_count += 1
	_last_foot = foot
	_update_debug_label()

	# Spend stamina and push the darkness back. Low stamina makes this step
	# slower and heavier, but the step target itself is unchanged.
	stamina.call("consume_step")
	darkness.call("on_step_taken")
	var step_time: float = STEP_TIME * float(stamina.call("get_step_time_scale"))
	var heaviness: float = float(stamina.call("get_heaviness"))

	# Move exactly one stair up and one tread forward.
	var target := _start_position + Vector3(
		0.0,
		_step_count * Stairs.STEP_HEIGHT,
		-_step_count * Stairs.STEP_DEPTH
	)
	_step_tween = create_tween()
	_step_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_step_tween.tween_property(player, "position", target, step_time)
	_step_tween.finished.connect(_on_step_finished)

	_play_step_bob(foot, step_time, heaviness)
	feet.call("play_step", foot, step_time)

func _on_step_finished() -> void:
	if _state == State.STEPPING:
		_state = State.IDLE
	# The summit is safe: there are no more steps to push the darkness back.
	if _step_count >= Stairs.STEP_COUNT:
		darkness.call("set_paused", true)
	_update_debug_label()

func _play_step_bob(foot: int, duration: float, heaviness: float) -> void:
	# Normal steps keep the original lift/roll. Low-stamina steps take longer
	# and add a deeper downward dip on top of the step, making them feel heavy.
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()

	var tilt := deg_to_rad(STEP_TILT_DEG) * (1.0 if foot == Foot.LEFT else -1.0)
	_bob_tween = create_tween()
	_bob_tween.set_trans(Tween.TRANS_SINE)

	if heaviness <= 0.01:
		var half := duration * 0.5
		_bob_tween.tween_property(camera_bob, "position:y", STEP_LIFT, half)
		_bob_tween.parallel().tween_property(camera_bob, "rotation:z", tilt, half)
		_bob_tween.tween_property(camera_bob, "position:y", 0.0, half)
		_bob_tween.parallel().tween_property(camera_bob, "rotation:z", 0.0, half)
	else:
		var lift_time := duration * 0.35
		var dip_time := duration * 0.35
		var settle_time := duration - lift_time - dip_time
		var dip := -float(stamina.get("low_camera_dip")) * heaviness
		_bob_tween.tween_property(camera_bob, "position:y", STEP_LIFT, lift_time)
		_bob_tween.parallel().tween_property(camera_bob, "rotation:z", tilt, lift_time)
		_bob_tween.tween_property(camera_bob, "position:y", dip, dip_time)
		_bob_tween.parallel().tween_property(camera_bob, "rotation:z", 0.0, dip_time)
		_bob_tween.tween_property(camera_bob, "position:y", 0.0, settle_time)

# --- Stumble --------------------------------------------------------------

func _stumble(foot: int) -> void:
	_state = State.STUMBLING
	_update_debug_label()
	_play_stumble_wobble(foot)
	feet.call("play_stumble", foot)

	# Ignore all step input for the lockout period.
	await get_tree().create_timer(STUMBLE_LOCKOUT).timeout
	_state = State.IDLE
	_update_debug_label()

func _play_stumble_wobble(foot: int) -> void:
	# A quick side-to-side wobble with a small dip.
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()

	var direction := 1.0 if foot == Foot.LEFT else -1.0
	var angle := deg_to_rad(STUMBLE_WOBBLE_DEG) * direction
	_bob_tween = create_tween()
	_bob_tween.set_trans(Tween.TRANS_SINE)
	_bob_tween.tween_property(camera_bob, "rotation:z", angle, 0.08)
	_bob_tween.parallel().tween_property(camera_bob, "position:y", -STEP_LIFT, 0.08)
	_bob_tween.tween_property(camera_bob, "rotation:z", -angle * 0.8, 0.1)
	_bob_tween.parallel().tween_property(camera_bob, "position:y", 0.0, 0.1)
	_bob_tween.tween_property(camera_bob, "rotation:z", angle * 0.5, 0.1)
	_bob_tween.tween_property(camera_bob, "rotation:z", 0.0, 0.12)

# --- Stamina / darkness hooks --------------------------------------------

func _on_stamina_exhausted() -> void:
	# Forced catch-breath: sag the camera and hold it while stamina refills.
	if _sag_tween and _sag_tween.is_valid():
		_sag_tween.kill()

	var sag := float(stamina.get("exhausted_camera_sag"))
	var duration := float(stamina.get("catch_breath_time"))
	var sag_time := maxf(0.05, minf(0.25, duration * 0.3))
	_sag_tween = create_tween()
	_sag_tween.tween_property(head, "position:y",
		_head_base_position.y - sag, sag_time).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_sag_tween.tween_interval(maxf(0.1, duration - sag_time * 2.0))
	_sag_tween.tween_property(head, "position:y",
		_head_base_position.y, sag_time).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)

func _on_darkness_caught() -> void:
	_caught = true
	_state = State.IDLE
	_update_debug_label()

# --- Restart --------------------------------------------------------------

func _restart_from_bottom() -> void:
	# Kill any visual tweens so nothing overrides the reset transforms.
	if _step_tween and _step_tween.is_valid():
		_step_tween.kill()
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()
	if _sag_tween and _sag_tween.is_valid():
		_sag_tween.kill()

	player.position = _start_position
	head.position = _head_base_position
	camera_bob.position = Vector3.ZERO
	camera_bob.rotation = Vector3.ZERO

	_step_count = 0
	_last_foot = -1
	_state = State.IDLE
	_caught = false
	_yaw = 0.0
	_pitch = 0.0
	_apply_look()

	feet.call("reset_feet")
	stamina.call("reset_stamina")
	darkness.call("reset_darkness")

	_capture_mouse()
	_update_debug_label()

# --- Debug UI -------------------------------------------------------------

func _update_debug_label() -> void:
	var text := "Step %d / %d" % [_step_count, Stairs.STEP_COUNT]
	if _caught:
		text += "    CAUGHT"
	else:
		match _state:
			State.STUMBLING:
				text += "    STUMBLE - input locked"
			State.STEPPING:
				text += "    stepping %s" % ("left" if _last_foot == Foot.LEFT else "right")
			_:
				if _step_count >= Stairs.STEP_COUNT:
					text += "    TOP!"
				elif _last_foot == -1:
					text += "    next: either foot"
				else:
					text += "    next: %s" % ("right" if _last_foot == Foot.LEFT else "left")
	debug_label.text = text
