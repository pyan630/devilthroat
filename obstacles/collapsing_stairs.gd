class_name CollapsingStairs
extends "res://obstacles/obstacle.gd"
## Collapsing stairs. Once the player reaches the trigger step, a low rumble
## warns, then a collapse front climbs the stairs behind the player. The front
## is faster than normal stepping, so big strides are needed to stay ahead.

enum CollapseState { IDLE, RUMBLING, COLLAPSING, SPENT }

@export_group("Collapsing stairs")
@export var rumble_time := 1.5
@export var collapse_speed_steps_per_sec := 5.0
@export var collapse_length_steps := 15
@export var head_start_offset := 2
@export var fall_back_steps := 10
@export var stamina_loss := 20.0

var _state := CollapseState.IDLE
var _front := 0.0
var _collapse_end := 0.0
var _hidden_steps: Array[int] = []

func _build() -> void:
	if _step_node(step_number) == null:
		return
	# Low rumble comes from the base beep player; set by the scene defaults.
	var marker_mesh := BoxMesh.new()
	marker_mesh.size = Vector3(path_extent(Stairs.STEP_WIDTH), 0.12, 0.4)
	var marker := add_silhouette(marker_mesh, Color(0.40, 0.12, 0.08))
	marker.position = Vector3(
		path_center(), _step_top(_step_node(step_number)) + 0.03,
		_step_node(step_number).position.z)

func _on_step_reached(step_count: int) -> void:
	if _state == CollapseState.IDLE and step_count >= step_number \
			and player_on_path():
		_start_collapse()

func _start_collapse() -> void:
	_state = CollapseState.RUMBLING
	if _upgrades:
		_upgrades.on_collapsing_stairs_triggered()
	beep()
	await get_tree().create_timer(
		maxf(minimum_warning_time, rumble_time)).timeout
	if _state != CollapseState.RUMBLING:
		return
	_state = CollapseState.COLLAPSING
	_front = float(step_number - head_start_offset)
	_collapse_end = _front + collapse_length_steps

func _process_obstacle(delta: float) -> void:
	if _state != CollapseState.COLLAPSING:
		return
	_front += collapse_speed_steps_per_sec * delta
	_hide_steps_through(int(floor(_front)))

	# The front catches the player if it reaches their current step.
	if _main_step() <= int(floor(_front)) and player_on_path():
		_state = CollapseState.SPENT
		apply_hit(fall_back_steps, stamina_loss)
		_restore_steps()
		return

	if _front >= _collapse_end:
		_state = CollapseState.SPENT
		_restore_steps()

func _hide_steps_through(last_step: int) -> void:
	var first := step_number - head_start_offset
	for step in range(first, last_step + 1):
		if step < 1 or step > Stairs.STEP_COUNT:
			continue
		if path_side >= 0:
			if _fork == null or not _fork.get_path_surface_visible(step, path_side):
				continue
			_fork.set_path_surface_visible(step, path_side, false)
			_hidden_steps.append(step)
			continue
		if _stairs == null or _stairs.is_step_hidden(step):
			continue
		_stairs.hide_step(step)
		_hidden_steps.append(step)

func get_reserved_range() -> Vector2i:
	var start := step_number - head_start_offset
	return Vector2i(start, start + collapse_length_steps)

func _reset_obstacle() -> void:
	_state = CollapseState.IDLE
	_front = 0.0
	_collapse_end = 0.0
	_restore_steps()

func _exit_tree() -> void:
	_restore_steps()

## The collapse front advances behind the player, so it has to keep running even
## once the player is further than the obstacle processing range ahead.
func _requires_processing() -> bool:
	return _state != CollapseState.IDLE

func _restore_steps() -> void:
	for step in _hidden_steps:
		if path_side >= 0:
			if _fork and is_instance_valid(_fork) \
					and is_path_generation_current():
				_fork.set_path_surface_visible(step, path_side, true)
		elif _stairs and is_instance_valid(_stairs):
			_stairs.show_step(step)
	_hidden_steps.clear()

func hit_name() -> String:
	return "COLLAPSE"

## The stairs fall away under the player: no edge arc.
func hit_source() -> Vector3:
	return Vector3.INF
