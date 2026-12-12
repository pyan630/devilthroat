class_name Feet
extends Node3D
## Animates the two boot meshes attached to the player.
##
## This script only moves/rotates the existing nodes. The meshes and their
## rest positions live in main.tscn, so they can be replaced with nicer boot
## models later without touching the animation code.
##
## Public API (called from main.gd): play_step(foot, duration),
## play_big_step(foot, duration, arc_height, reach, step_size),
## play_charge(foot, lift, reach), cancel_charge(), play_stumble(foot),
## reset_feet().

const Stairs := preload("res://stairs.gd")

# Matching values of the Foot enum in main.gd.
enum Foot { LEFT, RIGHT }
enum FState { NONE, PLANTED, PEEL, SWING }

# Tuning.
const STEP_LIFT := 0.20        # how high the boot lifts during a normal step (m)
const STEP_REACH := 0.22       # how far ahead the boot swings (m)
const TOE_UP_DEG := 14.0       # toe-up rotation while the boot is in the air
const STUMBLE_SLIP := 0.12     # backwards slide during a stumble (m)

@export_group("Big-step feel")
@export_range(0.05, 0.4, 0.01) var big_step_trailing_drag_time := 0.14
@export_range(0.05, 0.4, 0.01) var charge_return_time := 0.16
@export_range(0.0, 0.5, 0.01) var charge_visual_delay := 0.15
@export_range(0.0, 2.0, 0.05) var charge_lift_steps := 2.0
@export_range(0.0, 2.0, 0.05) var charge_reach_steps := 2.0

@export_group("Feet scale")
## Scales the boot and ankle together. The rest positions are lifted so the
## soles still sit on the same stair surface.
@export_range(0.8, 3.0, 0.01) var feet_scale := 1.68
## Refactor home for 5bc7dea's feet_forward_offset (applied by main there).
@export_range(0.0, 0.6, 0.01) var forward_offset := 0.18

@export_group("Model legs")
## Use the imported rigged legs and hide the old box boots.
@export var use_model_legs := true
@export_node_path("Node3D") var model_legs_path: NodePath

@onready var left_foot: MeshInstance3D = $LeftFoot
@onready var right_foot: MeshInstance3D = $RightFoot

var _left_rest := Vector3.ZERO
var _right_rest := Vector3.ZERO
var _left_rest_rotation := Vector3.ZERO
var _right_rest_rotation := Vector3.ZERO
var _model_legs: Node3D
var _tween: Tween
var _trailing_tween: Tween
var _charge_tween: Tween
var _charge_foot := -1
var _charge_active := false
var _charge_rest := Vector3.ZERO
var _charge_hover := Vector3.ZERO
var _normal_active := false
var _normal_elapsed := 0.0
var _normal_duration := 0.25
var _normal_lead := 0
var _normal_trail := 1
var _lead_state := FState.NONE
var _trail_state := FState.NONE
var _lead_xf := Transform3D.IDENTITY
var _lead_land := Transform3D.IDENTITY
var _lead_swing_time := 0.1
var _trail_xf := Transform3D.IDENTITY
var _trail_land := Transform3D.IDENTITY
var _trail_swing_time := 0.1
var _trail_swing_start := Transform3D.IDENTITY
var _trail_swing_elapsed := 0.0
var _trail_start_xf := Transform3D.IDENTITY
var _trail_toe_world := Vector3.ZERO
var _trail_toe_local := Vector3.ZERO
var _trail_basis := Basis.IDENTITY
var _trail_peel_angle := 0.0
var _left_toe_local := Vector3.ZERO
var _right_toe_local := Vector3.ZERO

func _ready() -> void:
	left_foot.scale = Vector3.ONE * feet_scale
	right_foot.scale = Vector3.ONE * feet_scale
	var boot_half := 0.055
	if left_foot.mesh is BoxMesh:
		boot_half = (left_foot.mesh as BoxMesh).size.y * 0.5
	# Keep the sole on the same stair plane; scale the foot around its sole.
	var sole_lift := boot_half * (feet_scale - 1.0)
	left_foot.position.y += sole_lift
	right_foot.position.y += sole_lift

	# Remember the authored stance so every animation can return to it.
	_left_rest = left_foot.position
	_right_rest = right_foot.position
	_left_rest_rotation = left_foot.rotation
	_right_rest_rotation = right_foot.rotation
	var lb := left_foot.get_aabb()
	var rb := right_foot.get_aabb()
	_left_toe_local = Vector3(0.0, lb.position.y, lb.position.z) * feet_scale
	_right_toe_local = Vector3(0.0, rb.position.y, rb.position.z) * feet_scale

	position += Vector3(0.0, 0.0, -forward_offset)
	_apply_model_visibility()

func _apply_model_visibility() -> void:
	_model_legs = get_node_or_null(model_legs_path) as Node3D
	left_foot.visible = not use_model_legs
	right_foot.visible = not use_model_legs
	if _model_legs:
		_model_legs.visible = use_model_legs

## Toggle the comparison in one call (inspector export is the normal control).
func set_use_model_legs(enabled: bool) -> void:
	use_model_legs = enabled
	_apply_model_visibility()

# --- Charge-to-stride -----------------------------------------------------

## Begin a continuous charge pose. Only the charging boot moves; the other
## stays planted on its stair for the whole hold.
func begin_charge(foot: int, hover_height: float) -> void:
	_charge_foot = foot
	_charge_active = true
	_charge_rest = _rest_position(foot)
	_charge_hover = _charge_rest + Vector3(
		0.0,
		charge_lift_steps * Stairs.STEP_HEIGHT + hover_height,
		-charge_reach_steps * Stairs.STEP_DEPTH)

## progress 0..1 over the hold. Ease-out so the leg slows near full stretch.
func update_charge(progress: float, ease_strength: float,
		delay_fraction := 0.0) -> void:
	if not _charge_active or _charge_foot < 0:
		return
	if progress <= delay_fraction:
		return
	_normal_active = false
	var visual := clampf((progress - delay_fraction)
		/ maxf(0.001, 1.0 - delay_fraction), 0.0, 1.0)
	var eased := 1.0 - pow(1.0 - visual, maxf(0.1, ease_strength))
	var boot := _foot(_charge_foot)
	var rotation := _rest_rotation(_charge_foot)
	boot.position = _charge_rest.lerp(_charge_hover, eased)
	boot.rotation.x = rotation.x + deg_to_rad(TOE_UP_DEG * 0.6) * eased

## Aim the hovering boot at a lane offset while the stride is charged.
func set_charge_target_x(local_x: float) -> void:
	if not _charge_active:
		return
	_charge_hover.x = local_x

## Cancel the charge: smoothly lower the boot back to its original stair.
func cancel_charge() -> void:
	if _charge_tween and _charge_tween.is_valid():
		_charge_tween.kill()
	_charge_tween = null
	if not _charge_active or _charge_foot < 0:
		return
	var boot := _foot(_charge_foot)
	var rest := _rest_position(_charge_foot)
	var rest_rotation := _rest_rotation(_charge_foot)
	_charge_active = false
	_charge_foot = -1
	_charge_tween = create_tween()
	_charge_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_charge_tween.tween_property(boot, "position", rest, charge_return_time)
	_charge_tween.parallel().tween_property(boot, "rotation:x",
		rest_rotation.x, charge_return_time)

func _release_charge_normal(foot: int, duration: float) -> void:
	var boot := _foot(foot)
	var rest := _rest_position(foot)
	var rest_rotation := _rest_rotation(foot)
	_charge_active = false
	_charge_foot = -1
	_tween = create_tween()
	_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN)
	_tween.tween_property(boot, "position", rest, duration)
	_tween.parallel().tween_property(boot, "rotation:x", rest_rotation.x, duration)

func _release_charge_big(foot: int, duration: float, step_size: int) -> void:
	var boot := _foot(foot)
	var rest := _rest_position(foot)
	var rest_rotation := _rest_rotation(foot)
	var trail := _foot(1 - foot)
	var trail_rest := _rest_position(1 - foot)
	var trail_rest_rotation := _rest_rotation(1 - foot)
	var ready_lift := _charge_hover.y - _charge_rest.y
	var over_target := rest + Vector3(0.0, ready_lift, 0.0)
	_charge_active = false
	_charge_foot = -1

	# Hold the leading boot over the target stair while the body moves, then
	# drop it onto the stair. The trailing boot remains planted and catches up.
	_tween = create_tween()
	_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_tween.tween_property(boot, "position", over_target, duration * 0.7)
	_tween.parallel().tween_property(boot, "rotation:x",
		rest_rotation.x + deg_to_rad(TOE_UP_DEG * 0.5), duration * 0.7)
	_tween.tween_property(boot, "position", rest, duration * 0.3)
	_tween.parallel().tween_property(boot, "rotation:x", rest_rotation.x,
		duration * 0.3)

	var body_offset := Vector3(
		0.0, float(step_size) * Stairs.STEP_HEIGHT,
		-float(step_size) * Stairs.STEP_DEPTH)
	var planted := trail_rest - body_offset
	var caught_up := trail_rest + Vector3(
		0.0, -Stairs.STEP_HEIGHT, Stairs.STEP_DEPTH)
	_trailing_tween = create_tween()
	_trailing_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_trailing_tween.tween_property(trail, "position", planted, duration)
	_trailing_tween.tween_property(trail, "position", caught_up,
		big_step_trailing_drag_time)
	_trailing_tween.parallel().tween_property(trail, "rotation:x",
		trail_rest_rotation.x + deg_to_rad(TOE_UP_DEG * 0.5),
		big_step_trailing_drag_time * 0.45)
	_trailing_tween.tween_property(trail, "rotation:x",
		trail_rest_rotation.x, big_step_trailing_drag_time * 0.55)

# --- Step animation -------------------------------------------------------

func _physics_process(delta: float) -> void:
	if _normal_active:
		_update_normal(delta)

func _kill_foot_tweens() -> void:
	if _tween and _tween.is_valid():
		_tween.kill()
	_tween = null
	if _trailing_tween and _trailing_tween.is_valid():
		_trailing_tween.kill()
	_trailing_tween = null
	if _charge_tween and _charge_tween.is_valid():
		_charge_tween.kill()
	_charge_tween = null

func _landing_world(foot: int, target_player: Vector3) -> Vector3:
	return target_player + position + _rest_position(foot)

func play_step(foot: int, duration: float, target_player := Vector3.ZERO) -> void:
	if _charge_active and _charge_foot == foot:
		_charge_active = false
		_charge_foot = -1
	_begin_normal_step(foot, duration, target_player)

func _begin_normal_step(foot: int, duration: float, target_player: Vector3) -> void:
	_kill_foot_tweens()
	_normal_active = true
	_normal_elapsed = 0.0
	_normal_duration = duration
	_normal_lead = foot
	_normal_trail = 1 - foot
	var lead_boot := _foot(foot)
	var trail_boot := _foot(1 - foot)
	_lead_xf = lead_boot.global_transform
	_trail_xf = trail_boot.global_transform
	_lead_land = Transform3D(Basis.from_euler(_rest_rotation(foot)),
		_landing_world(foot, target_player))
	_trail_land = Transform3D(Basis.from_euler(_rest_rotation(1 - foot)),
		_landing_world(1 - foot, target_player))
	_lead_state = FState.SWING
	_trail_state = FState.PLANTED
	_lead_swing_time = duration * 0.50
	_trail_swing_time = duration * 0.80
	_trail_swing_elapsed = 0.0
	_trail_start_xf = _trail_xf
	_trail_toe_local = _left_toe_local if 1 - foot == Foot.LEFT else _right_toe_local
	_trail_toe_world = _trail_xf * _trail_toe_local
	_trail_basis = _trail_xf.basis.orthonormalized()
	_trail_peel_angle = 0.0
	lead_boot.global_transform = _lead_xf
	trail_boot.global_transform = _trail_xf

func _swing_xf(start: Transform3D, end: Transform3D, t: float) -> Transform3D:
	var peak_y := maxf(start.origin.y, end.origin.y) + 0.12
	var pos: Vector3
	if t < 0.40:
		var u := smoothstep(0.0, 1.0, t / 0.40)
		pos = Vector3(start.origin.x, lerpf(start.origin.y, peak_y, u),
			start.origin.z)
	elif t < 0.80:
		var u := smoothstep(0.0, 1.0, (t - 0.40) / 0.40)
		pos = Vector3(lerpf(start.origin.x, end.origin.x, u), peak_y,
			lerpf(start.origin.z, end.origin.z, u))
	else:
		var u := smoothstep(0.0, 1.0, (t - 0.80) / 0.20)
		pos = Vector3(end.origin.x, lerpf(peak_y, end.origin.y, u),
			end.origin.z)
	var q := start.basis.get_rotation_quaternion().slerp(
		end.basis.get_rotation_quaternion(), smoothstep(0.0, 1.0, t))
	return Transform3D(Basis(q), pos)
func _update_normal(delta: float) -> void:
	_normal_elapsed += delta
	var lead_boot := _foot(_normal_lead)
	var trail_boot := _foot(_normal_trail)
	if _lead_state == FState.SWING:
		var t := clampf(_normal_elapsed / maxf(0.001, _lead_swing_time), 0.0, 1.0)
		lead_boot.global_transform = _swing_xf(_lead_xf, _lead_land, t)
		if t >= 1.0:
			_lead_state = FState.PLANTED
			lead_boot.global_transform = _lead_land
	elif _lead_state == FState.PLANTED:
		lead_boot.global_transform = _lead_land
	var peel_end := _normal_duration * 0.50
	if _normal_elapsed >= _normal_duration \
			and _trail_state != FState.SWING:
		_trail_state = FState.PLANTED
		trail_boot.global_transform = _trail_land
	elif _normal_elapsed < peel_end or _lead_state != FState.PLANTED:
		_trail_state = FState.PLANTED
		trail_boot.global_transform = _trail_start_xf
	else:
		if _trail_state != FState.SWING:
			_trail_state = FState.SWING
			_trail_swing_start = trail_boot.global_transform
			_trail_swing_elapsed = 0.0
		_trail_swing_elapsed += delta
		var t := clampf(_trail_swing_elapsed / maxf(0.001, _trail_swing_time),
			0.0, 1.0)
		trail_boot.global_transform = _swing_xf(_trail_swing_start,
			_trail_land, t)
		if t >= 1.0:
			_trail_state = FState.PLANTED
			trail_boot.global_transform = _trail_land
	if _normal_elapsed >= _normal_duration:
		lead_boot.global_transform = _lead_land
		_lead_state = FState.PLANTED

## Big step: high, long arc; the trailing boot stays planted while the body
## moves, then drags up to the stair below the leading boot.
func play_big_step(foot: int, duration: float, arc_height: float,
		reach: float, step_size: int) -> void:
	_normal_active = false
	if _charge_active and _charge_foot == foot:
		_release_charge_big(foot, duration, step_size)
		return
	var boot := _foot(foot)
	var rest := _rest_position(foot)
	var rest_rotation := _rest_rotation(foot)
	var trail := _foot(1 - foot)
	var trail_rest := _rest_position(1 - foot)
	var trail_rest_rotation := _rest_rotation(1 - foot)
	_reset_feet()

	var lift := maxf(0.0, arc_height)
	var lead := maxf(0.0, reach)
	var lift_time := duration * 0.35
	var swing_time := duration * 0.2
	var land_time := maxf(0.05, duration - lift_time - swing_time)

	_tween = create_tween()
	_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_tween.tween_property(boot, "position",
		rest + Vector3(0.0, lift * 0.7, -lead * 0.8), lift_time)
	_tween.parallel().tween_property(boot, "rotation:x",
		rest_rotation.x + deg_to_rad(TOE_UP_DEG), lift_time)
	_tween.tween_property(boot, "position",
		rest + Vector3(0.0, lift, -lead), swing_time)
	_tween.tween_property(boot, "position", rest, land_time)
	_tween.parallel().tween_property(boot, "rotation:x", rest_rotation.x, land_time)

	# Keep the trailing boot at its original world stair while the body moves.
	var body_offset := Vector3(
		0.0, float(step_size) * Stairs.STEP_HEIGHT,
		-float(step_size) * Stairs.STEP_DEPTH)
	var planted := trail_rest - body_offset
	var caught_up := trail_rest + Vector3(
		0.0, -Stairs.STEP_HEIGHT, Stairs.STEP_DEPTH)
	_trailing_tween = create_tween()
	_trailing_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_trailing_tween.tween_property(trail, "position", planted, duration)
	_trailing_tween.tween_property(trail, "position", caught_up,
		big_step_trailing_drag_time)
	_trailing_tween.parallel().tween_property(trail, "rotation:x",
		trail_rest_rotation.x + deg_to_rad(TOE_UP_DEG * 0.5),
		big_step_trailing_drag_time * 0.45)
	_trailing_tween.tween_property(trail, "rotation:x",
		trail_rest_rotation.x, big_step_trailing_drag_time * 0.55)

# --- Step animation -------------------------------------------------------

func _play_step_with_lift(foot: int, duration: float, lift_bonus: float) -> void:
	var boot := _foot(foot)
	var rest := _rest_position(foot)
	var rest_rotation := _rest_rotation(foot)
	_reset_feet()

	# A quarter-second step: lift, swing forward, then plant on the new stair.
	# The player body moves at the same time, so "forward" here is relative to
	# the body; the boot finishes back at its rest position on the next step.
	var lift_time := duration * 0.35
	var swing_time := duration * 0.25
	var land_time := duration - lift_time - swing_time
	var lift := STEP_LIFT + lift_bonus

	_tween = create_tween()
	_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_tween.tween_property(boot, "position",
		rest + Vector3(0.0, lift, -STEP_REACH * 0.35), lift_time)
	_tween.parallel().tween_property(boot, "rotation:x",
		rest_rotation.x + deg_to_rad(TOE_UP_DEG), lift_time)
	_tween.tween_property(boot, "position",
		rest + Vector3(0.0, lift * 0.8, -STEP_REACH), swing_time)
	_tween.tween_property(boot, "position", rest, land_time)
	_tween.parallel().tween_property(boot, "rotation:x", rest_rotation.x, land_time)

# --- Stumble animation ----------------------------------------------------

## Used by main.gd when the climb restarts from the bottom.
func reset_feet() -> void:
	_reset_feet()

func play_stumble(foot: int) -> void:
	# The offending foot slips backwards/outwards and shuffles back.
	var boot := _foot(foot)
	var rest := _rest_position(foot)
	var rest_rotation := _rest_rotation(foot)
	var side := 1.0 if foot == Foot.LEFT else -1.0
	_reset_feet()

	_tween = create_tween()
	_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_tween.tween_property(boot, "position",
		rest + Vector3(-0.05 * side, 0.01, STUMBLE_SLIP), 0.08)
	_tween.parallel().tween_property(boot, "rotation:y",
		rest_rotation.y + deg_to_rad(10.0) * side, 0.08)
	_tween.tween_property(boot, "position",
		rest + Vector3(0.0, 0.0, 0.03), 0.14)
	_tween.parallel().tween_property(boot, "rotation:y",
		rest_rotation.y - deg_to_rad(3.0) * side, 0.14)
	_tween.tween_property(boot, "position", rest, 0.12)
	_tween.parallel().tween_property(boot, "rotation:y",
		rest_rotation.y, 0.12)

## Wet-step slip: the boot slides back over the edge and drops before it
## scrambles back onto the tread.
func play_slip(foot: int) -> void:
	var boot := _foot(foot)
	var rest := _rest_position(foot)
	var rest_rotation := _rest_rotation(foot)
	var side := 1.0 if foot == Foot.LEFT else -1.0
	_reset_feet()

	_tween = create_tween()
	_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_tween.tween_property(boot, "position",
		rest + Vector3(-0.08 * side, -0.17, 0.42), 0.10)
	_tween.parallel().tween_property(boot, "rotation:x",
		rest_rotation.x - deg_to_rad(18.0), 0.10)
	_tween.parallel().tween_property(boot, "rotation:z",
		rest_rotation.z + deg_to_rad(12.0) * side, 0.10)
	_tween.tween_property(boot, "position",
		rest + Vector3(-0.03 * side, -0.05, 0.26), 0.18)
	_tween.parallel().tween_property(boot, "rotation:x",
		rest_rotation.x + deg_to_rad(5.0), 0.18)
	_tween.parallel().tween_property(boot, "rotation:z",
		rest_rotation.z - deg_to_rad(4.0) * side, 0.18)
	_tween.tween_property(boot, "position", rest, 0.24)
	_tween.parallel().tween_property(boot, "rotation:x", rest_rotation.x, 0.24)
	_tween.parallel().tween_property(boot, "rotation:z", rest_rotation.z, 0.24)

# --- Helpers --------------------------------------------------------------

func _reset_feet() -> void:
	# Finish any previous animation cleanly before starting a new one.
	if _tween and _tween.is_valid():
		_tween.kill()
	_tween = null
	if _trailing_tween and _trailing_tween.is_valid():
		_trailing_tween.kill()
	_trailing_tween = null
	if _charge_tween and _charge_tween.is_valid():
		_charge_tween.kill()
	_charge_tween = null
	_charge_active = false
	_charge_foot = -1
	left_foot.position = _left_rest
	left_foot.rotation = _left_rest_rotation
	right_foot.position = _right_rest
	right_foot.rotation = _right_rest_rotation

func _foot(foot: int) -> MeshInstance3D:
	return left_foot if foot == Foot.LEFT else right_foot

func _rest_position(foot: int) -> Vector3:
	return _left_rest if foot == Foot.LEFT else _right_rest

func _rest_rotation(foot: int) -> Vector3:
	return _left_rest_rotation if foot == Foot.LEFT else _right_rest_rotation
