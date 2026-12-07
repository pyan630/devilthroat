class_name RewardFactory
extends RefCounted
## Reusable reward geometry for old forks and the segment splits in Phase 3.
##
## These helpers only build the visual reward. Collecting/using it stays with
## the owner (ForkManager today, SegmentManager later), so both can reuse the
## same ledge/cube/resting-stone look.

static func build_rest(parent: Node3D, end_step: int, x: float, top: float,
		z: float, radius: float, height: float, light_energy: float,
		light_range: float, light_color: Color) -> Dictionary:
	var stone_material := StandardMaterial3D.new()
	stone_material.albedo_color = Color(0.24, 0.22, 0.19)
	stone_material.roughness = 0.98
	var stone_mesh := CylinderMesh.new()
	stone_mesh.top_radius = radius
	stone_mesh.bottom_radius = radius
	stone_mesh.height = height
	stone_mesh.radial_segments = 14
	stone_mesh.material = stone_material
	var stone := MeshInstance3D.new()
	stone.name = "RestStone%03d" % end_step
	stone.mesh = stone_mesh
	stone.visible = false
	stone.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	parent.add_child(stone)
	stone.position = Vector3(x, top + height * 0.5, z)

	var light := OmniLight3D.new()
	light.name = "RestGlow%03d" % end_step
	light.light_color = light_color
	light.light_energy = light_energy
	light.omni_range = light_range
	light.shadow_enabled = false
	light.visible = false
	parent.add_child(light)
	light.position = Vector3(x, top + 0.65, z)
	return {"stone": stone, "rest_light": light}

static func build_treasure(parent: Node3D, end_step: int, x: float, top: float,
		z: float, path_width: float, size: float, color: Color,
		emission: Color) -> Dictionary:
	var ledge_material := StandardMaterial3D.new()
	ledge_material.albedo_color = Color(0.20, 0.17, 0.13)
	ledge_material.roughness = 0.95
	var ledge_mesh := BoxMesh.new()
	ledge_mesh.size = Vector3(path_width, 0.10, Stairs.STEP_DEPTH + 0.16)
	ledge_mesh.material = ledge_material
	var ledge := MeshInstance3D.new()
	ledge.name = "TreasureLedge%03d" % end_step
	ledge.mesh = ledge_mesh
	ledge.visible = false
	parent.add_child(ledge)
	ledge.position = Vector3(x, top + 0.05, z)

	var cube_material := StandardMaterial3D.new()
	cube_material.albedo_color = color
	cube_material.emission_enabled = true
	cube_material.emission = emission
	cube_material.emission_energy_multiplier = 1.6
	cube_material.roughness = 0.45
	var cube_mesh := BoxMesh.new()
	cube_mesh.size = Vector3.ONE * size
	cube_mesh.material = cube_material
	var cube := MeshInstance3D.new()
	cube.name = "TreasureCube%03d" % end_step
	cube.mesh = cube_mesh
	cube.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	cube.visible = false
	parent.add_child(cube)
	cube.position = Vector3(x, top + 0.10 + size * 0.5, z)
	return {"cube": cube, "cube_material": cube_material, "ledge": ledge}
