class_name TargetPreview
extends Node
## Faint wireframe outline on the next stair (or two-stair stride target).
##
## The preview is driven by a per-frame tick from Main. Keeping the decision
## inputs as arguments lets this node stay independent of Stepping.

@export_group("Target preview")
## If enabled, a faint next-lane preview also appears when looking past the deadzone.
@export var show_lane_preview_on_turn := false
@export_range(0.0, 0.6, 0.01) var target_fade_in_time := 0.12
@export_range(0.0, 0.3, 0.01) var target_fade_out_time := 0.08
@export_range(0.0, 1.0, 0.01) var target_max_opacity := 0.32

@export_group("References")
@export_node_path("Node") var refs_path: NodePath
@export_node_path("Node") var lanes_path: NodePath

var _refs: GameRefs
var _lanes: Lanes
var _target_outline: MeshInstance3D
var _target_fade_tween: Tween
var _target_outline_alpha := 0.0
var _target_preview_active := false
var _target_fading_out := false

func _ready() -> void:
	_refs = get_node_or_null(refs_path) as GameRefs
	_lanes = get_node_or_null(lanes_path) as Lanes

## state: Stepping.State, ints keep this node independent of that class.
func tick(state: int, step_count: int, caught: bool, hold_active: bool,
		big_charge_active: bool, shrine_active: bool,
		held_lane := -1) -> void:
	if state != 0 or caught or shrine_active \
			or step_count >= Stairs.STEP_COUNT:
		hide()
		return
	var target_step := step_count + 1
	var should_show := false
	if hold_active:
		should_show = true
		if big_charge_active:
			target_step += 1
	elif show_lane_preview_on_turn and _lanes.is_looking_past_deadzone():
		should_show = true
	if not should_show or target_step > Stairs.STEP_COUNT:
		hide()
		return
	var lane := _lanes.target_lane_for_look()
	if hold_active and held_lane >= 0:
		lane = held_lane
	_lanes.set_aim_lane(lane)
	if hold_active:
		_refs.feet.set_charge_target_x(
			_lanes.step_lane_offset(target_step, lane) \
			- _refs.player.position.x)
	var was_active := _target_preview_active
	_show_step_target(target_step, lane)
	if _target_outline == null:
		return
	if not was_active:
		_target_preview_active = true
		_fade_target_in()

func hide() -> void:
	if not _target_preview_active and (_target_outline == null \
			or not _target_outline.visible):
		return
	_target_preview_active = false
	_fade_target_out()

func _show_step_target(target_step: int, target_lane: int) -> void:
	if target_step > Stairs.STEP_COUNT or _refs.stairs == null:
		_fade_target_out()
		return
	var step_node := _refs.stairs.get_step_node(target_step)
	if step_node == null or not step_node.is_inside_tree() \
			or not (step_node.mesh is BoxMesh):
		_fade_target_out()
		return
	if _target_outline == null:
		_target_outline = MeshInstance3D.new()
		_target_outline.name = "StepTarget"
		var material := StandardMaterial3D.new()
		material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		material.albedo_color = Color(0.55, 0.8, 1.0, 0.0)
		material.cull_mode = BaseMaterial3D.CULL_DISABLED
		_target_outline.material_override = material
		_target_outline.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_target_outline.visible = false
		_target_outline_alpha = 0.0
		get_parent().add_child(_target_outline)

	var size := Vector3(_lanes.lane_width + 0.04, 0.04,
		Stairs.STEP_DEPTH + 0.05)
	var hx := size.x * 0.5
	var hy := size.y * 0.5
	var hz := size.z * 0.5
	var corners := [
		Vector3(-hx, -hy, -hz), Vector3(hx, -hy, -hz),
		Vector3(hx, -hy, hz), Vector3(-hx, -hy, hz),
		Vector3(-hx, hy, -hz), Vector3(hx, hy, -hz),
		Vector3(hx, hy, hz), Vector3(-hx, hy, hz),
	]
	var edges := [
		[0, 1], [1, 2], [2, 3], [3, 0],
		[4, 5], [5, 6], [6, 7], [7, 4],
		[0, 4], [1, 5], [2, 6], [3, 7],
	]
	var mesh := ImmediateMesh.new()
	mesh.surface_begin(Mesh.PRIMITIVE_LINES, _target_outline.material_override)
	for edge in edges:
		mesh.surface_add_vertex(corners[edge[0]])
		mesh.surface_add_vertex(corners[edge[1]])
	mesh.surface_end()
	_target_outline.mesh = mesh
	_target_outline.position = Vector3(
		_lanes.step_lane_offset(target_step, target_lane),
		step_node.global_position.y + (step_node.mesh as BoxMesh).size.y * 0.5 + 0.03,
		step_node.global_position.z)

func _set_target_alpha(value: float) -> void:
	_target_outline_alpha = clampf(value, 0.0, target_max_opacity)
	if _target_outline and _target_outline.material_override is StandardMaterial3D:
		(_target_outline.material_override as StandardMaterial3D).albedo_color.a = \
			_target_outline_alpha

func _finish_target_fade_out() -> void:
	_target_fading_out = false
	_target_outline_alpha = 0.0
	if _target_outline:
		_target_outline.visible = false

func _fade_target_out() -> void:
	if _target_outline == null or not _target_outline.visible:
		return
	if _target_fading_out:
		return
	if _target_fade_tween and _target_fade_tween.is_valid():
		_target_fade_tween.kill()
	_target_fading_out = true
	if target_fade_out_time <= 0.0:
		_set_target_alpha(0.0)
		_finish_target_fade_out()
		return
	_target_fade_tween = create_tween()
	_target_fade_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_target_fade_tween.tween_method(_set_target_alpha, _target_outline_alpha,
		0.0, target_fade_out_time)
	_target_fade_tween.tween_callback(_finish_target_fade_out)

func _fade_target_in() -> void:
	if _target_outline == null:
		return
	if _target_outline.visible \
			and _target_outline_alpha >= target_max_opacity - 0.001 \
			and not _target_fading_out:
		return
	if _target_fade_tween and _target_fade_tween.is_valid():
		_target_fade_tween.kill()
	_target_fading_out = false
	_target_outline.visible = true
	if target_fade_in_time <= 0.0:
		_set_target_alpha(target_max_opacity)
		return
	_target_fade_tween = create_tween()
	_target_fade_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_target_fade_tween.tween_method(_set_target_alpha, _target_outline_alpha,
		target_max_opacity, target_fade_in_time)
