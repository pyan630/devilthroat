extends Node
## Headless shrine/checkpoint/restart regression harness (not part of the game).
##
## Teleports to the save shrine, takes an item, forces a catch, restarts from the
## checkpoint, then clears the checkpoint and restarts from the bottom. It writes
## a frame trace of run state and camera transforms so both restart paths can be
## diffed against an older commit.

const SETTLE_FRAMES := 130

var _main: Node
var _shrine: Node
var _save_step := 0
var _camera_bob: Node3D
var _camera: Camera3D
var _head: Node3D
var _darkness: Node
var _stamina: Node

var _lines: PackedStringArray = []
var _frame := 0
var _phase := 0
var _wait := 0
var _settle := 0
var _finished := false

func _ready() -> void:
	seed(909090)
	_main = load("res://main.tscn").instantiate()
	_main.get_node("ObstacleSpawner").set("enabled", false)
	add_child(_main)
	if _main.has_method("start_for_probes"):
		_main.call("start_for_probes")
	_shrine = _main.get_node("Shrine")
	_save_step = int(_shrine.call("get_save_shrine_steps")[0])
	_camera_bob = _main.get_node("Player/Head/CameraBob") as Node3D
	_camera = _main.get_node("Player/Head/CameraBob/Camera") as Camera3D
	_head = _main.get_node("Player/Head") as Node3D
	_darkness = _main.get_node("DarknessLayer")
	_stamina = _main.get_node("Stamina")
	process_priority = 100

func _process(_delta: float) -> void:
	_frame += 1
	if _finished:
		_finish()
		return
	match _phase:
		0:
			if _frame >= 4:
				_teleport(_save_step)
				_shrine.call("on_step_reached", _save_step)
				_record("teleported_save")
				_phase = 1
				_wait = 0
		1:
			_wait += 1
			if _wait >= 100:
				if not _locked() and not _chosen():
					_shrine.call("choose", 0)
					_record("chose_save")
				_phase = 2
		2:
			if bool(_shrine.call("has_checkpoint")) \
					and not bool(_shrine.call("is_active")):
				_record("checkpoint_saved")
				_phase = 3
				_wait = 0
		3:
			_main.call("_on_darkness_caught")
			_record("forced_catch_checkpoint")
			_phase = 4
			_wait = 0
		4:
			_wait += 1
			if _wait >= 2:
				_restart()
				_record("restart_checkpoint")
				_phase = 5
				_settle = 0
		5:
			_record("after_checkpoint")
			_settle += 1
			if _settle >= SETTLE_FRAMES:
				_shrine.call("reset_shrine")
				_main.call("_on_darkness_caught")
				_record("forced_catch_bottom")
				_phase = 6
				_wait = 0
		6:
			_wait += 1
			if _wait >= 2:
				_restart()
				_record("restart_bottom")
				_phase = 7
				_settle = 0
		7:
			_record("after_bottom")
			_settle += 1
			if _settle >= SETTLE_FRAMES:
				_finished = true

func _teleport(step: int) -> void:
	if _main.has_method("debug_teleport"):
		_main.debug_teleport(step, 0)
	else:
		_main.call("_teleport_debug", step, 0)

func _restart() -> void:
	if _main.has_method("restart_after_caught"):
		_main.restart_after_caught()
	else:
		_main.call("_restart_after_caught")

func _step_count() -> int:
	if _main.has_method("get_step_count"):
		return int(_main.get_step_count())
	return int(_main.get("_step_count"))

func _caught() -> bool:
	if _main.has_method("is_caught"):
		return bool(_main.is_caught())
	return bool(_main.get("_caught"))

func _locked() -> bool:
	if _shrine.has_method("is_locked"):
		return bool(_shrine.is_locked())
	return bool(_shrine.get("_locked"))

func _chosen() -> bool:
	if _shrine.has_method("is_chosen"):
		return bool(_shrine.is_chosen())
	return bool(_shrine.get("_chosen"))

func _record(label: String) -> void:
	var player := _main.get_node("Player") as Node3D
	var text := (
		"f%04d %s step=%d caught=%d shrine_active=%d locked=%d chosen=%d "
		+ "checkpoint=%d has_checkpoint=%d "
		+ "player=(%.4f,%.4f,%.4f) bob=(%.5f,%.5f,%.5f) fov=%.4f "
		+ "head=(%.5f,%.5f,%.5f) stamina=%.2f darkness=%.4f"
	) % [
		_frame, label, _step_count(), int(_caught()),
		int(bool(_shrine.call("is_active"))),
		int(_locked()),
		int(_chosen()),
		int(_shrine.call("checkpoint_step")),
		int(bool(_shrine.call("has_checkpoint"))),
		player.position.x, player.position.y, player.position.z,
		_camera_bob.position.x, _camera_bob.position.y, _camera_bob.position.z,
		_camera.fov,
		_head.rotation.x, _head.rotation.y, _head.rotation.z,
		float(_stamina.call("get_stamina_value")),
		float(_darkness.call("get_darkness_level")),
	]
	_lines.append(text)

func _finish() -> void:
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_restart_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("verify_restart: cannot write " + path)
	else:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
		print("verify_restart: wrote %d lines to %s" % [_lines.size(), path])
	get_tree().quit()
