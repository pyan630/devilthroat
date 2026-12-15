class_name ModelLegs
extends Node3D
## Runtime rig setup for the imported leg model.
##
## feet.gd keeps animating LeftFoot / RightFoot. This node only adds the IK and
## ankle-rotation modifiers under the imported Skeleton3D, and binds their
## targets to the animated boot nodes.

@export_node_path("Skeleton3D") var skeleton_path: NodePath
@export_node_path("Node3D") var left_foot_path: NodePath
@export_node_path("Node3D") var right_foot_path: NodePath
@export_node_path("Node3D") var left_target_path: NodePath
@export_node_path("Node3D") var right_target_path: NodePath
@export_node_path("Node3D") var left_pole_path: NodePath
@export_node_path("Node3D") var right_pole_path: NodePath
## The corrected FBX already faces -Z and has the L chain on player-left (-X).
## Keep this false; it remains only for rigs exported with the old orientation.
@export var mirror_leg_names_after_rotation := false
## Outward yaw of each leg; 0 keeps the FBX rest direction.
@export_range(0.0, 30.0, 0.5) var leg_turn_out_deg := 6.0

@export_group("Near fade")
## The part of the legs closest to the camera turns see-through, so the legs
## seem to come out of the dark instead of being cut off by the screen edge.
@export var near_fade_enabled := true
## Closer than this (metres from the camera) the leg is fully see-through.
@export_range(0.0, 3.0, 0.01) var near_fade_min := 0.35
## Farther than this the leg is fully solid.
@export_range(0.0, 3.0, 0.01) var near_fade_max := 0.95

var _skeleton: Skeleton3D
var _left_foot: Node3D
var _right_foot: Node3D
var _left_target: Node3D
var _right_target: Node3D
var _ankle_height := 0.1
var _leg_length := 1.292
var _left_ik: TwoBoneIK3D
var _right_ik: TwoBoneIK3D
var _left_copy: CopyTransformModifier3D
var _right_copy: CopyTransformModifier3D
var _left_ref: Node3D
var _right_ref: Node3D
var _left_ankle_rest := Basis.IDENTITY
var _right_ankle_rest := Basis.IDENTITY
var _left_foot_rest := Basis.IDENTITY
var _right_foot_rest := Basis.IDENTITY

func _ready() -> void:
	_apply_near_fade()
	_skeleton = get_node_or_null(skeleton_path) as Skeleton3D
	_left_foot = get_node_or_null(left_foot_path) as Node3D
	_right_foot = get_node_or_null(right_foot_path) as Node3D
	_left_target = get_node_or_null(left_target_path) as Node3D
	_right_target = get_node_or_null(right_target_path) as Node3D
	var left_target := _left_target
	var right_target := _right_target
	var left_pole := get_node_or_null(left_pole_path) as Node3D
	var right_pole := get_node_or_null(right_pole_path) as Node3D
	var left_foot := _left_foot
	var right_foot := _right_foot
	if _skeleton == null or left_foot == null or right_foot == null \
			or left_target == null or right_target == null \
			or left_pole == null or right_pole == null:
		push_warning("ModelLegs: missing rig reference")
		return
	if mirror_leg_names_after_rotation:
		_swap_leg_bone_names()
	_lower_hips_and_place_targets()
	_left_ik = _add_ik("LeftLegIK", "L_hip", "L_knee", "L_ankle",
		left_target, left_pole)
	_right_ik = _add_ik("RightLegIK", "R_hip", "R_knee", "R_ankle",
		right_target, right_pole)
	_aim_knee_poles_once(left_pole, right_pole)
	var left_ankle := _skeleton.find_bone("L_ankle")
	var right_ankle := _skeleton.find_bone("R_ankle")
	_left_ankle_rest = (_skeleton.global_basis \
		* _skeleton.get_bone_global_rest(left_ankle).basis).orthonormalized()
	_right_ankle_rest = (_skeleton.global_basis \
		* _skeleton.get_bone_global_rest(right_ankle).basis).orthonormalized()
	_left_foot_rest = left_foot.global_basis.orthonormalized()
	_right_foot_rest = right_foot.global_basis.orthonormalized()
	_left_ref = _add_ankle_reference("LeftAnkleReference", left_foot)
	_right_ref = _add_ankle_reference("RightAnkleReference", right_foot)
	_left_copy = _add_ankle_copy("LeftAnkleRotation", "L_ankle", _left_ref)
	_right_copy = _add_ankle_copy("RightAnkleRotation", "R_ankle", _right_ref)
	set_process(true)
	call_deferred("_apply_turn_out_pose")

func _process(_delta: float) -> void:
	if _left_ref == null or _right_ref == null:
		return
	var turn := deg_to_rad(leg_turn_out_deg)
	var left_delta := _left_foot.global_basis.orthonormalized() \
		* _left_foot_rest.inverse()
	var right_delta := _right_foot.global_basis.orthonormalized() \
		* _right_foot_rest.inverse()
	# The boot's rotation is a world-space delta, so apply it on the left.
	# (Applied on the right it acts in the ankle bone's own axes, where X points
	# forward, and a toe-up pitch rolls the foot sideways instead.)
	_left_ref.global_basis = left_delta * Basis(Vector3.UP, turn) \
		* _left_ankle_rest
	_right_ref.global_basis = right_delta * Basis(Vector3.UP, -turn) \
		* _right_ankle_rest

func _apply_turn_out_pose() -> void:
	var turn := deg_to_rad(leg_turn_out_deg)
	var skeleton_basis := _skeleton.global_basis.orthonormalized()
	for side in ["L", "R"]:
		var ai := _skeleton.find_bone(side + "_ankle")
		if ai < 0:
			continue
		var sign := 1.0 if side == "L" else -1.0
		var parent := _skeleton.get_bone_parent(ai)
		var parent_basis := Basis.IDENTITY
		if parent >= 0:
			parent_basis = _skeleton.get_bone_global_pose(parent).basis.orthonormalized()
		var current_world := skeleton_basis \
			* _skeleton.get_bone_global_pose(ai).basis.orthonormalized()
		var desired_world := Basis(Vector3.UP, turn * sign) * current_world
		var desired_skel := skeleton_basis.inverse() * desired_world
		var local := parent_basis.inverse() * desired_skel
		_skeleton.set_bone_pose_rotation(ai, local.get_rotation_quaternion())

func _lower_hips_and_place_targets() -> void:
	var player := get_parent() as Node3D
	var model := _skeleton.get_parent() as Node3D
	var hip_i := _skeleton.find_bone("L_hip")
	var knee_i := _skeleton.find_bone("L_knee")
	var ankle_i := _skeleton.find_bone("L_ankle")
	var hip_world := _skeleton.global_transform \
		* _skeleton.get_bone_global_rest(hip_i).origin
	var knee_world := _skeleton.global_transform \
		* _skeleton.get_bone_global_rest(knee_i).origin
	var ankle_world := _skeleton.global_transform \
		* _skeleton.get_bone_global_rest(ankle_i).origin
	_leg_length = hip_world.distance_to(knee_world) \
		+ knee_world.distance_to(ankle_world)
	if model and player:
		model.position.y -= hip_world.y - player.global_position.y - 1.25
	var min_y := INF
	for node in _skeleton.find_children("*", "MeshInstance3D", true, false):
		var mesh := node as MeshInstance3D
		var box := mesh.get_aabb()
		for corner in 8:
			var point := box.position + Vector3(
				box.size.x if corner & 1 else 0.0,
				box.size.y if corner & 2 else 0.0,
				box.size.z if corner & 4 else 0.0)
			min_y = minf(min_y, (mesh.global_transform * point).y)
	var ankle_now := _skeleton.global_transform \
		* _skeleton.get_bone_global_rest(ankle_i).origin
	if is_finite(min_y):
		_ankle_height = ankle_now.y - min_y
	if player and _left_target and _right_target:
		_left_target.position.y = _ankle_height \
			- (_left_foot.global_position.y - player.global_position.y)
		_right_target.position.y = _ankle_height \
			- (_right_foot.global_position.y - player.global_position.y)

func get_ankle_height() -> float:
	return _ankle_height

func get_leg_length(side: String) -> float:
	return _leg_length

func get_hip_world(side: String) -> Vector3:
	var i := _skeleton.find_bone(side + "_hip")
	if i < 0:
		return Vector3.ZERO
	return _skeleton.global_transform * _skeleton.get_bone_global_rest(i).origin
func _swap_leg_bone_names() -> void:
	_swap_bone_pair("L_hip", "R_hip")
	_swap_bone_pair("L_knee", "R_knee")
	_swap_bone_pair("L_ankle", "R_ankle")
	_swap_bone_pair("L_toe", "R_toe")

func _swap_bone_pair(a: String, b: String) -> void:
	var ia := _skeleton.find_bone(a)
	var ib := _skeleton.find_bone(b)
	if ia < 0 or ib < 0:
		return
	_skeleton.set_bone_name(ia, "__leg_swap")
	_skeleton.set_bone_name(ib, a)
	_skeleton.set_bone_name(ia, b)

func _add_ik(node_name: String, root: String, middle: String, end: String,
		target: Node3D, pole: Node3D) -> TwoBoneIK3D:
	var ik := TwoBoneIK3D.new()
	ik.name = node_name
	_skeleton.add_child(ik)
	ik.set_setting_count(1)
	ik.set_root_bone_name(0, root)
	ik.set_middle_bone_name(0, middle)
	ik.set_end_bone_name(0, end)
	ik.set_target_node(0, ik.get_path_to(target))
	ik.set_pole_node(0, ik.get_path_to(pole))
	ik.set_extend_end_bone(0, false)
	ik.set_mutable_bone_axes(false)
	ik.active = true
	return ik

func _aim_knee_poles_once(left_pole: Node3D, right_pole: Node3D) -> void:
	var turn := deg_to_rad(leg_turn_out_deg)
	var hip := _skeleton.get_bone_global_rest(_skeleton.find_bone("L_hip")).origin
	left_pole.position = Vector3(hip.x - sin(turn) * 0.6,
		left_pole.position.y, -cos(turn) * 0.6)
	right_pole.position = Vector3(-hip.x + sin(turn) * 0.6,
		right_pole.position.y, -cos(turn) * 0.6)

func _add_ankle_reference(node_name: String, foot: Node3D) -> Node3D:
	var reference := Node3D.new()
	reference.name = node_name
	foot.add_child(reference)
	return reference

func _add_ankle_copy(node_name: String, bone: String,
		reference: Node3D) -> CopyTransformModifier3D:
	var copy := CopyTransformModifier3D.new()
	copy.name = node_name
	_skeleton.add_child(copy)
	copy.set_setting_count(1)
	copy.set_apply_bone_name(0, bone)
	copy.set_reference_type(0, 1)
	copy.set_reference_node(0, copy.get_path_to(reference))
	copy.set_copy_position(0, false)
	copy.set_copy_rotation(0, true)
	copy.set_copy_scale(0, false)
	copy.set_relative(0, false)
	copy.set_additive(0, false)
	copy.set_amount(0, 1.0)
	copy.active = true
	return copy

# --- Near fade ------------------------------------------------------------

## Give every leg mesh a copy of its material that fades out near the camera.
## The boots are not under this node, so they stay fully solid.
func _apply_near_fade() -> void:
	if not near_fade_enabled:
		return
	var meshes: Array[MeshInstance3D] = []
	_collect_meshes(self, meshes)
	for mesh in meshes:
		if mesh.mesh == null:
			continue
		for surface in mesh.mesh.get_surface_count():
			var source := mesh.get_active_material(surface) as BaseMaterial3D
			if source == null:
				continue
			var mat := source.duplicate() as BaseMaterial3D
			mat.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_PIXEL_ALPHA
			mat.distance_fade_min_distance = near_fade_min
			mat.distance_fade_max_distance = near_fade_max
			# Only the nearest leg surface is drawn, so the inside of the
			# thigh never shows through its own see-through front.
			mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_ALWAYS
			mesh.set_surface_override_material(surface, mat)

func _collect_meshes(node: Node, out: Array[MeshInstance3D]) -> void:
	if node is MeshInstance3D:
		out.append(node)
	for child in node.get_children():
		_collect_meshes(child, out)

## Leg materials that fade near the camera (tests).
func get_near_fade_materials() -> Array[BaseMaterial3D]:
	var out: Array[BaseMaterial3D] = []
	var meshes: Array[MeshInstance3D] = []
	_collect_meshes(self, meshes)
	for mesh in meshes:
		if mesh.mesh == null:
			continue
		for surface in mesh.mesh.get_surface_count():
			var mat := mesh.get_surface_override_material(surface) as BaseMaterial3D
			if mat and mat.distance_fade_mode != BaseMaterial3D.DISTANCE_FADE_DISABLED:
				out.append(mat)
	return out

func get_skeleton() -> Skeleton3D:
	return _skeleton
