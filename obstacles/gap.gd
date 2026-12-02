extends "res://obstacles/obstacle.gd"
## Missing stair. A normal step landing on it falls back; a big stride clears it
## because the intermediate step is never landed on. Random spawners must not
## place it before min_spawn_step (set to 90 in the scene).

@export_group("Gap")
@export var gap_knockback := 5
@export var gap_stamina_loss := 30.0

var _gap_node: MeshInstance3D
var _gap_hole: MeshInstance3D
var _gap_front: MeshInstance3D
var _gap_rim: MeshInstance3D
var _gap_silhouette: MeshInstance3D

func _build() -> void:
	_gap_node = _step_node(step_number)
	if _gap_node == null:
		return

	var step_top := _step_top(_gap_node)
	var step_z := _gap_node.global_position.z

	var rim_mesh := BoxMesh.new()
	rim_mesh.size = Vector3(
		Stairs.STEP_WIDTH + 0.02, 0.018, Stairs.STEP_DEPTH + 0.02)
	_gap_rim = MeshInstance3D.new()
	_gap_rim.name = "GapRim"
	_gap_rim.mesh = rim_mesh
	var rim_material := StandardMaterial3D.new()
	rim_material.albedo_color = Color(0.055, 0.05, 0.045)
	rim_material.roughness = 1.0
	_gap_rim.material_override = rim_material
	_gap_rim.position = Vector3(0.0, step_top + 0.006, step_z)
	_gap_rim.visible = false
	add_child(_gap_rim)

	var hole_mesh := BoxMesh.new()
	hole_mesh.size = Vector3(
		Stairs.STEP_WIDTH - 0.14, 0.012, Stairs.STEP_DEPTH - 0.05)
	_gap_hole = MeshInstance3D.new()
	_gap_hole.name = "GapHole"
	_gap_hole.mesh = hole_mesh
	var hole_material := StandardMaterial3D.new()
	hole_material.albedo_color = Color(0.002, 0.002, 0.003)
	hole_material.roughness = 1.0
	_gap_hole.material_override = hole_material
	_gap_hole.position = Vector3(0.0, step_top + 0.015, step_z)
	_gap_hole.visible = false
	add_child(_gap_hole)

	var front_mesh := BoxMesh.new()
	front_mesh.size = Vector3(
		Stairs.STEP_WIDTH - 0.14, Stairs.STEP_HEIGHT, 0.02)
	_gap_front = MeshInstance3D.new()
	_gap_front.name = "GapFront"
	_gap_front.mesh = front_mesh
	_gap_front.material_override = hole_material
	_gap_front.position = Vector3(
		0.0,
		step_top - Stairs.STEP_HEIGHT * 0.5,
		step_z + Stairs.STEP_DEPTH * 0.5 + 0.012)
	_gap_front.visible = false
	add_child(_gap_front)

	var silhouette_mesh := BoxMesh.new()
	silhouette_mesh.size = Vector3(
		Stairs.STEP_WIDTH + 0.04, Stairs.STEP_HEIGHT + 0.02, 0.01)
	_gap_silhouette = add_silhouette(silhouette_mesh, Color(0.13, 0.115, 0.10))
	_gap_silhouette.position = Vector3(
		0.0,
		step_top - Stairs.STEP_HEIGHT * 0.5,
		step_z + Stairs.STEP_DEPTH * 0.5 + 0.025)

func _process_obstacle(_delta: float) -> void:
	if _gap_hole == null or _gap_rim == null or _gap_front == null:
		return
	_detail_visible = _is_in_spotlight(_gap_front.global_position)
	_gap_hole.visible = _detail_visible
	_gap_rim.visible = _detail_visible
	_gap_front.visible = _detail_visible

func _on_step_reached(step_count: int) -> void:
	if step_count == step_number:
		# A fall is not a hit: Iron Shell must not leave the player standing on
		# the missing tread.
		apply_hit_ignore_iron(gap_knockback, gap_stamina_loss)

func _reset_obstacle() -> void:
	_detail_visible = false
	if _gap_hole:
		_gap_hole.visible = false
	if _gap_rim:
		_gap_rim.visible = false
	if _gap_front:
		_gap_front.visible = false
