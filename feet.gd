extends Node3D
## Animates the two boot meshes attached to the player.
##
## This script only moves/rotates the existing nodes. The meshes and their
## rest positions live in main.tscn, so they can be replaced with nicer boot
## models later without touching the animation code.
##
## Public API (called from main.gd): play_step(foot, duration),
## play_big_step(foot, duration, lift_bonus), play_charge(foot, lift),
## cancel_charge(), play_stumble(foot), reset_feet().

# Matching values of the Foot enum in main.gd.
enum Foot { LEFT, RIGHT }

# Tuning.
const STEP_LIFT := 0.20        # how high the boot lifts during a step (m)
const STEP_REACH := 0.22       # how far ahead the boot swings (m)
const TOE_UP_DEG := 14.0       # toe-up rotation while the boot is in the air
const STUMBLE_SLIP := 0.12     # backwards slide during a stumble (m)

@onready var left_foot: MeshInstance3D = $LeftFoot
@onready var right_foot: MeshInstance3D = $RightFoot

var _left_rest := Vector3.ZERO
var _right_rest := Vector3.ZERO
var _left_rest_rotation := Vector3.ZERO
var _right_rest_rotation := Vector3.ZERO
var _tween: Tween

func _ready() -> void:
	# Remember the authored stance so every animation can return to it.
	_left_rest = left_foot.position
	_right_rest = right_foot.position
	_left_rest_rotation = left_foot.rotation
	_right_rest_rotation = right_foot.rotation

# --- Step animation -------------------------------------------------------

func play_step(foot: int, duration: float) -> void:
	_play_step_with_lift(foot, duration, 0.0)

## Big step: the same swing with a visibly higher knee lift.
func play_big_step(foot: int, duration: float, lift_bonus: float) -> void:
	_play_step_with_lift(foot, duration, lift_bonus)

## Hold cue: lift the boot higher than the stance and keep it there.
func play_charge(foot: int, lift: float) -> void:
	var boot := _foot(foot)
	var rest := _rest_position(foot)
	var rest_rotation := _rest_rotation(foot)
	_reset_feet()

	_tween = create_tween()
	_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_tween.tween_property(boot, "position",
		rest + Vector3(0.0, lift, -0.015), 0.16)
	_tween.parallel().tween_property(boot, "rotation:x",
		rest_rotation.x + deg_to_rad(TOE_UP_DEG * 0.6), 0.16)

func cancel_charge() -> void:
	_reset_feet()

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

# --- Helpers --------------------------------------------------------------

func _reset_feet() -> void:
	# Finish any previous animation cleanly before starting a new one.
	if _tween and _tween.is_valid():
		_tween.kill()
	_tween = null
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
