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
# World-space foot controller for normal steps (see "Normal step controller").
var _world := false
var _st: Array[int] = [FState.NONE, FState.NONE]
var _pin: Array[Transform3D] = [Transform3D.IDENTITY, Transform3D.IDENTITY]
var _sw_from: Array[Transform3D] = [Transform3D.IDENTITY, Transform3D.IDENTITY]
var _sw_to: Array[Transform3D] = [Transform3D.IDENTITY, Transform3D.IDENTITY]
var _sw_t: Array[float] = [0.0, 0.0]
var _sw_dur: Array[float] = [0.1, 0.1]
var _peel: Array[float] = [0.0, 0.0]
var _sw_peeled: Array[bool] = [false, false]
var _step_t := 0.0
var _step_d := 0.25
var _lead := 0
var _trail_land := Transform3D.IDENTITY
var _trail_queued := false
var _left_rest_xf := Transform3D.IDENTITY
var _right_rest_xf := Transform3D.IDENTITY
var _toe_offset: Array[Vector3] = [Vector3(0.0, -0.10, -0.22), Vector3(0.0, -0.10, -0.22)]
var _toe_offset_ready := false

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
	_left_rest_xf = left_foot.transform
	_right_rest_xf = right_foot.transform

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
	_end_world_mode()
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
	_end_world_mode()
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
	_end_world_mode()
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

# --- Normal step controller -----------------------------------------------
#
# One normal step lasts D seconds (the body tween's duration). Step-to gait:
# both feet end on the new stair.
#   lead foot:  SWING from 0 to LEAD_SWING * D, then PLANTED.
#   trail foot: PLANTED, then PEEL (heel lifts, the foot pitches around its
#               toe, the toe stays put) from PEEL_START * D, then SWING once
#               the lead is planted, finishing TRAIL_OVERRUN s after the body.
# The peel goes further (up to PEEL_LIMIT_DEG) if the rising body would pull
# the leg straight, and the foot pushes off early if even that isn't enough.
# A SWING path moves the ankle up first, then forward, then down, so the toe
# clears the edge of the stair ahead; the foot turns around the ankle. A swing
# lasts at least long enough to stay under SWING_MAX_SPEED.
# Fast clicks: a foot still in the air keeps flying to where it was going and
# then catches up, so at running pace both feet are briefly in the air.
# While a normal step runs the boots are top-level
# nodes moved in world space every frame, so the body can never drag a planted
# foot. When both feet are planted again the boots go back to following the
# player (no visible change: their transforms are kept).

const LEAD_SWING := 0.55       # lead lands at this fraction of the step
const PEEL_START := 0.10       # trailing heel starts lifting (fraction of D)
const PEEL_END := 0.50         # ...and reaches PEEL_MAX_DEG here
const PEEL_MAX_DEG := 35.0     # scheduled peel by PEEL_END
const PEEL_LIMIT_DEG := 50.0   # extra peel allowed to keep the foot within reach
const REACH_MARGIN := 0.03     # keep ankle targets this far inside leg length (m)
const TRAIL_OVERRUN := 0.08    # trailing foot may land this long after the body
const SWING_CLEAR := 0.07      # ankle passes this far above its landing height (m)
const MIN_SWING := 0.08        # shortest swing (s)
const RISE_END := 0.45         # swing: fraction of the path spent rising
const FORWARD_START := 0.25    # swing: forward motion starts here (flat start)...
const PEELED_FORWARD_START := 0.40  # ...or here when the foot starts heel-up
const PEELED_LEVEL := Vector2(0.30, 0.60)  # heel-up foot levels out in this part
const FORWARD_END := 0.90      # ...and ends here
const DROP_START := 0.75       # swing: final lowering onto the tread starts here
const SWING_MAX_SPEED := 6.5   # m/s peak ankle speed (~0.11 m per physics frame)

func _process(delta: float) -> void:
	if _world:
		_update_world(delta)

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

## World transform of a boot at rest when the player stands at target_player.
func _landing_xf(foot: int, target_player: Vector3) -> Transform3D:
	var player := get_parent() as Node3D
	var body := Transform3D(Basis.IDENTITY, target_player)
	if player:
		var space := player.get_parent() as Node3D
		var origin := space.global_transform * target_player if space else target_player
		body = Transform3D(player.global_basis, origin)
	var rest_xf := _left_rest_xf if foot == Foot.LEFT else _right_rest_xf
	return body * transform * rest_xf

func play_step(foot: int, duration: float, target_player := Vector3.ZERO) -> void:
	if _charge_active and _charge_foot == foot:
		_charge_active = false
		_charge_foot = -1
	_kill_foot_tweens()
	_begin_world_mode()
	var other := 1 - foot
	_step_t = 0.0
	_step_d = maxf(0.05, duration)
	_lead = foot
	_trail_land = _landing_xf(other, target_player)
	_trail_queued = true
	# A foot still in the air (fast clicks) keeps flying to where it was going,
	# then catches up as the trailing foot. At running pace that gives a short
	# moment with both feet in the air, like real stair running.
	_start_swing(foot, _landing_xf(foot, target_player),
		maxf(MIN_SWING, LEAD_SWING * _step_d))

func _begin_world_mode() -> void:
	if _world:
		return
	_world = true
	for f in 2:
		var boot := _foot(f)
		boot.set_as_top_level(true)   # keeps its current global transform
		_st[f] = FState.PLANTED
		_pin[f] = boot.global_transform
		_peel[f] = 0.0

## Hand the boots back to the player node, exactly where they are now.
func _end_world_mode() -> void:
	if not _world:
		return
	_world = false
	_trail_queued = false
	for f in 2:
		_foot(f).set_as_top_level(false)   # keeps its current global transform
		_st[f] = FState.NONE
		_peel[f] = 0.0

func _start_swing(f: int, to: Transform3D, duration: float) -> void:
	var from := _foot(f).global_transform
	_sw_from[f] = from
	_sw_to[f] = to
	# Started heel-up (from a peel)? Then rise with the toe down, level out
	# near the top and only then move forward, so the toe can't swing into
	# the stair edge.
	var qa := from.basis.orthonormalized().get_rotation_quaternion()
	var qb := to.basis.orthonormalized().get_rotation_quaternion()
	_sw_peeled[f] = qa.angle_to(qb) > deg_to_rad(8.0)
	_sw_t[f] = 0.0
	_sw_dur[f] = maxf(duration, _min_swing_time(from, to, f))
	_st[f] = FState.SWING
	_peel[f] = 0.0

func _update_world(delta: float) -> void:
	_step_t += delta
	var trail := 1 - _lead
	if _trail_queued:
		if _st[trail] == FState.PLANTED and _step_t >= PEEL_START * _step_d:
			_st[trail] = FState.PEEL
		if _st[trail] == FState.PEEL:
			var k := smoothstep(PEEL_START * _step_d, PEEL_END * _step_d, _step_t)
			_peel[trail] = maxf(_peel[trail], deg_to_rad(PEEL_MAX_DEG) * k)
			# Peel further if the rising body would otherwise pull the leg
			# straight; if even that's not enough, push off now.
			var reach_ok := _peel_for_reach(trail)
			if not reach_ok or (_st[_lead] == FState.PLANTED
					and _step_t >= LEAD_SWING * _step_d):
				_start_swing(trail, _trail_land, maxf(MIN_SWING,
					(1.0 - LEAD_SWING) * _step_d + TRAIL_OVERRUN))
				_trail_queued = false
	for f in 2:
		var boot := _foot(f)
		match _st[f]:
			FState.SWING:
				_sw_t[f] += delta
				var s := clampf(_sw_t[f] / maxf(0.001, _sw_dur[f]), 0.0, 1.0)
				boot.global_transform = _swing_xf(f, s)
				if s >= 1.0:
					_st[f] = FState.PLANTED
					_pin[f] = _sw_to[f]
					_peel[f] = 0.0
			FState.PLANTED:
				boot.global_transform = _pin[f]
			FState.PEEL:
				boot.global_transform = _peeled_xf(f)
	if not _trail_queued and _step_t >= _step_d \
			and _st[0] == FState.PLANTED and _st[1] == FState.PLANTED:
		_end_world_mode()

## The ankle target's position inside its boot (boot space).
func _ankle_local(f: int) -> Vector3:
	var target := _foot(f).get_node_or_null(
		"LeftAnkleTarget" if f == Foot.LEFT else "RightAnkleTarget") as Node3D
	return target.position if target else Vector3.ZERO

## Shortest swing time that keeps the peak speed under SWING_MAX_SPEED.
## Each path component is smoothstep-eased, whose peak rate is 1.5x average.
func _min_swing_time(a_xf: Transform3D, b_xf: Transform3D, f := 0) -> float:
	var a := a_xf * _ankle_local(f)
	var b := b_xf * _ankle_local(f)
	var clear := maxf(a.y, b.y + SWING_CLEAR)
	var rise := clear - a.y
	var drop := clear - b.y
	var horiz := Vector2(b.x - a.x, b.z - a.z).length()
	var fwd0 := PEELED_FORWARD_START if _sw_peeled[f] else FORWARD_START
	var peak := maxf(1.5 * rise / RISE_END, 1.5 * horiz / (FORWARD_END - fwd0))
	peak = maxf(peak, 1.5 * drop / (1.0 - DROP_START))
	return peak / SWING_MAX_SPEED

## Up, then forward, then down. The path moves the ankle; the foot turns
## around the ankle (toe up in the air, flat on landing). s is linear in time;
## each component is eased on its own so the speed along the path stays even.
func _swing_xf(f: int, s: float) -> Transform3D:
	var local := _ankle_local(f)
	var a := _sw_from[f] * local
	var b := _sw_to[f] * local
	var clear := maxf(a.y, b.y + SWING_CLEAR)
	var y: float
	if s < DROP_START:
		y = lerpf(a.y, clear, smoothstep(0.0, RISE_END, s))
	else:
		y = lerpf(clear, b.y, smoothstep(DROP_START, 1.0, s))
	var fwd0 := PEELED_FORWARD_START if _sw_peeled[f] else FORWARD_START
	var h := smoothstep(fwd0, FORWARD_END, s)
	var ankle := Vector3(lerpf(a.x, b.x, h), y, lerpf(a.z, b.z, h))
	var qa := _sw_from[f].basis.orthonormalized().get_rotation_quaternion()
	var qb := _sw_to[f].basis.orthonormalized().get_rotation_quaternion()
	var level := smoothstep(PEELED_LEVEL.x, PEELED_LEVEL.y, s) if _sw_peeled[f] \
		else smoothstep(0.0, FORWARD_START + 0.05, s)
	var rot := Basis(qa.slerp(qb, level))
	var toe_up := deg_to_rad(TOE_UP_DEG) * sin(PI * s)
	if _sw_peeled[f]:
		toe_up *= level   # no toe-up until the heel-up foot has levelled out
	rot = Basis(global_basis.x.normalized(), toe_up) * rot
	var basis := rot.scaled(_sw_to[f].basis.get_scale())
	return Transform3D(basis, ankle - basis * local)

## Raise _peel[f] until the ankle target is within reach of its hip.
## Returns false if even PEEL_LIMIT_DEG isn't enough.
func _peel_for_reach(f: int) -> bool:
	var legs := _model_legs
	if legs == null or not legs.has_method("get_hip_world"):
		return true
	var side := "L" if f == Foot.LEFT else "R"
	var hip: Vector3 = legs.call("get_hip_world", side)
	var reach: float = float(legs.call("get_leg_length", side)) - REACH_MARGIN
	var target := _foot(f).get_node_or_null(
		"LeftAnkleTarget" if f == Foot.LEFT else "RightAnkleTarget") as Node3D
	var local := target.position if target else Vector3.ZERO
	var limit := deg_to_rad(PEEL_LIMIT_DEG)
	while true:
		var ankle := _peeled_xf(f) * local
		if ankle.distance_to(hip) <= reach:
			return true
		if _peel[f] >= limit:
			return false
		_peel[f] = minf(limit, _peel[f] + deg_to_rad(1.0))
	return true

## Planted pose pitched heel-up around the toe; the toe stays where it is.
func _peeled_xf(f: int) -> Transform3D:
	var pin := _pin[f]
	var target := _foot(f).get_node_or_null(
		"LeftAnkleTarget" if f == Foot.LEFT else "RightAnkleTarget") as Node3D
	var ankle := pin * (target.position if target else Vector3.ZERO)
	var pivot := ankle + _toe_offset_world(f)
	var r := Basis(global_basis.x.normalized(), -_peel[f])
	return Transform3D(r, pivot - r * pivot) * pin

## Ankle-to-toe-sole offset of the leg model at rest (world axes), with turn-out.
func _toe_offset_world(f: int) -> Vector3:
	if not _toe_offset_ready:
		_toe_offset_ready = true
		var legs := _model_legs
		if legs and legs.has_method("get_skeleton"):
			var sk := legs.call("get_skeleton") as Skeleton3D
			var turn := deg_to_rad(float(legs.get("leg_turn_out_deg"))) \
				if legs.get("leg_turn_out_deg") != null else 0.0
			if sk:
				for side in 2:
					var prefix := "L_" if side == Foot.LEFT else "R_"
					var ai := sk.find_bone(prefix + "ankle")
					var ti := sk.find_bone(prefix + "toe")
					if ai < 0 or ti < 0:
						continue
					var ankle := sk.global_transform * sk.get_bone_global_rest(ai).origin
					var toe := sk.global_transform * sk.get_bone_global_rest(ti).origin
					var off := toe - ankle
					var yaw := turn if side == Foot.LEFT else -turn
					# store in this node's axes so a turned player still works
					_toe_offset[side] = global_basis.orthonormalized().inverse() \
						* (Basis(Vector3.UP, yaw) * off)
	return global_basis.orthonormalized() * _toe_offset[f]

## Big step: high, long arc; the trailing boot stays planted while the body
## moves, then drags up to the stair below the leading boot.
func play_big_step(foot: int, duration: float, arc_height: float,
		reach: float, step_size: int) -> void:
	_end_world_mode()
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
	_end_world_mode()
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
