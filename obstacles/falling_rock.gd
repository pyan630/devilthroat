extends "res://obstacles/obstacle.gd"
## Hanging rock. Entering the trigger range arms it; after the delay it falls
## onto the target step. It hits a player standing there, or a big stride
## crossing the target step at impact.

enum RockState { IDLE, WARNING, FALLING, SPENT }

@export_group("Falling rock")
@export var rock_trigger_range := 3
@export var rock_fall_delay := 1.5
@export var rock_knockback := 5
@export var rock_stamina_loss := 30.0
## Start high above the spotlight and only enter the light while dropping.
@export var rock_hang_height := 14.0
@export var rock_fall_time := 0.5

var _rock_root: Node3D
var _rock_base_position := Vector3.ZERO
var _rock_state := RockState.IDLE
var _rock_fall_tween: Tween

func _build() -> void:
	var step := _step_node(step_number)
	if step == null:
		return

	_rock_root = Node3D.new()
	_rock_root.name = "HangingRock"
	add_child(_rock_root)
	_rock_root.global_position = Vector3(
		0.0, _step_top(step) + rock_hang_height, step.global_position.z)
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
	_rock_root.visible = false

func _process_obstacle(_delta: float) -> void:
	if _rock_root == null:
		return

	var step_count := _main_step()
	var caught := _is_caught()

	if _rock_state == RockState.IDLE and not caught:
		var first_step := step_number - rock_trigger_range
		if step_count >= first_step and step_count <= step_number:
			_start_falling_rock()
	elif _rock_state == RockState.SPENT:
		var first := step_number - rock_trigger_range
		if step_count < first or step_count > step_number:
			_reset_rock()

	# Deliberately no silhouette/detail until the rock drops into the spotlight.
	_rock_root.visible = _rock_state == RockState.FALLING \
		and _is_in_spotlight(_rock_root.global_position)

func _start_falling_rock() -> void:
	if _rock_state != RockState.IDLE or _rock_root == null:
		return
	_rock_state = RockState.WARNING
	show_top_warning(true)
	beep()

	var delay := rock_fall_delay + warning_bonus()
	var fall_time := maxf(0.1, rock_fall_time)
	# Preserve the old impact time (delay + 0.3 s); the extra fall duration is
	# taken out of the warning wait so the rock still lands on schedule.
	var pre_fall := maxf(0.05, delay - (fall_time - 0.3))
	await get_tree().create_timer(pre_fall).timeout
	if _rock_state != RockState.WARNING:
		return

	_rock_state = RockState.FALLING
	var step := _step_node(step_number)
	if step == null:
		_rock_state = RockState.IDLE
		show_top_warning(false)
		return
	var landing_y := _step_top(step) + 0.38
	_rock_fall_tween = create_tween()
	_rock_fall_tween.tween_property(_rock_root, "position:y", landing_y, fall_time) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	await _rock_fall_tween.finished

	if _rock_state != RockState.FALLING:
		return
	_rock_root.visible = false
	show_top_warning(false)
	if _main_step() == step_number:
		apply_hit(rock_knockback, rock_stamina_loss)
	elif is_striding_over(step_number):
		apply_hit_at_step(step_number, rock_knockback, rock_stamina_loss)
	_rock_state = RockState.SPENT

func _reset_rock() -> void:
	if _rock_fall_tween and _rock_fall_tween.is_valid():
		_rock_fall_tween.kill()
	_rock_fall_tween = null
	_rock_state = RockState.IDLE
	if _rock_root:
		_rock_root.position = _rock_base_position
		_rock_root.visible = false
	show_top_warning(false)

func _reset_obstacle() -> void:
	if _rock_fall_tween and _rock_fall_tween.is_valid():
		_rock_fall_tween.kill()
	_rock_fall_tween = null
	_rock_state = RockState.IDLE
	if _rock_root:
		_rock_root.position = _rock_base_position
		_rock_root.visible = false

func _stone_material(color: Color) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.95
	return material
