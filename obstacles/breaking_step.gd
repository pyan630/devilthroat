extends "res://obstacles/obstacle.gd"
## Breaking stair. Stand on it and it flashes, drops after a delay, then
## restores. A big stride over the step is allowed (the player never stands on
## it), matching the design.

enum BreakState { IDLE, FLASHING, SPENT }

@export_group("Breaking step")
@export var break_drop_delay := 1.2
@export var break_knockback := 5
@export var break_stamina_loss := 30.0
@export var break_restore_delay := 0.6

var _break_node: MeshInstance3D
var _break_orig_position := Vector3.ZERO
var _break_flash: MeshInstance3D
var _break_flash_material: StandardMaterial3D
var _break_state := BreakState.IDLE
var _break_flash_tween: Tween
var _break_drop_tween: Tween

func _build() -> void:
	_break_node = _step_node(step_number)
	if _break_node == null:
		return
	_break_orig_position = _break_node.position

	var box := BoxMesh.new()
	box.size = Vector3(Stairs.STEP_WIDTH + 0.05, 0.02, Stairs.STEP_DEPTH + 0.05)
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
	_break_flash.global_position = Vector3(
		0.0, _step_top(_break_node) + 0.035, _break_node.global_position.z)

	var silhouette_mesh := BoxMesh.new()
	silhouette_mesh.size = Vector3(
		Stairs.STEP_WIDTH + 0.04, Stairs.STEP_HEIGHT + 0.01, 0.01)
	var silhouette := add_silhouette(silhouette_mesh, Color(0.5, 0.04, 0.03))
	silhouette.position = Vector3(
		0.0,
		_step_top(_break_node) - Stairs.STEP_HEIGHT * 0.5,
		_break_node.global_position.z + Stairs.STEP_DEPTH * 0.5 + 0.025)

func _process_obstacle(_delta: float) -> void:
	_detail_visible = _break_flash != null and _break_flash.visible
	if _break_flash == null or _break_state != BreakState.FLASHING:
		return
	# The flash is only visible while the player is on or next to the step.
	_break_flash.visible = absi(_main_step() - step_number) <= 1
	_detail_visible = _break_flash.visible

func _on_step_reached(step_count: int) -> void:
	if step_count == step_number and _break_state == BreakState.IDLE:
		_start_breaking_step()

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

func _stop_break_flash() -> void:
	if _break_flash_tween and _break_flash_tween.is_valid():
		_break_flash_tween.kill()
	_break_flash_tween = null
	if _break_flash:
		_break_flash.visible = false
	_detail_visible = false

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

func _reset_obstacle() -> void:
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
