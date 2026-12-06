extends Node
## Headless wet-slip regression harness (not part of the game).
##
## Forces a wet big-step slip and records the slip animation, feet, camera,
## stamina and darkness so the slip path can be compared with an older commit.

const HOLD_FRAMES := 30
const RECORD_FRAMES := 90

var _main: Node
var _feet: Node3D
var _left_foot: Node3D
var _right_foot: Node3D
var _camera_bob: Node3D
var _camera: Camera3D
var _head: Node3D
var _stamina: Node
var _darkness: Node
var _section: Node

var _lines: PackedStringArray = []
var _frame := 0
var _phase := 0
var _hold := 0
var _settle := 0
var _finished := false

func _ready() -> void:
	seed(525252)
	_main = load("res://main.tscn").instantiate()
	_main.get_node("ObstacleSpawner").set("enabled", false)
	add_child(_main)
	if _main.has_method("start_for_probes"):
		_main.call("start_for_probes")
	_feet = _main.get_node("Player/Feet") as Node3D
	_left_foot = _feet.get_node("LeftFoot") as Node3D
	_right_foot = _feet.get_node("RightFoot") as Node3D
	_camera_bob = _main.get_node("Player/Head/CameraBob") as Node3D
	_camera = _main.get_node("Player/Head/CameraBob/Camera") as Camera3D
	_head = _main.get_node("Player/Head") as Node3D
	_stamina = _main.get_node("Stamina")
	_darkness = _main.get_node("DarknessLayer")
	_section = _main.get_node("SectionOne")
	_section.call("register_wet_step", 0)
	if _main.has_method("get_state"):
		_main.get_node("Stepping").set("wet_slip_chance", 1.0)
	else:
		_main.set("wet_slip_chance", 1.0)
	process_priority = 100

func _process(_delta: float) -> void:
	_frame += 1
	if _finished:
		_finish()
		return
	match _phase:
		0:
			if _frame >= 4:
				_record("start")
				_press(0)
				_phase = 1
				_hold = 0
		1:
			_hold += 1
			if _hold >= HOLD_FRAMES:
				_release(0)
				_phase = 2
				_settle = 0
		2:
			_record("slip")
			_settle += 1
			if _settle >= RECORD_FRAMES:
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

func _state() -> int:
	if _main.has_method("get_state"):
		return int(_main.get_state())
	return int(_main.get("_state"))

func _record(label: String) -> void:
	var step := int(_main.get_step_count()) \
		if _main.has_method("get_step_count") else int(_main.get("_step_count"))
	var text := (
		"f%04d %s state=%d step=%d "
		+ "player=(%.5f,%.5f,%.5f) "
		+ "lL=(%.5f,%.5f,%.5f) lG=(%.5f,%.5f,%.5f) "
		+ "rL=(%.5f,%.5f,%.5f) rG=(%.5f,%.5f,%.5f) "
		+ "lrot=(%.5f,%.5f,%.5f) rrot=(%.5f,%.5f,%.5f) "
		+ "bob=(%.5f,%.5f,%.5f) bobr=(%.5f,%.5f,%.5f) fov=%.4f "
		+ "stamina=%.3f darkness=%.5f"
	) % [
		_frame, label, _state(), step,
		(_main.get_node("Player") as Node3D).position.x,
		(_main.get_node("Player") as Node3D).position.y,
		(_main.get_node("Player") as Node3D).position.z,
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
		float(_stamina.call("get_stamina_value")),
		float(_darkness.call("get_darkness_level")),
	]
	_lines.append(text)

func _finish() -> void:
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_slip_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("verify_slip: cannot write " + path)
	else:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
		print("verify_slip: wrote %d lines to %s" % [_lines.size(), path])
	get_tree().quit()
