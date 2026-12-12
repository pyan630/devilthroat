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
## The FBX is authored facing +Z; the game faces -Z. Rotating 180 degrees puts
## the L bones on +X, so swap the L/R bone names at runtime to keep the named
## L chain on the visual left and bound to LeftFoot.
@export var mirror_leg_names_after_rotation := true

var _skeleton: Skeleton3D
var _hip_rest_offset := 0.932
var _player: Node3D
var _left_target: Node3D
var _right_target: Node3D
var _left_foot: Node3D
var _right_foot: Node3D
var _left_pole: Node3D
var _right_pole: Node3D
var _left_ik: TwoBoneIK3D
var _right_ik: TwoBoneIK3D
var _left_copy: CopyTransformModifier3D
var _right_copy: CopyTransformModifier3D

func _ready() -> void:
	_player = get_parent() as Node3D
	_skeleton = get_node_or_null(skeleton_path) as Skeleton3D
	_left_foot = get_node_or_null(left_foot_path) as Node3D
	_right_foot = get_node_or_null(right_foot_path) as Node3D
	_left_target = get_node_or_null(left_target_path) as Node3D
	_right_target = get_node_or_null(right_target_path) as Node3D
	var left_target := _left_target
	var right_target := _right_target
	_left_pole = get_node_or_null(left_pole_path) as Node3D
	_right_pole = get_node_or_null(right_pole_path) as Node3D
	var left_foot := _left_foot
	var right_foot := _right_foot
	var left_pole := _left_pole
	var right_pole := _right_pole
	if _skeleton == null or left_foot == null or right_foot == null \
			or left_target == null or right_target == null \
			or left_pole == null or right_pole == null:
		push_warning("ModelLegs: missing rig reference")
		return
	if mirror_leg_names_after_rotation:
		_swap_leg_bone_names()
	var hip_index := _skeleton.find_bone("L_hip")
	if hip_index >= 0:
		_hip_rest_offset = (_skeleton.global_basis * _skeleton.get_bone_global_rest(hip_index).origin).y
	_left_ik = _add_ik("LeftLegIK", "L_hip", "L_knee", "L_ankle",
		left_target, left_pole)
	_right_ik = _add_ik("RightLegIK", "R_hip", "R_knee", "R_ankle",
		right_target, right_pole)
	_left_copy = _add_ankle_copy("LeftAnkleRotation", "L_ankle", left_foot)
	_right_copy = _add_ankle_copy("RightAnkleRotation", "R_ankle", right_foot)
	set_process(true)

func _process(_delta: float) -> void:
	# The poles are children of Player so they follow the climb, but their
	# useful height is relative to the animated ankle, not the player origin.
	if _left_foot and _left_pole:
		_left_pole.global_position = _left_foot.global_position \
			+ _player.global_basis * Vector3(0.0, 0.5, -0.5)
	if _right_foot and _right_pole:
		_right_pole.global_position = _right_foot.global_position \
			+ _player.global_basis * Vector3(0.0, 0.5, -0.5)
	if _left_target and _right_target and _player:
		var avg_z := (_left_target.global_position.z + _right_target.global_position.z) * 0.5
		var low_y := minf(_left_target.global_position.y, _right_target.global_position.y)
		# The existing boot animation can leave a trailing big-step foot far
		# behind the player. Keep the leg-only rig anchored to the lower foot so
		# the short two-bone chains can still reach both ankle targets.
		global_position.y = low_y + 0.695 - _hip_rest_offset
		global_position.z = avg_z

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
	ik.set_mutable_bone_axes(true)
	ik.active = true
	return ik

func _add_ankle_copy(node_name: String, bone: String,
		foot: Node3D) -> CopyTransformModifier3D:
	var copy := CopyTransformModifier3D.new()
	copy.name = node_name
	_skeleton.add_child(copy)
	copy.set_setting_count(1)
	copy.set_apply_bone_name(0, bone)
	copy.set_reference_type(0, 1) # REFERENCE_TYPE_NODE
	copy.set_reference_node(0, copy.get_path_to(foot))
	copy.set_copy_position(0, false)
	copy.set_copy_rotation(0, true)
	copy.set_copy_scale(0, false)
	copy.set_relative(0, false)
	copy.set_additive(0, false)
	copy.set_amount(0, 1.0)
	return copy

func get_skeleton() -> Skeleton3D:
	return _skeleton
