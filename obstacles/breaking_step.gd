class_name BreakingStep
extends "res://obstacles/obstacle.gd"
## Breaking stair. Cracks and a red pulse warn before the drop. Standing on it
## grows a camera shake, speeds the pulse up, sheds debris, and sags the tread
## just before it gives way. A big stride over the step is still allowed.

enum BreakState { IDLE, FLASHING, SPENT }

@export_group("Breaking step")
@export var break_drop_delay := 1.2
@export var break_knockback := 5
@export var break_stamina_loss := 30.0
@export var break_restore_delay := 0.6
@export var break_sag_offset := 0.075
@export var break_sag_angle_deg := 1.4

var _break_node: MeshInstance3D
var _break_orig_position := Vector3.ZERO
var _break_orig_rotation := Vector3.ZERO
var _break_flash: MeshInstance3D
var _break_flash_material: StandardMaterial3D
var _break_front_marker: MeshInstance3D
var _break_top_marker: MeshInstance3D
var _break_cracks: Node3D
var _break_debris: CPUParticles3D
var _break_state := BreakState.IDLE
var _break_drop_tween: Tween
var _break_sag_tween: Tween
var _break_elapsed := 0.0
var _break_pulse_phase := 0.0
var _step_hidden := false

func _build() -> void:
	# Inside a fork the breaking tread is the path surface, so the other path
	# keeps its stair and the drop reveals the pit below only on this side.
	if path_side >= 0:
		_break_node = path_surface()
	else:
		_break_node = _step_node(step_number)
	if _break_node == null:
		return
	_break_orig_position = _break_node.position
	_break_orig_rotation = _break_node.rotation

	# Cracks are visible before the player trusts the step.
	_break_cracks = Node3D.new()
	_break_cracks.name = "BreakCracks"
	add_child(_break_cracks)
	var crack_material := StandardMaterial3D.new()
	crack_material.albedo_color = Color(0.045, 0.022, 0.018)
	crack_material.roughness = 1.0
	var step_top := _step_top(_break_node)
	var step_z := _break_node.position.z
	var crack_offsets := [
		Vector3(-0.55, 0.0, -0.04),
		Vector3(-0.18, 0.0, 0.09),
		Vector3(0.18, 0.0, -0.08),
		Vector3(0.53, 0.0, 0.05),
		Vector3(0.02, 0.0, 0.13),
	]
	for i in crack_offsets.size():
		var crack_mesh := BoxMesh.new()
		crack_mesh.size = Vector3(0.022, 0.008, 0.32)
		crack_mesh.material = crack_material
		var crack := MeshInstance3D.new()
		crack.mesh = crack_mesh
		var offset: Vector3 = crack_offsets[i]
		var crack_x := offset.x * _path_scale() + path_center()
		crack.position = Vector3(crack_x, step_top + 0.022,
			step_z + offset.z)
		crack.rotation.y = deg_to_rad(-24.0 + float(i) * 13.0)
		crack.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_break_cracks.add_child(crack)
	_break_cracks.visible = false

	var box := BoxMesh.new()
	box.size = Vector3(path_extent(Stairs.STEP_WIDTH + 0.05), 0.02,
		Stairs.STEP_DEPTH + 0.05)
	_break_flash_material = StandardMaterial3D.new()
	# Normal lit material: the flashlight is what makes the flash readable.
	_break_flash_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_break_flash_material.albedo_color = Color(0.9, 0.03, 0.02, 0.9)
	box.material = _break_flash_material

	_break_flash = MeshInstance3D.new()
	_break_flash.name = "BreakFlash"
	_break_flash.mesh = box
	_break_flash.visible = false
	add_child(_break_flash)
	_break_flash.position = Vector3(
		path_center(), step_top + 0.035, step_z)

	# Small stone chips falling from the tread edges while it is failing.
	_break_debris = CPUParticles3D.new()
	_break_debris.name = "BreakDebris"
	_break_debris.amount = 16
	_break_debris.lifetime = 0.7
	_break_debris.one_shot = false
	_break_debris.emitting = false
	_break_debris.local_coords = false
	_break_debris.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
	_break_debris.emission_box_extents = Vector3(
		path_extent(Stairs.STEP_WIDTH) * 0.5, 0.03,
		Stairs.STEP_DEPTH * 0.42)
	_break_debris.direction = Vector3(0.0, -1.0, 0.0)
	_break_debris.spread = 22.0
	_break_debris.gravity = Vector3(0.0, -6.0, 0.0)
	_break_debris.initial_velocity_min = 0.35
	_break_debris.initial_velocity_max = 1.1
	_break_debris.scale_amount_min = 0.5
	_break_debris.scale_amount_max = 1.2
	var debris_mesh := BoxMesh.new()
	debris_mesh.size = Vector3(0.055, 0.035, 0.055)
	var debris_material := StandardMaterial3D.new()
	debris_material.albedo_color = Color(0.16, 0.14, 0.12)
	debris_material.roughness = 1.0
	debris_mesh.material = debris_material
	_break_debris.mesh = debris_mesh
	_break_debris.position = Vector3(path_center(), step_top + 0.03, step_z)
	add_child(_break_debris)

	var silhouette_mesh := BoxMesh.new()
	silhouette_mesh.size = Vector3(
		path_extent(Stairs.STEP_WIDTH + 0.04), Stairs.STEP_HEIGHT + 0.01, 0.01)
	var silhouette := add_silhouette(silhouette_mesh, Color(0.5, 0.04, 0.03))
	silhouette.position = Vector3(
		path_center(),
		_step_top(_break_node) - Stairs.STEP_HEIGHT * 0.5,
		_break_node.position.z + Stairs.STEP_DEPTH * 0.5 + 0.025)

	# Persistent close-up markers. The base silhouette is hidden when the
	# hand-authored detail is visible; these remain under the cracks/flash.
	var step_box := _break_node.mesh as BoxMesh
	var marker_material := StandardMaterial3D.new()
	marker_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	marker_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	marker_material.albedo_color = Color(0.07, 0.025, 0.018, 0.62)
	marker_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	marker_material.no_depth_test = false

	var front_mesh := BoxMesh.new()
	front_mesh.size = Vector3(
		path_extent(Stairs.STEP_WIDTH + 0.03), Stairs.STEP_HEIGHT + 0.01, 0.012)
	_break_front_marker = MeshInstance3D.new()
	_break_front_marker.name = "BreakMarkerFront"
	_break_front_marker.mesh = front_mesh
	_break_front_marker.material_override = marker_material
	_break_front_marker.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_break_front_marker.position = Vector3(
		0.0, 0.0, step_box.size.z * 0.5 + 0.026)
	_break_node.add_child(_break_front_marker)

	var top_mesh := BoxMesh.new()
	top_mesh.size = Vector3(
		path_extent(Stairs.STEP_WIDTH + 0.03), 0.008, Stairs.STEP_DEPTH + 0.03)
	_break_top_marker = MeshInstance3D.new()
	_break_top_marker.name = "BreakMarkerTop"
	_break_top_marker.mesh = top_mesh
	_break_top_marker.material_override = marker_material
	_break_top_marker.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_break_top_marker.position = Vector3(
		0.0, step_box.size.y * 0.5 + 0.011, 0.0)
	_break_node.add_child(_break_top_marker)

func _process_obstacle(delta: float) -> void:
	if _break_flash == null or not _valid_break_node():
		return
	var near := absi(_main_step() - step_number) <= 1
	var lit := _is_in_spotlight(_break_node.global_position)
	if _break_cracks:
		_break_cracks.visible = lit and _break_state != BreakState.SPENT
	if _break_state != BreakState.FLASHING:
		if _break_debris:
			_break_debris.emitting = false
		_detail_visible = _break_cracks.visible if _break_cracks else false
		return

	_break_elapsed += delta
	var warning_time := maxf(minimum_warning_time, break_drop_delay)
	var progress := clampf(_break_elapsed / maxf(0.01, warning_time), 0.0, 1.0)
	var pulse_speed := lerpf(9.0, 24.0, progress)
	_break_pulse_phase += delta * pulse_speed
	var pulse := 0.5 + 0.5 * sin(_break_pulse_phase)
	_break_flash_material.albedo_color = Color(0.95, 0.03, 0.02,
		lerpf(0.16, 0.95, pulse))
	_break_flash.visible = near
	_detail_visible = _break_flash.visible
	_break_debris.emitting = _main_step() == step_number
	if _main_step() == step_number:
		_main.set_hazard_shake(lerpf(0.25, 1.0, progress))
	else:
		_main.set_hazard_shake(0.0)

func _on_step_reached(step_count: int) -> void:
	if step_count == step_number and _break_state == BreakState.IDLE \
			and player_on_path():
		_start_breaking_step()

func _start_breaking_step() -> void:
	if not _valid_break_node():
		return
	_break_state = BreakState.FLASHING
	_break_elapsed = 0.0
	_break_pulse_phase = 0.0
	_break_flash.visible = true
	_break_cracks.visible = true

	var warning_time := maxf(minimum_warning_time, break_drop_delay)
	var sag_start := maxf(0.0, warning_time - 0.35)
	await get_tree().create_timer(sag_start).timeout
	if _break_state != BreakState.FLASHING:
		return
	_play_sag()
	await get_tree().create_timer(maxf(0.02, warning_time - sag_start)).timeout
	if _break_state != BreakState.FLASHING:
		return

	_break_state = BreakState.SPENT
	_stop_break_flash()

	# If the player already stepped off, the count is no longer this step.
	if _main_step() == step_number:
		apply_hit(break_knockback, break_stamina_loss)

	_break_drop_tween = create_tween()
	_break_drop_tween.tween_property(_break_node, "position:y",
		_break_orig_position.y - 3.0, 0.35)
	_break_drop_tween.tween_callback(_hide_break_node)
	await _break_drop_tween.finished

	await get_tree().create_timer(break_restore_delay).timeout
	if _break_state == BreakState.SPENT:
		_restore_breaking_step()

func _play_sag() -> void:
	if not _valid_break_node():
		return
	if _break_sag_tween and _break_sag_tween.is_valid():
		_break_sag_tween.kill()
	var direction := 1.0 if (step_number % 2 == 0) else -1.0
	_break_sag_tween = create_tween()
	_break_sag_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN)
	_break_sag_tween.tween_property(_break_node, "position:y",
		_break_orig_position.y - break_sag_offset, 0.18)
	_break_sag_tween.parallel().tween_property(_break_node, "rotation:z",
		deg_to_rad(break_sag_angle_deg) * direction, 0.18)

func _stop_break_flash() -> void:
	if _break_flash:
		_break_flash.visible = false
	if _break_debris:
		_break_debris.emitting = false
	if _main:
		_main.set_hazard_shake(0.0)
	_detail_visible = false

func _hide_break_node() -> void:
	# Hide through the stairs so distance culling stays the only writer of step
	# visibility. Inside a fork only the path surface drops; the other path and
	# its stair mesh stay visible.
	if _step_hidden:
		return
	_step_hidden = true
	if path_side >= 0:
		set_path_surface_visible(false)
		return
	if _stairs == null:
		return
	_stairs.hide_step(step_number)

func _show_break_node() -> void:
	if not _step_hidden:
		return
	_step_hidden = false
	if path_side >= 0:
		set_path_surface_visible(true)
		return
	if _stairs == null:
		return
	_stairs.show_step(step_number)

## Fork paths are narrower; scale crack X offsets into the path width.
func _path_scale() -> float:
	if path_side < 0 or Stairs.STEP_WIDTH <= 0.0:
		return 1.0
	return path_width / Stairs.STEP_WIDTH

func _restore_breaking_step() -> void:
	_break_state = BreakState.IDLE
	if _break_drop_tween and _break_drop_tween.is_valid():
		_break_drop_tween.kill()
	if _break_sag_tween and _break_sag_tween.is_valid():
		_break_sag_tween.kill()
	if _valid_break_node():
		_break_node.position = _break_orig_position
		_break_node.rotation = _break_orig_rotation
	_show_break_node()
	if _break_flash:
		_break_flash.visible = false
	if _break_debris:
		_break_debris.emitting = false

func _reset_obstacle() -> void:
	if _break_drop_tween and _break_drop_tween.is_valid():
		_break_drop_tween.kill()
	if _break_sag_tween and _break_sag_tween.is_valid():
		_break_sag_tween.kill()
	_break_state = BreakState.IDLE
	_break_elapsed = 0.0
	if _break_flash:
		_break_flash.visible = false
	if _break_cracks:
		_break_cracks.visible = false
	if _break_debris:
		_break_debris.emitting = false
	if _valid_break_node():
		_break_node.position = _break_orig_position
		_break_node.rotation = _break_orig_rotation
	_show_break_node()
	if _main:
		_main.set_hazard_shake(0.0)

func _valid_break_node() -> bool:
	return _break_node != null and is_instance_valid(_break_node)

func _exit_tree() -> void:
	# Never leave the main camera shaking after a checkpoint reroll/free.
	if _main and is_instance_valid(_main):
		_main.set_hazard_shake(0.0)
	# A rerolled obstacle must not leave its step hidden behind it.
	_show_break_node()
	# These two markers are attached to the shared stair node instead of this
	# obstacle, so they must be removed explicitly or every segment reload adds
	# another pair.
	for marker in [_break_front_marker, _break_top_marker]:
		if marker != null and is_instance_valid(marker):
			marker.queue_free()
	_break_front_marker = null
	_break_top_marker = null

func hit_name() -> String:
	return "BREAKING STEP"

## The step breaks under the player: no edge arc.
func hit_source() -> Vector3:
	return Vector3.INF
