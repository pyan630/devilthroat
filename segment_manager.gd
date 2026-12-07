class_name SegmentManager
extends Node3D
## Splits the straight 1000-step biome into streamed segments joined by landings.
##
## Phase 1 keeps every segment upright. Each segment has one transform root for
## its landing geometry, so later phases can rotate that root without touching
## the global-step systems inside the segment.

const Stairs := preload("res://stairs.gd")

@export_group("Segments")
@export var segment_target_steps := 85
@export var segment_min_steps := 70
@export var segment_max_steps := 100
## The final segment may need a little extra room to stop before the last fork.
@export var segment_final_max_steps := 110
## How close to the end of the current segment the next one is loaded.
@export var load_ahead_steps := 20
## Clearing at the start and end of every segment/landing.
@export var segment_start_clear_steps := 5
@export var segment_end_clear_steps := 3
## Generic clearance used by shrine/remain checks.
@export var landing_clearance := 3
## Probe-only switch: keep every segment/content node loaded so whole-plan
## validation can inspect the run. Normal play keeps only current/prev/next.
@export var stream_all_content_for_debug := false

@export_group("Landing geometry")
@export var landing_width := 4.2
@export var landing_depth_steps := 2.0
@export var arch_height := 3.2
@export var landing_color := Color(0.10, 0.09, 0.08)

@export_group("References")
@export_node_path("Node") var refs_path: NodePath
@export_node_path("Node") var stairs_path: NodePath
@export_node_path("Node") var spawner_path: NodePath
@export_node_path("Node") var section_path: NodePath
@export_node_path("Node") var fork_path: NodePath
@export_node_path("Node") var shrine_path: NodePath
@export_node_path("Node") var remains_path: NodePath

var _refs: GameRefs
var _stairs: Stairs
var _spawner: ObstacleSpawner
var _section: SectionOne
var _fork: ForkManager
var _shrine: Shrine
var _remains: RemainsManager

var _segments: Array[Dictionary] = []
var _roots: Array[Node3D] = []
var _loaded: Dictionary = {}
var _loaded_indices: Array[int] = []
var _current_index := -1
var _built := false
var _planning_all_roots := false
var _hidden_landing_steps: Array[int] = []
var _moved_obstacles: Array[String] = []

func _ready() -> void:
	_refs = get_node_or_null(refs_path) as GameRefs
	_stairs = get_node_or_null(stairs_path) as Stairs
	_spawner = get_node_or_null(spawner_path) as ObstacleSpawner
	_section = get_node_or_null(section_path) as SectionOne
	_fork = get_node_or_null(fork_path) as ForkManager
	_shrine = get_node_or_null(shrine_path) as Shrine
	_remains = get_node_or_null(remains_path) as RemainsManager
	if _refs and _refs.events:
		_refs.events.obstacles_planned.connect(_on_obstacles_planned)
		_refs.events.step_taken.connect(_on_step_taken)
		_refs.events.restarted.connect(_on_restarted)

func _process(_delta: float) -> void:
	if not _built:
		return
	_update_loaded()
	var spotlight := _refs.spotlight if _refs else null
	for index in _loaded_indices:
		var root := _roots[index]
		if root == null or not root.is_inside_tree():
			continue
		root.visible = Lighting.is_in_spotlight(spotlight,
			root.global_position + Vector3(0.0, arch_height * 0.5, -0.2))

func _on_obstacles_planned(_seed_value: int, from_step: int) -> void:
	var first := int(_spawner.first_step) if _spawner else 55
	if from_step <= first:
		_build_segments()
	elif _built and _spawner:
		# Checkpoint reroll: keep the segment layout, replace obstacle content.
		for index in _loaded_indices:
			_unload_segment_content(index)
		_spawner.capture_plan_entries()
		_spawner.release_all_spawned()
		if _remains:
			_remains.detach_all_sites()
		for index in _loaded_indices:
			_load_segment_content(index)
		_end_obstacle_planning()

## Checkpoint replanning builds the full obstacle set before the new plan is
## captured, so all step nodes must exist temporarily even in unloaded roots.
func begin_obstacle_planning() -> void:
	if not _built:
		return
	_planning_all_roots = true
	for root in _roots:
		if root and not root.is_inside_tree():
			add_child(root)

func _end_obstacle_planning() -> void:
	if not _planning_all_roots:
		return
	_planning_all_roots = false
	for index in _segments.size():
		var root := _roots[index]
		if root == null:
			continue
		if _loaded.has(index):
			if not root.is_inside_tree():
				add_child(root)
		elif root.is_inside_tree():
			remove_child(root)

func _on_step_taken(_step: int) -> void:
	if _built:
		_update_loaded()

func _on_restarted(_from_checkpoint: bool, _checkpoint_step: int) -> void:
	if _built:
		_update_loaded()

# --- Build ---------------------------------------------------------------

## Called by the spawner before a full reseed so old landings cannot constrain
## the fresh obstacle plan.
func clear_for_run() -> void:
	_clear_roots()
	_segments.clear()
	_roots.clear()
	_loaded.clear()
	_loaded_indices.clear()
	_current_index = -1
	_built = false
	_moved_obstacles.clear()
	if _stairs:
		_stairs.set_loaded_step_range(1, Stairs.STEP_COUNT)

func _build_segments() -> void:
	_clear_roots()
	_segments.clear()
	_roots.clear()
	_loaded.clear()
	_loaded_indices.clear()
	_moved_obstacles.clear()
	_built = false
	var desired_count := _segment_count()
	if desired_count < 1:
		return
	var boundaries := _solve_boundaries(desired_count)
	if boundaries.is_empty():
		return
	var count := boundaries.size() - 1

	for i in count:
		var seg_start := boundaries[i]
		var seg_end := boundaries[i + 1] - 1
		var landing := seg_start if i > 0 else 0
		_segments.append({
			"index": i,
			"start": seg_start,
			"end": seg_end,
			"landing": landing,
		})
	_relocate_obstacles_for_landings()
	if _spawner:
		_spawner.capture_plan_entries()
		_spawner.release_all_spawned()
	for i in count:
		var seg_start := int(_segments[i]["start"])
		var landing := int(_segments[i]["landing"])
		var root := _build_segment_root(i, seg_start, landing)
		_roots.append(root)
	if _stairs:
		_stairs.adopt_segment_steps(_roots, _segments)
	if _remains:
		_remains.detach_all_sites()
	_built = true
	_update_loaded(true)

func _segment_count() -> int:
	var min_count := ceili(float(Stairs.STEP_COUNT) \
		/ float(maxi(1, segment_max_steps)))
	var max_count := floori(float(Stairs.STEP_COUNT) \
		/ float(maxi(1, segment_min_steps)))
	var desired := roundi(float(Stairs.STEP_COUNT) \
		/ float(maxi(1, segment_target_steps)))
	return clampi(desired, maxi(1, min_count), maxi(1, max_count))

## Find a complete chain of clear landings. A simple depth-first search over the
## few hundred clear steps is fast and avoids backing into a long fork range.
func _solve_boundaries(desired_count: int) -> Array[int]:
	var clear_steps: Array[int] = []
	for step in range(2, Stairs.STEP_COUNT + 1):
		if _is_landing_clear(step):
			clear_steps.append(step)
	var min_count := ceili(float(Stairs.STEP_COUNT) \
		/ float(maxi(1, segment_max_steps)))
	var max_count := floori(float(Stairs.STEP_COUNT) \
		/ float(maxi(1, segment_min_steps)))
	var candidates: Array[int] = [desired_count]
	for delta in range(1, maxi(desired_count - min_count, max_count - desired_count) + 1):
		if desired_count - delta >= min_count:
			candidates.append(desired_count - delta)
		if desired_count + delta <= max_count:
			candidates.append(desired_count + delta)
	for count in candidates:
		var solution: Array[int] = [1]
		var failed: Dictionary = {}
		if _search_boundaries(1, 0, count, clear_steps, solution, failed):
			solution.append(Stairs.STEP_COUNT + 1)
			return solution
	return []

func _search_boundaries(start: int, placed: int, count: int,
		clear_steps: Array[int], solution: Array[int],
		failed: Dictionary) -> bool:
	var key := "%d:%d:%d" % [count, placed, start]
	if failed.has(key):
		return false
	if placed == count - 1:
		var final_length := Stairs.STEP_COUNT + 1 - start
		var ok := final_length >= segment_min_steps \
			and final_length <= segment_final_max_steps
		if not ok:
			failed[key] = true
		return ok
	var min_next := start + segment_min_steps
	var max_next := mini(start + segment_max_steps,
		Stairs.STEP_COUNT + 1 - (count - placed - 1) * segment_min_steps)
	for step in clear_steps:
		if step < min_next:
			continue
		if step > max_next:
			break
		solution.append(step)
		if _search_boundaries(step, placed + 1, count, clear_steps,
				solution, failed):
			return true
		solution.pop_back()
	failed[key] = true
	return false

func _is_landing_clear(step: int) -> bool:
	if step < 2 or step > Stairs.STEP_COUNT:
		return false
	var clearance := maxi(0, landing_clearance)
	for shrine_step in _shrine.get_shrine_steps() if _shrine else []:
		if absi(step - int(shrine_step)) <= clearance:
			return false
	if _fork and _fork.is_enabled():
		for fork in _fork.get_forks():
			if step >= int(fork["start"]) - clearance \
					and step <= int(fork["end"]) + clearance:
				return false
	if _remains:
		for site in _remains.get_sites():
			if absi(step - int(site["step"])) <= clearance:
				return false
	# Multi-step/registered obstacles and path-confined obstacles cannot be
	# moved safely. Simple global obstacles are relocated after boundaries.
	for obstacle in _all_obstacles():
		if not is_instance_valid(obstacle) or not _is_hard_obstacle(obstacle):
			continue
		var reserved: Vector2i = obstacle.get_reserved_range()
		if reserved.y >= step - segment_end_clear_steps \
				and reserved.x <= step + segment_start_clear_steps:
			return false
	return true

func _is_hard_obstacle(obstacle: Obstacle) -> bool:
	if _section and _section.get_fixed_obstacles().has(obstacle):
		return true
	if obstacle.path_side >= 0:
		return true
	var name := str(obstacle.scene_file_path).get_file().get_basename()
	return name in ["gap", "wet_step", "collapsing_stairs",
		"small_sliding_rock"]

func _relocate_obstacles_for_landings() -> void:
	_moved_obstacles.clear()
	if _spawner == null:
		return
	for landing in get_landing_steps():
		for obstacle in _spawner.get_spawned().duplicate():
			if not is_instance_valid(obstacle) or _is_hard_obstacle(obstacle):
				continue
			var reserved: Vector2i = obstacle.get_reserved_range()
			if reserved.y < int(landing) - segment_end_clear_steps \
					or reserved.x > int(landing) + segment_start_clear_steps:
				continue
			var old_step: int = obstacle.step_number
			var new_step := _find_relocation_step(obstacle, int(landing))
			if new_step <= 0:
				continue
			_spawner.relocate_obstacle(obstacle, new_step)
			_moved_obstacles.append("%s:%d->%d" % [
				str(obstacle.scene_file_path).get_file().get_basename(),
				old_step, new_step])

func _find_relocation_step(obstacle: Obstacle, landing: int) -> int:
	var old_step: int = obstacle.step_number
	for radius in range(1, 121):
		for candidate in [landing - landing_clearance - radius,
				landing + landing_clearance + radius,
				old_step - radius, old_step + radius]:
			if candidate < 2 or candidate > Stairs.STEP_COUNT:
				continue
			if _is_step_free_for_obstacle(candidate, obstacle):
				return candidate
	return -1

func _is_step_free_for_obstacle(step: int, ignore: Obstacle) -> bool:
	var old_range: Vector2i = ignore.get_reserved_range()
	var delta := step - ignore.step_number
	var candidate_range := old_range + Vector2i(delta, delta)
	if is_range_near_landing(candidate_range):
		return false
	if is_step_near_landing(step):
		return false
	if _shrine:
		for shrine_step in _shrine.get_shrine_steps():
			if absi(step - int(shrine_step)) <= landing_clearance:
				return false
	if _fork and _fork.is_enabled():
		for fork in _fork.get_forks():
			if step >= int(fork["start"]) - landing_clearance \
					and step <= int(fork["end"]) + landing_clearance:
				return false
	if _remains:
		for site in _remains.get_sites():
			if absi(step - int(site["step"])) <= landing_clearance:
				return false
	for obstacle in _all_obstacles():
		if obstacle == ignore or not is_instance_valid(obstacle):
			continue
		var reserved: Vector2i = obstacle.get_reserved_range()
		if candidate_range.x <= reserved.y + 1 \
				and candidate_range.y >= reserved.x - 1:
			return false
	return true

func _all_obstacles() -> Array[Obstacle]:
	var result: Array[Obstacle] = []
	if _spawner:
		result.append_array(_spawner.get_spawned())
	if _section:
		result.append_array(_section.get_fixed_obstacles())
	return result

func _build_segment_root(index: int, start_step: int,
		landing_step: int) -> Node3D:
	var root := Node3D.new()
	root.name = "Segment%02d" % index
	root.position = Vector3(0.0,
		(float(start_step) - 1.0) * Stairs.STEP_HEIGHT,
		-(float(start_step) - 1.0) * Stairs.STEP_DEPTH)
	root.visible = false
	if landing_step > 0:
		_build_landing(root)
		if _stairs:
			_stairs.hide_step(landing_step)
			_hidden_landing_steps.append(landing_step)
	return root

func _build_landing(root: Node3D) -> void:
	var material := StandardMaterial3D.new()
	material.albedo_color = landing_color
	material.roughness = 0.96

	var platform_mesh := BoxMesh.new()
	platform_mesh.size = Vector3(
		landing_width, 0.12, Stairs.STEP_DEPTH * maxf(2.0, landing_depth_steps))
	platform_mesh.material = material
	var platform := MeshInstance3D.new()
	platform.name = "LandingPlatform"
	platform.mesh = platform_mesh
	platform.position = Vector3(0.0, 0.24, -0.2)
	root.add_child(platform)

	for side in [-1.0, 1.0]:
		var post_mesh := BoxMesh.new()
		post_mesh.size = Vector3(0.34, arch_height, 0.42)
		post_mesh.material = material
		var post := MeshInstance3D.new()
		post.mesh = post_mesh
		post.position = Vector3(
			side * (Stairs.STEP_WIDTH * 0.5 + 0.55),
			arch_height * 0.5, -0.2)
		root.add_child(post)

	var beam_mesh := BoxMesh.new()
	beam_mesh.size = Vector3(landing_width, 0.36, 0.52)
	beam_mesh.material = material
	var beam := MeshInstance3D.new()
	beam.mesh = beam_mesh
	beam.position = Vector3(0.0, arch_height, -0.2)
	root.add_child(beam)

	var roof_mesh := BoxMesh.new()
	roof_mesh.size = Vector3(landing_width + 0.3, 0.26, 1.1)
	roof_mesh.material = material
	var roof := MeshInstance3D.new()
	roof.mesh = roof_mesh
	roof.position = Vector3(0.0, arch_height + 0.22, -0.2)
	root.add_child(roof)

func _clear_roots() -> void:
	if _stairs:
		for step in _hidden_landing_steps:
			_stairs.show_step(step)
		_hidden_landing_steps.clear()
		_stairs.reclaim_segment_steps()
	if _section:
		_section.clear_fixed_obstacles()
	if _shrine:
		_shrine.detach_all_sites()
	for root in _roots:
		if root == null:
			continue
		# Register the prebuilt root with the tree so its rendering resources
		# are released cleanly when the queued deletion runs.
		if not root.is_inside_tree():
			add_child(root)
		root.queue_free()
	_roots.clear()
	_loaded.clear()
	_loaded_indices.clear()

# --- Streaming -----------------------------------------------------------

func _update_loaded(force := false) -> void:
	if not _built or _segments.is_empty():
		return
	var step := _stairs.get_player_step()
	var current := _segment_index_for_step(step)
	var desired: Array[int] = []
	if stream_all_content_for_debug:
		for i in _segments.size():
			desired.append(i)
	elif current >= 0:
		if current > 0:
			desired.append(current - 1)
		desired.append(current)
		var seg: Dictionary = _segments[current]
		if current + 1 < _segments.size() \
				and step >= int(seg["end"]) - load_ahead_steps:
			desired.append(current + 1)
	elif not _segments.is_empty():
		desired.append(0)
	_current_index = current if current >= 0 else 0
	desired.sort()
	var changed := force or str(desired) != str(_loaded_indices)
	if changed:
		for index in _loaded_indices:
			if desired.has(index):
				continue
			_unload_segment_content(index)
			var old_root := _roots[index]
			if old_root and old_root.is_inside_tree():
				remove_child(old_root)
		var previous := _loaded.duplicate()
		_loaded_indices = desired
		_loaded.clear()
		for index in desired:
			_loaded[index] = true
			var root := _roots[index]
			if root and not root.is_inside_tree():
				add_child(root)
			if not previous.has(index):
				_load_segment_content(index)
		var from_step := int(_segments[desired[0]]["start"])
		var to_step := int(_segments[desired[desired.size() - 1]]["end"])
		_stairs.set_loaded_step_range(from_step, to_step)
	if changed:
		_stairs.refresh_window()

func _load_segment_content(index: int) -> void:
	if index < 0 or index >= _segments.size() or _spawner == null:
		return
	var root := _roots[index]
	if root == null or not root.is_inside_tree():
		return
	var start := int(_segments[index]["start"])
	var end := int(_segments[index]["end"])
	if index == 0 and _section:
		_section.rebuild_fixed_obstacles()
		_section.set_segment_loaded(true)
		for obstacle in _section.get_fixed_obstacles():
			if is_instance_valid(obstacle) and obstacle.get_parent() != root:
				obstacle.reparent(root, true)
	for entry in _spawner.get_plan_entries():
		var step := int(entry["step"])
		if step < start or step > end:
			continue
		var obstacle := _spawner.instantiate_plan_entry(entry, self)
		if obstacle:
			obstacle.reparent(root, true)
	_spawner.rebuild_loaded_fork_counts()
	if _shrine:
		_shrine.attach_sites_in_range(start, end, root)
	if _remains:
		_remains.attach_sites_in_range(start, end, root)

func _unload_segment_content(index: int) -> void:
	if index < 0 or index >= _segments.size() or _spawner == null:
		return
	var start := int(_segments[index]["start"])
	var end := int(_segments[index]["end"])
	_spawner.release_spawned_in_range(start, end)
	if index == 0 and _section:
		_section.set_segment_loaded(false)
		_section.clear_fixed_obstacles()
	if _shrine:
		_shrine.detach_sites_in_range(start, end)
	if _remains:
		_remains.detach_sites_in_range(start, end)

func _segment_index_for_step(step: int) -> int:
	if _segments.is_empty():
		return -1
	if step < 1:
		return 0
	for i in _segments.size():
		if step >= int(_segments[i]["start"]) and step <= int(_segments[i]["end"]):
			return i
	return _segments.size() - 1

# --- Gameplay rules ------------------------------------------------------

## Knockback floor: the landing at the start of the player's current segment.
func get_knockback_floor(step: int) -> int:
	if step < 1:
		return 0
	var index := _segment_index_for_step(step)
	if index < 0:
		return 0
	return int(_segments[index]["start"])

func is_step_near_landing(step: int, clearance := -1) -> bool:
	var before := clearance if clearance >= 0 else segment_end_clear_steps
	var after := clearance if clearance >= 0 else segment_start_clear_steps
	for segment in _segments:
		var landing := int(segment["landing"])
		if landing > 0 and step >= landing - before \
				and step <= landing + after:
			return true
	return false

func is_range_near_landing(reserved: Vector2i, clearance := -1) -> bool:
	var before := clearance if clearance >= 0 else segment_end_clear_steps
	var after := clearance if clearance >= 0 else segment_start_clear_steps
	for segment in _segments:
		var landing := int(segment["landing"])
		if landing > 0 and reserved.y >= landing - before \
				and reserved.x <= landing + after:
			return true
	return false

# --- Probe API -----------------------------------------------------------

func get_segments() -> Array[Dictionary]:
	return _segments

func get_segment_count() -> int:
	return _segments.size()

func get_landing_steps() -> Array[int]:
	var result: Array[int] = []
	for segment in _segments:
		if int(segment["landing"]) > 0:
			result.append(int(segment["landing"]))
	return result

func get_loaded_segment_indices() -> Array[int]:
	return _loaded_indices

func get_loaded_step_range() -> Vector2i:
	return _stairs.get_loaded_step_range()

func is_segment_loaded(index: int) -> bool:
	return _loaded.has(index)

func get_segment_root(index: int) -> Node3D:
	if index < 0 or index >= _roots.size():
		return null
	return _roots[index]

func get_current_segment_index() -> int:
	return _current_index

func get_moved_obstacles() -> Array[String]:
	return _moved_obstacles
