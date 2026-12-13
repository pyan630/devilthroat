extends Node
## Headless foot-rotation regression probe (not part of the game).
##
## Exercises normal taps, a charged big step, a stumble and a slip, and checks
## that foot pitch stays small and always returns to the rest rotation.

const REST_EPS_DEG := 1.5
const MAX_JUMP_DEG := 30.0

var _main: Node
var _feet: Node3D
var _left: Node3D
var _right: Node3D
var _left_rest := Vector3.ZERO
var _right_rest := Vector3.ZERO

var _frame := 0
var _phase := 0
var _timer := 0
var _last_left := Vector3.ZERO
var _last_right := Vector3.ZERO
var _max_pitch_deg := 0.0
var _max_yaw_deg := 0.0
var _max_roll_deg := 0.0
var _max_jump_deg := 0.0
var _rest_failures := 0
var _finished := false

func _ready() -> void:
	seed(919191)
	_main = load("res://main.tscn").instantiate()
	_main.get_node("ObstacleSpawner").set("enabled", false)
	add_child(_main)
	if _main.has_method("start_for_probes"):
		_main.call("start_for_probes")
	_feet = _main.get_node("Player/Feet") as Node3D
	_left = _feet.get_node("LeftFoot") as Node3D
	_right = _feet.get_node("RightFoot") as Node3D
	_left_rest = _left.rotation
	_right_rest = _right.rotation
	_last_left = _left.rotation
	_last_right = _right.rotation
	process_priority = 100

func _process(delta: float) -> void:
	_time += delta
	_frame += 1
	if _finished:
		_finish()
		return
	_sample()
	match _phase:
		0:
			if _frame >= 4:
				_begin_phase()
				_press(0)
				_hold(4)
		1:
			if _tick_hold():
				_release(0)
				_wait(45)
		2:
			if _tick_wait():
				_check_rest("normal left")
				_press(1)
				_hold(4)
		3:
			if _tick_hold():
				_release(1)
				_wait(45)
		4:
			if _tick_wait():
				_check_rest("normal right")
				_press(0)
				_hold(30)
		5:
			if _tick_hold():
				_release(0)
				_wait(70)
		6:
			if _tick_wait():
				_check_rest("big left")
				_press(1)
				_hold(4)
		7:
			if _tick_hold():
				_release(1)
				_wait(45)
		8:
			if _tick_wait():
				_check_rest("normal right 2")
				# Same foot twice: stumble.
				_press(1)
				_hold(4)
		9:
			if _tick_hold():
				_release(1)
				_wait(90)
		10:
			if _tick_wait():
				_check_rest("stumble")
				_feet.call("play_slip", 0)
				_wait(60)
		11:
			if _tick_wait():
				_check_rest("slip")
				_feet.call("play_stumble", 1)
				_wait(60)
		12:
			if _tick_wait():
				_check_rest("direct stumble")
				_finished = true

func _begin_phase() -> void:
	_timer = 0

var _time := 0.0          # game time (sum of frame deltas)
var _wait_until := 0.0

func _hold(frames: int) -> void:
	_phase += 1
	_timer = frames

func _wait(frames: int) -> void:
	_phase += 1
	_timer = frames
	# Headless frames are uncapped, so also wait the game time those frames
	# would take at 60 fps (works with and without --fixed-fps).
	_wait_until = _time + frames / 60.0

func _tick_hold() -> bool:
	_timer -= 1
	return _timer <= 0

func _tick_wait() -> bool:
	_timer -= 1
	return _timer <= 0 and _time >= _wait_until

func _sample() -> void:
	var pitch := maxf(
		absf(_left.rotation.x - _left_rest.x),
		absf(_right.rotation.x - _right_rest.x))
	var yaw := maxf(
		absf(_left.rotation.y - _left_rest.y),
		absf(_right.rotation.y - _right_rest.y))
	var roll := maxf(
		absf(_left.rotation.z - _left_rest.z),
		absf(_right.rotation.z - _right_rest.z))
	_max_pitch_deg = maxf(_max_pitch_deg, rad_to_deg(pitch))
	_max_yaw_deg = maxf(_max_yaw_deg, rad_to_deg(yaw))
	_max_roll_deg = maxf(_max_roll_deg, rad_to_deg(roll))
	var jump := maxf(
		maxf(absf(_left.rotation.x - _last_left.x),
			absf(_right.rotation.x - _last_right.x)),
		maxf(maxf(absf(_left.rotation.y - _last_left.y),
			absf(_right.rotation.y - _last_right.y)),
			maxf(absf(_left.rotation.z - _last_left.z),
			absf(_right.rotation.z - _last_right.z))))
	_max_jump_deg = maxf(_max_jump_deg, rad_to_deg(jump))
	_last_left = _left.rotation
	_last_right = _right.rotation

func _fail(message: String) -> void:
	print("verify_foot_rotation: FAIL - " + message)
	push_error(message)

func _check_rest(label: String) -> void:
	var left_ok := _left.rotation.distance_to(_left_rest) \
		< deg_to_rad(REST_EPS_DEG)
	var right_ok := _right.rotation.distance_to(_right_rest) \
		< deg_to_rad(REST_EPS_DEG)
	if not left_ok or not right_ok:
		_rest_failures += 1
		_fail("foot rotation %s: did not return to rest (L %s, R %s)"
			% [label, str(_left.rotation), str(_right.rotation)])

func _press(foot: int) -> void:
	_main.press_foot(foot)

func _release(foot: int) -> void:
	_main.release_foot(foot)

func _finish() -> void:
	print("foot rotation metrics: pitch=%.1f° yaw=%.1f° roll=%.1f° "
		% [_max_pitch_deg, _max_yaw_deg, _max_roll_deg]
		+ "max_jump=%.1f° rest_failures=%d"
		% [_max_jump_deg, _rest_failures])
	var failed := _rest_failures > 0 or _max_jump_deg > MAX_JUMP_DEG \
		or _max_yaw_deg > 25.0 or _max_roll_deg > 25.0
	if failed:
		print("verify_foot_rotation: FAIL max_jump=%.1f rest_failures=%d "
			% [_max_jump_deg, _rest_failures]
			+ "yaw=%.1f roll=%.1f" % [_max_yaw_deg, _max_roll_deg])
	get_tree().quit(1 if failed else 0)
