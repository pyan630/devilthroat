class_name Feet
extends Node3D
## Animates the two boot meshes attached to the player.
##
## This script only moves/rotates the existing nodes. The meshes and their
## rest positions live in main.tscn, so they can be replaced with nicer boot
## models later without touching the animation code.
##
## Public API (called from stepping.gd / main.gd): play_step, begin_charge,
## update_charge, set_charge_target_x, cancel_charge, play_big_step,
## play_stumble, play_slip, reset_feet.

const Stairs := preload("res://stairs.gd")

# Matching values of the Foot enum in main.gd.
enum Foot { LEFT, RIGHT }
enum FState { NONE, PLANTED, PEEL, SWING, HOVER }

# Tuning.
const STEP_LIFT := 0.20        # how high the boot lifts during a normal step (m)
const STEP_REACH := 0.22       # how far ahead the boot swings (m)
const TOE_UP_DEG := 14.0       # toe-up rotation while the boot is in the air
const STUMBLE_SLIP := 0.12     # backwards slide during a stumble (m)
const SLIP_BACK := 0.24        # wet slip: how far the boot slides back (m)
const BUCKLE_LIFT := 0.38      # hit knockback: boots come up this much (m)
const BUCKLE_FORWARD := 0.22   # ...and this far forward, knees folding up
const BUCKLE_TOE_UP_DEG := 22.0
const SLIP_HEEL_DROP_DEG := 22.0  # wet slip: heel drops off the edge

@export_group("Big-step feel")
## A held foot doesn't move until the hold has lasted this long, so a normal
## click never shows a charge pose.
@export_range(0.0, 0.5, 0.01) var charge_visual_delay := 0.15
## Shortest time to lower a cancelled charge back onto its stair.
@export_range(0.05, 0.4, 0.01) var charge_return_time := 0.16
## Peak speed of the charging foot (m/s). 6.5 = 0.11 m per physics frame,
## like a normal swing; the hover is reached ~0.48 s after the press.
@export_range(1.0, 10.0, 0.1) var charge_max_speed := 6.5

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
var _charge_goal := 0.0      # eased charge progress the hold asks for (0..1)
var _hover_p := 0.0          # how far the foot has actually got (0..1)
var _hover_from := Transform3D.IDENTITY
var _hover_height := 0.04
var _charge_x := 0.0         # body lane x for the stride, relative to the player
var _charge_x_now := 0.0     # smoothed, so a lane change doesn't jerk the foot
var _charge_x_set := false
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
var _sw_clear: Array[float] = [0.07, 0.07]
var _trail_after := 0.55     # trailing foot may swing from this fraction of D
var _peel_from := 0.10       # trailing heel starts lifting at this fraction of D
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

## Called on every press. Nothing moves yet: a click is released before
## charge_visual_delay, and the charge pose only starts after it.
func begin_charge(foot: int, hover_height: float) -> void:
	_charge_foot = foot
	_charge_active = true
	_charge_goal = 0.0
	_hover_p = 0.0
	_hover_height = hover_height
	_charge_x_set = false

## progress 0..1 over the hold (including the delay). Ease-out so the leg
## slows near full stretch. The foot follows at no more than charge_max_speed.
func update_charge(progress: float, ease_strength: float,
		delay_fraction := 0.0) -> void:
	if not _charge_active or _charge_foot < 0:
		return
	if progress <= delay_fraction:
		return
	var visual := clampf((progress - delay_fraction)
		/ maxf(0.001, 1.0 - delay_fraction), 0.0, 1.0)
	_charge_goal = 1.0 - pow(1.0 - visual, maxf(0.1, ease_strength))
	_begin_world_mode()
	var f := _charge_foot
	if _st[f] == FState.PLANTED or _st[f] == FState.PEEL:
		if _st[1 - f] != FState.SWING:
			_hover_from = _pin[f]
			_hover_p = 0.0
			_st[f] = FState.HOVER

## Aim the hovering boot at a lane offset while the stride is charged.
func set_charge_target_x(local_x: float) -> void:
	if not _charge_active:
		return
	_charge_x = local_x
	if not _charge_x_set:
		_charge_x_now = local_x
		_charge_x_set = true

## Cancel the charge: lower the boot back onto the stair it came from.
func cancel_charge() -> void:
	var f := _charge_foot
	_charge_active = false
	_charge_foot = -1
	_charge_goal = 0.0
	if f < 0 or not _world or _st[f] != FState.HOVER:
		return
	_start_swing(f, _hover_from, charge_return_time, 0.0)
	_step_t = maxf(_step_t, _step_d)   # nothing else to wait for

## Where the charging foot hovers: above its landing two stairs up.
func _hover_target(f: int) -> Transform3D:
	var player := get_parent() as Node3D
	var body := player.position if player else Vector3.ZERO
	body += Vector3(_charge_x_now, 2.0 * Stairs.STEP_HEIGHT,
		-2.0 * Stairs.STEP_DEPTH)
	var xf := _landing_xf(f, body)
	xf.origin.y += _hover_height
	return xf

## Charge path: rise first (to the hover height), then forward over the
## stairs, so the toe never cuts into a stair edge. p = 0..1.
func _hover_xf(f: int, p: float) -> Transform3D:
	var local := _ankle_local(f)
	var target := _hover_target(f)
	var a := _hover_from * local
	var b := target * local
	# Rising leads; forward starts early enough to look natural but late
	# enough that the toe is above each stair top before it crosses its edge.
	var y := lerpf(a.y, b.y, smoothstep(0.0, HOVER_RISE_END, p))
	var h := smoothstep(HOVER_FORWARD_START, 1.0, p)
	var ankle := Vector3(lerpf(a.x, b.x, h), y, lerpf(a.z, b.z, h))
	var qa := _hover_from.basis.orthonormalized().get_rotation_quaternion()
	var qb := target.basis.orthonormalized().get_rotation_quaternion()
	var rot := Basis(qa.slerp(qb, smoothstep(0.0, 0.4, p)))
	rot = Basis(global_basis.x.normalized(),
		deg_to_rad(TOE_UP_DEG * 0.6) * smoothstep(0.0, 0.4, p)) * rot
	var basis := rot.scaled(target.basis.get_scale())
	return Transform3D(basis, ankle - basis * local)

func _update_hover(f: int, delta: float) -> void:
	# Smooth lane aiming (m/s), then advance along the path at capped speed.
	_charge_x_now = move_toward(_charge_x_now, _charge_x, 2.0 * delta)
	var goal := _charge_goal if _charge_active else _hover_p
	var a := _hover_from * _ankle_local(f)
	var b := _hover_target(f) * _ankle_local(f)
	var rise := absf(b.y - a.y)
	var horiz := Vector2(b.x - a.x, b.z - a.z).length()
	# smoothstep peaks at 1.5x its average rate.
	var peak := maxf(1.5 * rise / HOVER_RISE_END,
		1.5 * horiz / (1.0 - HOVER_FORWARD_START))
	var step := charge_max_speed * delta / maxf(0.001, peak)
	_hover_p = move_toward(_hover_p, goal, step)
	_foot(f).global_transform = _hover_xf(f, _hover_p)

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
const BIG_LOWER_TIME := 0.10   # big step: hovering foot lowers onto the tread
const HOVER_RISE_END := 0.45   # charge path: rising part of the path (0..1)
const HOVER_FORWARD_START := 0.15  # charge path: forward motion starts here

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
	_trail_after = LEAD_SWING
	_peel_from = PEEL_START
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

func _start_swing(f: int, to: Transform3D, duration: float,
		clear := SWING_CLEAR) -> void:
	var from := _foot(f).global_transform
	_sw_from[f] = from
	_sw_to[f] = to
	_sw_clear[f] = clear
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
		if _st[trail] == FState.PLANTED and _step_t >= _peel_from * _step_d:
			_st[trail] = FState.PEEL
		if _st[trail] == FState.PEEL:
			var k := smoothstep(_peel_from * _step_d, PEEL_END * _step_d, _step_t)
			_peel[trail] = maxf(_peel[trail], deg_to_rad(PEEL_MAX_DEG) * k)
			# Peel further if the rising body would otherwise pull the leg
			# straight; if even that's not enough, push off now.
			var reach_ok := _peel_for_reach(trail)
			if not reach_ok or (_st[_lead] == FState.PLANTED
					and _step_t >= _trail_after * _step_d):
				_start_swing(trail, _trail_land, maxf(MIN_SWING,
					(1.0 - _trail_after) * _step_d + TRAIL_OVERRUN))
				_trail_queued = false
	for f in 2:
		var boot := _foot(f)
		match _st[f]:
			FState.SWING:
				_sw_t[f] += delta
				var s := clampf(_sw_t[f] / maxf(0.001, _sw_dur[f]), 0.0, 1.0)
				boot.global_transform = _within_reach(f, _swing_xf(f, s))
				if s >= 1.0:
					_st[f] = FState.PLANTED
					_pin[f] = _sw_to[f]
					_peel[f] = 0.0
			FState.PLANTED:
				boot.global_transform = _pin[f]
			FState.PEEL:
				boot.global_transform = _peeled_xf(f)
			FState.HOVER:
				_update_hover(f, delta)
	if not _trail_queued and _step_t >= _step_d and not _charge_active \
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
	var clear := maxf(a.y, b.y + _sw_clear[f])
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
	var clear := maxf(a.y, b.y + _sw_clear[f])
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

## A foot in the air can't be further from its hip than the leg is long: if
## the body has climbed away from it, the leg carries the foot along.
func _within_reach(f: int, xf: Transform3D) -> Transform3D:
	var legs := _model_legs
	if legs == null or not legs.has_method("get_hip_world"):
		return xf
	var side := "L" if f == Foot.LEFT else "R"
	var hip: Vector3 = legs.call("get_hip_world", side)
	var reach: float = float(legs.call("get_leg_length", side)) - REACH_MARGIN
	var ankle := xf * _ankle_local(f)
	var d := ankle.distance_to(hip)
	if d <= reach:
		return xf
	xf.origin += (hip - ankle) * ((d - reach) / d)
	return xf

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
## Big step (two stairs). The charged foot lowers from its hover straight onto
## the target stair; the trailing foot peels, then swings up beside it.
func play_big_step(foot: int, duration: float, _arc_height := 0.0,
		_reach := 0.0, step_size := 2, target_player := Vector3.INF) -> void:
	var player := get_parent() as Node3D
	if target_player == Vector3.INF:
		var here := player.position if player else Vector3.ZERO
		target_player = here + Vector3(_charge_x_now if _charge_x_set else 0.0,
			step_size * Stairs.STEP_HEIGHT, -step_size * Stairs.STEP_DEPTH)
	var was_hovering := _world and _st[foot] == FState.HOVER
	_charge_active = false
	_charge_foot = -1
	_kill_foot_tweens()
	_begin_world_mode()
	_step_t = 0.0
	_step_d = maxf(0.05, duration)
	_lead = foot
	_trail_land = _landing_xf(1 - foot, target_player)
	_trail_queued = true
	_trail_after = 0.0
	_peel_from = 0.0
	if was_hovering:
		# Straight down onto the tread: no rise, no step back.
		_start_swing(foot, _landing_xf(foot, target_player), BIG_LOWER_TIME, 0.0)
	else:
		_start_swing(foot, _landing_xf(foot, target_player),
			maxf(MIN_SWING, LEAD_SWING * _step_d))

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
	_settle_for_tween(foot)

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

## Knocked back down the stairs: both knees buckle (the boots come up and
## forward toward the body, toes up), then the feet settle back to rest as the
## slide ends. The boots follow the sliding body (local mode).
func play_buckle(duration: float) -> void:
	_end_world_mode()
	_kill_foot_tweens()
	_charge_active = false
	_charge_foot = -1
	var down := maxf(0.08, duration * 0.3)
	var hold := maxf(0.0, duration - down)
	_tween = create_tween()
	_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	var first := true
	for f in 2:
		var boot := _foot(f)
		var rest := _rest_position(f)
		var rest_rotation := _rest_rotation(f)
		var side := 1.0 if f == Foot.LEFT else -1.0
		var up := rest + Vector3(-0.04 * side, BUCKLE_LIFT * (1.0 if f == 0 else 0.8),
			-BUCKLE_FORWARD)
		var tw := _tween if first else _tween.parallel()
		tw.tween_property(boot, "position", up, down)
		_tween.parallel().tween_property(boot, "rotation:x",
			rest_rotation.x + deg_to_rad(BUCKLE_TOE_UP_DEG), down)
		first = false
	_tween.tween_interval(hold * 0.4)
	_tween.set_ease(Tween.EASE_IN_OUT)
	first = true
	for f in 2:
		var boot := _foot(f)
		var tw := _tween if first else _tween.parallel()
		tw.tween_property(boot, "position", _rest_position(f), hold * 0.6 + 0.12)
		_tween.parallel().tween_property(boot, "rotation", _rest_rotation(f),
			hold * 0.6 + 0.12)
		first = false

## Wet-step slip: the boot slides back along the tread until the heel is past
## the back edge, the heel drops off the edge while the toe catches it, then
## the boot scrambles back onto the tread. Nothing passes through the stair.
func play_slip(foot: int) -> void:
	var boot := _foot(foot)
	var rest := _rest_position(foot)
	var rest_rotation := _rest_rotation(foot)
	var side := 1.0 if foot == Foot.LEFT else -1.0
	_settle_for_tween(foot)

	_tween = create_tween()
	_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	# Slide back on the tread.
	_tween.tween_property(boot, "position",
		rest + Vector3(-0.05 * side, 0.0, SLIP_BACK), 0.12)
	_tween.parallel().tween_property(boot, "rotation:z",
		rest_rotation.z + deg_to_rad(10.0) * side, 0.12)
	# Heel drops off the back edge (toe up = heel down), toe stays on the edge.
	_tween.tween_property(boot, "rotation:x",
		rest_rotation.x + deg_to_rad(SLIP_HEEL_DROP_DEG), 0.10)
	_tween.parallel().tween_property(boot, "position",
		rest + Vector3(-0.06 * side, 0.01, SLIP_BACK + 0.02), 0.10)
	# Scramble back: lift a little, then plant at rest.
	_tween.tween_property(boot, "position",
		rest + Vector3(-0.02 * side, 0.06, 0.08), 0.18)
	_tween.parallel().tween_property(boot, "rotation:x", rest_rotation.x, 0.18)
	_tween.parallel().tween_property(boot, "rotation:z",
		rest_rotation.z - deg_to_rad(4.0) * side, 0.18)
	_tween.tween_property(boot, "position", rest, 0.16)
	_tween.parallel().tween_property(boot, "rotation:z", rest_rotation.z, 0.16)

# --- Helpers --------------------------------------------------------------

## Before a tween animation (stumble, slip): stop the controller and tweens
## without snapping. The animated foot tweens from where it is; the other
## foot eases back to its rest pose.
func _settle_for_tween(foot: int) -> void:
	_end_world_mode()
	_kill_foot_tweens()
	_charge_active = false
	_charge_foot = -1
	var other := _foot(1 - foot)
	var settle := create_tween()
	settle.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	settle.tween_property(other, "position", _rest_position(1 - foot), 0.12)
	settle.parallel().tween_property(other, "rotation", _rest_rotation(1 - foot), 0.12)
	_trailing_tween = settle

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
