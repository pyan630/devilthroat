extends Node3D
## Shrine checkpoint at step 50.
##
## Builds a wide landing + left platform + shrine cube + small warm light.
## On arrival it locks input, refills stamina, pauses and fades darkness to 0,
## turns the camera left, and offers two random items. The player picks with
## the normal left/right step buttons. After a confirmation the camera returns
## and darkness/control resume.

const Stairs := preload("res://stairs.gd")

@export_group("Shrine")
@export var shrine_step := 50
@export var landing_width := 6.0
@export var darkness_fade_time := 1.0
@export var camera_turn_time := 0.8
@export var confirmation_time := 1.4

@export_group("References")
@export var main_path: NodePath
@export var stairs_path: NodePath
@export var player_path: NodePath
@export var camera_bob_path: NodePath
@export var head_path: NodePath
@export var stamina_path: NodePath
@export var darkness_path: NodePath
@export var upgrades_path: NodePath
@export var shrine_ui_path: NodePath

var _main: Node
var _stairs: Node3D
var _player: Node3D
var _camera_bob: Node3D
var _head: Node3D
var _stamina: Node
var _darkness: Node
var _upgrades: Node
var _ui: Control
var _choices_root: Control
var _confirmation: Label
var _left_name: Label
var _left_desc: Label
var _right_name: Label
var _right_desc: Label

var _shrine_cube: MeshInstance3D
var _active := false
var _used := false
var _chosen := false
var _choices: Array[ItemData] = []
var _turn_tween: Tween

func _ready() -> void:
	_main = get_node_or_null(main_path)
	_stairs = get_node_or_null(stairs_path) as Node3D
	_player = get_node_or_null(player_path) as Node3D
	_camera_bob = get_node_or_null(camera_bob_path) as Node3D
	_head = get_node_or_null(head_path) as Node3D
	_stamina = get_node_or_null(stamina_path)
	_darkness = get_node_or_null(darkness_path)
	_upgrades = get_node_or_null(upgrades_path)
	_ui = get_node_or_null(shrine_ui_path) as Control

	if _ui:
		_choices_root = _ui.get_node_or_null("Panel/Choices") as Control
		_confirmation = _ui.get_node_or_null("Panel/Confirmation") as Label
		if _choices_root:
			_left_name = _choices_root.get_node_or_null("LeftName") as Label
			_left_desc = _choices_root.get_node_or_null("LeftDesc") as Label
			_right_name = _choices_root.get_node_or_null("RightName") as Label
			_right_desc = _choices_root.get_node_or_null("RightDesc") as Label
		_ui.visible = false

	_build_shrine()

func is_active() -> bool:
	return _active

## Called by main.gd after a step lands.
func on_step_reached(step_count: int) -> void:
	if step_count == shrine_step and not _used and not _active:
		_begin()

## Restart support.
func reset_shrine() -> void:
	if _turn_tween and _turn_tween.is_valid():
		_turn_tween.kill()
	_turn_tween = null
	_active = false
	_used = false
	_chosen = false
	_choices.clear()
	if _ui:
		_ui.visible = false
	if _camera_bob:
		_camera_bob.rotation.y = 0.0
		_camera_bob.rotation.x = 0.0

# --- Flow -----------------------------------------------------------------

func _begin() -> void:
	if _player == null or _camera_bob == null or _upgrades == null:
		return

	_active = true
	_used = true
	_chosen = false

	# Let main settle step-bob/sag transforms before pitching the camera.
	_main.call("prepare_for_shrine")
	_stamina.call("reset_stamina")
	_darkness.call("fade_to_zero", darkness_fade_time)

	_choices.assign(_upgrades.call("draw_choices", 2))
	_update_choice_text()
	if _ui:
		_ui.visible = true
	if _choices_root:
		_choices_root.visible = true
	if _confirmation:
		_confirmation.visible = false

	_turn_to_shrine()

## Left/right step input while the shrine is active.
func choose(side: int) -> void:
	if not _active or _chosen:
		return
	if side < 0 or side >= _choices.size():
		return

	_chosen = true
	var item: ItemData = _choices[side]
	_upgrades.call("add_item", item)

	if _choices_root:
		_choices_root.visible = false
	if _confirmation:
		_confirmation.visible = true
		_confirmation.text = "GOT: %s\n%s" % [item.display_name, item.description]

	_turn_back()

	await get_tree().create_timer(confirmation_time).timeout

	# Control and the chase resume; the shrine is a one-time safe point.
	if _ui:
		_ui.visible = false
	_active = false
	if _upgrades:
		_upgrades.call("recharge_shrine")
	if _stamina:
		_stamina.call("reset_stamina")
	if _darkness:
		_darkness.call("reset_darkness")

func _update_choice_text() -> void:
	if _left_name and _choices.size() > 0:
		_left_name.text = _choices[0].display_name
		_left_desc.text = _choices[0].description
	if _right_name and _choices.size() > 1:
		_right_name.text = _choices[1].display_name
		_right_desc.text = _choices[1].description

# --- Camera turn ----------------------------------------------------------

func _turn_to_shrine() -> void:
	if _shrine_cube == null:
		return

	var to := _shrine_cube.global_position - _camera_bob.global_position
	var horizontal := Vector2(to.x, to.z).length()
	var world_yaw := atan2(-to.x, -to.z)
	var world_pitch := atan2(to.y, maxf(0.001, horizontal))
	var bob_yaw := wrapf(world_yaw - _player.rotation.y, -PI, PI)
	var bob_pitch := world_pitch - _head.rotation.x

	if _turn_tween and _turn_tween.is_valid():
		_turn_tween.kill()
	_turn_tween = create_tween()
	_turn_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_turn_tween.tween_property(_camera_bob, "rotation:y", bob_yaw, camera_turn_time)
	_turn_tween.parallel().tween_property(_camera_bob, "rotation:x", bob_pitch, camera_turn_time)

func _turn_back() -> void:
	if _camera_bob == null:
		return
	if _turn_tween and _turn_tween.is_valid():
		_turn_tween.kill()
	_turn_tween = create_tween()
	_turn_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_turn_tween.tween_property(_camera_bob, "rotation:y", 0.0, camera_turn_time)
	_turn_tween.parallel().tween_property(_camera_bob, "rotation:x", 0.0, camera_turn_time)

# --- Placeholder shrine visuals ------------------------------------------

func _build_shrine() -> void:
	if _stairs == null or shrine_step < 1 or shrine_step > _stairs.get_child_count():
		return
	var step := _stairs.get_child(shrine_step - 1) as MeshInstance3D
	if step == null:
		return
	var box := step.mesh as BoxMesh
	var top := step.global_position.y + box.size.y * 0.5
	var center_z := step.global_position.z

	var landing_material := StandardMaterial3D.new()
	landing_material.albedo_color = Color(0.26, 0.24, 0.22)
	landing_material.roughness = 0.95

	var landing_mesh := BoxMesh.new()
	landing_mesh.size = Vector3(landing_width, 0.08, 1.1)
	landing_mesh.material = landing_material
	var landing := MeshInstance3D.new()
	landing.mesh = landing_mesh
	landing.position = Vector3(0.0, top - 0.05, center_z)
	add_child(landing)

	var platform_mesh := BoxMesh.new()
	platform_mesh.size = Vector3(1.5, 0.25, 1.5)
	platform_mesh.material = landing_material
	var platform := MeshInstance3D.new()
	platform.mesh = platform_mesh
	platform.position = Vector3(-2.6, top + 0.125, center_z)
	add_child(platform)

	var shrine_material := StandardMaterial3D.new()
	shrine_material.albedo_color = Color(0.35, 0.23, 0.12)
	shrine_material.emission_enabled = true
	shrine_material.emission = Color(0.8, 0.35, 0.1)
	shrine_material.emission_energy_multiplier = 0.8
	shrine_material.roughness = 0.7

	var cube_mesh := BoxMesh.new()
	cube_mesh.size = Vector3(0.6, 0.6, 0.6)
	cube_mesh.material = shrine_material
	_shrine_cube = MeshInstance3D.new()
	_shrine_cube.mesh = cube_mesh
	_shrine_cube.position = Vector3(-2.6, top + 0.55, center_z)
	add_child(_shrine_cube)

	var shrine_light := OmniLight3D.new()
	shrine_light.position = Vector3(-2.6, top + 1.2, center_z + 0.15)
	shrine_light.light_color = Color(1.0, 0.66, 0.4)
	shrine_light.light_energy = 2.2
	shrine_light.omni_range = 4.0
	shrine_light.shadow_enabled = false
	add_child(shrine_light)
