extends Node3D
## Section 1 hazards: breaking step (15), swinging boulder (28), falling rock (40)
## and a missing stair gap (90).
##
## All visuals are built from placeholder boxes/spheres at runtime. The hazards
## call main.apply_hit(steps_back, stamina_loss), which keeps player movement,
## knockback, camera jolt, stamina loss and Iron Shell handling in one place.
## Every position/timing/penalty is exported for tuning.

const Stairs := preload("res://stairs.gd")

enum BreakState { IDLE, FLASHING, SPENT }
enum RockState { IDLE, WARNING, FALLING, SPENT }

@export_group("Breaking step")
@export var break_step := 15
@export var break_drop_delay := 1.2
@export var break_knockback := 5
@export var break_stamina_loss := 30.0
@export var break_restore_delay := 0.6

@export_group("Swinging boulder")
@export var boulder_step := 28
@export var boulder_swing_period := 3.6
@export var boulder_swing_angle_deg := 60.0
@export var boulder_rope_length := 4.0
@export var boulder_hit_angle_deg := 10.0
@export var boulder_warning_lead := 1.5
@export var boulder_knockback := 5
@export var boulder_stamina_loss := 25.0

@export_group("Falling rock")
@export var rock_step := 40
@export var rock_trigger_range := 3
@export var rock_fall_delay := 1.5
@export var rock_knockback := 5
@export var rock_stamina_loss := 30.0

@export_group("Gap")
@export var gap_step := 90
@export var gap_knockback := 5
@export var gap_stamina_loss := 30.0

@export_group("Obstacle silhouettes")
@export_range(0.0, 1.0, 0.01) var silhouette_strength := 0.16
@export_range(0, 12, 1) var silhouette_distance_steps := 6

@export_group("Wet steps")
## Steps that count as wet for the big-step slip check. Empty until authored.
@export var wet_step_indices: Array[int] = []

@export_group("Warnings")
@export var beep_hz := 880.0
@export var beep_duration := 0.12

@export_group("References")
@export var main_path: NodePath
@export var stairs_path: NodePath
@export var upgrades_path: NodePath
@export var right_arrow_path: NodePath
@export var top_arrow_path: NodePath

var _main: Node
var _stairs: Node3D
var _upgrades: Node
var _right_arrow: Label
var _top_arrow: Label
var _beep_player: AudioStreamPlayer

# Breaking step.
var _break_node: MeshInstance3D
var _break_orig_position := Vector3.ZERO
var _break_flash: MeshInstance3D
var _break_flash_material: StandardMaterial3D
var _break_state := BreakState.IDLE
var _break_flash_tween: Tween
var _break_drop_tween: Tween

# Boulder.
var _boulder_pivot: Node3D
var _boulder_time := 0.0
var _boulder_last_warned_center := -999
var _boulder_cooldown := 0.0

# Falling rock.
var _rock_root: Node3D
var _rock_base_position := Vector3.ZERO
var _rock_state := RockState.IDLE
var _rock_fall_tween: Tween

# Gap.
var _gap_node: MeshInstance3D
var _gap_hole: MeshInstance3D
var _gap_front: MeshInstance3D
var _gap_rim: MeshInstance3D
var _gap_silhouette: MeshInstance3D
var _gap_detail_visible := false

# Faint silhouettes visible before the spotlight reaches an obstacle.
var _break_silhouette: MeshInstance3D
var _boulder_silhouette: MeshInstance3D
var _rock_silhouette: MeshInstance3D
var _silhouette_materials: Array[StandardMaterial3D] = []

func _ready() -> void:
	_main = get_node_or_null(main_path)
	_stairs = get_node_or_null(stairs_path) as Node3D
	_upgrades = get_node_or_null(upgrades_path)
	_right_arrow = get_node_or_null(right_arrow_path) as Label
	_top_arrow = get_node_or_null(top_arrow_path) as Label

	_build_beep()
	_build_breaking_step()
	_build_boulder()
	_build_rock()
	_build_gap()
	_build_silhouettes()
	_hide_warnings()

func _process(delta: float) -> void:
	if _main == null:
		return
	_update_break_flash_visibility()
	_update_obstacle_visibility()
	_update_boulder(delta)
	_update_rock()

## Detail meshes render only while their centre is inside the player's spotlight
## cone. Faint silhouettes are allowed a few steps earlier, outside the light.
func _update_obstacle_visibility() -> void:
	var spot := _main.get_node_or_null("Lighting/Spotlight") as SpotLight3D
	if spot == null:
		return

	var step_count := int(_main.get("_step_count"))
	_update_silhouette_alpha()

	# Swinging boulder.
	var boulder_visible := false
	if _boulder_pivot:
		var boulder_position := _boulder_pivot.to_global(
			Vector3(0.0, -boulder_rope_length, 0.0))
		boulder_visible = _is_in_spotlight(spot, boulder_position)
		_boulder_pivot.visible = boulder_visible
		if _boulder_silhouette:
			_boulder_silhouette.global_position = boulder_position
			_boulder_silhouette.visible = _silhouette_visible(boulder_step, step_count) \
				and not boulder_visible

	# Falling rock.
	var rock_visible := false
	if _rock_root:
		if _rock_state == RockState.SPENT:
			_rock_root.visible = false
		else:
			rock_visible = _is_in_spotlight(spot, _rock_root.global_position)
			_rock_root.visible = rock_visible
		if _rock_silhouette:
			_rock_silhouette.global_position = _rock_root.global_position
			_rock_silhouette.visible = _silhouette_visible(rock_step, step_count) \
				and not rock_visible and _rock_state != RockState.SPENT

	# Breaking step: the silhouette is a faint hint; the flash is the detail.
	var flash_visible := _break_flash != null and _break_flash.visible
	if _break_silhouette:
		_break_silhouette.visible = _silhouette_visible(break_step, step_count) \
			and not flash_visible

	# Gap: the black hole/rim/front are details; the silhouette appears beforehand.
	if _gap_hole and _gap_rim and _gap_front:
		_gap_detail_visible = _is_in_spotlight(spot, _gap_front.global_position)
		_gap_hole.visible = _gap_detail_visible
		_gap_rim.visible = _gap_detail_visible
		_gap_front.visible = _gap_detail_visible
		if _gap_silhouette:
			_gap_silhouette.visible = _silhouette_visible(gap_step, step_count) \
				and not _gap_detail_visible

func _update_silhouette_alpha() -> void:
	for material in _silhouette_materials:
		material.albedo_color.a = silhouette_strength

func _silhouette_visible(obstacle_step: int, player_step: int) -> bool:
	# Only the approach matters; details take over inside the light.
	var steps_ahead := obstacle_step - player_step
	return steps_ahead >= 1 and steps_ahead <= silhouette_distance_steps

func _is_in_spotlight(spot: SpotLight3D, world_position: Vector3) -> bool:
	var local := spot.to_local(world_position)
	var distance := local.length()
	if distance > spot.spot_range:
		return false
	if distance < 0.01:
		return true
	var angle := rad_to_deg(local.normalized().angle_to(Vector3(0.0, 0.0, -1.0)))
	return angle <= spot.spot_angle

## The breaking-step flash is only shown while the player is on or next to it.
func _update_break_flash_visibility() -> void:
	if _break_flash == null or _break_state != BreakState.FLASHING:
		return
	var step_count := int(_main.get("_step_count"))
	_break_flash.visible = absi(step_count - break_step) <= 1

## Called by main.gd after a step animation lands.
func on_step_reached(step_count: int) -> void:
	if step_count == break_step and _break_state == BreakState.IDLE:
		_start_breaking_step()
	if step_count == gap_step:
		_fall_into_gap()

## Big-step wetness hook. Add step numbers to wet_step_indices to enable.
func is_step_wet(step_number: int) -> bool:
	return wet_step_indices.has(step_number)

## Restore all hazard state after a full restart.
func reset_section() -> void:
	# Breaking step.
	if _break_flash_tween and _break_flash_tween.is_valid():
		_break_flash_tween.kill()
	if _break_drop_tween and _break_drop_tween.is_valid():
		_break_drop_tween.kill()
	_break_state = BreakState.IDLE
	if _break_flash:
		_break_flash.visible = false
	if _break_node:
		_break_node.position = _break_orig_position
		_break_node.visible = true

	# Boulder.
	_boulder_time = 0.0
	_boulder_cooldown = 0.0
	_boulder_last_warned_center = -999
	if _boulder_pivot:
		_boulder_pivot.rotation.z = 0.0

	# Rock.
	if _rock_fall_tween and _rock_fall_tween.is_valid():
		_rock_fall_tween.kill()
	_rock_state = RockState.IDLE
	if _rock_root:
		_rock_root.position = _rock_base_position
		_rock_root.visible = true

	# Gap detail is re-evaluated by the spotlight each frame.
	_gap_detail_visible = false
	if _gap_hole:
		_gap_hole.visible = false
	if _gap_rim:
		_gap_rim.visible = false
	if _gap_front:
		_gap_front.visible = false

	for silhouette in [
		_break_silhouette, _boulder_silhouette, _rock_silhouette, _gap_silhouette
	]:
		if silhouette:
			silhouette.visible = false

	_hide_warnings()
	if _beep_player:
		_beep_player.stop()

# --- Building placeholder visuals ----------------------------------------

func _step_node(step_number: int) -> MeshInstance3D:
	if _stairs == null or step_number < 1 or step_number > _stairs.get_child_count():
		return null
	return _stairs.get_child(step_number - 1) as MeshInstance3D

func _step_top(node: MeshInstance3D) -> float:
	var box := node.mesh as BoxMesh
	return node.global_position.y + box.size.y * 0.5

func _build_breaking_step() -> void:
	_break_node = _step_node(break_step)
	if _break_node == null:
		return
	_break_orig_position = _break_node.position

	var box := BoxMesh.new()
	box.size = Vector3(Stairs.STEP_WIDTH + 0.05, 0.02, Stairs.STEP_DEPTH + 0.05)
	_break_flash_material = StandardMaterial3D.new()
	# Normal lit material: the player's spotlight is what makes it visible.
	_break_flash_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_break_flash_material.albedo_color = Color(0.9, 0.03, 0.02, 0.9)
	box.material = _break_flash_material

	_break_flash = MeshInstance3D.new()
	_break_flash.mesh = box
	_break_flash.visible = false
	add_child(_break_flash)
	_break_flash.global_position = Vector3(
		0.0, _step_top(_break_node) + 0.035, _break_node.global_position.z)

func _build_boulder() -> void:
	var step := _step_node(boulder_step)
	if step == null:
		return

	_boulder_pivot = Node3D.new()
	_boulder_pivot.name = "BoulderPivot"
	add_child(_boulder_pivot)
	_boulder_pivot.global_position = Vector3(
		0.0,
		_step_top(step) + boulder_rope_length + 1.2,
		step.global_position.z - 1.2)

	var rope_mesh := BoxMesh.new()
	rope_mesh.size = Vector3(0.05, boulder_rope_length, 0.05)
	var rope := MeshInstance3D.new()
	rope.mesh = rope_mesh
	rope.position = Vector3(0.0, -boulder_rope_length * 0.5, 0.0)
	rope.material_override = _stone_material(Color(0.16, 0.14, 0.12))
	_boulder_pivot.add_child(rope)

	var boulder_mesh := SphereMesh.new()
	boulder_mesh.radius = 0.42
	boulder_mesh.height = 0.84
	var boulder := MeshInstance3D.new()
	boulder.mesh = boulder_mesh
	boulder.position = Vector3(0.0, -boulder_rope_length, 0.0)
	# Unlit by anything except the player's spotlight: no emission, no light.
	boulder.material_override = _stone_material(Color(0.14, 0.12, 0.10))
	_boulder_pivot.add_child(boulder)

	_boulder_pivot.rotation.z = deg_to_rad(boulder_swing_angle_deg)

func _build_rock() -> void:
	var step := _step_node(rock_step)
	if step == null:
		return

	_rock_root = Node3D.new()
	_rock_root.name = "HangingRock"
	add_child(_rock_root)
	_rock_root.global_position = Vector3(
		0.0, _step_top(step) + 1.6, step.global_position.z)
	_rock_base_position = _rock_root.position

	var rock_mesh := SphereMesh.new()
	rock_mesh.radius = 0.38
	rock_mesh.height = 0.76
	var rock := MeshInstance3D.new()
	rock.mesh = rock_mesh
	rock.material_override = _stone_material(Color(0.16, 0.14, 0.12))
	_rock_root.add_child(rock)

	var crack_mesh := BoxMesh.new()
	crack_mesh.size = Vector3(0.05, 0.28, 0.05)
	var crack := MeshInstance3D.new()
	crack.mesh = crack_mesh
	crack.position = Vector3(0.0, 0.02, -0.3)
	crack.rotation.x = deg_to_rad(20.0)
	var crack_material := StandardMaterial3D.new()
	crack_material.albedo_color = Color(0.5, 0.08, 0.05)
	crack.material_override = crack_material
	_rock_root.add_child(crack)

	var rope_mesh := BoxMesh.new()
	rope_mesh.size = Vector3(0.04, 2.0, 0.04)
	var rope := MeshInstance3D.new()
	rope.mesh = rope_mesh
	rope.position = Vector3(0.0, 1.4, 0.0)
	rope.material_override = _stone_material(Color(0.08, 0.07, 0.06))
	_rock_root.add_child(rope)

func _stone_material(color: Color) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.95
	return material

func _silhouette_material(color: Color) -> StandardMaterial3D:
	# Silhouettes are the deliberate exception to "normal lit" obstacle
	# materials: they must be faintly visible without the spotlight.
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.albedo_color = Color(color.r, color.g, color.b, silhouette_strength)
	material.no_depth_test = false
	_silhouette_materials.append(material)
	return material

func _build_gap() -> void:
	_gap_node = _step_node(gap_step)
	if _gap_node == null:
		return

	var step_top := _step_top(_gap_node)
	var step_z := _gap_node.global_position.z

	# A dark rim plus a near-black inset reads as a hole in the tread while
	# the stair box remains (there is no physics; main.gd applies the fall).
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

	# Vertical mouth of the hole: visible from below before the tread top is.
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
	_gap_silhouette = MeshInstance3D.new()
	_gap_silhouette.name = "GapSilhouette"
	_gap_silhouette.mesh = silhouette_mesh
	_gap_silhouette.material_override = _silhouette_material(
		Color(0.13, 0.115, 0.10))
	_gap_silhouette.position = Vector3(
		0.0,
		step_top - Stairs.STEP_HEIGHT * 0.5,
		step_z + Stairs.STEP_DEPTH * 0.5 + 0.025)
	_gap_silhouette.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_gap_silhouette.visible = false
	add_child(_gap_silhouette)

func _build_silhouettes() -> void:
	if _break_node:
		var break_mesh := BoxMesh.new()
		# Vertical front marker, so it is visible from six steps below the tread.
		break_mesh.size = Vector3(
			Stairs.STEP_WIDTH + 0.04, Stairs.STEP_HEIGHT + 0.01, 0.01)
		_break_silhouette = MeshInstance3D.new()
		_break_silhouette.name = "BreakSilhouette"
		_break_silhouette.mesh = break_mesh
		_break_silhouette.material_override = _silhouette_material(
			Color(0.5, 0.04, 0.03))
		_break_silhouette.position = Vector3(
			0.0,
			_step_top(_break_node) - Stairs.STEP_HEIGHT * 0.5,
			_break_node.global_position.z + Stairs.STEP_DEPTH * 0.5 + 0.025)
		_break_silhouette.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_break_silhouette.visible = false
		add_child(_break_silhouette)

	if _boulder_pivot:
		var boulder_mesh := SphereMesh.new()
		boulder_mesh.radius = 0.44
		boulder_mesh.height = 0.88
		_boulder_silhouette = MeshInstance3D.new()
		_boulder_silhouette.name = "BoulderSilhouette"
		_boulder_silhouette.mesh = boulder_mesh
		_boulder_silhouette.material_override = _silhouette_material(
			Color(0.24, 0.20, 0.16))
		_boulder_silhouette.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_boulder_silhouette.visible = false
		add_child(_boulder_silhouette)

	if _rock_root:
		var rock_mesh := SphereMesh.new()
		rock_mesh.radius = 0.40
		rock_mesh.height = 0.80
		_rock_silhouette = MeshInstance3D.new()
		_rock_silhouette.name = "RockSilhouette"
		_rock_silhouette.mesh = rock_mesh
		_rock_silhouette.material_override = _silhouette_material(
			Color(0.22, 0.19, 0.16))
		_rock_silhouette.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_rock_silhouette.visible = false
		add_child(_rock_silhouette)

func _fall_into_gap() -> void:
	if _main:
		# A fall is not a hit: Iron Shell must not leave the player standing on
		# the missing tread. The third argument bypasses the shield.
		_main.call("apply_hit", gap_knockback, gap_stamina_loss, true)

# --- Breaking step --------------------------------------------------------

func _start_breaking_step() -> void:
	if _break_node == null:
		return
	_break_state = BreakState.FLASHING
	_break_flash.visible = true

	if _break_flash_tween and _break_flash_tween.is_valid():
		_break_flash_tween.kill()
	_break_flash_tween = create_tween().set_loops()
	_break_flash_tween.tween_property(_break_flash_material, "albedo_color",
		Color(0.98, 0.02, 0.01, 0.98), 0.12)
	_break_flash_tween.tween_property(_break_flash_material, "albedo_color",
		Color(0.45, 0.0, 0.0, 0.35), 0.12)

	await get_tree().create_timer(break_drop_delay).timeout
	if _break_state != BreakState.FLASHING:
		return

	_break_state = BreakState.SPENT
	_stop_break_flash()

	# Penalty is checked at the drop instant. If the player already started
	# stepping off, main's step count is already the next step, so they are safe.
	if int(_main.get("_step_count")) == break_step:
		_main.call("apply_hit", break_knockback, break_stamina_loss)

	_break_drop_tween = create_tween()
	_break_drop_tween.tween_property(_break_node, "position:y",
		_break_orig_position.y - 3.0, 0.35)
	_break_drop_tween.tween_callback(_hide_break_node)
	await _break_drop_tween.finished

	await get_tree().create_timer(break_restore_delay).timeout
	if _break_state == BreakState.SPENT:
		_restore_breaking_step()

func _stop_break_flash() -> void:
	if _break_flash_tween and _break_flash_tween.is_valid():
		_break_flash_tween.kill()
	_break_flash_tween = null
	if _break_flash:
		_break_flash.visible = false

func _hide_break_node() -> void:
	if is_instance_valid(_break_node):
		_break_node.visible = false

func _restore_breaking_step() -> void:
	_break_state = BreakState.IDLE
	if _break_drop_tween and _break_drop_tween.is_valid():
		_break_drop_tween.kill()
	if _break_node:
		_break_node.position = _break_orig_position
		_break_node.visible = true

# --- Swinging boulder -----------------------------------------------------

func _update_boulder(delta: float) -> void:
	if _boulder_pivot == null:
		return

	_boulder_cooldown = maxf(0.0, _boulder_cooldown - delta)
	_boulder_time += delta

	var period := maxf(0.2, boulder_swing_period)
	var half := period * 0.5
	var phase := fmod(_boulder_time, period) / period * TAU
	var angle := deg_to_rad(boulder_swing_angle_deg) * cos(phase)
	_boulder_pivot.rotation.z = angle

	var step_count := int(_main.get("_step_count"))
	var caught := bool(_main.get("_caught"))
	var on_step := step_count == boulder_step and not caught

	# Next time the boulder reaches the centre of the stairs.
	var center_index := int(floor((_boulder_time - period * 0.25) / half)) + 1
	var next_center := period * 0.25 + center_index * half
	var to_center := next_center - _boulder_time

	var lead := boulder_warning_lead + _warning_bonus()
	if on_step and to_center <= lead:
		_show_right_arrow(true)
		if _boulder_last_warned_center != center_index:
			_boulder_last_warned_center = center_index
			_beep()
	else:
		_show_right_arrow(false)
		if not on_step:
			_boulder_last_warned_center = -999

	if on_step and absf(angle) < deg_to_rad(boulder_hit_angle_deg) and _boulder_cooldown <= 0.0:
		_boulder_cooldown = 1.0
		_show_right_arrow(false)
		_main.call("apply_hit", boulder_knockback, boulder_stamina_loss)

func _warning_bonus() -> float:
	return float(_upgrades.call("get_warning_bonus")) if _upgrades else 0.0

# --- Falling rock ---------------------------------------------------------

func _update_rock() -> void:
	if _rock_root == null:
		return

	var step_count := int(_main.get("_step_count"))
	var caught := bool(_main.get("_caught"))

	if _rock_state == RockState.IDLE and not caught:
		var first_step := rock_step - rock_trigger_range
		if step_count >= first_step and step_count <= rock_step:
			_start_falling_rock()
	elif _rock_state == RockState.SPENT:
		var first := rock_step - rock_trigger_range
		if step_count < first or step_count > rock_step:
			_reset_rock()

func _start_falling_rock() -> void:
	if _rock_state != RockState.IDLE or _rock_root == null:
		return
	_rock_state = RockState.WARNING
	_show_top_arrow(true)
	_beep()

	var delay := rock_fall_delay + _warning_bonus()
	await get_tree().create_timer(delay).timeout
	if _rock_state != RockState.WARNING:
		return

	_rock_state = RockState.FALLING
	var step := _step_node(rock_step)
	if step == null:
		_rock_state = RockState.IDLE
		_show_top_arrow(false)
		return
	var landing_y := _step_top(step) + 0.38
	_rock_fall_tween = create_tween()
	_rock_fall_tween.tween_property(_rock_root, "position:y", landing_y, 0.3) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	await _rock_fall_tween.finished

	if _rock_state != RockState.FALLING:
		return
	_rock_root.visible = false
	_show_top_arrow(false)
	if int(_main.get("_step_count")) == rock_step:
		_main.call("apply_hit", rock_knockback, rock_stamina_loss)
	_rock_state = RockState.SPENT

func _reset_rock() -> void:
	if _rock_fall_tween and _rock_fall_tween.is_valid():
		_rock_fall_tween.kill()
	_rock_fall_tween = null
	_rock_state = RockState.IDLE
	if _rock_root:
		_rock_root.position = _rock_base_position
		_rock_root.visible = true
	_show_top_arrow(false)

# --- Warning UI / beep ----------------------------------------------------

func _show_right_arrow(value: bool) -> void:
	if _right_arrow:
		_right_arrow.visible = value

func _show_top_arrow(value: bool) -> void:
	if _top_arrow:
		_top_arrow.visible = value

func _hide_warnings() -> void:
	_show_right_arrow(false)
	_show_top_arrow(false)

func _build_beep() -> void:
	_beep_player = AudioStreamPlayer.new()
	_beep_player.name = "WarningBeep"
	_beep_player.volume_db = -8.0
	add_child(_beep_player)
	_beep_player.stream = _make_beep_stream()

func _make_beep_stream() -> AudioStreamWAV:
	var mix_rate := 22050
	var sample_count := int(mix_rate * beep_duration)
	var data := PackedByteArray()
	for i in sample_count:
		var t := float(i) / float(mix_rate)
		var attack := clampf(float(i) / (mix_rate * 0.01), 0.0, 1.0)
		var release := clampf(float(sample_count - i) / (mix_rate * 0.03), 0.0, 1.0)
		var sample := sin(TAU * beep_hz * t) * 0.35 * minf(attack, release)
		var value := int(clampf(sample, -1.0, 1.0) * 32767.0)
		data.append(value & 0xFF)
		data.append((value >> 8) & 0xFF)

	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = mix_rate
	stream.stereo = false
	stream.data = data
	return stream

func _beep() -> void:
	if _beep_player:
		_beep_player.play()
