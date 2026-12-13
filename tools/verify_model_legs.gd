extends Node
## Model-leg IK probe.
##
## Checks the final modified bone poses (inside the modifier's processed signal)
## while the feet run through normal, interrupted, big, stumble and slip poses.

var _main: MainGame
var _player: Node3D
var _feet: Feet
var _skeleton: Skeleton3D
var _legs: Node3D
var _left_foot: Node3D
var _right_foot: Node3D
var _left_target: Node3D
var _right_target: Node3D
var _camera: Camera3D
var _lines: PackedStringArray = []
var _failed := false
var _frame_checks := 0
var _first_error := ""
var _leg_length := {}
var _rest_hip_local := {}
var _max_lateral := 0.0
var _max_lateral_frame := -1
var _max_lateral_info := ""

func _ready() -> void:
	Features.apply_preset("legs_lab")
	Features.input_assist = true
	_main = load("res://main.tscn").instantiate() as MainGame
	add_child(_main)
	_main.call("start_for_probes")
	await _wait(10)
	_player = _main.get_node("Player") as Node3D
	_feet = _player.get_node("Feet") as Feet
	_legs = _player.get_node("Legs") as Node3D
	_left_foot = _feet.get_node("LeftFoot") as Node3D
	_right_foot = _feet.get_node("RightFoot") as Node3D
	_left_target = _left_foot.get_node("LeftAnkleTarget") as Node3D
	_right_target = _right_foot.get_node("RightAnkleTarget") as Node3D
	_camera = _player.get_node("Head/CameraBob/Camera") as Camera3D
	_skeleton = _legs.find_child("Skeleton3D", true, false) as Skeleton3D
	_expect(_skeleton != null, "Skeleton3D exists under Legs")
	if _skeleton == null:
		_finish()
		return
	for side in ["L", "R"]:
		var hi := _skeleton.find_bone(side + "_hip")
		var ki := _skeleton.find_bone(side + "_knee")
		var ai := _skeleton.find_bone(side + "_ankle")
		var hp := _skeleton.global_transform * _skeleton.get_bone_global_rest(hi).origin
		var kp := _skeleton.global_transform * _skeleton.get_bone_global_rest(ki).origin
		var ap := _skeleton.global_transform * _skeleton.get_bone_global_rest(ai).origin
		_leg_length[side] = hp.distance_to(kp) + kp.distance_to(ap)
		_rest_hip_local[side] = _player.to_local(hp)
	_expect(_player.is_ancestor_of(_skeleton), "skeleton is under Player")
	_expect(_feet.use_model_legs, "use_model_legs is on by default")
	_expect(not _left_foot.visible and not _right_foot.visible,
		"old box boots are hidden")
	_expect(_legs.visible, "model legs are visible")
	var left_copy := _legs.find_child("LeftAnkleRotation", true, false)
	var right_copy := _legs.find_child("RightAnkleRotation", true, false)
	_expect(left_copy != null and right_copy != null,
		"ankle rotation modifiers exist")
	# RightAnkleRotation is the last modifier in the skeleton, so its signal
	# fires after both IK chains and both ankle copies have run.
	if right_copy:
		(right_copy as SkeletonModifier3D).modification_processed.connect(
			_check_frame)
	var spawner := _main.get_node("ObstacleSpawner") as ObstacleSpawner
	spawner.debug_prepare_run(20251206, spawner.first_step)
	await _wait(5)
	_main.call("debug_teleport", 0, 0)
	await _wait(8)
	_check_initial_geometry()
	await _run_pose_checks()
	_check_model_toggle()
	_lines.append("INFO frame_checks=%d max_lateral=%.4f frame=%d %s" % [_frame_checks, _max_lateral, _max_lateral_frame, _max_lateral_info])
	_finish()

func _check_initial_geometry() -> void:
	var hip := _bone_world("L_hip")
	var right_hip := _bone_world("R_hip")
	var ankle := _bone_world("L_ankle")
	var toe := _bone_world("L_toe")
	_check_rest_orientation("L_ankle")
	_check_rest_orientation("R_ankle")
	_expect(hip.x < 0.0 and right_hip.x > 0.0,
		"leg chains are on the correct sides")
	_check_toe_direction("L_ankle", "L_toe")
	_check_toe_direction("R_ankle", "R_toe")
	_check_turn_out("L_ankle", "L_toe", 1.0)
	_check_turn_out("R_ankle", "R_toe", -1.0)
	_expect(_left_target.global_position.x < 0.0
		and _right_target.global_position.x > 0.0,
		"ankle targets are on the correct sides")
	_expect(_leg_length["L"] > 0.8, "left leg length is usable")
	_expect(_leg_length["R"] > 0.8, "right leg length is usable")
	_lines.append("INFO hip_height=%.3f leg_length=%.3f toe_l=%s toe_r=%s" % [
		hip.y - ankle.y, _leg_length["L"], str(toe - ankle),
		str(_bone_world("R_toe") - _bone_world("R_ankle"))])

func _run_pose_checks() -> void:
	# Normal step.
	await _press_release(0)
	await _wait(30)
	# Cut short by a late press on the other foot.
	await _press_release(0)
	await _wait(9)
	_main.press_foot(1)
	await _wait(2)
	_main.release_foot(1)
	await _wait(30)
	# Big step.
	_main.press_foot(0)
	await _wait(30)
	_main.release_foot(0)
	await _wait(45)
	# Stumble.
	_main.get_node("Stepping").call("force_stumble", 0)
	await _wait(45)
	# Slip animation.
	_main.get_node("Stepping").call("_slip", 0)
	await _wait(45)
	_expect(_frame_checks > 0, "frame checks ran")

func _press_release(foot: int) -> void:
	_main.press_foot(foot)
	await _wait(5)
	_main.release_foot(foot)

func _check_frame() -> void:
	_frame_checks += 1
	if not _skeleton or not _main:
		return
	_check_ankle("L_ankle", _left_target)
	_check_ankle("R_ankle", _right_target)
	_check_knee("L_hip", "L_knee", "L_ankle")
	_check_knee("R_hip", "R_knee", "R_ankle")
	_check_toe_direction("L_ankle", "L_toe")
	_check_toe_direction("R_ankle", "R_toe")
	_check_hips_player_side()
	_check_hips_fixed()
	_check_finite()
	_check_camera_clearance()

func _check_ankle(bone: String, target: Node3D) -> void:
	var bi := _skeleton.find_bone(bone)
	if bi < 0:
		_fail_once("missing bone " + bone)
		return
	var pos := _bone_world(bone)
	var hip := _bone_world("L_hip" if bone.begins_with("L") else "R_hip")
	var leg_len: float = _leg_length["L" if bone.begins_with("L") else "R"]
	var target_pos := target.global_position
	var reach := leg_len - 0.001
	var dist := hip.distance_to(target_pos)
	if dist <= reach:
		var err := pos.distance_to(target_pos)
		if err > 0.03:
			_fail_once("%s is %.3f m from its target" % [bone, err])
	else:
		var to_target := (target_pos - hip).normalized()
		var along := (pos - hip).normalized()
		if along.dot(to_target) < cos(deg_to_rad(5.0)):
			_fail_once("%s does not point at its out-of-reach target" % bone)
		var leg_line := pos - hip
		var t := clampf((_bone_world("L_knee" if bone.begins_with("L") else "R_knee") - hip).dot(leg_line) / leg_line.length_squared(), 0.0, 1.0)
		var knee := _bone_world("L_knee" if bone.begins_with("L") else "R_knee")
		if (knee - (hip + leg_line * t)).length() > 0.02:
			_fail_once("%s is not straight when out of reach hip=%s knee=%s ankle=%s target=%s dist=%.3f leg=%.3f frame=%d" % [bone, str(hip), str(knee), str(pos), str(target_pos), dist, leg_len, _frame_checks])
func _check_rest_orientation(bone: String) -> void:
	var bi := _skeleton.find_bone(bone)
	var rest_basis := _skeleton.get_bone_global_rest(bi).basis
	var pose_basis := _skeleton.get_bone_global_pose(bi).basis
	var turn := deg_to_rad(float(_legs.get("leg_turn_out_deg")) \
		* (1.0 if bone.begins_with("L") else -1.0))
	var expected := Basis(Vector3.UP, turn) * rest_basis
	var rest_world := (_skeleton.global_basis * expected).get_rotation_quaternion()
	var pose_world := (_skeleton.global_basis * pose_basis).get_rotation_quaternion()
	var diff := rad_to_deg(rest_world.angle_to(pose_world))
	_expect(diff <= absf(float(_legs.get("leg_turn_out_deg"))) + 1.0,
		"%s turned rest orientation is %.2f deg" % [bone, diff])

func _check_toe_direction(ankle_name: String, toe_name: String) -> void:
	var ankle := _bone_world(ankle_name)
	var toe := _bone_world(toe_name)
	var climb := -_player.global_basis.z.normalized()
	var direction := toe - ankle
	if direction.length() < 0.001:
		_fail_once("zero-length toe " + toe_name)
		return
	# Seen from above the toe must point up the stairs. Its pitch may tip well
	# down while the heel peels before push-off (up to 50 deg peel on top of the
	# foot's own ~20 deg slope), so pitch is checked separately.
	var flat := Vector3(direction.x, 0.0, direction.z)
	var climb_flat := Vector3(climb.x, 0.0, climb.z).normalized()
	var pitch_down := rad_to_deg(atan2(-direction.y, flat.length()))
	if flat.length() < 0.001 or flat.normalized().dot(climb_flat) <= 0.9:
		_fail_once("%s does not point along the climb" % toe_name)
	elif pitch_down > 75.0:
		_fail_once("%s points %.0f deg down" % [toe_name, pitch_down])

func _check_turn_out(ankle_name: String, toe_name: String, sign: float) -> void:
	var direction := _bone_world(toe_name) - _bone_world(ankle_name)
	var flat := Vector2(direction.x, direction.z).normalized()
	var angle := rad_to_deg(atan2(-flat.x, -flat.y))
	var expected := float(_legs.get("leg_turn_out_deg")) * sign
	_expect(absf(angle - expected) <= 1.0,
		"%s toe turn is %.2f deg, expected %.2f" % [ankle_name, angle, expected])

func _check_hips_player_side() -> void:
	if _player.to_local(_bone_world("L_hip")).x >= 0.0:
		_fail_once("L_hip is not on the player left")
	if _player.to_local(_bone_world("R_hip")).x <= 0.0:
		_fail_once("R_hip is not on the player right")

func _check_knee(hip_name: String, knee_name: String, ankle_name: String) -> void:
	var hip := _bone_world(hip_name)
	var knee := _bone_world(knee_name)
	var ankle := _bone_world(ankle_name)
	var line := ankle - hip
	if line.length() < 0.001:
		_fail_once("zero-length leg line")
		return
	var forward := -_player.global_basis.z.normalized()
	# When the ankle folds above the hip (big-step charge), the hip->ankle
	# segment is no longer a useful line; require the knee to stay in front of
	# the hip instead. Otherwise check the knee against the hip->ankle line.
	if ankle.y > hip.y - 0.02:
		if knee.z >= hip.z - 0.005:
			_fail_once("%s folds behind the hip hip=%s knee=%s ankle=%s frame=%d" % [knee_name, str(hip), str(knee), str(ankle), _frame_checks])
		if absf(knee.x - hip.x) > 0.05:
			_fail_once("%s folds sideways" % knee_name)
		return
	var t := clampf((knee - hip).dot(line) / line.length_squared(), 0.0, 1.0)
	var closest := hip + line * t
	var fwd_dot := (knee - closest).dot(forward)
	if fwd_dot < -0.002:
		_fail_once("%s bends backwards dot=%.4f hip=%s knee=%s ankle=%s frame=%d" % [knee_name, fwd_dot, str(hip), str(knee), str(ankle), _frame_checks])
	var right := _player.global_basis.x.normalized()
	var lateral := (knee - closest).dot(right)
	if absf(lateral) > _max_lateral:
		_max_lateral = absf(lateral)
		_max_lateral_frame = _frame_checks
		_max_lateral_info = "hip=%s knee=%s ankle=%s" % [str(hip), str(knee), str(ankle)]
	if absf(lateral) > 0.17:
		_fail_once("%s bends sideways by %.3f" % [knee_name, lateral])

func _check_hips_fixed() -> void:
	for side in ["L", "R"]:
		var local := _player.to_local(_bone_world(side + "_hip"))
		if local.distance_to(_rest_hip_local[side]) > 0.01:
			_fail_once("%s hip moved relative to Player" % side)

func _check_finite() -> void:
	for bone in ["L_hip", "L_knee", "L_ankle", "L_toe",
			"R_hip", "R_knee", "R_ankle", "R_toe"]:
		var p := _bone_world(bone)
		if not (is_finite(p.x) and is_finite(p.y) and is_finite(p.z)):
			_fail_once("non-finite bone " + bone)
		if not _player.is_ancestor_of(_skeleton):
			_fail_once("skeleton left Player")
			return

func _check_camera_clearance() -> void:
	var cam := _camera.global_position
	for bone in ["L_hip", "L_knee", "L_ankle", "R_hip", "R_knee", "R_ankle"]:
		if _bone_world(bone).distance_to(cam) < 0.06:
			_fail_once("leg bone is inside the camera: " + bone)
			return

func _bone_world(bone: String) -> Vector3:
	var bi := _skeleton.find_bone(bone)
	if bi < 0:
		return Vector3(NAN, NAN, NAN)
	return _skeleton.global_transform * _skeleton.get_bone_global_pose(bi).origin

func _check_model_toggle() -> void:
	_feet.set_use_model_legs(false)
	_expect(_left_foot.visible and _right_foot.visible,
		"box boots return with use_model_legs off")
	_expect(not _legs.visible, "model legs hide with use_model_legs off")
	_feet.set_use_model_legs(true)
	_expect(not _left_foot.visible and _legs.visible,
		"model legs return with use_model_legs on")

func _wait(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame

func _expect(ok: bool, message: String) -> void:
	if ok:
		_lines.append("PASS %s" % message)
	else:
		_fail_once(message)

func _fail_once(message: String) -> void:
	_failed = true
	if _first_error.is_empty():
		_first_error = message
		print("verify_model_legs: FAIL - %s" % message)

func _finish() -> void:
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_model_legs_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
	print("verify_model_legs: %s (%d checks, %d frame checks)" % [
		"FAIL" if _failed else "PASS", _lines.size(), _frame_checks])
	if _failed and not _first_error.is_empty():
		print("verify_model_legs: first failure - " + _first_error)
	print("verify_model_legs: wrote " + path)
	get_tree().quit(1 if _failed else 0)
