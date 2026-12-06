extends Node
## Headless normal-step probe that drives the real _unhandled_input path.
##
## The driver runs before Main (process_priority -200), matching the input phase
## of a real click, then records the end-of-frame transforms at the top of the
## next frame.

const PRESS_FRAME := 4
const RELEASE_FRAME := 8
const END_FRAME := 90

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
var _finished := false

func _ready() -> void:
	seed(818181)
	_main = load("res://main.tscn").instantiate()
	_main.get_node("ObstacleSpawner").set("enabled", false)
	add_child(_main)
	if _main.has_method("start_for_probes"):
		_main.call("start_for_probes")
	_player = _main.get_node("Player") as Node3D
	_feet = _player.get_node("Feet") as Node3D
	_left_foot = _feet.get_node("LeftFoot") as Node3D
	_right_foot = _feet.get_node("RightFoot") as Node3D
	_camera_bob = _player.get_node("Head/CameraBob") as Node3D
	_camera = _main.get_node("Player/Head/CameraBob/Camera") as Camera3D
	_head = _main.get_node("Player/Head") as Node3D
	process_priority = -200
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)

func _process(_delta: float) -> void:
	_frame += 1
	if _finished:
		_finish()
		return
	# State at the start of this frame is the previous frame's rendered result.
	if _frame > 1:
		_record("frame")
	if _frame == PRESS_FRAME:
		_send_click(true)
	if _frame == RELEASE_FRAME:
		_send_click(false)
	if _frame >= END_FRAME:
		_finished = true

func _send_click(pressed: bool) -> void:
	# Joypad button 9 is the second binding of step_left. Using it exercises the
	# real _unhandled_input route without depending on headless mouse capture.
	var event := InputEventJoypadButton.new()
	event.button_index = JOY_BUTTON_LEFT_SHOULDER
	event.pressed = pressed
	event.pressure = 1.0 if pressed else 0.0
	_main._unhandled_input(event)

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
		+ "player=(%.5f,%.5f,%.5f) feet_p=(%.5f,%.5f,%.5f) "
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

func _finish() -> void:
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_input_step_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("verify_input_step: cannot write " + path)
	else:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
		print("verify_input_step: wrote %d lines to %s" % [_lines.size(), path])
	get_tree().quit()
