extends "res://obstacles/obstacle.gd"
## Wet step patch. It registers its step with SectionOne's existing
## wet_step_indices hook and adds a glossy sheen. The big-step slip itself is
## already handled by main.gd + stamina; this scene is only content/visual.

@export_group("Wet step")
@export var sheen_color := Color(0.045, 0.055, 0.065)
@export var sheen_roughness := 0.16

var _sheen: MeshInstance3D

func _build() -> void:
	var step := _step_node(step_number)
	if step == null:
		return

	# Reuse the section's existing wet-step hook rather than a new wetness system.
	if _main:
		var host := _main.get_node_or_null("SectionOne")
		if host and not bool(host.call("is_step_wet", step_number)):
			host.get("wet_step_indices").append(step_number)

	var step_top := _step_top(step)
	var sheen_mesh := BoxMesh.new()
	sheen_mesh.size = Vector3(
		Stairs.STEP_WIDTH - 0.06, 0.008, Stairs.STEP_DEPTH - 0.04)
	var sheen_material := StandardMaterial3D.new()
	sheen_material.albedo_color = sheen_color
	sheen_material.roughness = sheen_roughness
	sheen_material.metallic = 0.25
	_sheen = MeshInstance3D.new()
	_sheen.name = "WetSheen"
	_sheen.mesh = sheen_mesh
	_sheen.material_override = sheen_material
	_sheen.position = Vector3(0.0, step_top + 0.018, step.global_position.z)
	_sheen.visible = false
	add_child(_sheen)

	var silhouette := add_silhouette(sheen_mesh, Color(0.10, 0.11, 0.12))
	silhouette.position = _sheen.position

func _process_obstacle(_delta: float) -> void:
	if _sheen == null:
		return
	_detail_visible = _is_in_spotlight(_sheen.global_position)
	_sheen.visible = _detail_visible

func _reset_obstacle() -> void:
	_detail_visible = false
	if _sheen:
		_sheen.visible = false
