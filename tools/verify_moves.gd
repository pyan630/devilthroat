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
const STEP_LIFT := 0.2
const STEP_REACH := 0.22
const HOVER_HEIGHT := 0.18
const HOLD_TIME := 0.35
const CHARGE_ARC_TIME := 0.12
const NORMAL_STEP_TIME := 0.25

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

func _ready() -> void:
	seed(424242)
	_main = load("res://main.tscn").instantiate()
	_spawner = _main.get_node("ObstacleSpawner")
	_spawner.set("enabled", false)
	add_child(_main)
	_camera_bob = _main.get_node("Player/Head/CameraBob") as Node3D
	_camera = _main.get_node("Player/Head/CameraBob/Camera") as Camera3D
	_head = _main.get_node("Player/Head") as Node3D
	_feet = _main.get_node("Player/Feet") as Node3D
	_left_foot = _feet.get_node("LeftFoot") as Node3D
	_right_foot = _feet.get_node("RightFoot") as Node3D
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
				_left_rest_pos = _left_foot.position
				_right_rest_pos = _right_foot.position
				_charge_rest = _left_rest_pos
				_record("start")
				_press(0)
				_phase = 1
				_phase_label = "hold_left"
				_hold_frames = 0
		1:
			_record(_phase_label)
			_charge_samples.append(_left_foot.position)
			_hold_frames += 1
			if _hold_frames >= HOLD_FRAMES:
				_check_charge_continuity("left", _charge_rest)
				_record("release_left")
				_release(0)
				_phase = 2
				_phase_label = "after_left"
				_settle = 0
		2:
			_record(_phase_label)
			_settle += 1
			if _settle >= SETTLE_FRAMES:
				_charge_rest = _right_rest_pos
				_charge_samples.clear()
				_press(1)
				_phase = 3
				_phase_label = "hold_right"
				_hold_frames = 0
		3:
			_record(_phase_label)
			_charge_samples.append(_right_foot.position)
			_hold_frames += 1
			if _hold_frames >= HOLD_FRAMES:
				_check_charge_continuity("right", _charge_rest)
				_record("release_right")
				_release(1)
				_phase = 4
				_phase_label = "after_right"
				_settle = 0
		4:
			_record(_phase_label)
			_settle += 1
			if _settle >= SETTLE_FRAMES:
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

## A continuous charge must never stall before full progress and must end at the
## two-up hover. This catches a pose switch or stop at the next stair.
func _check_charge_continuity(label: String, rest: Vector3) -> void:
	if _charge_samples.size() < FULL_CHARGE_FRAMES:
		_charge_fail = true
		push_error("charge %s: not enough samples" % label)
		return
	var min_move := INF
	var max_path_error := 0.0
	var hover_y := rest.y + 2.0 * STEP_HEIGHT + HOVER_HEIGHT
	for i in range(2, FULL_CHARGE_FRAMES - 2):
		var a := _charge_samples[i - 1]
		var b := _charge_samples[i]
		min_move = minf(min_move, Vector2(b.y - a.y, b.z - a.z).length())
	# Compare every charge frame with the intended path: the normal-step arc for
	# charge_arc_time, then a C1 Hermite continuation to the two-up hover. A
	# stop, span switch or jump at the next stair deviates from this model.
	for i in range(FULL_CHARGE_FRAMES):
		var time := float(i + 1) / 60.0
		var expected_pos := _expected_charge_position(time, rest)
		max_path_error = maxf(max_path_error,
			(_charge_samples[i] - expected_pos).length())
	var final := _charge_samples[_charge_samples.size() - 1]
	# The probe always looks straight ahead, so the charge target is lane centre.
	var expected := Vector3(
		0.0, hover_y, rest.z - 2.0 * STEP_DEPTH)
	var final_error := (final - expected).length()
	print("charge %s: min_move=%.4f path_error=%.4f final_error=%.4f"
		% [label, min_move, max_path_error, final_error])
	if min_move < 0.002:
		_charge_fail = true
		push_error("charge %s: stalled before full progress" % label)
	if max_path_error > 0.03:
		_charge_fail = true
		push_error("charge %s: does not follow one eased path" % label)
	if final_error > 0.03:
		_charge_fail = true
		push_error("charge %s: did not reach the two-up hover" % label)

func _expected_charge_position(time: float, rest: Vector3) -> Vector3:
	var hover := Vector3(
		0.0, rest.y + 2.0 * STEP_HEIGHT + HOVER_HEIGHT,
		rest.z - 2.0 * STEP_DEPTH)
	if time <= CHARGE_ARC_TIME:
		return _normal_arc_position(time / NORMAL_STEP_TIME, rest)
	var arc_t := CHARGE_ARC_TIME / NORMAL_STEP_TIME
	var p0 := _normal_arc_position(arc_t, rest)
	var v0 := _normal_arc_velocity(arc_t, rest)
	var span := maxf(0.001, HOLD_TIME - CHARGE_ARC_TIME)
	var u := clampf((time - CHARGE_ARC_TIME) / span, 0.0, 1.0)
	var u2 := u * u
	var u3 := u2 * u
	var h00 := 2.0 * u3 - 3.0 * u2 + 1.0
	var h10 := u3 - 2.0 * u2 + u
	var h01 := -2.0 * u3 + 3.0 * u2
	return p0 * h00 + v0 * (span * h10) + hover * h01

func _normal_arc_position(t: float, rest: Vector3) -> Vector3:
	var lift_pos := rest + Vector3(0.0, STEP_LIFT, -STEP_REACH * 0.35)
	var swing_pos := rest + Vector3(0.0, STEP_LIFT * 0.8, -STEP_REACH)
	var pos: Vector3
	if t <= 0.35:
		pos = rest.lerp(lift_pos, _sine_in_out(t / 0.35))
	elif t <= 0.6:
		pos = lift_pos.lerp(swing_pos, _sine_in_out((t - 0.35) / 0.25))
	else:
		pos = swing_pos.lerp(rest, _sine_in_out((t - 0.6) / 0.4))
	pos.x = 0.0
	return pos

func _normal_arc_velocity(t: float, rest: Vector3) -> Vector3:
	const EPS := 0.001
	var a := _normal_arc_position(clampf(t - EPS, 0.0, 1.0), rest)
	var b := _normal_arc_position(clampf(t + EPS, 0.0, 1.0), rest)
	return (b - a) / (2.0 * EPS * NORMAL_STEP_TIME)

func _sine_in_out(u: float) -> float:
	return 0.5 - 0.5 * cos(PI * clampf(u, 0.0, 1.0))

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
	get_tree().quit(1 if _charge_fail else 0)
