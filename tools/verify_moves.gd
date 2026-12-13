extends Node
## Headless movement/feel regression harness (not part of the game).
##
## Unlike verify_run.gd (which plays quick steps to the summit), this probe holds
## each foot long enough to trigger a big step. It records player, feet, camera
## bob/FOV, head and target-preview transforms every frame, so camera/timing
## refactors can be diffed against an older commit.

const HOLD_FRAMES := 30
const SETTLE_FRAMES := 55
## The default big-step charge reaches full progress after ~0.35 s at 60 FPS.
const FULL_CHARGE_FRAMES := 21
const STEP_HEIGHT := 0.3
const STEP_DEPTH := 0.4
const HOVER_HEIGHT := 0.04   # fallback; the real value is read from Stepping
## Holds and waits also last at least this much GAME time (sum of frame
## deltas), so the test behaves the same with uncapped headless frames and with
## --fixed-fps (where frames run as fast as possible at 1/60 s each).
const HOLD_MIN_TIME := 0.8
const STALL_WINDOW := 0.05
const HOLD_TIME := 0.35
const CHARGE_EASE := 2.6

var _main: Node
var _camera_bob: Node3D
var _camera: Camera3D
var _head: Node3D
var _feet: Node3D
var _left_foot: Node3D
var _right_foot: Node3D
var _spawner: Node

var _lines: PackedStringArray = []
var _frame := 0
var _phase := 0
var _hold_frames := 0
var _settle := 0
var _phase_label := ""
var _finished := false
var _charge_samples: Array[Vector3] = []
var _charge_rest := Vector3.ZERO
var _left_rest_pos := Vector3.ZERO
var _right_rest_pos := Vector3.ZERO
var _charge_fail := false
var _time := 0.0              # game time since start (s)
var _hold_start := 0.0
var _settle_start := 0.0
const SETTLE_MIN_TIME := 1.0
const START_MIN_TIME := 0.25
var _charge_times: Array[float] = []

func _ready() -> void:
	seed(424242)
	_main = load("res://main.tscn").instantiate()
	_spawner = _main.get_node("ObstacleSpawner")
	_spawner.set("enabled", false)
	add_child(_main)
	if _main.has_method("start_for_probes"):
		_main.call("start_for_probes")
	_camera_bob = _main.get_node("Player/Head/CameraBob") as Node3D
	_camera = _main.get_node("Player/Head/CameraBob/Camera") as Camera3D
	_head = _main.get_node("Player/Head") as Node3D
	_feet = _main.get_node("Player/Feet") as Node3D
	_left_foot = _feet.get_node("LeftFoot") as Node3D
	_right_foot = _feet.get_node("RightFoot") as Node3D
	process_priority = 100
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)

func _process(delta: float) -> void:
	_frame += 1
	_time += delta
	if _finished:
		_finish()
		return
	match _phase:
		0:
			if _frame >= 4 and _time >= START_MIN_TIME:
				_left_rest_pos = _rel(_left_foot)
				_right_rest_pos = _rel(_right_foot)
				_charge_rest = _left_rest_pos
				_record("start")
				_press(0)
				_hold_start = _time
				_phase = 1
				_phase_label = "hold_left"
				_hold_frames = 0
		1:
			_record(_phase_label)
			_charge_samples.append(_rel(_left_foot))
			_charge_times.append(_time)
			_hold_frames += 1
			if _hold_frames >= HOLD_FRAMES \
					and _time - _hold_start >= HOLD_MIN_TIME:
				_check_charge_continuity("left", _charge_rest)
				_record("release_left")
				_release(0)
				_phase = 2
				_phase_label = "after_left"
				_settle = 0
				_settle_start = _time
		2:
			_record(_phase_label)
			_settle += 1
			if _settle >= SETTLE_FRAMES \
					and _time - _settle_start >= SETTLE_MIN_TIME:
				_charge_rest = _rel(_right_foot)
				_charge_samples.clear()
				_charge_times.clear()
				_press(1)
				_hold_start = _time
				_phase = 3
				_phase_label = "hold_right"
				_hold_frames = 0
		3:
			_record(_phase_label)
			_charge_samples.append(_rel(_right_foot))
			_charge_times.append(_time)
			_hold_frames += 1
			if _hold_frames >= HOLD_FRAMES \
					and _time - _hold_start >= HOLD_MIN_TIME:
				_check_charge_continuity("right", _charge_rest)
				_record("release_right")
				_release(1)
				_phase = 4
				_phase_label = "after_right"
				_settle = 0
				_settle_start = _time
		4:
			_record(_phase_label)
			_settle += 1
			if _settle >= SETTLE_FRAMES \
					and _time - _settle_start >= SETTLE_MIN_TIME:
				_phase = 5
				_phase_label = "final"
				_settle = 0
		5:
			_record(_phase_label)
			_settle += 1
			if _settle >= 5:
				# Same foot twice in a row: stumble, lockout, camera wobble.
				_press(1)
				_phase = 6
				_phase_label = "hold_stumble"
				_hold_frames = 0
		6:
			_record(_phase_label)
			_hold_frames += 1
			if _hold_frames >= 6:
				_release(1)
				_phase = 7
				_phase_label = "stumble"
				_settle = 0
		7:
			_record(_phase_label)
			_settle += 1
			if _settle >= 100:
				_finished = true

## Boot position relative to the player, measured in world space (while a
## step or charge runs the boots are top-level nodes).
func _rel(boot: Node3D) -> Vector3:
	var player := _main.get_node("Player") as Node3D
	return boot.global_position - player.global_position

## A charge must keep moving until it reaches the two-up hover (no stop at the
## next stair) and end there. Height, speed and stair-edge clearance of the
## charge are measured on the leg model by verify_step_feel.
func _check_charge_continuity(label: String, rest: Vector3) -> void:
	if _charge_samples.size() < FULL_CHARGE_FRAMES:
		_charge_fail = true
		_fail("charge %s: not enough samples" % label)
		return
	var hover := HOVER_HEIGHT
	var stepping := _main.get_node_or_null("Stepping")
	if stepping and stepping.get("big_step_charge_hover_height") != null:
		hover = float(stepping.get("big_step_charge_hover_height"))
	var expected := Vector3(rest.x, rest.y + 2.0 * STEP_HEIGHT + hover,
		rest.z - 2.0 * STEP_DEPTH)
	var final := _charge_samples[_charge_samples.size() - 1]
	var final_error := Vector2(final.y - expected.y, final.z - expected.z).length()
	# Longest stretch of game time without movement while the foot is still on
	# its way (time-based: on a fast machine one frame moves the foot very
	# little). Movement is measured over windows of at least STALL_WINDOW s.
	var started := false
	var longest_still := 0.0
	var still_since := -1.0
	var j := 0
	for i in range(1, _charge_samples.size()):
		while j < i and _charge_times[i] - _charge_times[j] > STALL_WINDOW:
			j += 1
		if _charge_times[i] - _charge_times[j] < STALL_WINDOW * 0.5:
			continue
		var a := _charge_samples[j]
		var b := _charge_samples[i]
		var moved := Vector2(b.y - a.y, b.z - a.z).length()
		var left := Vector2(b.y - expected.y, b.z - expected.z).length()
		if moved > 0.002:
			started = true
		if not started or left < 0.03 or moved > 0.002:
			still_since = -1.0
			continue
		if still_since < 0.0:
			still_since = _charge_times[j]
		longest_still = maxf(longest_still, _charge_times[i] - still_since)
	print("charge %s: longest_stall=%.3f s final_error=%.4f final=%s expected=%s"
		% [label, longest_still, final_error, str(final), str(expected)])
	if not started:
		_charge_fail = true
		_fail("charge %s: never moved" % label)
	if longest_still > 0.1:
		_charge_fail = true
		_fail("charge %s: stalled before full progress" % label)
	if final_error > 0.03:
		_charge_fail = true
		_fail("charge %s: did not reach the two-up hover" % label)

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

func _caught() -> bool:
	if _main.has_method("is_caught"):
		return bool(_main.is_caught())
	return bool(_main.get("_caught"))

func _holding() -> bool:
	if _main.has_method("is_holding"):
		return bool(_main.is_holding())
	return bool(_main.get("_hold_active"))

func _record(label: String) -> void:
	var target := _main.get_node_or_null("StepTarget") as MeshInstance3D
	var target_alpha := 0.0
	var target_visible := false
	var target_pos := Vector3.ZERO
	if target:
		target_visible = target.visible
		target_pos = target.position
		if target.material_override is StandardMaterial3D:
			target_alpha = (target.material_override as StandardMaterial3D).albedo_color.a
	var player := _main.get_node("Player") as Node3D
	var big := false
	if _main.has_method("is_big_charge_active"):
		big = bool(_main.is_big_charge_active())
	elif _main.get("_big_charge_active") != null:
		big = bool(_main.get("_big_charge_active"))
	var text := (
		"f%04d %s step=%d state=%d hold=%d big=%d caught=%d "
		+ "player=(%.4f,%.4f,%.4f) "
		+ "bob_p=(%.5f,%.5f,%.5f) bob_r=(%.5f,%.5f,%.5f) fov=%.4f "
		+ "head_r=(%.5f,%.5f,%.5f) "
		+ "target=%d a=%.4f tp=(%.4f,%.4f,%.4f) "
		+ "lfoot_p=(%.4f,%.4f,%.4f) lfoot_r=(%.4f,%.4f,%.4f) "
		+ "rfoot_p=(%.4f,%.4f,%.4f) rfoot_r=(%.4f,%.4f,%.4f)"
	) % [
			_frame, label, _step_count(), _state(), int(_holding()), int(big),
			int(_caught()),
			player.position.x, player.position.y, player.position.z,
			_camera_bob.position.x, _camera_bob.position.y, _camera_bob.position.z,
			_camera_bob.rotation.x, _camera_bob.rotation.y, _camera_bob.rotation.z,
			_camera.fov,
			_head.rotation.x, _head.rotation.y, _head.rotation.z,
			int(target_visible), target_alpha,
			target_pos.x, target_pos.y, target_pos.z,
			_left_foot.position.x, _left_foot.position.y, _left_foot.position.z,
			_left_foot.rotation.x, _left_foot.rotation.y, _left_foot.rotation.z,
			_right_foot.position.x, _right_foot.position.y, _right_foot.position.z,
			_right_foot.rotation.x, _right_foot.rotation.y, _right_foot.rotation.z,
		]
	_lines.append(text)

func _fail(message: String) -> void:
	print("verify_moves: FAIL - " + message)
	push_error(message)

func _finish() -> void:
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_moves_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("verify_moves: cannot write " + path)
	else:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
		print("verify_moves: wrote %d lines to %s" % [_lines.size(), path])
	if _charge_fail:
		print("verify_moves: FAIL charge animation checks")
	get_tree().quit(1 if _charge_fail else 0)
