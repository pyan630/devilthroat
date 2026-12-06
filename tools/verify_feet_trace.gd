extends Node
## Headless foot-animation trace (not part of the game).
##
## Runs normal steps, two big steps including the charge hold, a stumble and a
## wet slip, recording both boots' local/global positions and rotations every
## frame. Run the same probe on the 5bc7dea project and diff the traces.

var _main: Node
var _feet: Node3D
var _left_foot: Node3D
var _right_foot: Node3D
var _stamina: Node
var _section: Node

var _lines: PackedStringArray = []
var _frame := 0
var _phase := 0
var _timer := 0
var _finished := false

func _ready() -> void:
	seed(747474)
	_main = load("res://main.tscn").instantiate()
	_main.get_node("ObstacleSpawner").set("enabled", false)
	add_child(_main)
	if _main.has_method("start_for_probes"):
		_main.call("start_for_probes")
	_feet = _main.get_node("Player/Feet") as Node3D
	_left_foot = _feet.get_node("LeftFoot") as Node3D
	_right_foot = _feet.get_node("RightFoot") as Node3D
	_stamina = _main.get_node("Stamina")
	_section = _main.get_node_or_null("SectionOne")
	var stepping := _main.get_node_or_null("Stepping")
	if stepping != null:
		stepping.set("wet_slip_chance", 1.0)
	else:
		_main.set("wet_slip_chance", 1.0)
	process_priority = 100

func _process(_delta: float) -> void:
	_frame += 1
	if _finished:
		_finish()
		return
	_record()
	match _phase:
		0:
			if _frame >= 4:
				_begin_action()
				_press(0)
				_hold(4)
		1:
			if _tick():
				_release(0)
				_wait(40)
		2:
			if _tick():
				_press(1)
				_hold(4)
		3:
			if _tick():
				_release(1)
				_wait(40)
		4:
			if _tick():
				_press(0)
				_hold(30)
		5:
			if _tick():
				_release(0)
				_wait(60)
		6:
			if _tick():
				_press(1)
				_hold(4)
		7:
			if _tick():
				_release(1)
				_wait(40)
		8:
			if _tick():
				# Same foot twice: stumble.
				_press(1)
				_hold(4)
		9:
			if _tick():
				_release(1)
				_wait(80)
		10:
			if _tick():
				# Force a wet big step so play_slip runs.
				_stamina.set("_stamina", 100.0)
				_stamina.set("_time_since_step", 999.0)
				if _section != null:
					_section.call("register_wet_step", _step_count())
				_press(0)
				_hold(30)
		11:
			if _tick():
				_release(0)
				_wait(90)
		12:
			if _tick():
				_finished = true

func _begin_action() -> void:
	_timer = 0

func _hold(frames: int) -> void:
	_phase += 1
	_timer = frames

func _wait(frames: int) -> void:
	_phase += 1
	_timer = frames

func _tick() -> bool:
	_timer -= 1
	return _timer <= 0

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

func _record() -> void:
	var text := (
		"f%04d phase=%d step=%d state=%d "
		+ "lL=(%.5f,%.5f,%.5f) lG=(%.5f,%.5f,%.5f) "
		+ "rL=(%.5f,%.5f,%.5f) rG=(%.5f,%.5f,%.5f) "
		+ "lrot=(%.5f,%.5f,%.5f) rrot=(%.5f,%.5f,%.5f)"
	) % [
		_frame, _phase, _step_count(), _state(),
		_left_foot.position.x, _left_foot.position.y, _left_foot.position.z,
		_left_foot.global_position.x, _left_foot.global_position.y,
		_left_foot.global_position.z,
		_right_foot.position.x, _right_foot.position.y, _right_foot.position.z,
		_right_foot.global_position.x, _right_foot.global_position.y,
		_right_foot.global_position.z,
		_left_foot.rotation.x, _left_foot.rotation.y, _left_foot.rotation.z,
		_right_foot.rotation.x, _right_foot.rotation.y, _right_foot.rotation.z,
	]
	_lines.append(text)

func _finish() -> void:
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_feet_trace_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("verify_feet_trace: cannot write " + path)
	else:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
		print("verify_feet_trace: wrote %d lines to %s"
			% [_lines.size(), path])
	get_tree().quit()
