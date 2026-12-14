class_name FallingRock
extends "res://obstacles/obstacle.gd"
## Hanging rock. Entering the trigger range arms it; after the delay it falls
## onto the target step. It hits a player standing there, or a big stride
## crossing the target step at impact.

enum RockState { IDLE, WARNING, FALLING, SPENT }

@export_group("Falling rock")
@export var rock_trigger_range := 3
## Seconds between the warning and the rock being released. Extended from the
## old 1.1 s so the total warning-to-impact time stays ~2.8 s.
@export var rock_fall_delay := 1.4
@export var rock_knockback := 5
@export var rock_stamina_loss := 30.0
## Start just above the spotlight edge; the rock enters the light as it drops.
@export var rock_hang_height := 6.0
## Faster fall, with the added time moved into the warning wait.
@export var rock_fall_time := 1.4
@export var rock_size := 0.72
@export var rock_shadow_size := 0.9
@export_range(0, 40, 1) var rock_pebble_count := 16
@export_range(0.01, 0.2, 0.005) var rock_pebble_size := 0.065
## Hang the rock this far up the stairs (ahead of the target step) and let it
## fall on a slant onto the target step. 0 = straight down. The tutorial uses
## it so a rock falling on the player's own step is in view.
@export var rock_fall_from_ahead := 0.0

var _rock_root: Node3D
var _rock_body: Node3D
var _rock_base_position := Vector3.ZERO
var _rock_state := RockState.IDLE
var _rock_fall_tween: Tween
var _rock_tumble_tween: Tween
var _rock_tumble_base := Vector3.ZERO
var _rock_shadow: MeshInstance3D
var _rock_shadow_material: StandardMaterial3D
var _fall_start_y := 0.0
var _landing_y := 0.0
var _pebble_material: StandardMaterial3D
var _pebble_rng := RandomNumberGenerator.new()
var _pebble_spawn_times: PackedFloat32Array
var _pebbles_spawned := 0
var _warning_elapsed := 0.0
var _pebbles: Array[MeshInstance3D] = []
var _pebble_tweens: Array[Tween] = []
var _fall_warning_elapsed := 0.0
var _fall_warning_total := 1.0

func _build() -> void:
	var step := _step_node(step_number)
	if step == null:
		return

	_rock_root = Node3D.new()
	_rock_root.name = "HangingRock"
	add_child(_rock_root)
	_rock_root.position = Vector3(
		path_center(), _step_top(step) + rock_hang_height,
		step.position.z - rock_fall_from_ahead)
	_rock_base_position = _rock_root.position

	var rock_mesh := _irregular_rock_mesh(rock_size)
	_rock_body = Node3D.new()
	_rock_body.name = "RockBody"
	_rock_root.add_child(_rock_body)
	var rock := MeshInstance3D.new()
	rock.mesh = rock_mesh
	rock.material_override = _stone_material(Color(0.16, 0.14, 0.12))
	_rock_body.add_child(rock)

	var crack_mesh := BoxMesh.new()
	crack_mesh.size = Vector3(0.05, 0.28, 0.05)
	var crack := MeshInstance3D.new()
	crack.mesh = crack_mesh
	crack.position = Vector3(0.0, 0.02, -0.31)
	crack.rotation.x = deg_to_rad(20.0)
	var crack_material := StandardMaterial3D.new()
	crack_material.albedo_color = Color(0.5, 0.08, 0.05)
	crack.material_override = crack_material
	_rock_body.add_child(crack)

	var rope_mesh := BoxMesh.new()
	rope_mesh.size = Vector3(0.04, 2.0, 0.04)
	var rope := MeshInstance3D.new()
	rope.mesh = rope_mesh
	rope.position = Vector3(0.0, 1.4, 0.0)
	rope.material_override = _stone_material(Color(0.08, 0.07, 0.06))
	_rock_root.add_child(rope)
	_rock_tumble_base = Vector3(deg_to_rad(11.0), deg_to_rad(23.0),
		deg_to_rad(-7.0))
	_rock_body.rotation = _rock_tumble_base
	_rock_root.visible = false
	if tutorial_mode:
		attach_tutorial_light(_rock_root)

	_pebble_material = _stone_material(Color(0.19, 0.165, 0.14))
	_pebble_rng.seed = step_number * 7919 + 13

	# Soft dark circle on the target step; grows as the rock drops.
	_rock_shadow_material = StandardMaterial3D.new()
	_rock_shadow_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_rock_shadow_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_rock_shadow_material.albedo_texture = _soft_shadow_texture()
	_rock_shadow_material.albedo_color = Color(0.0, 0.0, 0.0, 0.5)
	_rock_shadow_material.cull_mode = BaseMaterial3D.CULL_DISABLED

	var shadow_mesh := QuadMesh.new()
	shadow_mesh.size = Vector2(rock_shadow_size, rock_shadow_size)
	_rock_shadow = MeshInstance3D.new()
	_rock_shadow.name = "RockShadow"
	_rock_shadow.mesh = shadow_mesh
	_rock_shadow.material_override = _rock_shadow_material
	_rock_shadow.rotation.x = -PI * 0.5
	_rock_shadow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_rock_shadow.visible = false
	add_child(_rock_shadow)
	_rock_shadow.position = Vector3(
		path_center(), _step_top(step) + 0.012, step.position.z)
	_rock_shadow.scale = Vector3.ONE * 0.25

func _process_obstacle(delta: float) -> void:
	if _rock_root == null:
		return

	var step_count := _main_step()
	var caught := _is_caught()

	if _rock_state == RockState.WARNING:
		_warning_elapsed += delta
		while _pebbles_spawned < _pebble_spawn_times.size() \
				and _warning_elapsed >= _pebble_spawn_times[_pebbles_spawned]:
			_spawn_pebble()
			_pebbles_spawned += 1
	if _rock_state == RockState.WARNING or _rock_state == RockState.FALLING:
		_fall_warning_elapsed += delta
		var urgency := clampf(
			_fall_warning_elapsed / maxf(0.01, _fall_warning_total), 0.0, 1.0)
		show_top_warning(true, urgency)

	if _rock_state == RockState.IDLE and not caught:
		var first_step := step_number - rock_trigger_range
		if step_count >= first_step and step_count <= step_number \
				and player_on_path():
			_start_falling_rock()
	elif _rock_state == RockState.SPENT:
		var first := step_number - rock_trigger_range
		if step_count < first or step_count > step_number:
			_reset_rock()

	# Deliberately no silhouette/detail until the rock drops into the spotlight.
	_rock_root.visible = (_rock_state == RockState.FALLING \
		or (tutorial_mode and _rock_state == RockState.WARNING)) \
		and _is_in_spotlight(_rock_root.global_position)
	if _rock_shadow:
		if _rock_state == RockState.WARNING:
			_rock_shadow.visible = true
			_rock_shadow.scale = Vector3.ONE * 0.25
		elif _rock_state == RockState.FALLING:
			_rock_shadow.visible = true
			var total := maxf(0.01, _fall_start_y - _landing_y)
			var t := clampf((_fall_start_y - _rock_root.position.y) / total,
				0.0, 1.0)
			_rock_shadow.scale = Vector3.ONE * lerpf(0.25, 1.0, t)
		else:
			_rock_shadow.visible = false

func _start_falling_rock() -> void:
	if _rock_state != RockState.IDLE or _rock_root == null:
		return
	_rock_state = RockState.WARNING
	show_top_warning(true)
	beep()
	_fall_start_y = _rock_root.position.y

	var delay := final_warning_time(rock_fall_delay)
	var fall_time := maxf(0.1, rock_fall_time)
	# Warning-to-impact is delay + fall_time (~2.8 s by default). The warning
	# wait is exported separately so the fall itself can stay slow and legible.
	var pre_fall := maxf(0.05, delay)
	_clear_pebbles()
	_warning_elapsed = 0.0
	_pebbles_spawned = 0
	_fall_warning_elapsed = 0.0
	_fall_warning_total = maxf(0.01, pre_fall + fall_time)
	for i in rock_pebble_count:
		# Denser toward impact: sqrt spacing puts more pebbles later in the wait.
		var u := (float(i) + 0.5) / maxf(1.0, float(rock_pebble_count))
		_pebble_spawn_times.append(pre_fall * sqrt(u))
	await get_tree().create_timer(pre_fall).timeout
	if _rock_state != RockState.WARNING:
		return

	_rock_state = RockState.FALLING
	var step := _step_node(step_number)
	if step == null:
		_rock_state = RockState.IDLE
		show_top_warning(false)
		return
	_landing_y = _step_top(step) + rock_size * 0.5
	if _rock_body:
		_rock_body.rotation = _rock_tumble_base
		_rock_tumble_tween = create_tween()
		_rock_tumble_tween.tween_property(_rock_body, "rotation",
			_rock_tumble_base + Vector3(deg_to_rad(42.0), deg_to_rad(58.0),
				deg_to_rad(-31.0)), fall_time) \
			.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_rock_fall_tween = create_tween()
	_rock_fall_tween.tween_property(_rock_root, "position:y", _landing_y, fall_time) \
		.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN)
	if not is_zero_approx(rock_fall_from_ahead):
		_rock_fall_tween.parallel().tween_property(_rock_root, "position:z",
			step.position.z, fall_time)
	await _rock_fall_tween.finished

	if _rock_state != RockState.FALLING:
		return
	_rock_root.visible = false
	if _rock_shadow:
		_rock_shadow.visible = false
	show_top_warning(false)
	if _hits_target_at_impact():
		apply_hit(rock_knockback, rock_stamina_loss)
	elif _hits_stride_at_impact():
		apply_hit_at_step(step_number, rock_knockback, rock_stamina_loss)
	_rock_state = RockState.SPENT

func _hits_target_at_impact() -> bool:
	return _main_step() == step_number and player_on_path()

func _hits_stride_at_impact() -> bool:
	return is_striding_over(step_number) and player_on_path()

func danger_point() -> Vector3:
	if _rock_root == null or _rock_state == RockState.SPENT:
		return Vector3.INF
	return _rock_root.global_position

func time_to_impact() -> float:
	if _rock_state == RockState.WARNING or _rock_state == RockState.FALLING:
		return maxf(0.0, _fall_warning_total - _fall_warning_elapsed)
	return INF

func _reset_rock() -> void:
	if _rock_fall_tween and _rock_fall_tween.is_valid():
		_rock_fall_tween.kill()
	_rock_fall_tween = null
	if _rock_tumble_tween and _rock_tumble_tween.is_valid():
		_rock_tumble_tween.kill()
	_rock_tumble_tween = null
	_clear_pebbles()
	_rock_state = RockState.IDLE
	if _rock_root:
		_rock_root.position = _rock_base_position
		_rock_root.visible = false
	if _rock_body:
		_rock_body.rotation = _rock_tumble_base
	if _rock_shadow:
		_rock_shadow.visible = false
	show_top_warning(false)

func _reset_obstacle() -> void:
	if _rock_fall_tween and _rock_fall_tween.is_valid():
		_rock_fall_tween.kill()
	_rock_fall_tween = null
	if _rock_tumble_tween and _rock_tumble_tween.is_valid():
		_rock_tumble_tween.kill()
	_rock_tumble_tween = null
	_clear_pebbles()
	_rock_state = RockState.IDLE
	if _rock_root:
		_rock_root.position = _rock_base_position
		_rock_root.visible = false
	if _rock_body:
		_rock_body.rotation = _rock_tumble_base
	if _rock_shadow:
		_rock_shadow.visible = false

func _clear_pebbles() -> void:
	for tween in _pebble_tweens:
		if tween and tween.is_valid():
			tween.kill()
	_pebble_tweens.clear()
	for pebble in _pebbles:
		if is_instance_valid(pebble):
			pebble.queue_free()
	_pebbles.clear()
	_pebble_spawn_times.clear()
	_pebbles_spawned = 0
	_warning_elapsed = 0.0

func _spawn_pebble() -> void:
	var step := _step_node(step_number)
	if step == null or _pebble_material == null:
		return
	var step_top := _step_top(step)
	var size := rock_pebble_size * _pebble_rng.randf_range(0.8, 1.25)
	var mesh := BoxMesh.new()
	mesh.size = Vector3.ONE * size
	var pebble := MeshInstance3D.new()
	pebble.mesh = mesh
	pebble.material_override = _pebble_material
	pebble.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(pebble)
	var pebble_half := path_extent(Stairs.STEP_WIDTH) * 0.3
	var x := path_center() + _pebble_rng.randf_range(-pebble_half, pebble_half)
	var z := step.position.z + _pebble_rng.randf_range(
		-Stairs.STEP_DEPTH * 0.3, Stairs.STEP_DEPTH * 0.3)
	var spawn_y := step_top + _pebble_rng.randf_range(3.6, 5.0)
	pebble.position = Vector3(x, spawn_y, z)
	pebble.rotation = Vector3(
		_pebble_rng.randf_range(0.0, TAU),
		_pebble_rng.randf_range(0.0, TAU),
		_pebble_rng.randf_range(0.0, TAU))
	_pebbles.append(pebble)

	var land_y := step_top + size * 0.5
	var fall_time := _pebble_rng.randf_range(0.38, 0.55)
	var bounce := size * _pebble_rng.randf_range(1.6, 3.0)
	var scatter_x := _pebble_rng.randf_range(-0.12, 0.12)
	var scatter_z := _pebble_rng.randf_range(-0.12, 0.12)
	var tween := create_tween()
	_pebble_tweens.append(tween)
	tween.tween_property(pebble, "position:y", land_y, fall_time) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tween.tween_property(pebble, "position:y", land_y + bounce, 0.06) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tween.parallel().tween_property(pebble, "position:x", x + scatter_x, 0.22)
	tween.parallel().tween_property(pebble, "position:z", z + scatter_z, 0.22)
	tween.tween_property(pebble, "position:y", land_y, 0.1) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tween.tween_property(pebble, "rotation",
		pebble.rotation + Vector3(1.2, 1.8, 0.9), 0.25)
	tween.tween_interval(0.25)
	tween.tween_property(pebble, "scale", Vector3.ONE * 0.01, 0.2)
	tween.tween_callback(pebble.queue_free)

func _irregular_rock_mesh(size: float) -> ArrayMesh:
	var h := size * 0.5
	var corners: Array[Vector3] = [
		Vector3(-h, -h, -h), Vector3(h, -h, -h),
		Vector3(h, h, -h), Vector3(-h, h, -h),
		Vector3(-h, -h, h), Vector3(h, -h, h),
		Vector3(h, h, h), Vector3(-h, h, h),
	]
	var jitter := size * 0.06
	for i in corners.size():
		corners[i] += Vector3(
			sin(float(i) * 12.9898) * jitter,
			cos(float(i) * 4.1414) * jitter,
			sin(float(i) * 7.233 + 1.3) * jitter)
	var faces := [
		[4, 5, 6, 7], [1, 0, 3, 2], [5, 1, 2, 6],
		[0, 4, 7, 3], [7, 6, 2, 3], [0, 1, 5, 4],
	]
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for face in faces:
		var a: Vector3 = corners[face[0]]
		var b: Vector3 = corners[face[1]]
		var c: Vector3 = corners[face[2]]
		var d: Vector3 = corners[face[3]]
		var normal := (b - a).cross(c - a).normalized()
		st.set_normal(normal)
		st.add_vertex(a)
		st.add_vertex(b)
		st.add_vertex(c)
		st.set_normal(normal)
		st.add_vertex(a)
		st.add_vertex(c)
		st.add_vertex(d)
	return st.commit()

func _soft_shadow_texture() -> GradientTexture2D:
	var gradient := Gradient.new()
	gradient.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0)])
	gradient.offsets = PackedFloat32Array([0.0, 1.0])
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.width = 64
	texture.height = 64
	texture.fill = GradientTexture2D.FILL_RADIAL
	texture.fill_from = Vector2(0.5, 0.5)
	texture.fill_to = Vector2(1.0, 0.5)
	return texture

func _stone_material(color: Color) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.95
	return material

func hit_name() -> String:
	return "ROCK"

## Falling rocks come down from above the player.
func hit_source() -> Vector3:
	return player_head() + Vector3(0.0, 2.0, -0.3)
