class_name WetStep
extends "res://obstacles/obstacle.gd"
## Wet step patch. It registers its step with SectionOne's existing
## wet_step_indices hook and adds a glossy sheen. The big-step slip itself is
## already handled by main.gd + stamina; this scene is only content/visual.

@export_group("Wet step")
@export var sheen_color := Color(0.11, 0.14, 0.17)
@export var sheen_roughness := 0.055
@export var sheen_metallic := 0.58
@export var sheen_emission := 0.09

var _sheen: MeshInstance3D

func _build() -> void:
	var step := _step_node(step_number)
	if step == null or step.mesh == null:
		return

	# The spawner's wet list is authoritative; never add a visual for a step
	# that is not registered as wet. Fork paths use the side-aware registry so
	# only the wet path slips.
	if _context == null:
		return
	if path_side >= 0:
		if not _context.is_step_wet_for_side.call(step_number, path_side):
			return
	elif not _context.is_step_wet.call(step_number):
		return

	var step_top := _step_top(step)
	var sheen_mesh := BoxMesh.new()
	sheen_mesh.size = Vector3(
		path_extent(Stairs.STEP_WIDTH - 0.06), 0.008,
		Stairs.STEP_DEPTH - 0.04)
	var sheen_material := StandardMaterial3D.new()
	sheen_material.albedo_color = sheen_color
	sheen_material.roughness = sheen_roughness
	sheen_material.metallic = sheen_metallic
	sheen_material.metallic_specular = 0.9
	sheen_material.emission_enabled = true
	sheen_material.emission = Color(0.16, 0.24, 0.32)
	sheen_material.emission_energy_multiplier = sheen_emission
	_sheen = MeshInstance3D.new()
	_sheen.name = "WetSheen"
	_sheen.mesh = sheen_mesh
	_sheen.material_override = sheen_material
	_sheen.position = Vector3(path_center(), step_top + 0.018,
		step.global_position.z)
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
