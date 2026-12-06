extends Node
## Headless normal-step regression harness (not part of the game).
##
## Performs quick press/release steps (no big-step hold) and records the feet
## root, each boot's local/global transform and the player/camera every frame.
## This is the probe that catches normal-step animation regressions.

const SETTLE_FRAMES := 55
## Halfway through a 0.25 s step at 60 FPS. Used by the visual diagnostic.
const STEP_MID_FRAME := 10
## 5bc7dea's normal-step arc constants (_play_step_with_lift).
const STEP_LIFT := 0.20
const STEP_REACH := 0.22
## With VERIFY_HOLD_FRAMES=0, compare the tap against the stored 5bc7dea
## normal-arc trace (the charge path bypassed to capture _play_step_with_lift).
const REFERENCE_PATH := "res://tools/reference_normal_arc_5bc7dea.txt"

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
var _lead_rest_y := 0.0
var _lead_max_lift := 0.0
var _lead_max_reach := 0.0
var _trail_rest_z := 0.0
var _lead_rest_pos := Vector3.ZERO
var _trail_rest_pos := Vector3.ZERO
var _lead_rest_rot := Vector3.ZERO
var _trail_rest_rot := Vector3.ZERO
var _ref_lead: Array[Vector3] = []
var _ref_trail: Array[Vector3] = []
var _ref_index := 0
var _ref_failures := 0
var _diagnosed := false
var _visual_fail := false
var _hold := 0
var _settle := 0
var _finished := false
var _hold_frames_required := 4

func _ready() -> void:
	seed(717171)
	var hold_env := OS.get_environment("VERIFY_HOLD_FRAMES")
	if not hold_env.is_empty():
		_hold_frames_required = maxi(0, int(hold_env))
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
	_load_reference()
	process_priority = 100
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)

func _load_reference() -> void:
	var file := FileAccess.open(REFERENCE_PATH, FileAccess.READ)
	if file == null:
		return
	while not file.eof_reached():
		var line := file.get_line().strip_edges()
		if line.is_empty() or line.begins_with("#"):
			continue
		var parts := line.split(",")
		if parts.size() < 6:
			continue
		_ref_lead.append(Vector3(float(parts[0]), float(parts[1]),
			float(parts[2])))
		_ref_trail.append(Vector3(float(parts[3]), float(parts[4]),
			float(parts[5])))

func _process(_delta: float) -> void:
	_frame += 1
	if _finished:
		_finish()
		return
	match _phase:
		0:
			if _frame >= 4:
				_lead_rest_pos = _left_foot.position
				_trail_rest_pos = _right_foot.position
				_lead_rest_rot = _left_foot.rotation
				_trail_rest_rot = _right_foot.rotation
				_lead_rest_z = _left_foot.position.z
				_lead_rest_y = _left_foot.position.y
				_trail_rest_z = _right_foot.position.z
				_record("start")
				_press(0)
				if _hold_frames_required <= 0:
					_release(0)
					_phase = 2
					_settle = 0
				else:
					_phase = 1
					_hold = 0
		1:
			_record("hold_left")
			_hold += 1
			if _hold >= _hold_frames_required:
				_release(0)
				_phase = 2
				_settle = 0
		2:
			if _settle == 0:
				_trail_world_z_start = _right_foot.global_position.z
				_lead_local_z_start = _left_foot.position.z
			_lead_max_lift = maxf(_lead_max_lift,
				_left_foot.position.y - _lead_rest_y)
			_lead_max_reach = maxf(_lead_max_reach,
				_lead_rest_z - _left_foot.position.z)
			if _hold_frames_required == 0 and _ref_index < _ref_lead.size():
				var lead_off := _left_foot.position - _lead_rest_pos
				var trail_off := _right_foot.position - _trail_rest_pos
				if (lead_off - _ref_lead[_ref_index]).length() > 0.002 \
						or (trail_off - _ref_trail[_ref_index]).length() > 0.002:
					_ref_failures += 1
				_ref_index += 1
			_record("step_left")
			_settle += 1
			if _settle == STEP_MID_FRAME:
				_diagnose_normal_step()
			if _settle >= SETTLE_FRAMES:
				_check_normal_end()
				_press(1)
				if _hold_frames_required <= 0:
					_release(1)
					_phase = 4
					_settle = 0
				else:
					_phase = 3
					_hold = 0
		3:
			_record("hold_right")
			_hold += 1
			if _hold >= _hold_frames_required:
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

func _diagnose_normal_step() -> void:
	if _diagnosed:
		return
	_diagnosed = true
	var trail_slide := absf(_right_foot.global_position.z - _trail_world_z_start)
	var lead_local_back := _left_foot.position.z - _lead_local_z_start
	print("normal step mid metrics: trail_slide=%.3f lead_local_back=%.3f"
		% [trail_slide, lead_local_back])

## The released tap must use 5bc7dea's normal arc (same lift/reach) and land
## both boots on the next stair.
func _check_normal_end() -> void:
	var expected_lead := _player.position.z + _feet.position.z + _lead_rest_z
	var expected_trail := _player.position.z + _feet.position.z + _trail_rest_z
	var lead_error := absf(_left_foot.global_position.z - expected_lead)
	var trail_error := absf(_right_foot.global_position.z - expected_trail)
	print("normal step end metrics: lead_error=%.3f trail_error=%.3f "
		% [lead_error, trail_error] + "max_lift=%.3f max_reach=%.3f"
		% [_lead_max_lift, _lead_max_reach])
	var lead_rot_error := absf(
		_left_foot.rotation.x - _lead_rest_rot.x)
	var trail_rot_error := absf(
		_right_foot.rotation.x - _trail_rest_rot.x)
	print("normal step rotation: lead=%.3f° trail=%.3f°"
		% [rad_to_deg(lead_rot_error), rad_to_deg(trail_rot_error)])
	if lead_error > 0.03 or trail_error > 0.03:
		_visual_fail = true
		push_error("normal step: boots did not land on the next stair")
	if lead_rot_error > deg_to_rad(1.5) \
			or trail_rot_error > deg_to_rad(1.5):
		_visual_fail = true
		push_error("normal step: boot did not return to rest rotation")
	if _lead_max_lift < STEP_LIFT - 0.03 or _lead_max_lift > STEP_LIFT + 0.03:
		_visual_fail = true
		push_error("normal step: lift %.3f differs from 5bc7dea"
			% _lead_max_lift)
	if _lead_max_reach < STEP_REACH - 0.03 \
			or _lead_max_reach > STEP_REACH + 0.03:
		_visual_fail = true
		push_error("normal step: reach %.3f differs from 5bc7dea"
			% _lead_max_reach)
	if _hold_frames_required == 0 and not _ref_lead.is_empty():
		print("normal arc reference: matched %d/%d frames"
			% [_ref_index - _ref_failures, _ref_index])
		if _ref_failures > 0 or _ref_index != _ref_lead.size():
			_visual_fail = true
			push_error("normal step: does not match the 5bc7dea normal arc")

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
