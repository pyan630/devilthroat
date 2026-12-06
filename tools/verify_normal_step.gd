extends Node
## Headless normal-step regression harness (not part of the game).
##
## Performs quick press/release steps (no big-step hold) and records the feet
## root, each boot's local/global transform and the player/camera every frame.
## This is the probe that catches normal-step animation regressions.

const HOLD_FRAMES := 4
const SETTLE_FRAMES := 55
## Halfway through a 0.25 s step at 60 FPS. Used by the visual diagnostic.
const STEP_MID_FRAME := 10

var _main: Node
var _feet: Node3D
var _left_foot: Node3D
var _right_foot: Node3D
var _player: Node3D
var _camera_bob: Node3D
var _camera: Camera3D
var _head: Node3D

var _lines: PackedStringArray = []
var _frame := 0
var _phase := 0
var _trail_world_z_start := 0.0
var _lead_local_z_start := 0.0
var _lead_rest_z := 0.0
var _trail_rest_z := 0.0
var _diagnosed := false
var _visual_fail := false
var _hold := 0
var _settle := 0
var _finished := false

func _ready() -> void:
	seed(717171)
	_main = load("res://main.tscn").instantiate()
	_main.get_node("ObstacleSpawner").set("enabled", false)
	add_child(_main)
	_player = _main.get_node("Player") as Node3D
	_feet = _player.get_node("Feet") as Node3D
	_left_foot = _feet.get_node("LeftFoot") as Node3D
	_right_foot = _feet.get_node("RightFoot") as Node3D
	_camera_bob = _player.get_node("Head/CameraBob") as Node3D
	_camera = _player.get_node("Head/CameraBob/Camera") as Camera3D
	_head = _player.get_node("Head") as Node3D
	process_priority = 100
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)

func _process(_delta: float) -> void:
	_frame += 1
	if _finished:
		_finish()
		return
	match _phase:
		0:
			if _frame >= 4:
				_lead_rest_z = _left_foot.position.z
				_trail_rest_z = _right_foot.position.z
				_record("start")
				_press(0)
				_phase = 1
				_hold = 0
		1:
			_record("hold_left")
			_hold += 1
			if _hold >= HOLD_FRAMES:
				_release(0)
				_phase = 2
				_settle = 0
		2:
			if _settle == 0:
				_trail_world_z_start = _right_foot.global_position.z
				_lead_local_z_start = _left_foot.position.z
			_record("step_left")
			_settle += 1
			if _settle == STEP_MID_FRAME:
				_diagnose_normal_step()
			if _settle >= SETTLE_FRAMES:
				_check_normal_end()
				_press(1)
				_phase = 3
				_hold = 0
		3:
			_record("hold_right")
			_hold += 1
			if _hold >= HOLD_FRAMES:
				_release(1)
				_phase = 4
				_settle = 0
		4:
			_record("step_right")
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

func _step_count() -> int:
	if _main.has_method("get_step_count"):
		return int(_main.get_step_count())
	return int(_main.get("_step_count"))

func _state() -> int:
	if _main.has_method("get_state"):
		return int(_main.get_state())
	return int(_main.get("_state"))

func _record(label: String) -> void:
	var text := (
		"f%04d %s step=%d state=%d "
		+ "player=(%.5f,%.5f,%.5f) "
		+ "feet_p=(%.5f,%.5f,%.5f) "
		+ "lL=(%.5f,%.5f,%.5f) lG=(%.5f,%.5f,%.5f) "
		+ "rL=(%.5f,%.5f,%.5f) rG=(%.5f,%.5f,%.5f) "
		+ "lrot=(%.5f,%.5f,%.5f) rrot=(%.5f,%.5f,%.5f) "
		+ "bob=(%.5f,%.5f,%.5f) bobr=(%.5f,%.5f,%.5f) fov=%.4f "
		+ "head_r=(%.5f,%.5f,%.5f)"
	) % [
		_frame, label, _step_count(), _state(),
		_player.position.x, _player.position.y, _player.position.z,
		_feet.position.x, _feet.position.y, _feet.position.z,
		_left_foot.position.x, _left_foot.position.y, _left_foot.position.z,
		_left_foot.global_position.x, _left_foot.global_position.y,
		_left_foot.global_position.z,
		_right_foot.position.x, _right_foot.position.y, _right_foot.position.z,
		_right_foot.global_position.x, _right_foot.global_position.y,
		_right_foot.global_position.z,
		_left_foot.rotation.x, _left_foot.rotation.y, _left_foot.rotation.z,
		_right_foot.rotation.x, _right_foot.rotation.y, _right_foot.rotation.z,
		_camera_bob.position.x, _camera_bob.position.y, _camera_bob.position.z,
		_camera_bob.rotation.x, _camera_bob.rotation.y, _camera_bob.rotation.z,
		_camera.fov,
		_head.rotation.x, _head.rotation.y, _head.rotation.z,
	]
	_lines.append(text)

## Flags the visible symptom of a non-planted normal step: the trailing boot
## travels with the body instead of staying on the old stair.
func _diagnose_normal_step() -> void:
	if _diagnosed:
		return
	_diagnosed = true
	var trail_slide := absf(_right_foot.global_position.z - _trail_world_z_start)
	var lead_local_back := _left_foot.position.z - _lead_local_z_start
	if trail_slide > 0.05:
		_visual_fail = true
		push_error("normal step: trailing foot slid %.3f m by mid-step"
			% trail_slide)
	print("normal step mid metrics: trail_slide=%.3f lead_local_back=%.3f"
		% [trail_slide, lead_local_back])

## Releasing early must still land both boots on the next stair, wherever the
## charge had reached.
func _check_normal_end() -> void:
	var expected_lead := _player.position.z + _feet.position.z + _lead_rest_z
	var expected_trail := _player.position.z + _feet.position.z + _trail_rest_z
	var lead_error := absf(_left_foot.global_position.z - expected_lead)
	var trail_error := absf(_right_foot.global_position.z - expected_trail)
	print("normal step end metrics: lead_error=%.3f trail_error=%.3f"
		% [lead_error, trail_error])
	if lead_error > 0.03 or trail_error > 0.03:
		_visual_fail = true
		push_error("normal step: boots did not land on the next stair")

func _finish() -> void:
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_normal_step_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("verify_normal_step: cannot write " + path)
	else:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
		print("verify_normal_step: wrote %d lines to %s"
			% [_lines.size(), path])
	get_tree().quit(1 if _visual_fail else 0)
