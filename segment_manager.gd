class_name SegmentManager
extends Node3D
## Streams the biome as normal segments with permanent branching splits.
##
## The run plan is a fixed height plan: segment boundaries, landings, three split
## landings, shrines and remains all have fixed step heights. At a split landing
## the route continues through either a LEFT or a RIGHT archway. Both branches
## are ordinary stair segments; the choice only rotates/offsets the geometry of
## the following segments. Only the chosen route is real. Before choosing, each
## archway shows a few visual-only angled steps as a preview.
##
## The global Stairs step array always means "the stairs of the current route":
## steps past the first unchosen split are hidden, and a choice reveals the
## steps up to the next split.

const Stairs := preload("res://stairs.gd")

enum SplitSide { LEFT, RIGHT }

@export_group("Segments")
@export var segment_target_steps := 85
@export var segment_min_steps := 70
@export var segment_max_steps := 100
@export var segment_final_max_steps := 110
@export var load_ahead_steps := 20
@export var segment_start_clear_steps := 5
@export var segment_end_clear_steps := 3
@export var landing_clearance := 3
@export var stream_all_content_for_debug := false

@export_group("Turns")
@export var turn_landing_every := 2
@export var turn_angle_degrees := 35.0
@export var max_same_direction_degrees := 90.0
@export var turn_duration := 0.6

@export_group("Landing geometry")
@export var landing_width := 4.2
@export var landing_depth_steps := 2.0
@export var arch_height := 3.2
@export var landing_color := Color(0.10, 0.09, 0.08)
@export var arch_color := Color(0.10, 0.09, 0.08)
@export var arch_lit_color := Color(0.54, 0.40, 0.24)
@export var arch_lit_emission := Color(1.0, 0.62, 0.28)
@export var arch_lit_energy := 0.9

@export_group("Splits")
## Permanent branching splits per run.
@export_range(0, 6, 1) var split_count := 3
## Minimum distance between two split landings, in steps.
@export var split_min_spacing := 150
## Each branch leaves the landing at this angle.
@export_range(10.0, 45.0, 0.5) var split_angle_degrees := 35.0
## Nominal outer reference for each arch. The two inner columns move toward
## each other by `split_middle_gap`; the arch center is derived from both posts.
@export var split_arch_offset_x := 2.0
## Clear gap between the two central archway columns. Smaller than before, so
## both side passages/archway entrances become wider.
@export var split_middle_gap := 0.24
## Extra clearance beyond one full stair width inside each archway.
@export var split_passage_margin := 0.2
@export var split_post_width := 0.34
@export var split_landing_width := 7.2
@export var split_landing_depth_steps := 3.2
## Visual-only steps shown through each archway before the choice.
@export_range(1, 8, 1) var split_preview_steps := 3
## Each branch is a normal segment; short branches are allowed only when the
## normal plan cannot fit three 150-step split landings.
@export var split_min_branch_steps := 30
## The first split landing never comes before this height.
@export var split_min_step := 205
## Shrines, the save shrine and remains stay this far from a split landing.
@export var split_content_clearance := 10
## Keep split landings this far from obstacles and forks.
@export var split_clearance := 5

@export_group("References")
@export_node_path("Node") var refs_path: NodePath
@export_node_path("Node") var stairs_path: NodePath
@export_node_path("Node") var spawner_path: NodePath
@export_node_path("Node") var section_path: NodePath
@export_node_path("Node") var fork_path: NodePath
@export_node_path("Node") var shrine_path: NodePath
@export_node_path("Node") var remains_path: NodePath
@export_node_path("Node") var lanes_path: NodePath
@export_node_path("Node") var hud_path: NodePath

var _refs: GameRefs
var _stairs: Stairs
var _spawner: Node
var _section: SectionOne
var _fork: ForkManager
var _shrine: Shrine
var _remains: Node
var _lanes: Lanes
var _hud: HudFeedback

var _world: Node3D
var _segments: Array[Dictionary] = []
var _segment_by_id: Dictionary = {}
var _route: Array[String] = []
var _current_segment_id := ""
var _roots: Array[Node3D] = []
var _segment_angles: Array[float] = []
var _segment_origins: Array[Vector3] = []
var _turn_deltas: Array[float] = []
var _world_segment := -1
var _turn_tween: Tween
var _turning := false
var _run_seed := 0
var _turn_start_angle := 0.0
var _turn_target_angle := 0.0
var _turn_pivot_local := Vector3.ZERO
var _turn_pivot_world := Vector3.ZERO
var _turn_target_transform := Transform3D()
var _loaded: Dictionary = {}
var _loaded_indices: Array[int] = []
var _current_index := -1
var _built := false
var _planning_all_roots := false
var _hidden_landing_steps: Array[int] = []
var _moved_obstacles: Array[String] = []
var _planned_deltas: Array[float] = []

# --- Permanent split state ------------------------------------------------
## One dictionary per split: landing, choice, segment ids, materials, previews.
var _split_landings: Array[Dictionary] = []
var _split_by_landing: Dictionary = {}
var _pending_split := -1
var _pending_side := 0
var _split_hidden_steps: Dictionary = {}

func _ready() -> void:
	if OS.get_environment("SPLIT_DISABLED") == "1":
		split_count = 0
	_world = Node3D.new()
	_world.name = "World"
	add_child(_world)
	call_deferred("_reparent_floor_into_world")
	_refs = get_node_or_null(refs_path) as GameRefs
	_stairs = get_node_or_null(stairs_path) as Stairs
	_spawner = get_node_or_null(spawner_path)
	_section = get_node_or_null(section_path) as SectionOne
	_fork = get_node_or_null(fork_path) as ForkManager
	_shrine = get_node_or_null(shrine_path) as Shrine
	_remains = get_node_or_null(remains_path)
	_lanes = get_node_or_null(lanes_path) as Lanes
	_hud = get_node_or_null(hud_path) as HudFeedback
	if _refs and _refs.events:
		_refs.events.obstacles_planned.connect(_on_obstacles_planned)
		_refs.events.step_taken.connect(_on_step_taken)
		_refs.events.restarted.connect(_on_restarted)

func _reparent_floor_into_world() -> void:
	var floor_node := get_parent().get_node_or_null("Floor") as Node3D
	if floor_node and floor_node.get_parent() != _world:
		floor_node.reparent(_world, true)

func _process(_delta: float) -> void:
	if not _built:
		return
	_update_pending_split()
	_update_split_arch_brightness()
	_update_loaded()
	_sync_world_for_step(_stairs.get_player_step(), false)

func _on_obstacles_planned(seed_value: int, from_step: int) -> void:
	_run_seed = seed_value
	var first := int(_spawner.first_step) if _spawner else 110
	if from_step <= first:
		_build_segments()
		return
	if not _built or _spawner == null:
		return
	var checkpoint := from_step - 1
	# Checkpoint reroll: keep the route up to the checkpoint and regenerate the
	# future splits/obstacles. Segments before the checkpoint keep their choices.
	_reset_splits_after(checkpoint)
	for i in _split_landings.size():
		if int(_split_landings[i]["landing"]) > checkpoint:
			_rebuild_split_previews(i)
	for index in _loaded_indices:
		_unload_segment_content(index)
	_remove_obstacles_near_splits()
	if _spawner and _spawner.has_method("enforce_wind_boulder_clearance"):
		_spawner.call("enforce_wind_boulder_clearance")
	_spawner.capture_plan_entries()
	if _spawner.has_method("assign_plan_segments"):
		_spawner.assign_plan_segments(_segments)
	_spawner.release_all_spawned()
	if _remains:
		_remains.detach_all_sites()
		if _remains.has_method("revalidate_after_checkpoint"):
			_remains.revalidate_after_checkpoint()
	_generate_geometry_all()
	_apply_roots_geometry()
	_refresh_split_step_visibility()
	_rebuild_route()
	_world_segment = -1
	_update_loaded(true)
	_sync_world_for_step(_stairs.get_player_step(), false)
	_end_obstacle_planning()

## Checkpoint replanning builds the full obstacle set before the new plan is
## captured, so all step nodes must exist temporarily even in unloaded roots.
func begin_obstacle_planning() -> void:
	if not _built:
		return
	_planning_all_roots = true
	for root in _roots:
		if root and not root.is_inside_tree():
			_world.add_child(root)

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
				_world.add_child(root)
		elif root.is_inside_tree():
			_world.remove_child(root)

func _on_step_taken(step: int) -> void:
	if not _built:
		return
	var split_index := _split_at_landing(step)
	if split_index >= 0:
		if int(_split_landings[split_index]["choice"]) < 0:
			_pending_split = split_index
			_pending_side = _current_split_choice()
	else:
		var first := _first_uncommitted_split()
		if first >= 0 and step > int(_split_landings[first]["landing"]):
			_ensure_route_for_step(step)
	_update_loaded()
	_sync_world_for_step(step, true)

func _on_restarted(_from_checkpoint: bool, checkpoint_step: int) -> void:
	if not _built:
		return
	if _turn_tween and _turn_tween.is_valid():
		_turn_tween.kill()
	_turning = false
	_reset_splits_after(checkpoint_step)
	for i in _split_landings.size():
		if int(_split_landings[i]["landing"]) > checkpoint_step:
			_rebuild_split_previews(i)
	_generate_geometry_all()
	_apply_roots_geometry()
	_refresh_split_step_visibility()
	_rebuild_route()
	_pending_split = -1
	_world_segment = -1
	var step := _stairs.get_player_step()
	_ensure_route_for_step(step)
	_update_loaded()
	_sync_world_for_step(step, false)

# --- Split plan and probes ------------------------------------------------

func _split_plan_landing(index: int) -> int:
	if index < 0 or index >= _split_landings.size():
		return 0
	return int(_split_landings[index]["landing"])

func _first_uncommitted_split() -> int:
	for i in _split_landings.size():
		if int(_split_landings[i]["choice"]) < 0:
			return i
	return -1

func _split_at_landing(step: int) -> int:
	return int(_split_by_landing.get(step, -1))

func is_split_enabled() -> bool:
	return split_count > 0

func has_split() -> bool:
	return not _split_landings.is_empty()

func has_split_plan() -> bool:
	return not _split_landings.is_empty()

func get_split_count() -> int:
	return _split_landings.size()

func get_split_landing_steps() -> Array[int]:
	var result: Array[int] = []
	for split in _split_landings:
		result.append(int(split["landing"]))
	result.sort()
	return result

func get_split_landing_step() -> int:
	return _split_plan_landing(0)

func get_split_angle_degrees() -> float:
	return split_angle_degrees if Features.turns else 0.0

func get_split_plan() -> Dictionary:
	return {
		"count": _split_landings.size(),
		"landings": get_split_landing_steps(),
		"min_spacing": split_min_spacing,
		"min_step": split_min_step,
		"content_clearance": split_content_clearance,
		"angle_degrees": get_split_angle_degrees(),
	}

func get_split_choice(index: int = -1) -> int:
	if index < 0:
		index = 0
	if index < 0 or index >= _split_landings.size():
		return -1
	return int(_split_landings[index]["choice"])

func get_split_choices() -> Array[int]:
	var result: Array[int] = []
	for split in _split_landings:
		result.append(int(split["choice"]))
	return result

func is_split_committed(index: int = -1) -> bool:
	if index < 0:
		for split in _split_landings:
			if int(split["choice"]) < 0:
				return false
		return not _split_landings.is_empty()
	return get_split_choice(index) >= 0

func is_split_pending() -> bool:
	return _pending_split >= 0 \
		and int(_split_landings[_pending_split]["choice"]) < 0

func get_pending_split_index() -> int:
	return _pending_split

func get_pending_split_side() -> int:
	return _pending_side

func get_split_landing_segment_index(index: int) -> int:
	if index < 0 or index >= _split_landings.size():
		return -1
	return int(_split_landings[index]["split_segment"])

func get_split_after_segment_index(index: int) -> int:
	if index < 0 or index >= _split_landings.size():
		return -1
	return int(_split_landings[index]["after_segment"])

func get_split_preview_root(index: int, side: int) -> Node3D:
	if index < 0 or index >= _split_landings.size():
		return null
	var roots: Array = _split_landings[index].get("preview_roots", [])
	side = clampi(side, 0, 1)
	if side >= roots.size():
		return null
	return roots[side] as Node3D

func get_split_preview_count() -> int:
	var count := 0
	for split in _split_landings:
		for root in split.get("preview_roots", []):
			if root is Node3D and is_instance_valid(root):
				count += 1
	return count

func get_split_arch_energy(index: int, side: int) -> float:
	if index < 0 or index >= _split_landings.size():
		return 0.0
	var materials: Array = _split_landings[index].get("arch_materials", [])
	side = clampi(side, 0, 1)
	if side >= materials.size():
		return 0.0
	var material = materials[side]
	if material is StandardMaterial3D:
		return (material as StandardMaterial3D).emission_energy_multiplier
	return 0.0

func _split_arch_outer_x() -> float:
	return split_arch_offset_x + Stairs.STEP_WIDTH * 0.5 + 0.18

func _split_arch_inner_x() -> float:
	return split_middle_gap * 0.5 + split_post_width * 0.5

func _split_arch_center_x(side: int) -> float:
	var side_sign := -1.0 if clampi(side, 0, 1) == SplitSide.LEFT else 1.0
	return side_sign * (_split_arch_outer_x() + _split_arch_inner_x()) * 0.5

## Geometry queried by probes and used to keep previews/branches aligned with
## the widened archway opening.
func get_split_arch_geometry(index: int, side: int) -> Dictionary:
	var side_sign := -1.0 if clampi(side, 0, 1) == SplitSide.LEFT else 1.0
	var outer := _split_arch_outer_x()
	var inner := _split_arch_inner_x()
	var center := (outer + inner) * 0.5
	var opening := (outer - split_post_width * 0.5) \
		- (inner + split_post_width * 0.5)
	return {
		"outer_x": side_sign * outer,
		"inner_x": side_sign * inner,
		"center_x": side_sign * center,
		"opening": opening,
		"middle_gap": split_middle_gap,
		"passage_margin": split_passage_margin,
	}

## Planned world target of the segment just after a split's archway.
func get_split_world_target(index: int, side: int) -> Transform3D:
	if index < 0 or index >= _split_landings.size():
		return Transform3D()
	var split: Dictionary = _split_landings[index]
	var split_index := int(split["split_segment"])
	var after_index := int(split["after_segment"])
	if split_index < 0 or split_index >= _segments.size():
		return Transform3D()
	if after_index < 0 or after_index >= _segments.size():
		return Transform3D()
	var side_sign := -1.0 if clampi(side, 0, 1) == SplitSide.LEFT else 1.0
	var landing_angle := _segment_angles[split_index]
	var landing_origin := _segment_origins[split_index]
	var branch_origin := landing_origin + Basis(Vector3.UP, landing_angle) \
		* Vector3(_split_arch_center_x(side), Stairs.STEP_HEIGHT,
			-Stairs.STEP_DEPTH)
	var branch_angle := landing_angle - side_sign * deg_to_rad(get_split_angle_degrees())
	var segment: Dictionary = _segments[after_index]
	var p := Vector3(0.0,
		(float(segment["start"]) - 1.0) * Stairs.STEP_HEIGHT,
		-(float(segment["start"]) - 1.0) * Stairs.STEP_DEPTH)
	var basis := Basis(Vector3.UP, -branch_angle)
	return Transform3D(basis, p - basis * branch_origin)

func get_split_branch_angle_degrees(index: int, side: int) -> float:
	if index < 0 or index >= _split_landings.size():
		return 0.0
	var split_index := int(_split_landings[index]["split_segment"])
	var side_sign := -1.0 if clampi(side, 0, 1) == SplitSide.LEFT else 1.0
	return rad_to_deg(_segment_angles[split_index] \
		- side_sign * deg_to_rad(get_split_angle_degrees()))

func get_split_step_local(index: int, side: int, step: int) -> Vector3:
	if index < 0 or index >= _split_landings.size():
		return Vector3.ZERO
	var landing := int(_split_landings[index]["landing"])
	var after := int(_split_landings[index]["after_segment"])
	if after < 0 or after >= _segments.size():
		return Vector3.ZERO
	return _path_step_local(step, int(_segments[after]["start"]))

func get_split_step_world(index: int, side: int, step: int) -> Vector3:
	if index < 0 or index >= _split_landings.size():
		return Vector3.ZERO
	var split: Dictionary = _split_landings[index]
	var split_index := int(split["split_segment"])
	var after_index := int(split["after_segment"])
	if split_index < 0 or after_index < 0:
		return Vector3.ZERO
	var side_sign := -1.0 if clampi(side, 0, 1) == SplitSide.LEFT else 1.0
	var landing_angle := _segment_angles[split_index]
	var landing_origin := _segment_origins[split_index]
	var branch_origin := landing_origin + Basis(Vector3.UP, landing_angle) \
		* Vector3(_split_arch_center_x(side), Stairs.STEP_HEIGHT,
			-Stairs.STEP_DEPTH)
	var branch_angle := landing_angle - side_sign * deg_to_rad(get_split_angle_degrees())
	var start := int(_segments[after_index]["start"])
	return branch_origin + Basis(Vector3.UP, branch_angle) \
		* _path_step_local(step, start)

func split_needs_reset(landing: int) -> bool:
	var index := _split_index_for_landing(landing)
	if index < 0:
		return false
	for i in range(index, _split_landings.size()):
		if int(_split_landings[i]["choice"]) >= 0:
			return true
	return false

func _split_index_for_landing(landing: int) -> int:
	for i in _split_landings.size():
		if int(_split_landings[i]["landing"]) == landing:
			return i
	return -1

# --- Split choice ---------------------------------------------------------

func _current_split_choice() -> int:
	var lane := int(_lanes.get_current_lane()) if _lanes else 1
	var yaw := float(_lanes.get_yaw_degrees()) if _lanes else 0.0
	return _choice_from_lane_look(lane, yaw)

func _choice_from_lane_look(lane: int, yaw_deg: float) -> int:
	if lane <= 0:
		return SplitSide.LEFT
	if lane >= 2:
		return SplitSide.RIGHT
	var deadzone := float(_lanes.lane_look_deadzone_deg) if _lanes else 15.0
	if yaw_deg > deadzone:
		return SplitSide.LEFT
	if yaw_deg < -deadzone:
		return SplitSide.RIGHT
	return SplitSide.LEFT

func _update_pending_split() -> void:
	if _split_landings.is_empty():
		_pending_split = -1
		return
	var step := _stairs.get_player_step()
	var index := _split_at_landing(step)
	if index >= 0 and int(_split_landings[index]["choice"]) < 0:
		_pending_split = index
		_pending_side = _current_split_choice()
	else:
		_pending_split = -1

func _update_split_arch_brightness() -> void:
	for i in _split_landings.size():
		var materials: Array = _split_landings[i].get("arch_materials", [])
		for side in 2:
			if side >= materials.size():
				continue
			var material = materials[side]
			if not (material is StandardMaterial3D):
				continue
			var lit := i == _pending_split \
				and int(_split_landings[i]["choice"]) < 0 \
				and side == _pending_side
			var mat := material as StandardMaterial3D
			mat.albedo_color = arch_lit_color if lit else arch_color
			mat.emission_energy_multiplier = arch_lit_energy if lit else 0.0

## Resolve a step through a split archway. Called by Stepping before movement.
func resolve_split_step(from_step: int, to_step: int, current_lane: int,
		yaw_deg: float) -> Dictionary:
	if _split_landings.is_empty():
		return {}
	for i in _split_landings.size():
		var landing := int(_split_landings[i]["landing"])
		if from_step <= landing and to_step > landing \
				and int(_split_landings[i]["choice"]) < 0:
			var side := _choice_from_lane_look(current_lane, yaw_deg)
			_commit_split(i, side)
			return {"side": side, "lane": int(current_lane), "split": i}
	return {}

func _commit_split(index: int, side: int) -> void:
	if index < 0 or index >= _split_landings.size():
		return
	if int(_split_landings[index]["choice"]) >= 0:
		return
	# Committing an earlier split invalidates later choices; normal play never
	# has them, but debug resetting can.
	for i in range(index + 1, _split_landings.size()):
		_split_landings[i]["choice"] = -1
	_split_choice_store(index, clampi(side, 0, 1))
	_free_split_previews(index)
	_generate_geometry_all()
	_apply_roots_geometry()
	_refresh_split_step_visibility()
	_rebuild_route()
	_pending_split = -1
	_world_segment = -1
	_update_loaded(true)
	_sync_world_for_step(_stairs.get_player_step(), false)
	_update_split_arch_brightness()

func _split_choice_store(index: int, side: int) -> void:
	_split_landings[index]["choice"] = side
	var split_index := int(_split_landings[index]["split_segment"])
	if split_index >= 0 and split_index < _segments.size():
		_segments[split_index]["chosen"] = side

func _free_split_previews(index: int) -> void:
	var roots: Array = _split_landings[index].get("preview_roots", [])
	for root in roots:
		if root is Node3D and is_instance_valid(root):
			root.queue_free()
	_split_landings[index]["preview_roots"] = []
	_split_landings[index]["preview_steps"] = []

func _rebuild_split_previews(index: int) -> void:
	if index < 0 or index >= _split_landings.size():
		return
	_free_split_previews(index)
	var split_index := int(_split_landings[index]["split_segment"])
	if split_index < 0 or split_index >= _roots.size():
		return
	var root := _roots[split_index]
	if root == null:
		return
	_build_split_previews(index, root)

func debug_choose_split_side(side: int, index: int = -1) -> void:
	if index < 0:
		index = _first_uncommitted_split()
	if index < 0:
		return
	_commit_split(index, side)

func debug_reset_split_for_landing(landing: int) -> bool:
	var index := _split_index_for_landing(landing)
	if index < 0:
		return false
	var any := false
	for i in range(index, _split_landings.size()):
		if int(_split_landings[i]["choice"]) >= 0:
			any = true
		_split_landings[i]["choice"] = -1
		var split_index := int(_split_landings[i]["split_segment"])
		if split_index >= 0 and split_index < _segments.size():
			_segments[split_index]["chosen"] = -1
	if not any:
		return false
	_generate_geometry_all()
	_apply_roots_geometry()
	for i in range(index, _split_landings.size()):
		_rebuild_split_previews(i)
	_refresh_split_step_visibility()
	_rebuild_route()
	_pending_split = -1
	_world_segment = -1
	_update_loaded(true)
	_sync_world_for_step(_stairs.get_player_step(), false)
	_update_split_arch_brightness()
	return true

func _reset_splits_after(checkpoint_step: int) -> void:
	for i in _split_landings.size():
		if int(_split_landings[i]["landing"]) > checkpoint_step:
			_split_landings[i]["choice"] = -1
			var split_index := int(_split_landings[i]["split_segment"])
			if split_index >= 0 and split_index < _segments.size():
				_segments[split_index]["chosen"] = -1

# --- Build ---------------------------------------------------------------

func clear_for_run() -> void:
	_clear_roots()
	_segments.clear()
	_segment_by_id.clear()
	_roots.clear()
	_loaded.clear()
	_loaded_indices.clear()
	_route.clear()
	_split_landings.clear()
	_split_by_landing.clear()
	_split_hidden_steps.clear()
	_hidden_landing_steps.clear()
	_moved_obstacles.clear()
	_planned_deltas.clear()
	_current_segment_id = ""
	_current_index = -1
	_built = false
	_pending_split = -1
	if _stairs:
		_stairs.set_loaded_step_range(1, Stairs.STEP_COUNT)

func _build_segments() -> void:
	_clear_roots()
	_segments.clear()
	_segment_by_id.clear()
	_roots.clear()
	_loaded.clear()
	_loaded_indices.clear()
	_route.clear()
	_split_landings.clear()
	_split_by_landing.clear()
	_split_hidden_steps.clear()
	_hidden_landing_steps.clear()
	_moved_obstacles.clear()
	_planned_deltas.clear()
	_pending_split = -1
	_world_segment = -1
	_turning = false
	if _world:
		_world.transform = Transform3D()
	_built = false
	var desired_count := _segment_count()
	if desired_count < 1:
		return
	var boundaries := _solve_boundaries(desired_count)
	if boundaries.is_empty():
		return
	_build_normal_entries(boundaries)
	_plan_planned_deltas()
	_choose_splits()
	_convert_splits()
	_finalize_segments()
	# Split landings/boundaries were chosen from the full layout. Now drop the
	# obstacle types whose switches are off before content is placed.
	if _spawner and _spawner.has_method("apply_feature_filter"):
		_spawner.call("apply_feature_filter")
	if _section and _section.has_method("apply_feature_filter"):
		_section.call("apply_feature_filter")
	_relocate_obstacles_for_landings()
	_remove_obstacles_near_splits()
	if _spawner and _spawner.has_method("enforce_wind_boulder_clearance"):
		_spawner.call("enforce_wind_boulder_clearance")
	# Explicit content order: splits are already chosen, now place remains,
	# then push them off the new split landings.
	if _remains and _remains.has_method("plan_for_run"):
		_remains.plan_for_run(_run_seed)
	_revalidate_remains()
	if _spawner:
		_spawner.capture_plan_entries()
		if _spawner.has_method("assign_plan_segments"):
			_spawner.assign_plan_segments(_segments)
		_spawner.release_all_spawned()
	_generate_geometry_all()
	for i in _segments.size():
		_roots.append(_build_segment_root(i))
	_stairs.adopt_segment_steps(_roots, _segments)
	_bind_split_segments()
	_refresh_split_step_visibility()
	_pending_split = -1
	_rebuild_route()
	if _remains:
		_remains.detach_all_sites()
	_built = true
	_update_loaded(true)
	_sync_world_for_step(_stairs.get_player_step(), false)

func _segment_count() -> int:
	var min_count := ceili(float(Stairs.STEP_COUNT) \
		/ float(maxi(1, segment_max_steps)))
	var max_count := floori(float(Stairs.STEP_COUNT) \
		/ float(maxi(1, segment_min_steps)))
	var desired := roundi(float(Stairs.STEP_COUNT) \
		/ float(maxi(1, segment_target_steps)))
	return clampi(desired, maxi(1, min_count), maxi(1, max_count))

func _solve_boundaries(desired_count: int) -> Array[int]:
	for extra in [0, 10, 20, 30, 40, 60]:
		var solution := _solve_boundaries_between(1, Stairs.STEP_COUNT,
			desired_count, segment_final_max_steps + extra,
			segment_min_steps, segment_max_steps + extra)
		if not solution.is_empty():
			return solution
	return []

func _solve_boundaries_between(from_step: int, to_step: int,
		desired_count: int, final_max: int, min_len: int,
		max_len: int) -> Array[int]:
	if to_step < from_step or desired_count <= 0:
		return []
	var clear_steps: Array[int] = []
	for step in range(from_step + 1, to_step + 1):
		if _is_landing_clear(step):
			clear_steps.append(step)
	var min_count := ceili(float(to_step - from_step + 1) \
		/ float(maxi(1, max_len)))
	var max_count := floori(float(to_step - from_step + 1) \
		/ float(maxi(1, min_len)))
	if desired_count < min_count or desired_count > max_count:
		return []
	var candidates: Array[int] = [desired_count]
	var reach := maxi(desired_count - min_count, max_count - desired_count)
	for delta in range(1, reach + 1):
		if desired_count - delta >= min_count:
			candidates.append(desired_count - delta)
		if desired_count + delta <= max_count:
			candidates.append(desired_count + delta)
	for count in candidates:
		var solution: Array[int] = [from_step]
		var failed: Dictionary = {}
		if _search_boundaries(from_step, 0, count, clear_steps, solution,
				failed, to_step, min_len, max_len, final_max):
			solution.append(to_step + 1)
			return solution
	return []

func _search_boundaries(start: int, placed: int, count: int,
		clear_steps: Array[int], solution: Array[int], failed: Dictionary,
		to_step: int, min_len: int, max_len: int,
		final_max: int) -> bool:
	var key := "%d:%d:%d" % [count, placed, start]
	if failed.has(key):
		return false
	if placed == count - 1:
		var final_length := to_step + 1 - start
		var ok := final_length >= min_len and final_length <= final_max
		if not ok:
			failed[key] = true
		return ok
	var min_next := start + min_len
	var max_next := mini(start + max_len,
		to_step + 1 - (count - placed - 1) * min_len)
	for step in clear_steps:
		if step < min_next:
			continue
		if step > max_next:
			break
		solution.append(step)
		if _search_boundaries(step, placed + 1, count, clear_steps,
				solution, failed, to_step, min_len, max_len, final_max):
			return true
		solution.pop_back()
	failed[key] = true
	return false

func _is_landing_clear(step: int) -> bool:
	if step < 2 or step > Stairs.STEP_COUNT:
		return false
	var clearance := maxi(0, landing_clearance)
	# Section 1's fixed obstacles only ever load with segment 0, so the first
	# landing must come after the last of them (they may not be built yet).
	if _section and _section.has_method("get_last_fixed_step") \
			and step <= int(_section.call("get_last_fixed_step")) \
				+ segment_end_clear_steps:
		return false
	for shrine_step in _shrine.get_shrine_steps() if _shrine else []:
		if absi(step - int(shrine_step)) <= clearance:
			return false
	if _fork and _fork.is_enabled():
		for fork in _fork.get_forks():
			if step >= int(fork["start"]) - clearance \
					and step <= int(fork["end"]) + clearance:
				return false
	for obstacle in _all_obstacles():
		if not is_instance_valid(obstacle) or not _is_hard_obstacle(obstacle):
			continue
		var reserved: Vector2i = obstacle.get_reserved_range()
		if reserved.y >= step - segment_end_clear_steps \
				and reserved.x <= step + segment_start_clear_steps:
			return false
	if _remains:
		for target in _remains.remain_target_steps:
			if absi(step - int(target)) <= clearance:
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

func _all_obstacles() -> Array[Obstacle]:
	var result: Array[Obstacle] = []
	if _spawner:
		result.append_array(_spawner.get_spawned())
	if _section:
		result.append_array(_section.get_fixed_obstacles())
	return result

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
		for target in _remains.remain_target_steps:
			if absi(step - int(target)) <= landing_clearance:
				return false
	if _spawner and _spawner.has_method("is_wind_boulder_blocked"):
		var scene_name := str(ignore.scene_file_path).get_file().get_basename()
		if scene_name in ["wind_gust", "swinging_boulder"] \
				and bool(_spawner.call("is_wind_boulder_blocked",
					scene_name, step, -1)):
			return false
	for obstacle in _all_obstacles():
		if obstacle == ignore or not is_instance_valid(obstacle):
			continue
		var reserved: Vector2i = obstacle.get_reserved_range()
		if candidate_range.x <= reserved.y + 1 \
				and candidate_range.y >= reserved.x - 1:
			return false
	return true

func _remove_obstacles_near_splits() -> void:
	if _spawner == null or not _spawner.has_method("remove_obstacles_in_range"):
		return
	for split in _split_landings:
		var landing := int(split["landing"])
		_spawner.remove_obstacles_in_range(landing - split_clearance,
			landing + split_clearance)

func _revalidate_remains() -> void:
	if _remains and _remains.has_method("revalidate_for_splits"):
		var landings: Array[int] = []
		for split in _split_landings:
			landings.append(int(split["landing"]))
		_remains.revalidate_for_splits(landings, split_content_clearance)

func _build_normal_entries(boundaries: Array[int]) -> void:
	for j in range(0, boundaries.size() - 1):
		var start := boundaries[j]
		var end := boundaries[j + 1] - 1
		var landing := start if start > 1 else 0
		_segments.append({
			"id": "seg_%02d" % j,
			"index": j,
			"start": start,
			"end": end,
			"landing": landing,
			"parent_landing": landing,
			"next": [],
			"kind": "normal",
			"split_after": -1,
			"split_index": -1,
			"chosen": -1,
			"split_path": false,
			"split_side": -1,
			"split_stretch": -1,
			"floor": start,
			"landing_width": landing_width,
			"planned_delta": 0.0,
		})

func _plan_planned_deltas() -> void:
	_planned_deltas.clear()
	if not Features.turns:
		for i in _segments.size():
			_segments[i]["planned_delta"] = 0.0
			_planned_deltas.append(0.0)
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = _run_seed ^ 0x51A7C3
	var same_direction := 0.0
	var angle_step := deg_to_rad(turn_angle_degrees)
	for i in _segments.size():
		var delta := 0.0
		if i > 0 and turn_landing_every > 0 \
				and i % turn_landing_every == 0:
			var direction := -1.0 if rng.randi_range(0, 1) == 0 else 1.0
			if same_direction * direction < 0.0:
				same_direction = 0.0
			var proposed := direction * angle_step
			if absf(same_direction + proposed) \
					> deg_to_rad(max_same_direction_degrees):
				proposed = -proposed
				same_direction = 0.0
			delta = proposed
			same_direction += delta
		_segments[i]["planned_delta"] = delta
		_planned_deltas.append(delta)

func _choose_splits() -> void:
	_split_landings.clear()
	_split_by_landing.clear()
	if split_count <= 0 or _fork and _fork.is_enabled():
		return
	var chosen := _pick_split_landings(segment_min_steps)
	if chosen.size() < split_count:
		chosen = _pick_split_landings(split_min_branch_steps)
	if chosen.size() < split_count:
		chosen = _pick_split_landings(1)
	chosen.sort()
	for k in chosen.size():
		var landing: int = chosen[k]
		_split_landings.append({
			"index": k,
			"landing": landing,
			"choice": -1,
			"split_segment": -1,
			"after_segment": -1,
			"arch_materials": [],
			"preview_roots": [],
			"preview_steps": [],
		})
		_split_by_landing[landing] = k

func _pick_split_landings(min_after_steps: int) -> Array[int]:
	var candidates: Array[int] = []
	for i in _segments.size():
		var segment: Dictionary = _segments[i]
		if int(segment["landing"]) <= 1:
			continue
		var length := int(segment["end"]) - int(segment["start"]) + 1
		if length < min_after_steps + 1:
			continue
		var landing := int(segment["landing"])
		if landing < split_min_step:
			continue
		if not _split_landing_allowed(landing):
			continue
		candidates.append(landing)
	if candidates.is_empty():
		return []
	var rng := RandomNumberGenerator.new()
	rng.seed = _run_seed ^ (0x6A11F + min_after_steps * 7919)
	var sorted := candidates.duplicate()
	sorted.sort()
	var combos: Array[Array] = []
	_collect_split_combos(sorted, 0, [], mini(split_count, sorted.size()),
		combos, 64)
	if not combos.is_empty():
		var result: Array[int] = []
		result.assign(combos[rng.randi_range(0, combos.size() - 1)])
		return result
	var chosen: Array[int] = []
	for landing in sorted:
		if chosen.is_empty():
			chosen.append(int(landing))
		elif absi(int(landing) - int(chosen[chosen.size() - 1])) \
				>= split_min_spacing:
			chosen.append(int(landing))
		if chosen.size() >= split_count:
			break
	return chosen

func _collect_split_combos(sorted: Array[int], start: int,
		current: Array[int], target: int, out: Array[Array],
		limit: int) -> void:
	if out.size() >= limit:
		return
	if current.size() == target:
		out.append(current.duplicate())
		return
	for i in range(start, sorted.size()):
		var landing := int(sorted[i])
		if not current.is_empty() and absi(
				landing - int(current[current.size() - 1])) \
				< split_min_spacing:
			continue
		# Not enough remaining candidates to fill the combo.
		if sorted.size() - i < target - current.size():
			break
		current.append(landing)
		_collect_split_combos(sorted, i + 1, current, target, out, limit)
		current.pop_back()
		if out.size() >= limit:
			return

func _split_landing_allowed(landing: int) -> bool:
	for shrine_step in _shrine.get_shrine_steps() if _shrine else []:
		if absi(landing - int(shrine_step)) <= split_content_clearance:
			return false
	if _remains:
		for target in _remains.remain_target_steps:
			if absi(landing - int(target)) <= split_content_clearance:
				return false
	if _fork and _fork.is_enabled():
		for fork in _fork.get_forks():
			if landing >= int(fork["start"]) - split_clearance \
					and landing <= int(fork["end"]) + split_clearance:
				return false
	return true

func _convert_splits() -> void:
	if _split_landings.is_empty():
		return
	var converted: Array[Dictionary] = []
	var normal_counter := 0
	var split_counter := 0
	for segment in _segments:
		var start := int(segment["start"])
		var landing := int(segment["landing"])
		var split_index := int(_split_by_landing.get(start, -1))
		if split_index >= 0 and landing == start:
			var end := int(segment["end"])
			var split_id := "split_%02d" % split_counter
			split_counter += 1
			var split_entry := {
				"id": split_id,
				"index": -1,
				"start": start,
				"end": start,
				"landing": start,
				"parent_landing": start,
				"next": [],
				"kind": "split_landing",
				"split_after": -1,
				"split_index": split_index,
				"chosen": -1,
				"split_path": false,
				"split_side": -1,
				"split_stretch": -1,
				"floor": start,
				"landing_width": split_landing_width,
				"planned_delta": 0.0,
			}
			converted.append(split_entry)
			var after_id := "seg_%02d" % normal_counter
			normal_counter += 1
			var after_entry := {
				"id": after_id,
				"index": -1,
				"start": start + 1,
				"end": end,
				"landing": 0,
				"parent_landing": start,
				"next": [],
				"kind": "normal",
				"split_after": split_index,
				"split_index": -1,
				"chosen": -1,
				"split_path": false,
				"split_side": -1,
				"split_stretch": -1,
				"floor": start,
				"landing_width": landing_width,
				"planned_delta": 0.0,
			}
			converted.append(after_entry)
			_split_landings[split_index]["split_segment"] = converted.size() - 2
			_split_landings[split_index]["after_segment"] = converted.size() - 1
		else:
			var copy: Dictionary = segment.duplicate(true)
			copy["id"] = "seg_%02d" % normal_counter
			normal_counter += 1
			converted.append(copy)
	_segments = converted
	for i in _segments.size():
		_segments[i]["index"] = i

func _finalize_segments() -> void:
	_segment_by_id.clear()
	for i in _segments.size():
		_segment_by_id[str(_segments[i]["id"])] = i
	_set_next_links()

func _set_next_links() -> void:
	for i in _segments.size():
		_segments[i]["next"] = []
		if i + 1 < _segments.size():
			_segments[i]["next"] = [str(_segments[i + 1]["id"])]

func _bind_split_segments() -> void:
	for split in _split_landings:
		var split_index := int(split["split_segment"])
		var after_index := int(split["after_segment"])
		if split_index >= 0 and split_index < _segments.size():
			split["split_segment"] = split_index
		if after_index >= 0 and after_index < _segments.size():
			split["after_segment"] = after_index

func _generate_geometry_all() -> void:
	var count := _segments.size()
	_segment_angles.resize(count)
	_segment_origins.resize(count)
	_turn_deltas.resize(count)
	for i in count:
		_segment_angles[i] = 0.0
		_segment_origins[i] = Vector3.ZERO
		_turn_deltas[i] = 0.0
	for i in count:
		var segment: Dictionary = _segments[i]
		if i == 0:
			_segment_angles[0] = 0.0
			_segment_origins[0] = Vector3.ZERO
			_turn_deltas[0] = 0.0
			continue
		var previous := i - 1
		var previous_angle := _segment_angles[previous]
		var previous_end := _segment_origin_endpoint(previous)
		var kind := str(segment["kind"])
		var delta := 0.0
		var angle := previous_angle
		var origin := previous_end
		if kind == "split_landing":
			angle = previous_angle
			origin = previous_end
			delta = 0.0
		elif int(segment["split_after"]) >= 0:
			var split_index := int(segment["split_after"])
			var split: Dictionary = _split_landings[split_index]
			var split_segment := int(split["split_segment"])
			var landing_angle := _segment_angles[split_segment]
			var landing_origin := _segment_origins[split_segment]
			var choice := int(split["choice"])
			if choice >= 0:
				var side_sign := -1.0 if choice == SplitSide.LEFT else 1.0
				origin = landing_origin + Basis(Vector3.UP, landing_angle) \
					* Vector3(_split_arch_center_x(choice),
						Stairs.STEP_HEIGHT, -Stairs.STEP_DEPTH)
				angle = landing_angle \
					- side_sign * deg_to_rad(get_split_angle_degrees())
			else:
				angle = landing_angle
				origin = previous_end
			delta = 0.0
		else:
			delta = float(segment.get("planned_delta", 0.0))
			angle = previous_angle + delta
			origin = previous_end
		_segment_angles[i] = angle
		_segment_origins[i] = origin
		_turn_deltas[i] = delta

## Probe API: per-segment turn angles, zero when turns are disabled.
func get_segment_turn_angles() -> Array[float]:
	return _segment_angles.duplicate()

func _segment_origin_endpoint(index: int) -> Vector3:
	var length := int(_segments[index]["end"]) - int(_segments[index]["start"]) + 1
	return _segment_origins[index] + Basis(Vector3.UP, _segment_angles[index]) \
		* Vector3(0.0, float(length) * Stairs.STEP_HEIGHT,
			-float(length) * Stairs.STEP_DEPTH)

func _apply_roots_geometry() -> void:
	for i in mini(_roots.size(), _segments.size()):
		var root := _roots[i]
		if root == null or not is_instance_valid(root):
			continue
		root.position = _segment_origins[i]
		root.rotation.y = _segment_angles[i]

# --- Route ---------------------------------------------------------------

func _rebuild_route() -> void:
	_route.clear()
	_current_segment_id = ""
	if _segments.is_empty():
		return
	var id := str(_segments[0]["id"])
	var guard := 0
	while not id.is_empty() and guard < _segments.size() + 8:
		guard += 1
		var index := int(_segment_by_id.get(id, -1))
		if index < 0:
			break
		_route.append(id)
		var segment: Dictionary = _segments[index]
		if str(segment["kind"]) == "split_landing" \
				and int(segment["chosen"]) < 0:
			break
		var nexts: Array = segment["next"]
		if nexts.is_empty():
			break
		id = str(nexts[0])
	if not _route.is_empty():
		_current_segment_id = _route[_route.size() - 1]

func _ensure_route_for_step(step: int) -> void:
	if _segments.is_empty():
		return
	# Commit every split whose landing is below the target height.
	var guard := 0
	while guard < _split_landings.size() + 2:
		guard += 1
		var committed := false
		for i in _split_landings.size():
			var split: Dictionary = _split_landings[i]
			if int(split["choice"]) < 0 \
					and int(split["landing"]) < step:
				_commit_split(i, _current_split_choice())
				committed = true
				break
		if not committed:
			break
	# The route is always the full walkable prefix up to the first unchosen
	# split, not just the segment containing the player.
	_rebuild_route()

func _find_segment_index_by_chain(step: int) -> int:
	if _segments.is_empty():
		return -1
	if step < 1:
		return 0
	var id := str(_segments[0]["id"])
	var guard := 0
	while not id.is_empty() and guard < _segments.size() + 8:
		guard += 1
		var index := int(_segment_by_id.get(id, -1))
		if index < 0:
			return -1
		var segment: Dictionary = _segments[index]
		if step >= int(segment["start"]) and step <= int(segment["end"]):
			return index
		if step < int(segment["start"]):
			return -1
		if str(segment["kind"]) == "split_landing" \
				and int(segment["chosen"]) < 0:
			return -1
		var nexts: Array = segment["next"]
		if nexts.size() != 1:
			return -1
		id = str(nexts[0])
	return -1

func _segment_index_for_step(step: int) -> int:
	if _segments.is_empty():
		return -1
	if step < 1:
		return 0
	for id in _route:
		var index := int(_segment_by_id.get(id, -1))
		if index < 0:
			continue
		var segment: Dictionary = _segments[index]
		if step >= int(segment["start"]) and step <= int(segment["end"]):
			return index
	return _find_segment_index_by_chain(step)

func _route_position_for_step(step: int) -> int:
	var current := _segment_index_for_step(step)
	if current < 0:
		return -1
	for i in _route.size():
		if int(_segment_by_id.get(_route[i], -1)) == current:
			return i
	return -1

func _route_index(position: int) -> int:
	if position < 0 or position >= _route.size():
		return -1
	return int(_segment_by_id.get(_route[position], -1))

func get_current_route() -> Array[String]:
	return _route

func get_current_segment_id() -> String:
	return _current_segment_id

func get_segment_by_id(segment_id: String) -> Dictionary:
	var index := int(_segment_by_id.get(segment_id, -1))
	if index < 0 or index >= _segments.size():
		return {}
	return _segments[index]

func get_step_segment_id(step: int) -> String:
	var index := _segment_index_for_step(step)
	if index < 0 or index >= _segments.size():
		return ""
	return str(_segments[index]["id"])

func resolve_step(segment_id: String, step: int) -> Dictionary:
	var segment := get_segment_by_id(segment_id)
	if segment.is_empty():
		return {}
	if step < int(segment["start"]) or step > int(segment["end"]):
		return {}
	return {
		"segment": segment,
		"step": step,
		"node": _stairs.get_step_node(step) if _stairs else null,
	}

func get_step_node(segment_id: String, step: int) -> MeshInstance3D:
	var resolved := resolve_step(segment_id, step)
	return resolved.get("node") as MeshInstance3D

func get_step_position(segment_id: String, step: int) -> Vector3:
	var node := get_step_node(segment_id, step)
	return node.position if node else Vector3.ZERO

func is_segment_shared(segment_id: String) -> bool:
	var segment := get_segment_by_id(segment_id)
	return not segment.is_empty() \
		and str(segment.get("kind", "normal")) == "normal"

func get_route_ranges() -> Array[Vector2i]:
	var result: Array[Vector2i] = []
	for id in _route:
		var segment := get_segment_by_id(id)
		if not segment.is_empty():
			result.append(Vector2i(int(segment["start"]), int(segment["end"])))
	return result

# --- World sync -----------------------------------------------------------

func _world_target_for(index: int) -> Transform3D:
	var segment: Dictionary = _segments[index]
	var p := Vector3(0.0,
		(float(segment["start"]) - 1.0) * Stairs.STEP_HEIGHT,
		-(float(segment["start"]) - 1.0) * Stairs.STEP_DEPTH)
	var basis := Basis(Vector3.UP, -_segment_angles[index])
	return Transform3D(basis, p - basis * _segment_origins[index])

func _sync_world_for_step(step: int, animate: bool) -> void:
	var index := _segment_index_for_step(step)
	if index < 0 or _turning or index == _world_segment:
		return
	var target := _world_target_for(index)
	if animate and absf(_turn_deltas[index]) > 0.0001 \
			and step >= int(_segments[index]["start"]) \
			and step <= int(_segments[index]["start"]) + 1:
		_begin_turn(target, index)
	else:
		_set_world_transform(target)
		_world_segment = index

func _begin_turn(target: Transform3D, index: int) -> void:
	if _turn_tween and _turn_tween.is_valid():
		_turn_tween.kill()
	var start := _world.transform
	var segment: Dictionary = _segments[index]
	_turn_pivot_world = Vector3(0.0,
		(float(segment["start"]) - 1.0) * Stairs.STEP_HEIGHT,
		-(float(segment["start"]) - 1.0) * Stairs.STEP_DEPTH)
	_turn_pivot_local = start.affine_inverse() * _turn_pivot_world
	_turn_target_transform = target
	_turn_start_angle = start.basis.get_euler().y
	var target_angle := target.basis.get_euler().y
	_turn_target_angle = _turn_start_angle + wrapf(
		target_angle - _turn_start_angle, -PI, PI)
	_turning = true
	_world_segment = index
	_turn_tween = create_tween()
	_turn_tween.tween_method(_set_turn_pose, 0.0, 1.0, turn_duration)
	_turn_tween.tween_callback(_finish_turn)

func _set_turn_pose(t: float) -> void:
	var angle := lerpf(_turn_start_angle, _turn_target_angle, t)
	var basis := Basis(Vector3.UP, angle)
	_world.transform = Transform3D(basis,
		_turn_pivot_world - basis * _turn_pivot_local)

func _finish_turn() -> void:
	_world.transform = _turn_target_transform
	_turning = false

func _set_world_transform(target: Transform3D) -> void:
	if _turn_tween and _turn_tween.is_valid():
		_turn_tween.kill()
	_turning = false
	_world.transform = target

# --- Geometry helpers -----------------------------------------------------

func _path_step_local(step: int, start: int) -> Vector3:
	var block_height := Stairs.STEP_BLOCK_HEIGHT
	var node := _stairs.get_step_node(step) if _stairs else null
	if node and node.mesh is BoxMesh:
		block_height = (node.mesh as BoxMesh).size.y
	var top := float(step) * Stairs.STEP_HEIGHT
	return Vector3(0.0,
		top - block_height * 0.5 - (float(start) - 1.0) * Stairs.STEP_HEIGHT,
		-(float(step - start)) * Stairs.STEP_DEPTH - Stairs.STEP_DEPTH * 0.5)

func _build_segment_root(index: int) -> Node3D:
	var segment: Dictionary = _segments[index]
	var root := Node3D.new()
	root.name = str(segment["id"]).capitalize().replace("_", "")
	root.position = _segment_origins[index]
	root.rotation.y = _segment_angles[index]
	root.visible = true
	var kind := str(segment["kind"])
	if kind == "split_landing":
		_build_split_landing(int(segment["split_index"]), root)
		_hide_landing_step(int(segment["landing"]))
	elif int(segment["landing"]) > 0:
		_build_landing(root, float(segment.get("landing_width", landing_width)))
		_hide_landing_step(int(segment["landing"]))
	return root

func _hide_landing_step(step: int) -> void:
	if step <= 0 or _hidden_landing_steps.has(step):
		return
	if _stairs:
		_stairs.hide_step(step)
	_hidden_landing_steps.append(step)

func _build_landing(root: Node3D, width: float) -> void:
	var material := StandardMaterial3D.new()
	material.albedo_color = landing_color
	material.roughness = 0.96
	var platform_mesh := BoxMesh.new()
	platform_mesh.size = Vector3(width, 0.12,
		Stairs.STEP_DEPTH * maxf(2.0, landing_depth_steps))
	platform_mesh.material = material
	var platform := MeshInstance3D.new()
	platform.name = "LandingPlatform"
	platform.mesh = platform_mesh
	platform.position = Vector3(0.0, 0.24, -0.2)
	root.add_child(platform)
	for side: float in [-1.0, 1.0]:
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
	beam_mesh.size = Vector3(width, 0.36, 0.52)
	beam_mesh.material = material
	var beam := MeshInstance3D.new()
	beam.mesh = beam_mesh
	beam.position = Vector3(0.0, arch_height, -0.2)
	root.add_child(beam)
	var roof_mesh := BoxMesh.new()
	roof_mesh.size = Vector3(width + 0.3, 0.26, 1.1)
	roof_mesh.material = material
	var roof := MeshInstance3D.new()
	roof.mesh = roof_mesh
	roof.position = Vector3(0.0, arch_height + 0.22, -0.2)
	root.add_child(roof)

func _build_split_landing(index: int, root: Node3D) -> void:
	var split: Dictionary = _split_landings[index]
	var material := StandardMaterial3D.new()
	material.albedo_color = landing_color
	material.roughness = 0.96
	var depth := Stairs.STEP_DEPTH * maxf(3.0, split_landing_depth_steps)
	var platform_mesh := BoxMesh.new()
	platform_mesh.size = Vector3(split_landing_width, 0.12, depth)
	platform_mesh.material = material
	var platform := MeshInstance3D.new()
	platform.name = "LandingPlatform"
	platform.mesh = platform_mesh
	platform.position = Vector3(0.0, 0.24, -depth * 0.5 + 0.2)
	root.add_child(platform)
	var materials: Array = []
	var arch_z := -Stairs.STEP_DEPTH - 0.15
	var arch_base_y := 0.3
	for side in 2:
		var side_sign := -1.0 if side == SplitSide.LEFT else 1.0
		var center_x := _split_arch_center_x(side)
		var inner_x := side_sign * _split_arch_inner_x()
		var outer_x := side_sign * _split_arch_outer_x()
		var arch_material := StandardMaterial3D.new()
		arch_material.albedo_color = arch_color
		arch_material.roughness = 0.9
		arch_material.emission_enabled = true
		arch_material.emission = arch_lit_emission
		arch_material.emission_energy_multiplier = 0.0
		materials.append(arch_material)
		var post_index := 0
		for post_x in [inner_x, outer_x]:
			var post_mesh := BoxMesh.new()
			post_mesh.size = Vector3(split_post_width, arch_height, 0.42)
			post_mesh.material = arch_material
			var post := MeshInstance3D.new()
			post.name = "SplitPost%s%s" % [
				"L" if side == SplitSide.LEFT else "R",
				"I" if post_index == 0 else "O"]
			post.mesh = post_mesh
			post.position = Vector3(post_x,
				arch_base_y + arch_height * 0.5, arch_z)
			root.add_child(post)
			post_index += 1
		var span := _split_arch_outer_x() - _split_arch_inner_x()
		var beam_mesh := BoxMesh.new()
		beam_mesh.size = Vector3(span + 0.2, 0.36, 0.52)
		beam_mesh.material = arch_material
		var beam := MeshInstance3D.new()
		beam.name = "SplitBeam%s" % ("L" if side == SplitSide.LEFT else "R")
		beam.mesh = beam_mesh
		beam.position = Vector3(center_x, arch_base_y + arch_height, arch_z)
		root.add_child(beam)
		var roof_mesh := BoxMesh.new()
		roof_mesh.size = Vector3(span + 0.4, 0.24, 0.9)
		roof_mesh.material = arch_material
		var roof := MeshInstance3D.new()
		roof.name = "SplitRoof%s" % ("L" if side == SplitSide.LEFT else "R")
		roof.mesh = roof_mesh
		roof.position = Vector3(center_x,
			arch_base_y + arch_height + 0.24, arch_z)
		root.add_child(roof)
	split["arch_materials"] = materials
	_build_split_previews(index, root)

func _build_split_previews(index: int, root: Node3D) -> void:
	var split: Dictionary = _split_landings[index]
	var landing := int(split["landing"])
	var preview_roots: Array = []
	var preview_steps: Array = []
	var theta := deg_to_rad(get_split_angle_degrees())
	for side in 2:
		var side_sign := -1.0 if side == SplitSide.LEFT else 1.0
		var preview_root := Node3D.new()
		preview_root.name = "SplitPreview%s" % (
			"L" if side == SplitSide.LEFT else "R")
		preview_root.position = Vector3(_split_arch_center_x(side),
			Stairs.STEP_HEIGHT, -Stairs.STEP_DEPTH)
		preview_root.rotation.y = -side_sign * theta
		preview_root.set_meta("split_preview_root", true)
		root.add_child(preview_root)
		for step in range(landing + 1, landing + split_preview_steps + 1):
			var source := _stairs.get_step_node(step) if _stairs else null
			if source == null or source.mesh == null:
				continue
			var preview := MeshInstance3D.new()
			preview.name = "SplitPreviewStep%03d" % step
			# Every preview step is an independent, full-size stair block. Do
			# not share the live stair's mesh resource, so nothing can shear or
			# stretch both at once.
			preview.mesh = source.mesh.duplicate()
			preview.position = _path_step_local(step, landing + 1)
			preview.visible = true
			preview.set_meta("split_preview", true)
			preview_root.add_child(preview)
			preview_steps.append(preview)
		preview_roots.append(preview_root)
	split["preview_roots"] = preview_roots
	split["preview_steps"] = preview_steps

func _refresh_split_step_visibility() -> void:
	if _stairs == null or _segments.is_empty():
		return
	var limit := Stairs.STEP_COUNT
	var first := _first_uncommitted_split()
	if first >= 0:
		limit = _split_plan_landing(first)
	for step in range(1, Stairs.STEP_COUNT + 1):
		if _hidden_landing_steps.has(step):
			continue
		var should_hide := step > limit
		if should_hide:
			if not _split_hidden_steps.has(step):
				_stairs.hide_step(step)
				_split_hidden_steps[step] = true
		elif _split_hidden_steps.has(step):
			_stairs.show_step(step)
			_split_hidden_steps.erase(step)

func _clear_roots() -> void:
	if _stairs:
		for step in _hidden_landing_steps:
			_stairs.show_step(step)
		_hidden_landing_steps.clear()
		for step in _split_hidden_steps.keys():
			_stairs.show_step(int(step))
		_split_hidden_steps.clear()
		_stairs.reclaim_segment_steps(_segments, _roots)
	if _section:
		_section.clear_fixed_obstacles()
	if _shrine:
		_shrine.detach_all_sites()
	for root in _roots:
		if root == null:
			continue
		if not root.is_inside_tree():
			_world.add_child(root)
		root.queue_free()
	_roots.clear()
	_loaded.clear()
	_loaded_indices.clear()

# --- Streaming -----------------------------------------------------------

func _update_loaded(force := false) -> void:
	if not _built or _segments.is_empty():
		return
	var step := _stairs.get_player_step()
	_ensure_route_for_step(step)
	var current := _segment_index_for_step(step)
	var desired: Array[int] = []
	var first := _first_uncommitted_split()
	var limit_index := _segments.size() - 1
	if first >= 0:
		limit_index = int(_split_landings[first]["split_segment"])
	if stream_all_content_for_debug:
		for i in _segments.size():
			desired.append(i)
	else:
		var route_pos := _route_position_for_step(step)
		if route_pos >= 0:
			if route_pos > 0:
				var previous_index := _route_index(route_pos - 1)
				if previous_index >= 0:
					desired.append(previous_index)
			var current_index := _route_index(route_pos)
			if current_index >= 0:
				desired.append(current_index)
				if step >= int(_segments[current_index]["end"]) \
						- load_ahead_steps:
					var next_index := _route_index(route_pos + 1)
					if next_index >= 0:
						desired.append(next_index)
		else:
			desired.append(0)
	if current < 0:
		current = 0
	desired.sort()
	_current_index = current
	if _current_index >= 0 and _current_index < _segments.size():
		_current_segment_id = str(_segments[_current_index]["id"])
	var changed := force or str(desired) != str(_loaded_indices)
	if changed:
		for index in _loaded_indices.duplicate():
			if desired.has(index):
				continue
			_unload_segment_content(index)
			var old_root := _roots[index]
			if old_root and old_root.is_inside_tree():
				_world.remove_child(old_root)
		var previous := _loaded.duplicate()
		_loaded_indices = desired
		_loaded.clear()
		for index in desired:
			_loaded[index] = true
			var root := _roots[index]
			if root:
				root.visible = true
				if not root.is_inside_tree():
					_world.add_child(root)
			if not previous.has(index):
				_load_segment_content(index)
		if not desired.is_empty():
			var from_step := Stairs.STEP_COUNT
			var to_step := 0
			for index in desired:
				from_step = mini(from_step, int(_segments[index]["start"]))
				to_step = maxi(to_step, int(_segments[index]["end"]))
			_stairs.set_loaded_step_range(from_step, to_step)
		_stairs.refresh_window()

func _load_segment_content(index: int) -> void:
	if index < 0 or index >= _segments.size() or _spawner == null:
		return
	var segment: Dictionary = _segments[index]
	var root := _roots[index]
	if root == null or not root.is_inside_tree():
		return
	var start := int(segment["start"])
	var end := int(segment["end"])
	if index == 0 and _section:
		_section.rebuild_fixed_obstacles(root)
		_section.set_segment_loaded(true)
	var segment_id := str(segment["id"])
	for entry in _spawner.get_plan_entries():
		if str(entry.get("segment_id", "")) != segment_id:
			continue
		_spawner.instantiate_plan_entry(entry, root)
	_spawner.rebuild_loaded_fork_counts()
	if is_segment_shared(segment_id):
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

func _exit_tree() -> void:
	for root in _roots:
		if root != null and is_instance_valid(root) and root.get_parent() == null:
			root.free()
	_roots.clear()
	_loaded.clear()
	_loaded_indices.clear()

# --- Gameplay rules ------------------------------------------------------

func get_knockback_floor(step: int) -> int:
	if step < 1:
		return 0
	var index := _segment_index_for_step(step)
	if index < 0:
		return 0
	return int(_segments[index].get("floor", _segments[index]["start"]))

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
		var landing := int(segment["landing"])
		if landing > 0 and not result.has(landing):
			result.append(landing)
	result.sort()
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

func is_built() -> bool:
	return _built

func refresh_remains_content() -> void:
	if not _built or _remains == null:
		return
	_remains.detach_all_sites()
	for index in _loaded_indices:
		var segment: Dictionary = _segments[index]
		var root := _roots[index]
		if root and root.is_inside_tree() and is_segment_shared(
				str(segment["id"])):
			_remains.attach_sites_in_range(int(segment["start"]),
				int(segment["end"]), root)

func get_turn_landing_indices() -> Array[int]:
	var result: Array[int] = []
	for i in _turn_deltas.size():
		if absf(_turn_deltas[i]) > 0.0001:
			result.append(i)
	return result

func get_segment_angle_degrees(index: int) -> float:
	if index < 0 or index >= _segment_angles.size():
		return 0.0
	return rad_to_deg(_segment_angles[index])

func get_turn_delta_degrees(index: int) -> float:
	if index < 0 or index >= _turn_deltas.size():
		return 0.0
	return rad_to_deg(_turn_deltas[index])

func is_turning() -> bool:
	return _turning

func get_world() -> Node3D:
	return _world

func get_world_target(index: int) -> Transform3D:
	if index < 0 or index >= _segments.size():
		return Transform3D()
	return _world_target_for(index)

func get_segment_origin(index: int) -> Vector3:
	if index < 0 or index >= _segment_origins.size():
		return Vector3.ZERO
	return _segment_origins[index]

func get_step_world_position(index: int, step: int) -> Vector3:
	if index < 0 or index >= _segments.size():
		return Vector3.ZERO
	var segment: Dictionary = _segments[index]
	if step < int(segment["start"]) or step > int(segment["end"]):
		return Vector3.ZERO
	return _segment_origins[index] + Basis(Vector3.UP, _segment_angles[index]) \
		* _path_step_local(step, int(segment["start"]))

func get_landing_center(index: int) -> Vector3:
	if index < 0 or index >= _segments.size():
		return Vector3.ZERO
	var segment: Dictionary = _segments[index]
	return Vector3(0.0,
		(float(segment["start"]) - 1.0) * Stairs.STEP_HEIGHT,
		-(float(segment["start"]) - 1.0) * Stairs.STEP_DEPTH)

func sync_to_step(step: int) -> void:
	if not _built:
		return
	_ensure_route_for_step(step)
	_world_segment = -1
	_sync_world_for_step(step, false)
