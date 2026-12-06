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

# Tuning.
const STEP_LIFT := 0.20        # how high the boot lifts during a normal step (m)
const STEP_REACH := 0.22       # how far ahead the boot swings (m)
const TOE_UP_DEG := 14.0       # toe-up rotation while the boot is in the air
const STUMBLE_SLIP := 0.12     # backwards slide during a stumble (m)
const NORMAL_STEP_TIME := 0.25 # authored normal step duration

@export_group("Charge")
## The charge starts with this much of the normal-step arc before reaching
## toward the two-up big-step hover.
@export_range(0.05, 0.3, 0.01) var charge_arc_time := 0.12
## Hard safety limit for boot pitch relative to its rest rotation.
@export_range(5.0, 45.0, 1.0) var max_foot_pitch_deg := 25.0

@export_group("Big-step feel")
@export_range(0.05, 0.4, 0.01) var big_step_trailing_drag_time := 0.14
@export_range(0.05, 0.4, 0.01) var charge_return_time := 0.16

@export_group("Feet scale")
## Scales the boot and ankle together. The rest positions are lifted so the
## soles still sit on the same stair surface.
@export_range(0.8, 3.0, 0.01) var feet_scale := 1.176
## Moves both feet forward (camera-facing -Z) so they stay in view.
@export_range(0.0, 0.6, 0.01) var forward_offset := 0.18

@onready var left_foot: MeshInstance3D = $LeftFoot
@onready var right_foot: MeshInstance3D = $RightFoot

var _left_rest := Vector3.ZERO
var _right_rest := Vector3.ZERO
var _left_rest_rotation := Vector3.ZERO
var _right_rest_rotation := Vector3.ZERO
var _tween: Tween
var _trailing_tween: Tween
var _charge_tween: Tween
var _charge_foot := -1
var _charge_active := false
var _charge_rest := Vector3.ZERO
var _charge_hover := Vector3.ZERO
var _charge_height := 0.0
var _charge_target_x := 0.0
var _charge_elapsed := 0.0
var _charge_in_arc := true
var _release_foot: MeshInstance3D
var _release_rest := Vector3.ZERO
var _release_rest_rotation := Vector3.ZERO
var _release_start_x := 0.0
var _release_target_x := 0.0
var _release_start_t := 0.0
var _left_guard_q := Quaternion.IDENTITY
var _right_guard_q := Quaternion.IDENTITY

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
	_left_guard_q = left_foot.quaternion
	_right_guard_q = right_foot.quaternion

	position += Vector3(0.0, 0.0, -forward_offset)

# --- Charge-to-stride -----------------------------------------------------

## Begin a continuous charge pose. Only the charging boot moves; the other
## stays planted on its stair for the whole hold.
func begin_charge(foot: int, hover_height: float) -> void:
	_reset_feet()
	_charge_foot = foot
	_charge_active = true
	_charge_rest = _rest_position(foot)
	_charge_height = hover_height
	_charge_target_x = _charge_rest.x
	_charge_elapsed = 0.0
	_charge_in_arc = true
	_update_charge_hover()
	_foot(foot).position = _charge_rest

## `charge_time` is the effective time spent charging (capped when a big step
## is not available). The first charge_arc_time follows the normal-step arc,
## then a C1 Hermite curve continues to the two-up hover without a pause.
func update_charge(progress: float, _ease_strength: float, charge_time: float,
		hold_needed: float) -> void:
	if not _charge_active or _charge_foot < 0:
		return
	_charge_elapsed = maxf(0.0, charge_time)
	_update_charge_hover()
	var boot := _foot(_charge_foot)
	var rest_rotation := _rest_rotation(_charge_foot)
	if _charge_elapsed <= charge_arc_time:
		_charge_in_arc = true
		var t := _charge_elapsed / NORMAL_STEP_TIME
		boot.position = _normal_arc_position(t, _charge_rest)
		boot.rotation.x = _normal_arc_rotation(t, rest_rotation)
		return
	_charge_in_arc = false
	var arc_t := charge_arc_time / NORMAL_STEP_TIME
	var p0 := _normal_arc_position(arc_t, _charge_rest)
	var v0 := _normal_arc_velocity(arc_t, _charge_rest)
	var span := maxf(0.001, hold_needed - charge_arc_time)
	var u := clampf((_charge_elapsed - charge_arc_time) / span, 0.0, 1.0)
	boot.position = _hermite(p0, _charge_hover, v0, span, u)
	boot.rotation.x = _clamp_pitch(rest_rotation,
		rest_rotation.x + deg_to_rad(TOE_UP_DEG))

func _normal_arc_position(t: float, rest: Vector3) -> Vector3:
	var lift_pos := rest + Vector3(0.0, STEP_LIFT, -STEP_REACH * 0.35)
	var swing_pos := rest + Vector3(0.0, STEP_LIFT * 0.8, -STEP_REACH)
	var pos: Vector3
	if t <= 0.35:
		pos = rest.lerp(lift_pos, _sine_in_out(t / 0.35))
	elif t <= 0.6:
		pos = lift_pos.lerp(swing_pos, _sine_in_out((t - 0.35) / 0.25))
	else:
		pos = swing_pos.lerp(rest, _sine_in_out((t - 0.6) / 0.4))
	pos.x = _charge_target_x
	return pos

func _normal_arc_rotation(t: float, rest_rotation: Vector3) -> float:
	# Toe up during the lift, hold through the swing, then return to rest during
	# the landing phase. The tap must never leave the boot toe-up.
	var toe_deg := 0.0
	if t <= 0.35:
		toe_deg = TOE_UP_DEG * _sine_in_out(t / 0.35)
	elif t <= 0.6:
		toe_deg = TOE_UP_DEG
	else:
		toe_deg = TOE_UP_DEG * (1.0 - _sine_in_out((t - 0.6) / 0.4))
	return _clamp_pitch(rest_rotation,
		rest_rotation.x + deg_to_rad(toe_deg))

func _clamp_pitch(rest_rotation: Vector3, value: float) -> float:
	var limit := deg_to_rad(max_foot_pitch_deg)
	return rest_rotation.x + clampf(value - rest_rotation.x, -limit, limit)

func _process(_delta: float) -> void:
	# Safety net: no tween or external system can spin a boot past the limit.
	left_foot.rotation.x = _clamp_pitch(
		_left_rest_rotation, left_foot.rotation.x)
	right_foot.rotation.x = _clamp_pitch(
		_right_rest_rotation, right_foot.rotation.x)
	_guard_foot(left_foot, _left_rest_rotation, true)
	_guard_foot(right_foot, _right_rest_rotation, false)

func _guard_foot(boot: MeshInstance3D, rest_rotation: Vector3,
		is_left: bool) -> void:
	var q := boot.quaternion
	var rest_q := Quaternion.from_euler(rest_rotation)
	var last_q := _left_guard_q if is_left else _right_guard_q
	var limit := deg_to_rad(max_foot_pitch_deg)
	if q.angle_to(rest_q) > limit \
			or q.angle_to(last_q) > deg_to_rad(45.0):
		# A wrapped tween / second rotation system tried to flip the boot.
		# Snap to the authored stance instead of rendering a spin.
		boot.rotation = rest_rotation
		q = boot.quaternion
		push_warning("foot pitch guard reset a large rotation")
	if is_left:
		_left_guard_q = q
	else:
		_right_guard_q = q

func _normal_arc_velocity(t: float, rest: Vector3) -> Vector3:
	const EPS := 0.001
	var a := _normal_arc_position(clampf(t - EPS, 0.0, 1.0), rest)
	var b := _normal_arc_position(clampf(t + EPS, 0.0, 1.0), rest)
	return (b - a) / (2.0 * EPS * NORMAL_STEP_TIME)

func _hermite(p0: Vector3, p1: Vector3, v0: Vector3, span: float,
		u: float) -> Vector3:
	var u2 := u * u
	var u3 := u2 * u
	var h00 := 2.0 * u3 - 3.0 * u2 + 1.0
	var h10 := u3 - 2.0 * u2 + u
	var h01 := -2.0 * u3 + 3.0 * u2
	return p0 * h00 + v0 * (span * h10) + p1 * h01

func _sine_in_out(u: float) -> float:
	return 0.5 - 0.5 * cos(PI * clampf(u, 0.0, 1.0))

func _update_charge_hover() -> void:
	_charge_hover = Vector3(
		_charge_target_x,
		_charge_rest.y + 2.0 * Stairs.STEP_HEIGHT + _charge_height,
		_charge_rest.z - 2.0 * Stairs.STEP_DEPTH)

## Aim the hovering boot at a lane offset while the stride is charged.
func set_charge_target_x(local_x: float) -> void:
	if not _charge_active:
		return
	_charge_target_x = local_x
	_charge_hover.x = local_x

## Cancel the charge: smoothly lower the boot back to its original stair.
func cancel_charge() -> void:
	if _charge_tween and _charge_tween.is_valid():
		_charge_tween.kill()
	_charge_tween = null
	if not _charge_active or _charge_foot < 0:
		_reset_feet()
		return
	var boot := _foot(_charge_foot)
	var rest := _rest_position(_charge_foot)
	var rest_rotation := _rest_rotation(_charge_foot)
	_charge_active = false
	_charge_foot = -1
	_charge_elapsed = 0.0
	_charge_in_arc = true
	_charge_tween = create_tween()
	_charge_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_charge_tween.tween_property(boot, "position", rest, charge_return_time)
	_charge_tween.parallel().tween_property(boot, "rotation:x",
		rest_rotation.x, charge_return_time)

func _release_charge_normal(foot: int, duration: float) -> void:
	var boot := _foot(foot)
	var rest := _rest_position(foot)
	var rest_rotation := _rest_rotation(foot)
	var was_in_arc := _charge_elapsed < charge_arc_time
	_charge_active = false
	_charge_foot = -1
	_charge_elapsed = 0.0
	_charge_in_arc = true

	if _tween and _tween.is_valid():
		_tween.kill()
	if _trailing_tween and _trailing_tween.is_valid():
		_trailing_tween.kill()
	_trailing_tween = null

	if was_in_arc:
		# Finish the normal-step arc from wherever the preview reached. This is
		# the same lift, reach and segment easing as _play_step_with_lift().
		_release_foot = boot
		_release_rest = rest
		_release_rest_rotation = rest_rotation
		_release_start_x = boot.position.x
		_release_target_x = _charge_target_x
		_release_start_t = clampf(_charge_elapsed / NORMAL_STEP_TIME, 0.0, 1.0)
		_tween = create_tween()
		_tween.tween_method(_set_release_arc, 0.0, 1.0, duration)
		return

	# Released after the arc window: lower the boot from wherever the charge
	# path reached, with no extra lift.
	_tween = create_tween()
	_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN)
	_tween.tween_property(boot, "position", rest, duration)
	_tween.parallel().tween_property(boot, "rotation:x", rest_rotation.x,
		duration)

func _set_release_arc(u: float) -> void:
	if _release_foot == null:
		return
	var blend := clampf(u, 0.0, 1.0)
	var t := lerpf(_release_start_t, 1.0, blend)
	var old_target := _charge_target_x
	_charge_target_x = _release_target_x
	_release_foot.position = _normal_arc_position(t, _release_rest)
	_release_foot.rotation.x = _normal_arc_rotation(t, _release_rest_rotation)
	_charge_target_x = old_target
	# Return to this boot's stance x as the arc lands.
	_release_foot.position.x = lerpf(_release_start_x, _release_rest.x, blend)

func _release_charge_big(foot: int, duration: float, step_size: int) -> void:
	var boot := _foot(foot)
	var rest := _rest_position(foot)
	var rest_rotation := _rest_rotation(foot)
	var trail := _foot(1 - foot)
	var trail_rest := _rest_position(1 - foot)
	var trail_rest_rotation := _rest_rotation(1 - foot)
	var hover_height := _charge_hover.y - _charge_rest.y \
		- 2.0 * Stairs.STEP_HEIGHT
	var over_target := rest + Vector3(0.0, hover_height, 0.0)
	_charge_active = false
	_charge_foot = -1

	# Hold the leading boot over the target stair while the body moves, then
	# drop it onto the stair. The trailing boot remains planted and catches up.
	_tween = create_tween()
	_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_tween.tween_property(boot, "position", over_target, duration * 0.7)
	_tween.parallel().tween_property(boot, "rotation:x",
		_clamp_pitch(rest_rotation,
		rest_rotation.x + deg_to_rad(TOE_UP_DEG * 0.5)), duration * 0.7)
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
		_clamp_pitch(trail_rest_rotation,
		trail_rest_rotation.x + deg_to_rad(TOE_UP_DEG * 0.5)),
		big_step_trailing_drag_time * 0.45)
	_trailing_tween.tween_property(trail, "rotation:x",
		trail_rest_rotation.x, big_step_trailing_drag_time * 0.55)

# --- Step animation -------------------------------------------------------

func play_step(foot: int, duration: float) -> void:
	if _charge_active and _charge_foot == foot:
		_release_charge_normal(foot, duration)
	else:
		_play_step_with_lift(foot, duration, 0.0)

## Big step: high, long arc; the trailing boot stays planted while the body
## moves, then drags up to the stair below the leading boot.
func play_big_step(foot: int, duration: float, arc_height: float,
		reach: float, step_size: int) -> void:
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
		_clamp_pitch(rest_rotation,
		rest_rotation.x + deg_to_rad(TOE_UP_DEG)), lift_time)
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
		_clamp_pitch(trail_rest_rotation,
		trail_rest_rotation.x + deg_to_rad(TOE_UP_DEG * 0.5)),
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
		_clamp_pitch(rest_rotation,
		rest_rotation.x + deg_to_rad(TOE_UP_DEG)), lift_time)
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
		_clamp_pitch(rest_rotation, rest_rotation.x - deg_to_rad(18.0)),
		0.10)
	_tween.parallel().tween_property(boot, "rotation:z",
		rest_rotation.z + deg_to_rad(12.0) * side, 0.10)
	_tween.tween_property(boot, "position",
		rest + Vector3(-0.03 * side, -0.05, 0.26), 0.18)
	_tween.parallel().tween_property(boot, "rotation:x",
		_clamp_pitch(rest_rotation, rest_rotation.x + deg_to_rad(5.0)),
		0.18)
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
