class_name Lanes
extends Node
## Look direction and lane state.
##
## The player never walks freely: yaw picks one of three lanes, and a successful
## step slides the body into the previewed lane. Gamepad look is processed here;
## PlayerInput owns the mouse-look event routing.

signal lanes_changed

const MOUSE_SENSITIVITY := 0.0025 # radians per pixel of mouse movement
const YAW_LIMIT := deg_to_rad(80.0)   # cannot spin fully around
const PITCH_LIMIT := deg_to_rad(70.0) # cannot flip over

enum Lane { LEFT, CENTER, RIGHT }

@export_group("Lanes")
## Horizontal spacing between lane centres. The stairs are 2.6 m wide.
@export_range(0.2, 1.2, 0.01) var lane_width := 0.8
## Yaw inside this half-angle stays in the current lane.
@export_range(0.0, 45.0, 0.5) var lane_look_deadzone_deg := 15.0
## Gentle yaw recentre after a lane-changing step.
@export_range(0.05, 2.0, 0.01) var lane_recenter_time := 0.55
@export_range(0.0, 10.0, 0.01) var gamepad_look_speed := 2.2
@export_range(0.0, 1.0, 0.01) var gamepad_look_deadzone := 0.2

@export_group("Camera")
## Negative looks down; positive looks up.
@export_range(-30.0, 30.0, 0.5) var camera_default_pitch_deg := -11.0

@export_group("References")
@export_node_path("Node") var refs_path: NodePath
@export_node_path("Node") var fork_path: NodePath

var _refs: GameRefs
var _fork: ForkManager
var _yaw := 0.0
var _pitch := 0.0
var _start_position := Vector3.ZERO
var _lane := int(Lane.CENTER)
var _aim_lane := int(Lane.CENTER)
var _lane_recenter_tween: Tween

func _ready() -> void:
	_refs = get_node_or_null(refs_path) as GameRefs
	_fork = get_node_or_null(fork_path) as ForkManager
	_start_position = _refs.player.position
	apply_look()

# --- Look -----------------------------------------------------------------

func look(relative: Vector2) -> void:
	cancel_recenter()
	_yaw -= relative.x * MOUSE_SENSITIVITY
	_pitch -= relative.y * MOUSE_SENSITIVITY
	apply_look()

func apply_look() -> void:
	# Clamp so the player can look around but never spin or flip fully.
	_yaw = clampf(_yaw, -YAW_LIMIT, YAW_LIMIT)
	_pitch = clampf(_pitch, -PITCH_LIMIT, PITCH_LIMIT)
	_refs.player.rotation.y = _yaw
	_refs.head.rotation.x = _pitch + deg_to_rad(camera_default_pitch_deg)

func update_gamepad_look(delta: float) -> void:
	var stick := Vector2(
		Input.get_joy_axis(0, JOY_AXIS_RIGHT_X),
		Input.get_joy_axis(0, JOY_AXIS_RIGHT_Y))
	if stick.length() <= gamepad_look_deadzone:
		return
	cancel_recenter()
	_yaw -= stick.x * gamepad_look_speed * delta
	_pitch -= stick.y * gamepad_look_speed * delta
	apply_look()

func is_looking_past_deadzone() -> bool:
	return absf(rad_to_deg(_yaw)) > lane_look_deadzone_deg

# --- Lane state -----------------------------------------------------------

func lane_offset(lane: int) -> float:
	# Inside a fork the locked side owns the X offset. Each path has inner and
	# outer lanes, so looking can still change lanes but never cross the wall.
	if _fork and _fork.is_path_locked():
		return _fork.get_path_lane_x(_fork.get_active_side(), lane)
	return (float(clampi(lane, Lane.LEFT, Lane.RIGHT)) - 1.0) * lane_width

func lane_name(lane: int) -> String:
	if _fork and _fork.is_path_locked():
		return _fork.get_path_lane_name(_fork.get_active_side(), lane)
	match clampi(lane, Lane.LEFT, Lane.RIGHT):
		Lane.LEFT:
			return "LEFT"
		Lane.RIGHT:
			return "RIGHT"
		_:
			return "CENTER"

## The lane previewed for the next step; at most one lane from the current one.
func target_lane_for_look() -> int:
	# Path locking keeps the side, but the inner/outer lane still follows look.
	if _fork and _fork.is_path_locked():
		return _fork.get_path_lane_for_look(_fork.get_active_side(), _lane,
			get_yaw_degrees())
	var yaw_deg := rad_to_deg(_yaw)
	var target := _lane
	if yaw_deg > lane_look_deadzone_deg:
		target -= 1
	elif yaw_deg < -lane_look_deadzone_deg:
		target += 1
	return clampi(target, Lane.LEFT, Lane.RIGHT)

## X offset for a previewed step. On the entry step this resolves the fork's
## inner lane before the side actually locks, so the target outline and the
## charging foot point at the stair the player will land on.
func step_lane_offset(target_step: int, lane: int) -> float:
	if _fork:
		var preview: float = _fork.get_preview_lane_offset(
			target_step, _lane, lane, get_yaw_degrees())
		if not is_nan(preview):
			return preview
	return lane_offset(lane)

func get_yaw_degrees() -> float:
	return rad_to_deg(_yaw)

## Probe/debug hook: aim the view without synthesising mouse motion.
func set_look_yaw_degrees(yaw_degrees: float) -> void:
	cancel_recenter()
	_yaw = deg_to_rad(yaw_degrees)
	apply_look()

## Probe/debug hook: point the camera at a world position (body, shrine, etc.).
func aim_at_point(point: Vector3) -> void:
	if _refs == null or _refs.head == null:
		return
	cancel_recenter()
	var head_position: Vector3 = _refs.head.global_position
	var to := point - head_position
	var horizontal := Vector2(to.x, to.z).length()
	_yaw = atan2(-to.x, -to.z)
	var target_pitch := atan2(to.y, maxf(0.001, horizontal))
	_pitch = target_pitch - deg_to_rad(camera_default_pitch_deg)
	apply_look()

## Yaw and pitch (radians, as stored here) that would point the view at a
## world position.
func look_angles_to(point: Vector3) -> Vector2:
	if _refs == null or _refs.head == null:
		return Vector2(_yaw, _pitch)
	var to := point - _refs.head.global_position
	var horizontal := Vector2(to.x, to.z).length()
	return Vector2(atan2(-to.x, -to.z),
		atan2(to.y, maxf(0.001, horizontal)) - deg_to_rad(camera_default_pitch_deg))

func get_look_angles() -> Vector2:
	return Vector2(_yaw, _pitch)

## Set the view (yaw, pitch in radians); clamped like mouse look.
func set_look_angles(angles: Vector2) -> void:
	cancel_recenter()
	_yaw = angles.x
	_pitch = angles.y
	apply_look()

func get_current_lane() -> int:
	return _lane

func set_current_lane(lane: int) -> void:
	_lane = clampi(lane, Lane.LEFT, Lane.RIGHT)

func get_aim_lane() -> int:
	return _aim_lane

func set_aim_lane(lane: int) -> void:
	_aim_lane = clampi(lane, Lane.LEFT, Lane.RIGHT)

func get_start_position() -> Vector3:
	return _start_position

## Shrines use this to snap the player to the lane nearest their cube.
func move_to_lane_nearest(world_x: float) -> void:
	var best := int(Lane.CENTER)
	var best_distance := INF
	for lane in 3:
		var distance := absf(_start_position.x + lane_offset(lane) - world_x)
		if distance < best_distance:
			best_distance = distance
			best = lane
	_lane = best
	_aim_lane = best
	_refs.player.position.x = _start_position.x + lane_offset(best)
	cancel_recenter()
	lanes_changed.emit()

func cancel_recenter() -> void:
	if _lane_recenter_tween and _lane_recenter_tween.is_valid():
		_lane_recenter_tween.kill()
	_lane_recenter_tween = null

func start_recenter() -> void:
	cancel_recenter()
	_lane_recenter_tween = create_tween()
	_lane_recenter_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_lane_recenter_tween.tween_method(set_recenter_yaw, _yaw, 0.0,
		lane_recenter_time)

func set_recenter_yaw(value: float) -> void:
	_yaw = value
	apply_look()

func reset_for_restart() -> void:
	_lane = int(Lane.CENTER)
	_aim_lane = int(Lane.CENTER)
	cancel_recenter()
	_yaw = 0.0
	_pitch = 0.0
	apply_look()
