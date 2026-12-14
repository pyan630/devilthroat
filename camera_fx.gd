class_name CameraFx
extends Node
## Camera feedback: step bob, big-step lunge, FOV kick, shake and tilt resets.
##
## This node only moves the authored CameraBob/Camera transforms. Step rules and
## timing live in Stepping; CameraFx just plays the pose it is asked for.

const STEP_LIFT := 0.06           # camera bob lift during a step (metres)
const STEP_TILT_DEG := 3.0        # camera roll toward the stepping foot
const STUMBLE_WOBBLE_DEG := 8.0   # camera roll during a stumble

@export_group("Camera")
@export_group("Big step")
@export_range(0.0, 15.0, 0.1) var big_step_camera_lean_deg := 3.0

@export_group("Big step feel")
@export_range(0.0, 0.3, 0.01) var big_step_charge_dip := 0.045
@export_range(0.0, 0.3, 0.01) var big_step_charge_back := 0.05
@export_range(0.0, 0.5, 0.01) var big_step_camera_lunge_strength := 0.14
@export_range(0.0, 0.3, 0.01) var big_step_camera_dip := 0.11
@export_range(0.0, 10.0, 0.1) var big_step_camera_tilt_deg := 3.6
@export_range(0.0, 10.0, 0.1) var big_step_landing_lean_deg := 1.8
@export_range(0.0, 10.0, 0.1) var big_step_fov_kick := 3.0
@export_range(0.0, 0.5, 0.01) var big_step_camera_settle_time := 0.16

@export_group("Hit knockback")
## How far the head drops while sliding back after a hit (legs buckle), how
## far the view tips up and rolls, and how long it takes to stand back up.
@export_range(0.0, 0.8, 0.01) var knockback_dip := 0.32
@export_range(0.0, 30.0, 0.5) var knockback_look_up_deg := 9.0
@export_range(0.0, 30.0, 0.5) var knockback_roll_deg := 7.0
@export_range(0.0, 1.0, 0.01) var knockback_recover_time := 0.22

@export_group("References")
@export_node_path("Node") var refs_path: NodePath

var _refs: GameRefs
var _camera_bob: Node3D
var _camera: Camera3D
var _head: Node3D
var _head_base_position := Vector3.ZERO
var _camera_base_position := Vector3.ZERO
var _camera_base_rotation := Vector3.ZERO
var _base_fov := 60.0
var _fov_kick_active := false
var _bob_tween: Tween
var _sag_tween: Tween
var _fov_tween: Tween
var _charge_tween: Tween
var _hazard_shake := 0.0

func _ready() -> void:
	_refs = get_node_or_null(refs_path) as GameRefs
	_camera_bob = _refs.camera_bob
	_camera = _refs.camera
	_head = _refs.head
	_head_base_position = _head.position
	_base_fov = _camera.fov
	_camera_base_position = _camera.position
	_camera_base_rotation = _camera.rotation

# --- Frame shake ----------------------------------------------------------

func update_shake() -> void:
	if not Features.camera_effects:
		_camera.position = _camera_base_position
		_camera.rotation = _camera_base_rotation
		return
	if _hazard_shake > 0.0:
		var strength := _hazard_shake
		_camera.position = _camera_base_position + Vector3(
			randf_range(-0.032, 0.032),
			randf_range(-0.028, 0.028),
			0.0) * strength
		_camera.rotation = _camera_base_rotation + Vector3(
			randf_range(-0.012, 0.012),
			randf_range(-0.012, 0.012),
			randf_range(-0.02, 0.02)) * strength
	else:
		_camera.position = _camera_base_position
		_camera.rotation = _camera_base_rotation

func set_hazard_shake(strength: float) -> void:
	if not Features.camera_effects:
		_hazard_shake = 0.0
		return
	_hazard_shake = clampf(strength, 0.0, 1.0)

## Cancel the hazard shake and return the Camera3D to its neutral transform.
func clear_shake() -> void:
	_hazard_shake = 0.0
	_camera.position = _camera_base_position
	_camera.rotation = _camera_base_rotation

# --- Step bob -------------------------------------------------------------

func play_step_bob(foot: int, duration: float, heaviness: float,
		is_big_step: bool) -> void:
	if not Features.camera_effects:
		_camera_bob.position = Vector3.ZERO
		_camera_bob.rotation = Vector3.ZERO
		reset_fov()
		return
	# Big strides get a lunge: push forward/up, then dip and settle heavily.
	if is_big_step:
		play_big_step_bob(foot, duration)
		return

	# Normal steps keep the original lift/roll. Low-stamina steps take longer
	# and add a deeper downward dip on top of the step, making them feel heavy.
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()

	var tilt := deg_to_rad(STEP_TILT_DEG) * (1.0 if foot == 0 else -1.0)
	_bob_tween = create_tween()
	_bob_tween.set_trans(Tween.TRANS_SINE)

	if heaviness <= 0.01:
		var half := duration * 0.5
		_bob_tween.tween_property(_camera_bob, "position:y", STEP_LIFT, half)
		_bob_tween.parallel().tween_property(_camera_bob, "rotation:z", tilt, half)
		_bob_tween.tween_property(_camera_bob, "position:y", 0.0, half)
		_bob_tween.parallel().tween_property(_camera_bob, "rotation:z", 0.0, half)
	else:
		var lift_time := duration * 0.35
		var dip_time := duration * 0.35
		var settle_time := duration - lift_time - dip_time
		var dip := -_refs.stamina.low_camera_dip * heaviness
		_bob_tween.tween_property(_camera_bob, "position:y", STEP_LIFT, lift_time)
		_bob_tween.parallel().tween_property(_camera_bob, "rotation:z", tilt, lift_time)
		_bob_tween.tween_property(_camera_bob, "position:y", dip, dip_time)
		_bob_tween.parallel().tween_property(_camera_bob, "rotation:z", 0.0, dip_time)
		_bob_tween.tween_property(_camera_bob, "position:y", 0.0, settle_time)

func play_big_step_bob(foot: int, duration: float) -> void:
	if not Features.camera_effects:
		_camera_bob.position = Vector3.ZERO
		_camera_bob.rotation = Vector3.ZERO
		reset_fov()
		return
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()
	reset_fov()

	var side := 1.0 if foot == 0 else -1.0
	var tilt := deg_to_rad(big_step_camera_tilt_deg) * side
	var forward := -big_step_camera_lunge_strength
	var push_time := duration * 0.55
	var dip_time := duration - push_time
	var settle := big_step_camera_settle_time
	var push_pitch := deg_to_rad(-big_step_camera_lean_deg * 0.8)
	var land_pitch := deg_to_rad(big_step_landing_lean_deg)

	_bob_tween = create_tween()
	_bob_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_bob_tween.tween_property(_camera_bob, "position",
		Vector3(0.0, big_step_camera_lunge_strength * 0.7, forward), push_time)
	_bob_tween.parallel().tween_property(_camera_bob, "rotation:x", push_pitch, push_time)
	_bob_tween.parallel().tween_property(_camera_bob, "rotation:z", tilt, push_time)
	_bob_tween.tween_property(_camera_bob, "position",
		Vector3(0.0, -big_step_camera_dip, 0.0), dip_time)
	_bob_tween.parallel().tween_property(_camera_bob, "rotation:x", land_pitch, dip_time)
	_bob_tween.parallel().tween_property(_camera_bob, "rotation:z", tilt * 0.45, dip_time)
	_bob_tween.tween_property(_camera_bob, "position", Vector3.ZERO, settle) \
		.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_bob_tween.parallel().tween_property(_camera_bob, "rotation:x", 0.0, settle)
	_bob_tween.parallel().tween_property(_camera_bob, "rotation:z", 0.0, settle)

	if absf(big_step_fov_kick) > 0.01 and not _fov_kick_active:
		_base_fov = _camera.fov
		_fov_kick_active = true
		_fov_tween = create_tween()
		_fov_tween.tween_property(_camera, "fov", _base_fov + big_step_fov_kick,
			duration * 0.55).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
		_fov_tween.tween_property(_camera, "fov", _base_fov,
			duration * 0.45).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
		_fov_tween.finished.connect(_on_fov_kick_finished, CONNECT_ONE_SHOT)

func reset_fov() -> void:
	if _fov_kick_active:
		if _fov_tween and _fov_tween.is_valid():
			_fov_tween.kill()
		_fov_tween = null
		_fov_kick_active = false
		if _camera:
			_camera.fov = _base_fov

func _on_fov_kick_finished() -> void:
	_fov_tween = null
	_fov_kick_active = false

## Manual FOV change from the debug menu. Cancels an in-flight kick first.
func set_manual_fov(value: float) -> void:
	reset_fov()
	_base_fov = value
	if _camera:
		_camera.fov = value

# --- Hold / big-step charge pose -----------------------------------------

func begin_charge_lean() -> void:
	if not Features.camera_effects:
		_camera_bob.position = Vector3.ZERO
		_camera_bob.rotation = Vector3.ZERO
		return
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()
	reset_fov()
	_camera_bob.position = Vector3.ZERO
	_camera_bob.rotation = Vector3.ZERO
	_charge_tween = create_tween()
	_charge_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_charge_tween.tween_property(_camera_bob, "rotation:x",
		deg_to_rad(big_step_camera_lean_deg), 0.15)
	_charge_tween.parallel().tween_property(_camera_bob, "position:y",
		-big_step_charge_dip, 0.15)
	_charge_tween.parallel().tween_property(_camera_bob, "position:z",
		big_step_charge_back, 0.15)

func cancel_charge_pose() -> void:
	if _charge_tween and _charge_tween.is_valid():
		_charge_tween.kill()
	_charge_tween = null

func end_hold_cue_pose() -> void:
	cancel_charge_pose()
	_camera_bob.position = Vector3.ZERO
	_camera_bob.rotation = Vector3.ZERO

# --- Stumble / slip / hit -------------------------------------------------

func play_stumble_wobble(foot: int, strength: float = 1.0) -> void:
	if not Features.camera_effects:
		return
	# A quick side-to-side wobble with a small dip.
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()

	var direction := 1.0 if foot == 0 else -1.0
	var scale := clampf(strength, 0.0, 1.0)
	var angle := deg_to_rad(STUMBLE_WOBBLE_DEG) * direction * scale
	_bob_tween = create_tween()
	_bob_tween.set_trans(Tween.TRANS_SINE)
	_bob_tween.tween_property(_camera_bob, "rotation:z", angle, 0.08)
	_bob_tween.parallel().tween_property(_camera_bob, "position:y",
		-STEP_LIFT * scale, 0.08)
	_bob_tween.tween_property(_camera_bob, "rotation:z", -angle * 0.8, 0.1)
	_bob_tween.parallel().tween_property(_camera_bob, "position:y", 0.0, 0.1)
	_bob_tween.tween_property(_camera_bob, "rotation:z", angle * 0.5, 0.1)
	_bob_tween.tween_property(_camera_bob, "rotation:z", 0.0, 0.12)

func play_slip_camera(foot: int) -> void:
	if not Features.camera_effects:
		return
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()
	var direction := 1.0 if foot == 0 else -1.0
	_bob_tween = create_tween()
	_bob_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_bob_tween.tween_property(_camera_bob, "position:y", -0.24, 0.08)
	_bob_tween.parallel().tween_property(_camera_bob, "rotation:z",
		deg_to_rad(17.0) * direction, 0.08)
	_bob_tween.parallel().tween_property(_camera_bob, "rotation:x",
		deg_to_rad(-7.0), 0.08)
	_bob_tween.tween_property(_camera_bob, "position:y", -0.05, 0.2)
	_bob_tween.parallel().tween_property(_camera_bob, "rotation:z",
		deg_to_rad(-4.0) * direction, 0.2)
	_bob_tween.parallel().tween_property(_camera_bob, "rotation:x", 0.0, 0.2)
	_bob_tween.tween_property(_camera_bob, "position:y", 0.0, 0.22)
	_bob_tween.parallel().tween_property(_camera_bob, "rotation:z", 0.0, 0.22)

## Knocked back down the stairs: the head drops (legs buckle), the view tips
## up and rolls a little, then recovers as the slide ends.
func play_knockback_fall(duration: float) -> void:
	if not Features.camera_effects:
		return
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()
	var down := maxf(0.08, duration * 0.35)
	var hold := maxf(0.0, duration - down)
	_bob_tween = create_tween()
	_bob_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_bob_tween.tween_property(_camera_bob, "position:y", -knockback_dip, down)
	_bob_tween.parallel().tween_property(_camera_bob, "rotation:x",
		deg_to_rad(knockback_look_up_deg), down)
	_bob_tween.parallel().tween_property(_camera_bob, "rotation:z",
		deg_to_rad(knockback_roll_deg), down)
	_bob_tween.tween_property(_camera_bob, "rotation:z",
		deg_to_rad(-knockback_roll_deg * 0.4), hold * 0.6)
	_bob_tween.set_ease(Tween.EASE_IN_OUT)
	_bob_tween.tween_property(_camera_bob, "position:y", 0.0,
		hold * 0.4 + knockback_recover_time)
	_bob_tween.parallel().tween_property(_camera_bob, "rotation:x", 0.0,
		hold * 0.4 + knockback_recover_time)
	_bob_tween.parallel().tween_property(_camera_bob, "rotation:z", 0.0,
		hold * 0.4 + knockback_recover_time)

func play_camera_jolt() -> void:
	if not Features.camera_effects:
		return
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()

	_bob_tween = create_tween()
	_bob_tween.set_trans(Tween.TRANS_SINE)
	_bob_tween.tween_property(_camera_bob, "position:y", -0.12, 0.08)
	_bob_tween.parallel().tween_property(_camera_bob, "rotation:z", deg_to_rad(10.0), 0.08)
	_bob_tween.tween_property(_camera_bob, "position:y", 0.0, 0.18)
	_bob_tween.parallel().tween_property(_camera_bob, "rotation:z", 0.0, 0.18)

# --- Catch-breath sag -----------------------------------------------------

func on_stamina_exhausted() -> void:
	if not Features.camera_effects:
		return
	# Forced catch-breath: sag the camera and hold it while stamina refills.
	if _sag_tween and _sag_tween.is_valid():
		_sag_tween.kill()

	var sag := _refs.stamina.exhausted_camera_sag
	var duration := _refs.stamina.catch_breath_time
	var sag_time := maxf(0.05, minf(0.25, duration * 0.3))
	_sag_tween = create_tween()
	_sag_tween.tween_property(_head, "position:y",
		_head_base_position.y - sag, sag_time).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_sag_tween.tween_interval(maxf(0.1, duration - sag_time * 2.0))
	_sag_tween.tween_property(_head, "position:y",
		_head_base_position.y, sag_time).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)

# --- Shrine / restart poses ----------------------------------------------

## Prepare for the shrine's forced camera turn, keeping the current roll.
func prepare_for_shrine() -> void:
	reset_fov()
	if _sag_tween and _sag_tween.is_valid():
		_sag_tween.kill()
	_head.position = _head_base_position
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()
	# The camera shake lives on the Camera3D child, not on CameraBob.
	clear_shake()
	var roll := _camera_bob.rotation.z
	_camera_bob.position = Vector3.ZERO
	_camera_bob.rotation = Vector3(0.0, 0.0, roll)

## Final forced level pose used before shrine control resumes or after a restart.
func finish_shrine_camera() -> void:
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()
	if _charge_tween and _charge_tween.is_valid():
		_charge_tween.kill()
	clear_shake()
	_head.position = _head_base_position
	_camera_bob.position = Vector3.ZERO
	_camera_bob.rotation = Vector3.ZERO

## Neutral pose for a respawn or debug teleport.
func prepare_for_restart() -> void:
	reset_fov()
	clear_shake()
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()
	if _sag_tween and _sag_tween.is_valid():
		_sag_tween.kill()
	_head.position = _head_base_position
	_camera_bob.position = Vector3.ZERO
	_camera_bob.rotation = Vector3.ZERO
	clear_shake()
