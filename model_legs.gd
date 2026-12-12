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

var _skeleton: Skeleton3D
var _left_foot: Node3D
var _right_foot: Node3D
var _left_ik: TwoBoneIK3D
var _right_ik: TwoBoneIK3D
var _left_copy: SkeletonModifier3D
var _right_copy: SkeletonModifier3D

func _ready() -> void:
	_skeleton = get_node_or_null(skeleton_path) as Skeleton3D
	_left_foot = get_node_or_null(left_foot_path) as Node3D
	_right_foot = get_node_or_null(right_foot_path) as Node3D
	var left_target := get_node_or_null(left_target_path) as Node3D
	var right_target := get_node_or_null(right_target_path) as Node3D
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
	_left_ik = _add_ik("LeftLegIK", "L_hip", "L_knee", "L_ankle",
		left_target, left_pole)
	_right_ik = _add_ik("RightLegIK", "R_hip", "R_knee", "R_ankle",
		right_target, right_pole)
	_left_copy = _add_ankle_copy("LeftAnkleRotation", "L_ankle", left_foot)
	_right_copy = _add_ankle_copy("RightAnkleRotation", "R_ankle", right_foot)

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
		foot: Node3D) -> SkeletonModifier3D:
	var modifier: SkeletonModifier3D = load(
		"res://ankle_rotation_modifier.gd").new()
	modifier.name = node_name
	modifier.bone_name = bone
	# The modifier is inserted under the skeleton, so prefix one more parent.
	modifier.target_path = NodePath("../" + str(_skeleton.get_path_to(foot)))
	_skeleton.add_child(modifier)
	return modifier

func get_skeleton() -> Skeleton3D:
	return _skeleton
