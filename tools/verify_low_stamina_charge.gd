extends Node
## Headless low-stamina charge probe (not part of the game).
##
## Drains stamina, holds a foot past the big-step threshold, and verifies the
## charging boot settles at the lower charge cap without a jump or pose switch.

const HOLD_FRAMES := 30
const SETTLE_FRAMES := 40

var _main: Node
var _feet: Node3D
var _left_foot: Node3D
var _stamina: Node

var _frame := 0
var _phase := 0
var _hold := 0
var _settle := 0
var _y_at_8 := 0.0
var _y_at_21 := 0.0
var _last_y := 0.0
var _max_jump := 0.0
var _max_jump_after_cap := 0.0
var _big_active_at_21 := false
var _visual_fail := false
var _finished := false

func _ready() -> void:
	seed(636363)
	_main = load("res://main.tscn").instantiate()
	_main.get_node("ObstacleSpawner").set("enabled", false)
	add_child(_main)
	if _main.has_method("start_for_probes"):
		_main.call("start_for_probes")
	_feet = _main.get_node("Player/Feet") as Node3D
	_left_foot = _feet.get_node("LeftFoot") as Node3D
	_stamina = _main.get_node("Stamina")
	_stamina.call("drain", 95.0)
	process_priority = 100

func _process(_delta: float) -> void:
	_frame += 1
	if _finished:
		_finish()
		return
	match _phase:
		0:
			if _frame >= 4:
				_press(0)
				_phase = 1
				_hold = 0
				_last_y = _left_foot.position.y
		1:
			_hold += 1
			var y := _left_foot.position.y
			if _hold > 1:
				var step_move := absf(y - _last_y)
				_max_jump = maxf(_max_jump, step_move)
				if _hold > 8:
					_max_jump_after_cap = maxf(_max_jump_after_cap, step_move)
			_last_y = y
			if _hold == 8:
				_y_at_8 = y
			if _hold == 21:
				_y_at_21 = y
				_big_active_at_21 = bool(_main.is_big_charge_active()) \
					if _main.has_method("is_big_charge_active") else false
			if _hold >= HOLD_FRAMES:
				_release(0)
				_phase = 2
				_settle = 0
		2:
			_settle += 1
			if _settle >= SETTLE_FRAMES:
				_finished = true

func _press(foot: int) -> void:
	if _main.has_method("press_foot"):
		_main.press_foot(foot)
	else:
		_main.call("_on_foot_pressed", foot)

func _release(foot: int) -> void:
	if _main.has_method("release_foot"):
		_main.release_foot(foot)
	else:
		_main.call("_on_foot_released", foot)

func _fail(message: String) -> void:
	print("verify_low_stamina_charge: FAIL - " + message)
	push_error(message)

func _finish() -> void:
	var cap_drift := absf(_y_at_21 - _y_at_8)
	print("low-stamina charge metrics: cap_drift=%.4f max_jump=%.4f "
		% [cap_drift, _max_jump] + "after_cap=%.4f big=%s"
		% [_max_jump_after_cap, str(_big_active_at_21)])
	if cap_drift > 0.005:
		_visual_fail = true
		_fail("low-stamina charge: foot kept moving after the cap")
	if _max_jump_after_cap > 0.01:
		_visual_fail = true
		_fail("low-stamina charge: foot jumped %.3f m after the cap"
			% _max_jump_after_cap)
	if _big_active_at_21:
		_visual_fail = true
		_fail("low-stamina charge: big charge started despite the cap")
	if _visual_fail:
		print("verify_low_stamina_charge: FAIL cap_drift=%.4f after_cap=%.4f big=%s" % [
			cap_drift, _max_jump_after_cap, str(_big_active_at_21)])
	get_tree().quit(1 if _visual_fail else 0)
