class_name AnkleRotationModifier3D
extends SkeletonModifier3D
## Applies the animated boot's rotation delta to an ankle bone while preserving
## the ankle orientation authored in the FBX at rest.

@export var bone_name := ""
@export_node_path("Node3D") var target_path: NodePath

var _skeleton: Skeleton3D
var _target: Node3D
var _bone := -1
var _rest_skel_basis := Basis.IDENTITY
var _foot_rest_basis := Basis.IDENTITY

func _ready() -> void:
	_skeleton = get_skeleton()
	_target = get_node_or_null(target_path) as Node3D
	if _skeleton == null or _target == null:
		return
	_bone = _skeleton.find_bone(bone_name)
	if _bone < 0:
		return
	_rest_skel_basis = _skeleton.get_bone_global_rest(_bone).basis.orthonormalized()
	_foot_rest_basis = _target.global_basis.orthonormalized()

func _process_modification_with_delta(_delta: float) -> void:
	if _skeleton == null or _target == null or _bone < 0:
		return
	var skeleton_basis := _skeleton.global_basis.orthonormalized()
	var foot_delta := _target.global_basis.orthonormalized() \
		* _foot_rest_basis.inverse()
	var delta_in_skeleton := skeleton_basis.inverse() * foot_delta * skeleton_basis
	var desired_skel_basis := _rest_skel_basis * delta_in_skeleton
	var parent := _skeleton.get_bone_parent(_bone)
	var parent_basis := Basis.IDENTITY
	if parent >= 0:
		parent_basis = _skeleton.get_bone_global_pose(parent).basis.orthonormalized()
	var pose := _skeleton.get_bone_pose(_bone)
	var local_basis := parent_basis.inverse() * desired_skel_basis
	var scale := pose.basis.get_scale()
	_skeleton.set_bone_pose(_bone,
		Transform3D(local_basis.orthonormalized().scaled(scale), pose.origin))
