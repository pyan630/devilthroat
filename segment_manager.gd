class_name SegmentManager
extends Node3D
## Splits the straight 1000-step biome into streamed segments joined by landings.
##
## One real split per run (Phase 3). Around the middle of the biome the staircase
## opens into a wide landing with a LEFT and a RIGHT archway. Both paths are
## full-width, three-lane segments angled away from each other, each with its own
## turn landing and its own SAFE/RISKY obstacle plan, and both rejoin at the same
## shared landing after `split_path_steps` steps.
##
## Stairs and the global step array stay the single source of truth: before the
## choice both paths exist as visual-only stair meshes, and when the player walks
## through an archway the chosen path's stairs and obstacle plan are installed
## into the global array while the other path's visuals are freed. The player is
## only ever on one route, so two walkable paths never need to exist at once.

const Stairs := preload("res://stairs.gd")

enum SplitSide { LEFT, RIGHT }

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

@export_group("Turns")
## Every Nth landing is a turn landing.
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

@export_group("Split")
## One split per run. Turn this off to get the plain straight-segment biome.
## The headless regression baseline sets SPLIT_DISABLED=1 in the environment.
@export var split_enabled := true
## Stair steps between the split landing and the shared rejoin landing.
@export_range(24, 44, 1) var split_path_steps := 35
## Each path's deviation from the landing direction, in degrees.
@export_range(10.0, 45.0, 0.5) var split_angle_degrees := 35.0
## Distance from the landing centre to each archway centre.
@export var split_arch_offset_x := 1.6
@export var split_landing_width := 7.2
@export var split_landing_depth_steps := 3.2
@export var split_rejoin_landing_width := 7.2
@export var split_turn_landing_width := 3.6
## The split range must stay this far from every shrine step.
@export var split_shrine_clearance := 10
## Keep the split this far from a save shrine so a checkpoint restart is before it.
@export var split_save_shrine_clearance := 40
@export_range(0.0, 1.0, 0.01) var split_risky_rest_chance := 0.35
@export var split_reward_reveal_steps := 4

@export_group("Split SAFE path")
@export var split_safe_spacing_min := 6
@export var split_safe_spacing_max := 10
@export var split_safe_obstacle_types: Array[String] = [
	"breaking_step", "gap", "wet_step",
]

@export_group("Split RISKY path")
@export var split_risky_spacing_min := 2
@export var split_risky_spacing_max := 4
@export var split_risky_obstacle_types: Array[String] = [
	"breaking_step", "swinging_boulder", "falling_rock",
	"small_sliding_rock", "gap", "wet_step", "wind_gust",
	"collapsing_stairs",
]
@export_range(0.0, 1.0, 0.01) var split_risky_combo_chance := 0.5
## Empty steps kept clear after the archway and before the rejoin landing.
@export var split_path_entry_clear := 4
@export var split_path_exit_clear := 2
@export var split_path_min_gap := 1

@export_group("Split rewards")
@export var split_rest_spot_radius := 0.55
@export var split_rest_spot_height := 0.06
@export var split_rest_spot_light_energy := 0.8
@export var split_rest_spot_light_range := 2.5
@export var split_rest_spot_light_color := Color(1.0, 0.68, 0.38)
@export var split_treasure_size := 0.34
@export var split_treasure_color := Color(0.95, 0.62, 0.18)
@export var split_treasure_emission := Color(1.0, 0.52, 0.12)
@export var split_treasure_flash_energy := 4.5
@export var split_treasure_flash_range := 3.5
@export var split_treasure_flash_color := Color(1.0, 0.62, 0.2)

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
var _chain_rng := RandomNumberGenerator.new()

# --- Split state ----------------------------------------------------------
var _split_plan: Dictionary = {}
var _split_choice := -1
var _split_pending := false
var _split_pending_side := 0
var _split_committed := false
var _split_landing_index := -1
var _split_after_index := -1
var _split_path_indices: Dictionary = {}
var _split_preview_steps: Array[MeshInstance3D] = []
var _split_arch_materials: Dictionary = {}
var _split_reward: Dictionary = {}
var _split_reward_used := false
var _split_reward_revealed := false
var _split_ends: Array[Vector3] = []
var _split_flash_tween: Tween
var _split_flash_light: OmniLight3D

func _ready() -> void:
	if OS.get_environment("SPLIT_DISABLED") == "1":
		split_enabled = false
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
	# Arm the choice whenever the player is standing on the split landing, even
	# if a debug teleport/restart skipped the step event that normally does it.
	if _split_layout_active() and not _split_committed \
			and _stairs.get_player_step() == int(_split_plan["landing"]):
		_split_pending = true
	_update_split_choice_preview()
	if _split_committed:
		_update_split_reward(_stairs.get_player_step())
	_update_loaded()
	_sync_world_for_step(_stairs.get_player_step(), false)

func _on_obstacles_planned(seed_value: int, from_step: int) -> void:
	_run_seed = seed_value
	var first := int(_spawner.first_step) if _spawner else 55
	if from_step <= first:
		_build_segments()
		return
	if not _built or _spawner == null:
		return
	if _split_layout_active() and _split_committed \
			and from_step <= int(_split_plan["landing"]):
		_rebuild_after_checkpoint()
		return
	# Checkpoint reroll: keep the segment layout, replace obstacle content.
	for index in _loaded_indices:
		_unload_segment_content(index)
	_spawner.capture_plan_entries()
	if _spawner.has_method("assign_plan_segments"):
		_spawner.assign_plan_segments(_segments)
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
	if _split_layout_active() and not _split_committed:
		if step == int(_split_plan["landing"]):
			_split_pending = true
			_split_pending_side = _current_split_choice()
			_update_split_arch_brightness()
		elif step > int(_split_plan["landing"]):
			_ensure_route_for_step(step)
	_update_loaded()
	_sync_world_for_step(step, true)
	_update_split_reward(step)
	_update_split_choice_preview()

func _on_restarted(_from_checkpoint: bool, _checkpoint_step: int) -> void:
	if not _built:
		return
	if _turn_tween and _turn_tween.is_valid():
		_turn_tween.kill()
	_turning = false
	var step := _stairs.get_player_step()
	if _split_layout_active() and _split_committed \
			and step <= int(_split_plan["landing"]):
		_reset_split_to_uncommitted()
	_update_loaded()
	_sync_world_for_step(step, false)

# --- Split plan -----------------------------------------------------------

## Called by the spawner before it builds the obstacle plan. The landing choice
## only depends on shrine positions and the split's own rules; geometry origins
## are filled in later, once the normal boundaries are known.
func prepare_split(seed_value: int) -> void:
	if _split_plan.is_empty():
		_split_plan = _choose_split_plan(seed_value)

func _choose_split_plan(seed_value: int) -> Dictionary:
	if not split_enabled:
		return {}
	if _fork and _fork.is_enabled():
		# The legacy side-by-side forks already own the split budget.
		return {}
	var shrine_steps: Array[int] = []
	if _shrine and _shrine.has_method("get_shrine_steps"):
		shrine_steps.assign(_shrine.get_shrine_steps())
	shrine_steps.sort()
	var save_steps: Array[int] = []
	if _shrine and _shrine.has_method("get_save_shrine_steps"):
		save_steps.assign(_shrine.get_save_shrine_steps())
	var path_steps := clampi(split_path_steps, 24, 44)
	var span := path_steps + 1  # landing L .. rejoin R inclusive
	var best := {}
	var best_score := INF
	for clearance: int in [split_shrine_clearance, 4]:
		var bounds: Array[int] = [0]
		bounds.append_array(shrine_steps)
		bounds.append(Stairs.STEP_COUNT + 1)
		for k in range(0, bounds.size() - 1):
			var open_start := maxi(2, bounds[k] + clearance)
			var open_end := bounds[k + 1] - clearance - 1
			if bounds[k] == 0:
				open_start = 2
			var max_l := open_end - span + 1
			if open_start > max_l:
				continue
			var desired_l := clampi(Stairs.STEP_COUNT / 2,
				open_start, max_l)
			var l := desired_l
			var r := l + span
			if _near_save_step(l, r, save_steps):
				continue
			var score := absf(float(l + r) * 0.5 - float(Stairs.STEP_COUNT) * 0.5)
			score += float(clearance - split_shrine_clearance) * 100.0
			if score < best_score:
				best_score = score
				best = {"landing": l, "rejoin": r, "path_steps": path_steps}
		if not best.is_empty():
			break
	if best.is_empty():
		return {}
	var rng := RandomNumberGenerator.new()
	rng.seed = int(seed_value) ^ 0x51A7C3
	var safe_side := rng.randi_range(0, 1)
	var risky_reward := "rest" if rng.randf() < split_risky_rest_chance \
		else "treasure"
	var n_a := (path_steps - 1) / 2
	var n_b := path_steps - 1 - n_a
	var landing := int(best["landing"])
	var plan := {
		"landing": landing,
		"rejoin": int(best["rejoin"]),
		"turn": landing + n_a + 1,
		"path_steps": path_steps,
		"n_a": n_a,
		"n_b": n_b,
		"angle_degrees": split_angle_degrees,
		"arch_x": split_arch_offset_x,
		"safe_side": safe_side,
		"risky_side": 1 - safe_side,
		"risky_reward": risky_reward,
		"seed": int(seed_value),
	}
	return plan

func _near_save_step(l: int, r: int, save_steps: Array[int]) -> bool:
	var clearance := maxi(0, split_save_shrine_clearance)
	for step in save_steps:
		if step >= l - clearance and step <= r + clearance:
			return true
	return false

func _split_layout_active() -> bool:
	return split_enabled and not _split_plan.is_empty() \
		and _split_landing_index >= 0

func is_split_enabled() -> bool:
	return split_enabled

func has_split() -> bool:
	return _split_layout_active()

## True as soon as the split landing is planned, before the segment layout is
## built. The spawner uses this while planning each path's obstacles.
func has_split_plan() -> bool:
	return split_enabled and not _split_plan.is_empty()

func get_split_plan() -> Dictionary:
	return _split_plan

func get_split_landing_step() -> int:
	return int(_split_plan.get("landing", 0))

## Every split landing in the current run's plan, ascending. There is one split
## per run today, but the debug teleports use this list so more can be added
## without changing the input code.
func get_split_landing_steps() -> Array[int]:
	var result: Array[int] = []
	if split_enabled and not _split_plan.is_empty():
		var landing := int(_split_plan.get("landing", 0))
		if landing > 0:
			result.append(landing)
	return result

func get_split_rejoin_step() -> int:
	return int(_split_plan.get("rejoin", 0))

func get_split_turn_step() -> int:
	return int(_split_plan.get("turn", 0))

func get_split_angle_degrees() -> float:
	return float(_split_plan.get("angle_degrees", 0.0))

func get_split_choice() -> int:
	return _split_choice

func get_split_safe_side() -> int:
	return int(_split_plan.get("safe_side", -1))

func get_split_risky_side() -> int:
	return int(_split_plan.get("risky_side", -1))

func is_split_pending() -> bool:
	return _split_pending and not _split_committed

func is_split_committed() -> bool:
	return _split_committed

func is_step_in_split_range(step: int) -> bool:
	if not _split_layout_active():
		return false
	return step >= int(_split_plan["landing"]) \
		and step <= int(_split_plan["rejoin"])

func is_step_in_split_paths(step: int) -> bool:
	if not _split_layout_active():
		return false
	return step > int(_split_plan["landing"]) \
		and step < int(_split_plan["rejoin"])

## Steps of one split path, in order, from the archway to the shared rejoin.
func get_split_path_segment_ids(side: int) -> Array[String]:
	var result: Array[String] = []
	var indices: Array = _split_path_indices.get(clampi(side, 0, 1), [])
	for index in indices:
		if int(index) >= 0 and int(index) < _segments.size():
			result.append(str(_segments[int(index)]["id"]))
	return result

func get_split_path_steps() -> Array[int]:
	var result: Array[int] = []
	if not _split_layout_active():
		return result
	for step in range(int(_split_plan["landing"]) + 1,
			int(_split_plan["rejoin"])):
		result.append(step)
	return result

## Planned root-local position of one step's centre on a split path.
func get_split_step_local(side: int, step: int) -> Vector3:
	var indices: Array = _split_path_indices.get(clampi(side, 0, 1), [])
	for index in indices:
		if int(index) < 0 or int(index) >= _segments.size():
			continue
		var segment: Dictionary = _segments[int(index)]
		if step < int(segment["start"]) or step > int(segment["end"]):
			continue
		return _path_step_local(step, int(segment["start"]))
	return Vector3.ZERO

## Planned world position of one step's centre on a split path, independent of
## whichever path is currently installed.
func get_split_step_world(side: int, step: int) -> Vector3:
	var indices: Array = _split_path_indices.get(clampi(side, 0, 1), [])
	for index in indices:
		if int(index) < 0 or int(index) >= _segments.size():
			continue
		var segment: Dictionary = _segments[int(index)]
		if step < int(segment["start"]) or step > int(segment["end"]):
			continue
		var local := _path_step_local(step, int(segment["start"]))
		var basis := Basis(Vector3.UP, _segment_angles[int(index)])
		return _segment_origins[int(index)] + basis * local
	return Vector3.ZERO

func get_split_world_target(side: int, stretch: int) -> Transform3D:
	var indices: Array = _split_path_indices.get(clampi(side, 0, 1), [])
	var slot := clampi(stretch, 0, 1)
	if slot >= indices.size():
		return Transform3D()
	return _world_target_for(int(indices[slot]))

func get_split_path_root(side: int, stretch: int) -> Node3D:
	var indices: Array = _split_path_indices.get(clampi(side, 0, 1), [])
	var slot := clampi(stretch, 0, 1)
	if slot >= indices.size():
		return null
	return _roots[int(indices[slot])] if int(indices[slot]) < _roots.size() else null

func get_split_reward() -> Dictionary:
	return _split_reward

func is_split_reward_used() -> bool:
	return _split_reward_used

func get_split_preview_count() -> int:
	return _split_preview_steps.size()

## Emission energy of the planned archways. Zero until the split landing is
## reached; the pending choice's archway is the one that brightens.
func get_split_arch_energy(side: int) -> float:
	var material = _split_arch_materials.get(clampi(side, 0, 1))
	if material is StandardMaterial3D:
		return (material as StandardMaterial3D).emission_energy_multiplier
	return 0.0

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

func _update_split_choice_preview() -> void:
	if not _split_layout_active() or _split_committed:
		return
	if not _split_pending:
		return
	var side := _current_split_choice()
	if side != _split_pending_side:
		_split_pending_side = side
		_update_split_arch_brightness()

func _update_split_arch_brightness() -> void:
	for key in _split_arch_materials:
		var material = _split_arch_materials[key]
		if not (material is StandardMaterial3D):
			continue
		var lit := int(key) == _split_pending_side and _split_pending \
			and not _split_committed
		var mat := material as StandardMaterial3D
		mat.albedo_color = arch_lit_color if lit else arch_color
		mat.emission_energy_multiplier = arch_lit_energy if lit else 0.0

## Stepping resolves the split before the body moves. The archway snap uses the
## existing World rotation target for the chosen path's first stretch.
func resolve_split_step(from_step: int, to_step: int, current_lane: int,
		yaw_deg: float) -> Dictionary:
	if not _split_layout_active() or _split_committed:
		return {}
	var landing := int(_split_plan["landing"])
	var rejoin := int(_split_plan["rejoin"])
	if to_step < landing + 1 or from_step > rejoin - 1:
		return {}
	if from_step >= landing and to_step >= landing + 1:
		var side := _choice_from_lane_look(current_lane, yaw_deg)
		_split_pending_side = side
		_commit_split(side)
		return {"side": side, "lane": int(current_lane)}
	if from_step < landing and to_step > landing:
		var side := _choice_from_lane_look(current_lane, yaw_deg)
		_split_pending_side = side
		_commit_split(side)
		return {"side": side, "lane": int(current_lane)}
	return {}

func _commit_split(side: int) -> void:
	if _split_committed or not _split_layout_active():
		return
	side = clampi(side, SplitSide.LEFT, SplitSide.RIGHT)
	_split_choice = side
	_split_committed = true
	_split_pending = false
	_split_pending_side = side
	var chosen: Array = _split_path_indices.get(side, [])
	if chosen.size() < 2:
		return
	var index_a := int(chosen[0])
	var index_b := int(chosen[1])
	_install_split_path(index_a)
	_install_split_path(index_b)
	_free_split_previews()
	var other := 1 - side
	var other_indices: Array = _split_path_indices.get(other, [])
	for index in other_indices:
		var root := _roots[int(index)] if int(index) < _roots.size() else null
		if root:
			if root.is_inside_tree():
				_world.remove_child(root)
			root.queue_free()
		if int(index) < _roots.size():
			_roots[int(index)] = null
		_loaded.erase(int(index))
		_loaded_indices.erase(int(index))
	# Force the content load for the newly chosen path ranges.
	for index in chosen:
		_loaded.erase(int(index))
		_loaded_indices.erase(int(index))
	if _spawner and _spawner.has_method("commit_split_entries"):
		_spawner.commit_split_entries(side,
			str(_segments[index_a]["id"]), str(_segments[index_b]["id"]))
	_build_split_reward(side)
	if _split_after_index >= 0:
		var sign := 1.0 if side == SplitSide.LEFT else -1.0
		_turn_deltas[_split_after_index] = \
			sign * deg_to_rad(split_angle_degrees)
	_ensure_route_for_step(_stairs.get_player_step())
	_world_segment = -1
	_update_loaded(true)
	_sync_world_for_step(_stairs.get_player_step(), false)
	_update_split_arch_brightness()

func _install_split_path(index: int) -> void:
	if index < 0 or index >= _segments.size():
		return
	var root := _roots[index] if index < _roots.size() else null
	if root == null:
		return
	var segment: Dictionary = _segments[index]
	var start := int(segment["start"])
	var end := int(segment["end"])
	for step in range(start, end + 1):
		var local := _path_step_local(step, start)
		_stairs.install_step_in_root(step, root, local)
		if not _hidden_landing_steps.has(step) \
				and _stairs.is_step_hidden(step):
			_stairs.show_step(step)

func _free_split_previews() -> void:
	for node in _split_preview_steps:
		if node and is_instance_valid(node):
			node.queue_free()
	_split_preview_steps.clear()

func _reset_split_to_uncommitted() -> void:
	if not _split_layout_active():
		return
	for side: int in [SplitSide.LEFT, SplitSide.RIGHT]:
		var indices: Array = _split_path_indices.get(side, [])
		for raw in indices:
			var index := int(raw)
			var root := _roots[index] if index < _roots.size() else null
			if root == null:
				continue
			_stairs.reclaim_segment_steps([_segments[index]], [root])
			if root.is_inside_tree():
				_world.remove_child(root)
			root.queue_free()
			if index < _roots.size():
				_roots[index] = null
			_loaded.erase(index)
			_loaded_indices.erase(index)
	_split_reward.clear()
	_split_reward_used = false
	_split_reward_revealed = false
	_split_flash_light = null
	if _spawner and _spawner.has_method("clear_committed_split_entries"):
		_spawner.clear_committed_split_entries()
	_split_choice = -1
	_split_committed = false
	_split_pending = false
	_split_pending_side = 0
	if _split_after_index >= 0 and _split_after_index < _turn_deltas.size():
		_turn_deltas[_split_after_index] = 0.0
	# Recreate both visual-only paths for the next approach.
	for side: int in [SplitSide.LEFT, SplitSide.RIGHT]:
		var indices: Array = _split_path_indices.get(side, [])
		for raw in indices:
			var index := int(raw)
			if index < 0 or index >= _segments.size():
				continue
			if index < _roots.size():
				_roots[index] = _build_segment_root(index)
	_hide_split_steps()
	_ensure_route_for_step(_stairs.get_player_step())
	_world_segment = -1
	_update_loaded(true)
	_sync_world_for_step(_stairs.get_player_step(), false)

# --- Build ---------------------------------------------------------------

## Called by the spawner before a full reseed so old landings cannot constrain
## the fresh obstacle plan.
func clear_for_run() -> void:
	_clear_roots()
	_segments.clear()
	_roots.clear()
	_loaded.clear()
	_loaded_indices.clear()
	_route.clear()
	_segment_by_id.clear()
	_current_segment_id = ""
	_current_index = -1
	_built = false
	_moved_obstacles.clear()
	_split_plan.clear()
	_split_choice = -1
	_split_pending = false
	_split_pending_side = 0
	_split_committed = false
	_split_landing_index = -1
	_split_after_index = -1
	_split_path_indices.clear()
	_split_reward.clear()
	_split_reward_used = false
	_split_reward_revealed = false
	_split_ends.clear()
	if _stairs:
		_stairs.set_loaded_step_range(1, Stairs.STEP_COUNT)

func _build_segments() -> void:
	_clear_roots()
	_segments.clear()
	_roots.clear()
	_loaded.clear()
	_loaded_indices.clear()
	_moved_obstacles.clear()
	_split_landing_index = -1
	_split_after_index = -1
	_split_path_indices.clear()
	_split_choice = -1
	_split_pending = false
	_split_pending_side = 0
	_split_committed = false
	_split_reward.clear()
	_split_reward_used = false
	_split_reward_revealed = false
	_split_ends.clear()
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
	if _split_plan.is_empty() and split_enabled:
		prepare_split(_run_seed)
	var has_split := false
	var layout: Dictionary = {}
	if not _split_plan.is_empty() and split_enabled:
		layout = _plan_split_layout(boundaries)
		has_split = not layout.is_empty()
	if not has_split:
		_split_plan = {}
	if has_split:
		_build_split_layout(boundaries, layout)
	else:
		_build_normal_layout(boundaries)
	_segment_by_id.clear()
	for i in _segments.size():
		_segment_by_id[str(_segments[i]["id"])] = i
	_set_next_links()
	_plan_geometry()
	_relocate_obstacles_for_landings()
	if has_split and _spawner and _spawner.has_method("remove_obstacles_in_range"):
		# Also clear the landing clearance at both ends of the split: the normal
		# obstacle planner did not know these landings existed.
		var remove_from := maxi(1, int(_split_plan["landing"]) \
			- segment_end_clear_steps)
		var remove_to := mini(Stairs.STEP_COUNT, int(_split_plan["rejoin"]) \
			+ segment_start_clear_steps)
		_spawner.remove_obstacles_in_range(remove_from, remove_to)
	if _spawner:
		_spawner.capture_plan_entries()
		if _spawner.has_method("assign_plan_segments"):
			_spawner.assign_plan_segments(_segments)
		_spawner.release_all_spawned()
	for i in _segments.size():
		_roots.append(_build_segment_root(i))
	_stairs.adopt_segment_steps(_roots, _segments)
	if has_split:
		_hide_split_steps()
	_ensure_route_for_step(_stairs.get_player_step())
	if _remains:
		_remains.detach_all_sites()
	_built = true
	_update_loaded(true)
	_world_segment = -1
	_sync_world_for_step(_stairs.get_player_step(), false)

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
	return _solve_boundaries_between(1, Stairs.STEP_COUNT, desired_count,
		segment_final_max_steps, segment_min_steps, segment_max_steps)

## Solve normal segment boundaries for the half-open step range [from, to].
## Returns [from, ..., to + 1] or an empty array.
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
	if is_step_in_split_range(step):
		return false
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

# --- Split layout ---------------------------------------------------------

## Choose a window of normal segments around the split landing and rebalance its
## two normal pieces so the whole run keeps its usual 70-110 step segments.
func _plan_split_layout(boundaries: Array[int]) -> Dictionary:
	var landing := int(_split_plan["landing"])
	var rejoin := int(_split_plan["rejoin"])
	if boundaries.size() < 3:
		return {}
	var containing := 0
	for b in range(1, boundaries.size()):
		if boundaries[b] <= landing:
			containing = b
		else:
			break
	var min_lengths: Array[int] = [segment_min_steps,
		maxi(45, segment_min_steps - 10), 45]
	for min_len in min_lengths:
		for s in range(containing, maxi(-1, containing - 5), -1):
			if s < 0:
				break
			if boundaries[s] > landing:
				continue
			for e in range(s + 2, boundaries.size()):
				if boundaries[e] <= rejoin:
					continue
				var window := e - s
				if window > 7:
					break
				var before_length := landing - boundaries[s]
				var after_length := boundaries[e] - rejoin
				var nb_min := 0 if before_length == 0 else 1
				for nb in range(nb_min, window):
					var na := window - nb
					if na < 1:
						continue
					if not _range_lengths_feasible(before_length, nb, min_len):
						continue
					if not _range_lengths_feasible(after_length, na, min_len):
						continue
					var before_solution: Array[int] = []
					if nb > 0:
						before_solution = _solve_boundaries_between(
							boundaries[s], landing - 1, nb,
							segment_max_steps, min_len, segment_max_steps)
						if before_solution.is_empty():
							continue
					var after_solution := _solve_boundaries_between(
						rejoin, boundaries[e] - 1, na,
						segment_max_steps, min_len, segment_max_steps)
					if after_solution.is_empty():
						continue
					return {
						"s": s,
						"e": e,
						"nb": nb,
						"na": na,
						"min_len": min_len,
						"before": before_solution,
						"after": after_solution,
					}
	return {}

func _range_lengths_feasible(length: int, count: int, min_len: int) -> bool:
	if count <= 0:
		return length == 0
	return length >= count * min_len \
		and length <= count * segment_max_steps

func _build_normal_layout(boundaries: Array[int]) -> void:
	var normal_id := 0
	for j in range(0, boundaries.size() - 1):
		_append_normal_segment(boundaries[j], boundaries[j + 1] - 1,
			normal_id, false)
		normal_id += 1

func _build_split_layout(boundaries: Array[int], layout: Dictionary) -> void:
	var landing := int(_split_plan["landing"])
	var rejoin := int(_split_plan["rejoin"])
	var turn := int(_split_plan["turn"])
	var s := int(layout["s"])
	var e := int(layout["e"])
	var normal_id := 0
	for j in range(0, s):
		_append_normal_segment(boundaries[j], boundaries[j + 1] - 1,
			normal_id, false)
		normal_id += 1
	var before_solution: Array = layout["before"]
	for j in range(0, maxi(0, before_solution.size() - 1)):
		_append_normal_segment(int(before_solution[j]),
			int(before_solution[j + 1]) - 1, normal_id, false)
		normal_id += 1
	_split_landing_index = _append_segment(landing, landing, landing,
		"split_landing", -1, -1, landing, landing,
		str("split_00"), split_landing_width)
	for side: int in [SplitSide.LEFT, SplitSide.RIGHT]:
		var side_name := "left" if side == SplitSide.LEFT else "right"
		var index_a := _append_segment(landing + 1, turn - 1, 0,
			"split_path", side, 0, landing, landing,
			"split_00_%s_a" % side_name, 0.0)
		var index_b := _append_segment(turn, rejoin - 1, turn,
			"split_path", side, 1, turn, turn,
			"split_00_%s_b" % side_name, split_turn_landing_width)
		_split_path_indices[side] = [index_a, index_b]
	var after_solution: Array = layout["after"]
	var after_index := -1
	for j in range(0, maxi(0, after_solution.size() - 1)):
		var index := _append_normal_segment(int(after_solution[j]),
			int(after_solution[j + 1]) - 1, normal_id, j == 0)
		if j == 0:
			after_index = index
		normal_id += 1
	_split_after_index = after_index
	for j in range(e, boundaries.size() - 1):
		_append_normal_segment(boundaries[j], boundaries[j + 1] - 1,
			normal_id, false)
		normal_id += 1

func _append_normal_segment(start: int, end: int, normal_id: int,
		wide_landing: bool) -> int:
	var landing := start if start > 1 else 0
	var width := split_rejoin_landing_width if wide_landing else landing_width
	return _append_segment(start, end, landing, "normal", -1, -1,
		start, start if start > 1 else 0,
		"seg_%02d" % normal_id, width)

func _append_segment(start: int, end: int, landing: int, kind: String,
		split_side: int, split_stage: int, floor_step: int,
		parent_landing: int, id: String, width: float) -> int:
	var index := _segments.size()
	_segments.append({
		"id": id,
		"index": index,
		"start": start,
		"end": end,
		"landing": landing,
		"parent_landing": parent_landing,
		"next": [],
		"split_path": kind == "split_path",
		"kind": kind,
		"split_side": split_side,
		"split_stage": split_stage,
		"floor": floor_step,
		"landing_width": width,
	})
	return index

func _set_next_links() -> void:
	var count := _segments.size()
	for i in count:
		_segments[i]["next"] = []
		if i + 1 < count:
			_segments[i]["next"] = [str(_segments[i + 1]["id"])]
	if _split_landing_index < 0:
		return
	var left_ids: Array = _split_path_indices.get(SplitSide.LEFT, [])
	var right_ids: Array = _split_path_indices.get(SplitSide.RIGHT, [])
	if left_ids.size() < 2 or right_ids.size() < 2:
		return
	var left_a := str(_segments[int(left_ids[0])]["id"])
	var left_b := str(_segments[int(left_ids[1])]["id"])
	var right_a := str(_segments[int(right_ids[0])]["id"])
	var right_b := str(_segments[int(right_ids[1])]["id"])
	_segments[_split_landing_index]["next"] = [left_a, right_a]
	_segments[int(left_ids[0])]["next"] = [left_b]
	_segments[int(right_ids[0])]["next"] = [right_b]
	var after_id := ""
	if _split_after_index >= 0 and _split_after_index < count:
		after_id = str(_segments[_split_after_index]["id"])
	_segments[int(left_ids[1])]["next"] = [] if after_id.is_empty() \
		else [after_id]
	_segments[int(right_ids[1])]["next"] = [] if after_id.is_empty() \
		else [after_id]

func _plan_geometry() -> void:
	var count := _segments.size()
	_segment_angles.resize(count)
	_segment_origins.resize(count)
	_turn_deltas.resize(count)
	for i in count:
		_segment_angles[i] = 0.0
		_segment_origins[i] = Vector3.ZERO
		_turn_deltas[i] = 0.0
	_chain_rng = RandomNumberGenerator.new()
	_chain_rng.seed = _run_seed ^ 0x51A7C3
	if not _split_layout_active():
		var all_indices: Array[int] = []
		for i in count:
			if _segments[i]["kind"] == "normal":
				all_indices.append(i)
		_plan_normal_chain(all_indices, 0.0, Vector3.ZERO)
		return
	var before: Array[int] = []
	var after: Array[int] = []
	for i in count:
		if _segments[i]["kind"] != "normal":
			continue
		if i < _split_landing_index:
			before.append(i)
		else:
			after.append(i)
	if before.is_empty() or after.is_empty():
		return
	_plan_normal_chain(before, 0.0, Vector3.ZERO)
	var previous := before[before.size() - 1]
	var base_angle := _segment_angles[previous]
	var base_origin := _segment_origin_endpoint(previous)
	_segment_angles[_split_landing_index] = base_angle
	_segment_origins[_split_landing_index] = base_origin
	_turn_deltas[_split_landing_index] = 0.0
	var arch := float(_split_plan["arch_x"])
	var theta := deg_to_rad(float(_split_plan["angle_degrees"]))
	var n_a := int(_split_plan["n_a"])
	var n_b := int(_split_plan["n_b"])
	_split_ends.clear()
	for side: int in [SplitSide.LEFT, SplitSide.RIGHT]:
		var side_sign := -1.0 if side == SplitSide.LEFT else 1.0
		var arch_point := base_origin + Basis(Vector3.UP, base_angle) \
			* Vector3(side_sign * arch, Stairs.STEP_HEIGHT,
				-Stairs.STEP_DEPTH)
		var angle_a := base_angle - side_sign * theta
		var angle_b := base_angle + side_sign * theta
		var pivot_b := arch_point + Basis(Vector3.UP, angle_a) * Vector3(
			0.0, float(n_a) * Stairs.STEP_HEIGHT,
			-float(n_a) * Stairs.STEP_DEPTH)
		var end_point := pivot_b + Basis(Vector3.UP, angle_b) * Vector3(
			0.0, float(n_b + 1) * Stairs.STEP_HEIGHT,
			-float(n_b + 1) * Stairs.STEP_DEPTH)
		_split_ends.append(end_point)
		var indices: Array = _split_path_indices.get(side, [])
		if indices.size() < 2:
			continue
		_segment_origins[int(indices[0])] = arch_point
		_segment_angles[int(indices[0])] = angle_a
		_turn_deltas[int(indices[0])] = 0.0
		_segment_origins[int(indices[1])] = pivot_b
		_segment_angles[int(indices[1])] = angle_b
		_turn_deltas[int(indices[1])] = angle_b - angle_a
	var after_origin := (_split_ends[0] + _split_ends[1]) * 0.5
	_split_plan["base_angle"] = base_angle
	_split_plan["base_origin"] = base_origin
	_split_plan["after_origin"] = after_origin
	_split_plan["path_ends"] = _split_ends.duplicate()
	_plan_normal_chain(after, base_angle, after_origin)
	_split_after_index = after[0]
	_turn_deltas[_split_after_index] = 0.0

func _plan_normal_chain(indices: Array[int], start_angle: float,
		start_origin: Vector3) -> void:
	var angle_step := deg_to_rad(turn_angle_degrees)
	var same_direction := 0.0
	var previous := -1
	for pos in indices.size():
		var index := indices[pos]
		var delta := 0.0
		if pos > 0 and turn_landing_every > 0 \
				and index % turn_landing_every == 0:
			var direction := -1.0 if _chain_rng.randi_range(0, 1) == 0 else 1.0
			if same_direction * direction < 0.0:
				same_direction = 0.0
			var proposed := direction * angle_step
			if absf(same_direction + proposed) \
					> deg_to_rad(max_same_direction_degrees):
				proposed = -proposed
				same_direction = 0.0
			delta = proposed
			same_direction += delta
		var angle := start_angle if pos == 0 \
			else _segment_angles[previous] + delta
		var origin := start_origin if pos == 0 \
			else _segment_origin_endpoint(previous)
		_segment_angles[index] = angle
		_segment_origins[index] = origin
		_turn_deltas[index] = delta
		previous = index

func _segment_origin_endpoint(index: int) -> Vector3:
	var length := int(_segments[index]["end"]) - int(_segments[index]["start"]) + 1
	return _segment_origins[index] + Basis(Vector3.UP, _segment_angles[index]) \
		* Vector3(0.0, float(length) * Stairs.STEP_HEIGHT,
			-float(length) * Stairs.STEP_DEPTH)

# --- Route ---------------------------------------------------------------

## The route is the chain the player has actually reached: it grows when the
## player advances and shrinks when a restart or knockback moves them back.
## This matches the old straight-segment route behaviour exactly.
func _ensure_route_for_step(step: int) -> void:
	if _segments.is_empty():
		return
	if _split_layout_active() and not _split_committed \
			and step > int(_split_plan["landing"]):
		_commit_split(_current_split_choice())
		return
	var target := _find_segment_index_by_chain(step)
	if target < 0:
		return
	_route.clear()
	_current_segment_id = ""
	var id := str(_segments[0]["id"])
	var guard := 0
	while not id.is_empty() and guard < _segments.size() + 8:
		guard += 1
		var index := int(_segment_by_id.get(id, -1))
		if index < 0:
			break
		_route.append(id)
		_current_segment_id = id
		if index == target:
			break
		var nexts: Array = _segments[index]["next"]
		if nexts.size() == 1:
			id = str(nexts[0])
		elif nexts.size() > 1 and _split_choice >= 0:
			id = str(nexts[clampi(_split_choice, 0, 1)])
		else:
			break

## Walk the next-links from the first segment to the segment containing `step`.
## Returns -1 when the step is inside an unchosen split path.
func _find_segment_index_by_chain(step: int) -> int:
	if _segments.is_empty():
		return -1
	if step < 1:
		return int(_segments[0]["index"])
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
		var nexts: Array = _segments[index]["next"]
		if nexts.size() == 1:
			id = str(nexts[0])
			continue
		if nexts.size() > 1 and _split_choice >= 0:
			id = str(nexts[clampi(_split_choice, 0, 1)])
			continue
		return -1
	return -1

func _segment_index_for_step(step: int) -> int:
	if _segments.is_empty():
		return -1
	if step < 1:
		return int(_segments[0]["index"])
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
	return not bool(segment.get("split_path", false)) \
		and str(segment.get("kind", "normal")) != "split_landing"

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
		_build_split_landing(root)
		_hide_landing_step(int(segment["landing"]))
	elif int(segment["landing"]) > 0:
		_build_landing(root, float(segment.get("landing_width", landing_width)))
		_hide_landing_step(int(segment["landing"]))
	if kind == "split_path":
		_build_split_preview(root, segment)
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

func _build_split_landing(root: Node3D) -> void:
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
	_split_arch_materials.clear()
	var arch_z := -Stairs.STEP_DEPTH - 0.15
	var arch_base_y := 0.3
	for side: int in [SplitSide.LEFT, SplitSide.RIGHT]:
		var sign := -1.0 if side == SplitSide.LEFT else 1.0
		var center_x := sign * float(_split_plan.get("arch_x",
			split_arch_offset_x))
		var arch_material := StandardMaterial3D.new()
		arch_material.albedo_color = arch_color
		arch_material.roughness = 0.9
		arch_material.emission_enabled = true
		arch_material.emission = arch_lit_emission
		arch_material.emission_energy_multiplier = 0.0
		_split_arch_materials[side] = arch_material
		for post_side: float in [-1.0, 1.0]:
			var post_mesh := BoxMesh.new()
			post_mesh.size = Vector3(0.34, arch_height, 0.42)
			post_mesh.material = arch_material
			var post := MeshInstance3D.new()
			post.name = "SplitPost%s%s" % [
				"L" if side == SplitSide.LEFT else "R",
				"L" if post_side < 0.0 else "R"]
			post.mesh = post_mesh
			post.position = Vector3(
				center_x + post_side * (Stairs.STEP_WIDTH * 0.5 + 0.18),
				arch_base_y + arch_height * 0.5, arch_z)
			root.add_child(post)
		var beam_mesh := BoxMesh.new()
		beam_mesh.size = Vector3(Stairs.STEP_WIDTH + 0.7, 0.36, 0.52)
		beam_mesh.material = arch_material
		var beam := MeshInstance3D.new()
		beam.name = "SplitBeam%s" % ("L" if side == SplitSide.LEFT else "R")
		beam.mesh = beam_mesh
		beam.position = Vector3(center_x,
			arch_base_y + arch_height, arch_z)
		root.add_child(beam)
		var roof_mesh := BoxMesh.new()
		roof_mesh.size = Vector3(Stairs.STEP_WIDTH + 1.0, 0.24, 0.9)
		roof_mesh.material = arch_material
		var roof := MeshInstance3D.new()
		roof.mesh = roof_mesh
		roof.position = Vector3(center_x,
			arch_base_y + arch_height + 0.24, arch_z)
		root.add_child(roof)

func _build_split_preview(root: Node3D, segment: Dictionary) -> void:
	if _stairs == null:
		return
	var start := int(segment["start"])
	var end := int(segment["end"])
	var landing := int(segment["landing"])
	for step in range(start, end + 1):
		if landing > 0 and step == landing:
			continue
		var source := _stairs.get_step_node(step)
		if source == null or source.mesh == null:
			continue
		var preview := MeshInstance3D.new()
		preview.name = "SplitPreview%03d" % step
		preview.mesh = source.mesh
		preview.position = _path_step_local(step, start)
		preview.visible = true
		root.add_child(preview)
		_split_preview_steps.append(preview)

func _hide_split_steps() -> void:
	if not _split_layout_active() or _stairs == null:
		return
	var landing := int(_split_plan["landing"])
	var rejoin := int(_split_plan["rejoin"])
	for step in range(landing + 1, rejoin):
		if _hidden_landing_steps.has(step):
			continue
		if not _stairs.is_step_hidden(step):
			_stairs.hide_step(step)

func _clear_roots() -> void:
	if _stairs:
		for step in _hidden_landing_steps:
			_stairs.show_step(step)
		_hidden_landing_steps.clear()
		_stairs.reclaim_segment_steps(_segments, _roots)
	_free_split_previews()
	_split_arch_materials.clear()
	_split_reward.clear()
	_split_flash_light = null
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
	if stream_all_content_for_debug:
		for i in _segments.size():
			if bool(_segments[i]["split_path"]) and _split_committed \
					and int(_segments[i]["split_side"]) != _split_choice:
				continue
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
				# Load ahead from the full chain, even though the route record
				# itself only grows when the player actually reaches a segment.
				if step >= int(_segments[current_index]["end"]) \
						- load_ahead_steps:
					var next_index := _segment_index_for_step(
						int(_segments[current_index]["end"]) + 1)
					if next_index >= 0:
						desired.append(next_index)
		else:
			desired.append(int(_segments[0]["index"]))
		if _split_layout_active() and not _split_committed:
			var landing := int(_split_plan["landing"])
			var rejoin := int(_split_plan["rejoin"])
			if step >= landing - load_ahead_steps \
					and step <= rejoin + load_ahead_steps:
				if _split_landing_index >= 0 \
						and not desired.has(_split_landing_index):
					desired.append(_split_landing_index)
				for side: int in [SplitSide.LEFT, SplitSide.RIGHT]:
					var indices: Array = _split_path_indices.get(side, [])
					for raw in indices:
						if not desired.has(int(raw)):
							desired.append(int(raw))
	desired.sort()
	_current_index = current if current >= 0 else 0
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
	if changed:
		_stairs.refresh_window()

func _load_segment_content(index: int) -> void:
	if index < 0 or index >= _segments.size() or _spawner == null:
		return
	var segment: Dictionary = _segments[index]
	if bool(segment["split_path"]) and not _split_committed:
		return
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

# --- Split content --------------------------------------------------------

## Unloaded segment roots are detached from the World but still alive until the
## next load. Free them on exit; otherwise every detached root (and its stair
## nodes) is reported as a leaked instance when the game closes.
func _exit_tree() -> void:
	for root in _roots:
		if root != null and is_instance_valid(root) and root.get_parent() == null:
			root.free()
	for preview in _split_preview_steps:
		if preview != null and is_instance_valid(preview) \
				and preview.get_parent() == null:
			preview.free()
	_roots.clear()
	_loaded.clear()
	_loaded_indices.clear()
	_split_preview_steps.clear()

func _build_split_reward(side: int) -> void:
	_split_reward.clear()
	_split_reward_used = false
	_split_reward_revealed = false
	_split_flash_light = null
	if not _split_layout_active() or _stairs == null:
		return
	var indices: Array = _split_path_indices.get(side, [])
	if indices.size() < 2:
		return
	var index := int(indices[1])
	var root := _roots[index] if index < _roots.size() else null
	if root == null:
		return
	var segment: Dictionary = _segments[index]
	var end := int(segment["end"])
	var start := int(segment["start"])
	var node := _stairs.get_step_node(end)
	if node == null:
		return
	var local := _path_step_local(end, start)
	var box := node.mesh as BoxMesh
	var block_height := box.size.y if box else Stairs.STEP_BLOCK_HEIGHT
	var top := local.y + block_height * 0.5
	var safe_side := int(_split_plan.get("safe_side", -1))
	var reward_type := "rest" if side == safe_side \
		else str(_split_plan.get("risky_reward", "treasure"))
	var nodes: Array[Node] = []
	if reward_type == "rest":
		var reward := RewardFactory.build_rest(root, end, 0.0, top, local.z,
			split_rest_spot_radius, split_rest_spot_height,
			split_rest_spot_light_energy, split_rest_spot_light_range,
			split_rest_spot_light_color)
		nodes.append(reward["stone"])
		nodes.append(reward["rest_light"])
		_split_reward = {
			"type": "rest",
			"step": end,
			"side": side,
			"stone": reward["stone"],
			"light": reward["rest_light"],
		}
	else:
		var reward := RewardFactory.build_treasure(root, end, 0.0, top,
			local.z, Stairs.STEP_WIDTH, split_treasure_size,
			split_treasure_color, split_treasure_emission)
		nodes.append(reward["cube"])
		nodes.append(reward["ledge"])
		_split_reward = {
			"type": "treasure",
			"step": end,
			"side": side,
			"cube": reward["cube"],
			"ledge": reward["ledge"],
			"material": reward["cube_material"],
		}
	_set_split_reward_visible(false)

func _set_split_reward_visible(value: bool) -> void:
	if _split_reward.is_empty():
		return
	for key in ["stone", "light", "cube", "ledge"]:
		var node = _split_reward.get(key)
		if node is Node3D and is_instance_valid(node):
			(node as Node3D).visible = value
	_split_reward_revealed = value

func _update_split_reward(step: int) -> void:
	if not _split_committed or _split_reward.is_empty():
		return
	var end := int(_split_reward.get("step", 0))
	# Only the end of the chosen path (and the shared rejoin just after it) can
	# collect the reward. A teleport that skips the whole split must not pop the
	# rest/treasure notice much later on the shared route.
	var last_chance := int(_split_plan.get("rejoin", end + 1)) + 1
	if step > last_chance:
		return
	if not _split_reward_used and not _split_reward_revealed \
			and step >= end - split_reward_reveal_steps:
		_set_split_reward_visible(true)
	if not _split_reward_used and step >= end:
		_collect_split_reward()

func _collect_split_reward() -> void:
	if _split_reward_used or _split_reward.is_empty():
		return
	_split_reward_used = true
	var step := int(_split_reward.get("step", 0))
	if _split_reward.get("type", "") == "rest":
		if _refs:
			if _refs.stamina:
				_refs.stamina.reset_stamina()
			if _refs.darkness:
				_refs.darkness.reset_darkness()
		_set_split_reward_visible(false)
		if _hud:
			_hud.show_rest()
		if _refs and _refs.events:
			_refs.events.rest_spot_reached.emit(step)
		return
	if _refs == null or _refs.upgrades == null:
		return
	var choices: Array[ItemData] = _refs.upgrades.draw_choices(1)
	if choices.is_empty():
		return
	var item: ItemData = choices[0]
	_refs.upgrades.add_item(item)
	_set_split_reward_visible(true)
	_flash_split_treasure()
	if _hud:
		_hud.show_treasure(item.display_name, item.description)
	if _refs.events:
		_refs.events.treasure_collected.emit(step, str(item.id))

func _flash_split_treasure() -> void:
	var cube = _split_reward.get("cube")
	var material = _split_reward.get("material")
	if not (cube is MeshInstance3D) or not is_instance_valid(cube):
		return
	if material is StandardMaterial3D:
		(material as StandardMaterial3D).emission_energy_multiplier = 5.5
	var light := OmniLight3D.new()
	light.light_color = split_treasure_flash_color
	light.light_energy = split_treasure_flash_energy
	light.omni_range = split_treasure_flash_range
	light.shadow_enabled = false
	add_child(light)
	light.global_position = (cube as Node3D).global_position \
		+ Vector3(0.0, 0.2, 0.0)
	_split_flash_light = light
	var tween := create_tween()
	_split_flash_tween = tween
	tween.tween_property(light, "light_energy", 0.0, 0.35)
	tween.tween_callback(light.queue_free)
	var flash := create_tween()
	flash.tween_property(cube, "scale", Vector3.ONE * 1.65, 0.10)
	flash.parallel().tween_property(cube, "rotation:y",
		(cube as Node3D).rotation.y + PI, 0.10)
	flash.tween_property(cube, "scale", Vector3.ONE * 0.01, 0.22)
	flash.tween_callback(_finish_split_treasure_flash)

func _finish_split_treasure_flash() -> void:
	var cube = _split_reward.get("cube")
	var material = _split_reward.get("material")
	if cube is MeshInstance3D and is_instance_valid(cube):
		(cube as Node3D).visible = false
		(cube as Node3D).scale = Vector3.ONE
	var ledge = _split_reward.get("ledge")
	if ledge is Node3D and is_instance_valid(ledge):
		(ledge as Node3D).visible = false
	if material is StandardMaterial3D:
		(material as StandardMaterial3D).emission_energy_multiplier = 1.6

func _rebuild_after_checkpoint() -> void:
	if _spawner == null:
		return
	if _spawner.has_method("clear_committed_split_entries"):
		_spawner.clear_committed_split_entries()
	var landing := int(_split_plan["landing"])
	var rejoin := int(_split_plan["rejoin"])
	if _spawner.has_method("remove_obstacles_in_range"):
		_spawner.remove_obstacles_in_range(
			maxi(1, landing - segment_end_clear_steps),
			mini(Stairs.STEP_COUNT, rejoin + segment_start_clear_steps))
	_spawner.capture_plan_entries()
	if _spawner.has_method("assign_plan_segments"):
		_spawner.assign_plan_segments(_segments)
	_spawner.release_all_spawned()
	if _remains:
		_remains.detach_all_sites()
	_clear_roots()
	_split_reward.clear()
	_split_reward_used = false
	_split_reward_revealed = false
	_split_choice = -1
	_split_pending = false
	_split_pending_side = 0
	_split_committed = false
	if _split_after_index >= 0 and _split_after_index < _turn_deltas.size():
		_turn_deltas[_split_after_index] = 0.0
	for i in _segments.size():
		_roots.append(_build_segment_root(i))
	_stairs.adopt_segment_steps(_roots, _segments)
	_hide_split_steps()
	_ensure_route_for_step(_stairs.get_player_step())
	_world_segment = -1
	_update_loaded(true)
	_sync_world_for_step(_stairs.get_player_step(), false)
	_end_obstacle_planning()

# --- Gameplay rules ------------------------------------------------------

## Knockback floor: the landing at the start of the player's current segment.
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

func get_landing_center(index: int) -> Vector3:
	if index < 0 or index >= _segments.size():
		return Vector3.ZERO
	var segment: Dictionary = _segments[index]
	return Vector3(0.0,
		(float(segment["start"]) - 1.0) * Stairs.STEP_HEIGHT,
		-(float(segment["start"]) - 1.0) * Stairs.STEP_DEPTH)

## Re-sync the route after a teleport, restart or knockback. Emits no events and
## deliberately does not touch the loaded set: checkpoint rerolls capture the new
## plan before the restart step's segments are reloaded.
func sync_to_step(step: int) -> void:
	if not _built:
		return
	if _split_layout_active() and not _split_committed \
			and step > int(_split_plan["landing"]):
		_ensure_route_for_step(step)
	_world_segment = -1
	_sync_world_for_step(step, false)

## Probe helper: force one split side without synthesising look input.
func debug_choose_split_side(side: int) -> void:
	if not _split_layout_active():
		return
	_split_pending = true
	_split_pending_side = clampi(side, 0, 1)
	_commit_split(_split_pending_side)

## Debug teleport support: if this landing's split was already chosen, put it
## back into the visual-only state so both archways can be chosen again. This is
## a full layout rebuild, not an incremental patch, so the split behaves exactly
## like a split the player has never reached.
func debug_reset_split_for_landing(landing: int) -> bool:
	if not _split_layout_active():
		return false
	if landing != int(_split_plan.get("landing", 0)):
		return false
	if not _split_committed:
		return false
	_rebuild_split_state_for_debug()
	return true

func _rebuild_split_state_for_debug() -> void:
	if _spawner:
		if _spawner.has_method("clear_committed_split_entries"):
			_spawner.clear_committed_split_entries()
		_spawner.release_all_spawned()
	if _remains:
		_remains.detach_all_sites()
	_clear_roots()
	_split_reward.clear()
	_split_reward_used = false
	_split_reward_revealed = false
	_split_flash_light = null
	_split_choice = -1
	_split_pending = false
	_split_pending_side = 0
	_split_committed = false
	if _split_after_index >= 0 and _split_after_index < _turn_deltas.size():
		_turn_deltas[_split_after_index] = 0.0
	for i in _segments.size():
		_roots.append(_build_segment_root(i))
	_stairs.adopt_segment_steps(_roots, _segments)
	if _split_layout_active():
		_hide_split_steps()
	var step := _stairs.get_player_step()
	_ensure_route_for_step(step)
	_world_segment = -1
	_update_loaded(true)
	_sync_world_for_step(step, false)
