class_name ObstacleSpawner
extends Node
## Random obstacle spawner for the 1000-step biome.
##
## The run seed is randomized every run. Obstacle type never repeats back to
## back. Obstacle spacing mixes quiet stretches with clusters and tightens with
## height. Shrines get a 5-step clearance. Checkpoint restarts reroll everything
## after the save shrine with a new seed.

const Stairs := preload("res://stairs.gd")
const DEFAULT_SCENES: Array[PackedScene] = [
	preload("res://obstacles/breaking_step.tscn"),
	preload("res://obstacles/swinging_boulder.tscn"),
	preload("res://obstacles/falling_rock.tscn"),
	preload("res://obstacles/small_sliding_rock.tscn"),
	preload("res://obstacles/gap.tscn"),
	preload("res://obstacles/wet_step.tscn"),
	preload("res://obstacles/wind_gust.tscn"),
	preload("res://obstacles/collapsing_stairs.tscn"),
]

@export_group("Wind / boulder separation")
## Fork boulders swing along the stair direction; keep their whole arc clear of
## wind boxes.
@export var fork_wind_boulder_clearance := 17
## Global boulders hang three steps ahead of their marker; a smaller clearance
## keeps their rest position out of the wind box.
@export var wind_boulder_clearance := 8

@export_group("Spawner")
@export var enabled := true
@export var first_step := 55
@export var last_step := 1000
@export var obstacle_scenes: Array[PackedScene] = []
@export var spawn_parent_path: NodePath

@export_group("Spacing")
@export var cluster_gap_start_min := 8
@export var cluster_gap_start_max := 14
@export var cluster_gap_top_min := 4
@export var cluster_gap_top_max := 8
@export_range(0.0, 1.0, 0.01) var quiet_chance := 0.35
@export var quiet_gap_min := 10
@export var quiet_gap_max := 20
@export var shrine_clearance_steps := 5

@export_group("Wet runs")
@export var wet_run_min := 4
@export var wet_run_max := 8

@export_group("Small sliding rocks")
## From this step, a small sliding rock spawn may become a two-lane cluster.
@export var small_sliding_rock_cluster_from_step := 200
@export_range(0.0, 1.0, 0.01) var small_sliding_rock_cluster_chance := 0.35

@export_group("Forks")
## Full-width obstacles stay this far from a fork range, so the entrance and
## rejoin are always clear and nothing straddles the wall.
@export var fork_clearance := 4
## No path obstacles in the first five steps after the split...
@export var fork_path_entry_clear := 5
## ...or in the last two steps before the rejoin.
@export var fork_path_exit_clear := 2
## Empty steps required between two obstacles inside a fork path.
@export var fork_path_min_gap := 1

@export_group("Gaps")
## Relative spawn weight for the single-missing-stair scene.
@export_range(1.0, 8.0, 0.1) var gap_spawn_weight := 3.0
## Empty steps required after a gap before another obstacle may spawn.
@export var gap_clearance_after := 4
## Empty steps required before a gap.
@export var gap_clearance_before := 2
## Gaps must stay at least this far from a shrine.
@export var gap_shrine_clearance := 5

const WET_PATH := "res://obstacles/wet_step.tscn"
const GAP_PATH := "res://obstacles/gap.tscn"
const SMALL_SLIDING_ROCK_PATH := "res://obstacles/small_sliding_rock.tscn"

@export_group("Difficulty")
@export var section_length := 70
## Obstacle density stops ramping at this height.
@export var difficulty_cap_step := 500
@export_range(0.0, 1.0, 0.01) var darkness_speed_per_section := 0.08
## Darkness keeps ramping past this step, but at the slower late rate.
@export var darkness_late_ramp_step := 500
@export_range(0.0, 1.0, 0.01) var darkness_late_speed_per_section := 0.04

@export_group("References")
@export_node_path("Node") var main_path: NodePath
@export_node_path("Node") var refs_path: NodePath
@export_node_path("Node") var section_path: NodePath
@export_node_path("Node") var shrine_path: NodePath
@export_node_path("Node") var segments_path: NodePath

@export_group("Obstacle silhouettes")
@export_range(0.0, 1.0, 0.01) var silhouette_strength := 0.16
@export_range(0, 12, 1) var silhouette_distance_steps := 6

var run_seed := 0
var _rng := RandomNumberGenerator.new()
var _main: GameHost
var _refs: GameRefs
var _section: SectionOne
var _fork: ForkManager
var _context: HazardContext
var _stairs: Stairs
var _upgrades: Upgrades
var _right_arrow: WarningCurves
var _top_arrow: WarningCurves
var _shrine: Shrine
var _segments: SegmentManager
var _darkness: Darkness
var _spawned: Array[Obstacle] = []
## The full run plan survives segment unloads. Nodes are recreated from these
## entries when their segment becomes current again.
var _plan_entries: Array[Dictionary] = []
var _scenes: Array[PackedScene] = []
## Per scene file: min_spawn_step and the reserved-range offsets. Obstacle scenes
## never change these at runtime, so a probe instance is only ever built once.
var _scene_info: Dictionary = {}
var _last_scene_path := ""
var _shrine_steps: Array[int] = []
var _covered_until := -1
var _reserved_ranges: Array[Vector2i] = []
var _gap_ranges: Array[Vector2i] = []
var _frozen := false
## fork index -> {"left": count, "right": count}
var _fork_obstacle_counts: Dictionary = {}
## Split-path obstacle plans. They are planned for both sides but stay entries
## until the player chooses an archway; only the chosen side is instantiated.
var _split_plan_entries: Dictionary = {}
var _committed_split_wet_steps: Array[int] = []

func _ready() -> void:
	_rng.randomize()
	run_seed = _rng.seed
	_main = get_node_or_null(main_path) as GameHost
	_refs = get_node_or_null(refs_path) as GameRefs
	_section = get_node_or_null(section_path) as SectionOne
	_fork = _refs.fork as ForkManager
	_stairs = _refs.stairs
	_upgrades = _refs.upgrades
	_right_arrow = _refs.warning_curves
	_top_arrow = _refs.warning_curves
	_shrine = get_node_or_null(shrine_path) as Shrine
	_segments = get_node_or_null(segments_path) as SegmentManager
	_darkness = _refs.darkness
	_context = HazardContext.new()
	_context.main = _main
	_context.stairs = _stairs
	_context.upgrades = _upgrades
	_context.warning_curves = _refs.warning_curves
	_context.spotlight = _refs.spotlight
	_context.wind_notice = _refs.wind_notice
	_context.wind_timer = _refs.wind_timer
	_context.fork = _fork
	_context.is_step_wet = _section.is_step_wet
	_context.is_step_wet_for_side = _section.is_step_wet_for_side
	if _shrine:
		_shrine_steps.assign(_shrine.get_shrine_steps())
	_scenes = obstacle_scenes if not obstacle_scenes.is_empty() else DEFAULT_SCENES
	_cache_scene_info()
	if enabled:
		spawn_plan.call_deferred()

# --- Plan / spawning ------------------------------------------------------

func spawn_plan() -> void:
	_spawn_from(first_step)

## Read the spawn requirements of every scene once instead of instantiating a
## probe for each scene at every spawn slot. `get_reserved_range()` is always
## the step number plus a constant offset, so caching it at step 0 is exact.
func _cache_scene_info() -> void:
	_scene_info.clear()
	for scene in _scenes:
		var path := scene.resource_path
		if _scene_info.has(path):
			continue
		var probe := scene.instantiate() as Obstacle
		var min_step := probe.min_spawn_step
		var low := 0
		var high := 0
		probe.step_number = 0
		var reserved := probe.get_reserved_range()
		low = reserved.x
		high = reserved.y
		probe.free()
		_scene_info[path] = {"min_step": min_step, "low": low, "high": high}

func _spawn_from(from_step: int) -> void:
	if not enabled or _scenes.is_empty():
		return
	# The split landing must be known before the obstacle plan so its two paths
	# can get their own plans. Geometry origins are filled in by SegmentManager.
	if _segments and _segments.has_method("prepare_split"):
		_segments.prepare_split(run_seed)
	if from_step > first_step and _segments:
		_segments.begin_obstacle_planning()
	var parent := get_node_or_null(spawn_parent_path)
	if parent == null:
		parent = get_parent()
	if parent == null:
		return
	_covered_until = -1
	_reserved_ranges.clear()
	_gap_ranges.clear()
	_plan_entries.clear()
	for obstacle in _spawned:
		_reserved_ranges.append(obstacle.get_reserved_range())
		if obstacle.scene_file_path == GAP_PATH:
			_gap_ranges.append(obstacle.get_reserved_range())

	# Keep the original 1-500 gap/placement RNG pairing: build and place the
	# capped section first, then extend. Otherwise generating the whole 1000-step
	# plan up front would shift the placement stream for the first biome.
	var chunks: Array[Vector2i] = []
	if from_step <= difficulty_cap_step:
		chunks.append(Vector2i(from_step,
			mini(difficulty_cap_step, last_step)))
		if last_step > difficulty_cap_step:
			chunks.append(Vector2i(difficulty_cap_step + 1, last_step))
	else:
		chunks.append(Vector2i(from_step, last_step))
	for chunk in chunks:
		for step in _build_plan(chunk.x, chunk.y):
			_place_plan_step(step, parent)

	# Fork paths have their own safe/risky rules and stay inside their path.
	_spawn_fork_obstacles(parent, from_step)
	# Split paths are planned as entries only; either side may be chosen.
	_plan_split_obstacles()
	_rebuild_fork_counts()

	# Wake the obstacles that are already close to the player (a checkpoint reroll
	# spawns next to them) and keep the distant ones asleep.
	var player_step := _main.get_step_count() if _main else 0
	for obstacle in _spawned:
		obstacle.update_activity(player_step)
	_apply_frozen()
	if _refs and _refs.events:
		_refs.events.obstacles_planned.emit(run_seed, from_step)

func _place_plan_step(step: int, parent: Node) -> void:
	if _near_landing(step):
		return
	if step <= _covered_until or _in_reserved(step):
		return
	var scene := _pick_scene(step)
	if scene == null:
		return
	if scene.resource_path == SMALL_SLIDING_ROCK_PATH:
		var small_count := _place_small_sliding_rocks(scene, step, parent)
		if small_count > 0:
			_last_scene_path = scene.resource_path
			_covered_until = step
			_reserved_ranges.append(Vector2i(step, step))
		return
	var is_wet := scene.resource_path == WET_PATH
	if is_wet and _wet_fit_length(step) < wet_run_min:
		scene = _pick_scene(step, WET_PATH)
		if scene == null:
			return
		is_wet = false
	if is_wet:
		var run_length := mini(_rng.randi_range(wet_run_min, wet_run_max),
			_wet_fit_length(step))
		var placed := _place_wet_run(scene, step, run_length, parent)
		if placed > 0:
			_last_scene_path = scene.resource_path
			_covered_until = step + placed - 1
			_reserved_ranges.append(Vector2i(step, step + placed - 1))
		return
	var obstacle := scene.instantiate() as Obstacle
	obstacle.configure(
		step, _context, silhouette_strength, silhouette_distance_steps)
	parent.add_child(obstacle)
	_spawned.append(obstacle)
	var obstacle_range := _scene_range_at(obstacle, step)
	_reserved_ranges.append(obstacle_range)
	if scene.resource_path == GAP_PATH:
		_gap_ranges.append(obstacle_range)
	_last_scene_path = scene.resource_path

func _build_plan(from_step: int, to_step: int = last_step) -> Array[int]:
	var steps: Array[int] = []
	var step := maxi(from_step, first_step)
	while step <= to_step:
		if _near_landing(step):
			step += 1
			continue
		if _near_shrine(step):
			step += 1
			continue
		if _fork and _fork.is_near_fork(step, fork_clearance):
			step += 1
			continue
		steps.append(step)
		var t := clampf(float(step - first_step) / maxf(1.0, float(difficulty_cap_step - first_step)), 0.0, 1.0)
		if _rng.randf() < quiet_chance:
			step += _rng.randi_range(quiet_gap_min, quiet_gap_max)
		else:
			var gap_min := int(lerpf(cluster_gap_start_min, cluster_gap_top_min, t))
			var gap_max := int(lerpf(cluster_gap_start_max, cluster_gap_top_max, t))
			step += _rng.randi_range(mini(gap_min, gap_max), maxi(gap_min, gap_max))
	return steps

func _near_shrine(step: int) -> bool:
	for shrine_step in _shrine_steps:
		if absi(step - shrine_step) <= shrine_clearance_steps:
			return true
	return false

func _pick_scene(step: int, excluded_path := "") -> PackedScene:
	var eligible: Array[PackedScene] = []
	for scene in _scenes:
		if scene.resource_path == excluded_path:
			continue
		var info: Dictionary = _scene_info.get(scene.resource_path, {})
		if info.is_empty():
			continue
		if int(info["min_step"]) > step:
			continue
		if scene.resource_path == _last_scene_path:
			continue
		var reserved := Vector2i(step + int(info["low"]), step + int(info["high"]))
		if _range_blocked(reserved):
			continue
		if scene.resource_path == GAP_PATH and _gap_clearance_blocked(step):
			continue
		if _wind_boulder_blocked(_scene_name(scene), step, -1):
			continue
		eligible.append(scene)
	if eligible.is_empty():
		return null
	var total_weight := 0.0
	for scene in eligible:
		total_weight += gap_spawn_weight if scene.resource_path == GAP_PATH else 1.0
	if total_weight <= 0.0:
		return null
	var roll := _rng.randf() * total_weight
	for scene in eligible:
		roll -= gap_spawn_weight if scene.resource_path == GAP_PATH else 1.0
		if roll <= 0.0:
			return scene
	return eligible[eligible.size() - 1]

func _scene_range_at(instance: Obstacle, step: int) -> Vector2i:
	return instance.get_reserved_range()

func _near_landing(step: int) -> bool:
	return _segments != null and _segments.is_step_near_landing(step)

func _range_blocked(reserved: Vector2i) -> bool:
	if _segments and _segments.is_range_near_landing(reserved):
		return true
	for existing in _reserved_ranges:
		if reserved.x <= existing.y and existing.x <= reserved.y:
			return true
	# A gap keeps its before/after clearance free of every obstacle.
	for gap in _gap_ranges:
		if reserved.x <= gap.y + gap_clearance_after \
				and reserved.y >= gap.x - gap_clearance_before:
			return true
	for step in range(reserved.x, reserved.y + 1):
		if _near_shrine(step):
			return true
	if _fork and _fork.range_overlaps_fork(reserved, fork_clearance):
		return true
	return false

## A candidate gap must also keep its own clearance free of obstacles that
## were already placed before it.
func _gap_clearance_blocked(step: int) -> bool:
	if absi(step - _nearest_shrine(step)) <= gap_shrine_clearance:
		return true
	if _fork and _fork.is_near_fork(step, fork_clearance + gap_clearance_before):
		return true
	var low := step - gap_clearance_before
	var high := step + gap_clearance_after
	for existing in _reserved_ranges:
		if low <= existing.y and existing.x <= high:
			return true
	return false

func _step_in_gap_clearance(step: int) -> bool:
	for gap in _gap_ranges:
		if step >= gap.x - gap_clearance_before \
				and step <= gap.y + gap_clearance_after:
			return true
	return false

func _nearest_shrine(step: int) -> int:
	var nearest := -100000
	var best := 100000
	for shrine_step in _shrine_steps:
		var distance := absi(step - shrine_step)
		if distance < best:
			best = distance
			nearest = shrine_step
	return nearest

func _in_reserved(step: int) -> bool:
	for reserved in _reserved_ranges:
		if step >= reserved.x and step <= reserved.y:
			return true
	return false

func _wet_fit_length(start_step: int) -> int:
	var length := 0
	var limit_step := difficulty_cap_step if start_step <= difficulty_cap_step \
		else last_step
	for offset in wet_run_max:
		var step := start_step + offset
		if step > limit_step or _near_landing(step) \
				or _near_shrine(step) or _in_reserved(step) \
				or _step_in_gap_clearance(step):
			break
		if _fork and _fork.is_near_fork(step, fork_clearance):
			break
		length += 1
	return length

func _place_wet_run(scene: PackedScene, start_step: int, length: int, parent: Node) -> int:
	var placed := 0
	for offset in length:
		var step := start_step + offset
		if _near_landing(step):
			break
		var step_node := _stairs.get_step_node(step) if _stairs else null
		if step_node == null or step_node.mesh == null:
			continue
		if _section:
			_section.register_wet_step(step)
		var wet := scene.instantiate() as Obstacle
		wet.configure(
			step, _context, silhouette_strength, silhouette_distance_steps)
		parent.add_child(wet)
		_spawned.append(wet)
		placed += 1
	return placed

func _place_small_sliding_rocks(scene: PackedScene, step: int, parent: Node) -> int:
	var lanes: Array[int] = []
	if step >= small_sliding_rock_cluster_from_step \
			and _rng.randf() < small_sliding_rock_cluster_chance:
		var pool: Array[int] = [0, 1, 2]
		for i in range(pool.size() - 1, 0, -1):
			var j := _rng.randi_range(0, i)
			var swap := pool[i]
			pool[i] = pool[j]
			pool[j] = swap
		lanes = [pool[0], pool[1]]
	else:
		lanes = [_rng.randi_range(0, 2)]
	for lane in lanes:
		var rock := scene.instantiate() as SmallSlidingRock
		rock.configure(
			step, _context, silhouette_strength, silhouette_distance_steps)
		rock.target_lane = lane
		parent.add_child(rock)
		_spawned.append(rock)
	return lanes.size()

# --- Fork paths -----------------------------------------------------------

## Build each fork path from its own rule set. Global obstacles are kept out of
## the fork range; these obstacles are placed inside one path and never cross
## the wall.
func _spawn_fork_obstacles(parent: Node, from_step: int) -> void:
	if _fork == null:
		return
	var forks := _fork.get_forks()
	for index in forks.size():
		var fork: Dictionary = forks[index]
		var end := int(fork["end"])
		if end < from_step:
			continue
		_spawn_fork_path(index, fork, 0, int(fork["left_type"]), parent, from_step)
		_spawn_fork_path(index, fork, 1, int(fork["right_type"]), parent, from_step)

func _spawn_fork_path(index: int, fork: Dictionary, side: int, path_type: int,
		parent: Node, from_step: int) -> void:
	var rules: Dictionary = _fork.get_path_rules(path_type)
	var allowed: Array = rules["obstacle_types"]
	var spacing_min := int(rules["spacing_min"])
	var spacing_max := int(rules["spacing_max"])
	var start := int(fork["start"])
	var end := int(fork["end"])
	var first := start + fork_path_entry_clear
	var last := end - fork_path_exit_clear
	var step := maxi(first, from_step + 1)
	var last_name := ""
	while step <= last:
		# Only this path's obstacles block this path. The other side of the wall
		# may use the same steps.
		if _path_reserved(index, side, step):
			step += 1
			continue
		var preferred := ""
		var spacing := _rng.randi_range(spacing_min, spacing_max)
		# Harder, deliberate combinations on the risky path: wet then gap, and
		# sliding rock during a wind gust. Both remain passable with a big
		# stride, a brace or a hit.
		if path_type == ForkManager.PathType.RISKY \
				and _rng.randf() < _fork.risky_combo_chance:
			if last_name == "wet_step":
				spacing = 2
				preferred = "gap"
			elif last_name == "wind_gust":
				spacing = mini(4, spacing)
				preferred = "small_sliding_rock"
		var scene := _pick_fork_scene(index, side, step, allowed, last_name,
			start, end, preferred)
		if scene == null:
			step += 1
			continue
		_place_fork_obstacle(scene, step, side, parent)
		last_name = _scene_name(scene)
		step += spacing

func _pick_fork_scene(index: int, side: int, step: int, allowed: Array,
		last_name: String, start: int, end: int,
		preferred: String = "") -> PackedScene:
	var candidates: Array[PackedScene] = []
	for type_name in allowed:
		var scene := _scene_for_name(str(type_name))
		if scene == null:
			continue
		var info: Dictionary = _scene_info.get(scene.resource_path, {})
		if info.is_empty():
			continue
		if int(info["min_step"]) > step:
			continue
		var scene_name := _scene_name(scene)
		if scene_name == last_name:
			continue
		var reserved := Vector2i(step + int(info["low"]), step + int(info["high"]))
		# Keep both the settle-in entrance and the pre-rejoin stretch clear.
		if reserved.x < start + fork_path_entry_clear \
				or reserved.y > end - fork_path_exit_clear:
			continue
		if scene_name == "wind_gust" and _wind_too_close(step):
			continue
		if _wind_boulder_blocked(scene_name, step, side):
			continue
		if _path_range_blocked(index, side, reserved):
			continue
		candidates.append(scene)
	if candidates.is_empty():
		return null
	if not preferred.is_empty():
		for scene in candidates:
			if _scene_name(scene) == preferred:
				return scene
	return candidates[_rng.randi_range(0, candidates.size() - 1)]

func _place_fork_obstacle(scene: PackedScene, step: int, side: int,
		parent: Node) -> void:
	var scene_name := _scene_name(scene)
	if scene_name == "wet_step" and _section:
		_section.register_wet_step(step, side)
	var obstacle := scene.instantiate() as Obstacle
	# Configure the context first so configure_path can capture the fork
	# geometry generation; then add_child builds the path-confined visuals.
	obstacle.configure(
		step, _context, silhouette_strength, silhouette_distance_steps)
	obstacle.configure_path(side, _fork.get_side_center_x(side),
		_fork.path_width)
	# Lane-specific obstacles only use lanes that exist inside this path.
	if obstacle is SmallSlidingRock:
		var lanes := _fork.get_path_lanes(side)
		(obstacle as SmallSlidingRock).target_lane = \
			lanes[_rng.randi_range(0, lanes.size() - 1)]
	parent.add_child(obstacle)
	_spawned.append(obstacle)
	_reserved_ranges.append(obstacle.get_reserved_range())

# --- Split paths ----------------------------------------------------------

## Plan both split paths as lightweight entries. Nothing is instantiated until
## the player picks an archway, so the untaken path never carries obstacles.
func _plan_split_obstacles() -> void:
	_split_plan_entries.clear()
	if _segments == null or not _segments.has_split_plan():
		return
	var plan: Dictionary = _segments.get_split_plan()
	if plan.is_empty():
		return
	var landing := int(plan["landing"])
	var rejoin := int(plan["rejoin"])
	var turn := int(plan["turn"])
	var safe_side := int(plan.get("safe_side", -1))
	for side: int in [0, 1]:
		var risky: bool = side != safe_side
		var spacing_min := _segments.split_risky_spacing_min if risky \
			else _segments.split_safe_spacing_min
		var spacing_max := _segments.split_risky_spacing_max if risky \
			else _segments.split_safe_spacing_max
		var types: Array[String] = []
		if risky:
			types.assign(_segments.split_risky_obstacle_types)
		else:
			types.assign(_segments.split_safe_obstacle_types)
		_split_plan_entries[side] = _plan_split_path(landing, rejoin, turn,
			side, spacing_min, spacing_max, types, risky)

func _plan_split_path(landing: int, rejoin: int, turn: int, side: int,
		spacing_min: int, spacing_max: int, types: Array[String],
		risky: bool) -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	var entry_clear := maxi(0, _segments.split_path_entry_clear)
	var exit_clear := maxi(0, _segments.split_path_exit_clear)
	var min_gap := maxi(0, _segments.split_path_min_gap)
	var first := landing + 1 + entry_clear
	var last := rejoin - 1 - exit_clear
	var step := first
	var last_name := ""
	while step <= last:
		if step == turn \
				or _segments.is_range_near_landing(Vector2i(step, step)):
			step += 1
			continue
		var preferred := ""
		var low := maxi(1, spacing_min)
		var high := maxi(low, spacing_max)
		var spacing := _rng.randi_range(low, high)
		if risky and _rng.randf() < _segments.split_risky_combo_chance:
			if last_name == "wet_step":
				spacing = 2
				preferred = "gap"
			elif last_name == "wind_gust":
				spacing = mini(4, spacing)
				preferred = "small_sliding_rock"
		var pick := _pick_split_scene(side, step, types, last_name, first,
			last, landing, turn, rejoin, entries, min_gap, preferred)
		if pick.is_empty():
			step += 1
			continue
		var scene: PackedScene = pick["scene"]
		var reserved: Vector2i = pick["reserved"]
		var entry := {
			"scene_path": scene.resource_path,
			"step": step,
			"path_side": -1,
			"target_lane": -1,
			"reserved": reserved,
			"split_side": side,
			"split_stretch": 0 if step < turn else 1,
		}
		if _scene_name(scene) == "small_sliding_rock":
			entry["target_lane"] = _rng.randi_range(0, 2)
		entries.append(entry)
		last_name = _scene_name(scene)
		step += spacing
	return entries

func _pick_split_scene(side: int, step: int, types: Array[String],
		last_name: String, first: int, last: int, landing: int, turn: int,
		rejoin: int, entries: Array[Dictionary], min_gap: int,
		preferred := "") -> Dictionary:
	var candidates: Array[Dictionary] = []
	for type_name in types:
		var scene := _scene_for_name(str(type_name))
		if scene == null:
			continue
		var info: Dictionary = _scene_info.get(scene.resource_path, {})
		if info.is_empty():
			continue
		if int(info["min_step"]) > step:
			continue
		var scene_name := _scene_name(scene)
		if scene_name == last_name:
			continue
		var reserved := Vector2i(step + int(info["low"]),
			step + int(info["high"]))
		if reserved.x < first or reserved.y > last:
			continue
		if reserved.x <= turn + 1 and reserved.y >= turn - 1:
			continue
		# The split landing, the turn landing and the rejoin landing behave like
		# every other landing: no obstacle may sit on or against them.
		var too_close := false
		for landing_step in [landing, turn, rejoin]:
			if reserved.y >= landing_step \
					- _segments.segment_end_clear_steps \
					and reserved.x <= landing_step \
					+ _segments.segment_start_clear_steps:
				too_close = true
				break
		if too_close:
			continue
		if _segments.is_range_near_landing(reserved):
			continue
		if scene_name == "wind_gust" and _wind_too_close(step):
			continue
		if _split_entries_blocked(entries, scene_name, step, reserved,
				min_gap):
			continue
		candidates.append({
			"scene": scene,
			"reserved": reserved,
			"info": info,
		})
	if candidates.is_empty():
		return {}
	if not preferred.is_empty():
		for candidate in candidates:
			if _scene_name(candidate["scene"]) == preferred:
				return candidate
	return candidates[_rng.randi_range(0, candidates.size() - 1)]

func _split_entries_blocked(entries: Array[Dictionary], scene_name: String,
		step: int, reserved: Vector2i, min_gap: int) -> bool:
	for entry in entries:
		var other: Vector2i = entry["reserved"]
		if reserved.x <= other.y + min_gap \
				and other.x <= reserved.y + min_gap:
			return true
		var other_name := str(entry["scene_path"]).get_file().get_basename()
		var other_step := int(entry["step"])
		if scene_name == "wind_gust" and other_name == "swinging_boulder" \
				and absi(step - other_step) < fork_wind_boulder_clearance:
			return true
		if scene_name == "swinging_boulder" and other_name == "wind_gust" \
				and absi(step - other_step) < fork_wind_boulder_clearance:
			return true
	return false

## Called by SegmentManager once an archway is chosen. The entries join the
## normal plan so unload/reload recreates exactly the chosen path's obstacles.
func commit_split_entries(side: int, path_a_id: String,
		path_b_id: String) -> void:
	var entries: Array = _split_plan_entries.get(side, [])
	var turn := int(_segments.get_split_turn_step()) if _segments else 0
	for raw in entries:
		var entry: Dictionary = raw.duplicate(true)
		entry["segment_id"] = path_a_id if int(entry["step"]) < turn \
			else path_b_id
		entry["split_side"] = side
		_plan_entries.append(entry)
		if str(entry["scene_path"]) == WET_PATH and _section:
			_section.register_wet_step(int(entry["step"]))
			if not _committed_split_wet_steps.has(int(entry["step"])):
				_committed_split_wet_steps.append(int(entry["step"]))

## Remove the chosen path's entries and nodes so the split can be re-entered
## after a checkpoint restart before its landing.
func clear_committed_split_entries() -> void:
	for entry in _plan_entries.duplicate():
		if int(entry.get("split_side", -1)) >= 0:
			_plan_entries.erase(entry)
	for obstacle in _spawned.duplicate():
		if not is_instance_valid(obstacle):
			_spawned.erase(obstacle)
			continue
		if int(obstacle.get_meta("split_side", -1)) >= 0:
			_remove_wet_registration(obstacle)
			obstacle.queue_free()
			_spawned.erase(obstacle)
	for step in _committed_split_wet_steps:
		if _section:
			_section.unregister_wet_step(step)
	_committed_split_wet_steps.clear()
	_rebuild_fork_counts()

## Free everything the global plan placed on the split's step range. Those
## steps are replaced by the two path plans, so nothing may leak through.
func remove_obstacles_in_range(from_step: int, to_step: int) -> void:
	for obstacle in _spawned.duplicate():
		if not is_instance_valid(obstacle):
			_spawned.erase(obstacle)
			continue
		var reserved: Vector2i = obstacle.get_reserved_range()
		if reserved.y < from_step or reserved.x > to_step:
			continue
		_remove_wet_registration(obstacle)
		if obstacle.scene_file_path == GAP_PATH:
			obstacle.release_gap_step()
		obstacle.queue_free()
		_spawned.erase(obstacle)
	_rebuild_fork_counts()

func get_split_plan_entries(side: int) -> Array:
	return _split_plan_entries.get(clampi(side, 0, 1), [])

func get_committed_split_entries() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for entry in _plan_entries:
		if int(entry.get("split_side", -1)) >= 0:
			result.append(entry)
	return result

func _path_reserved(index: int, side: int, step: int) -> bool:
	return _path_range_blocked(index, side, Vector2i(step, step))

## Wind boxes and boulder arcs are much larger than their one-step reserved
## ranges. Keep the two obstacle types far apart in the same walking space.
func _wind_boulder_blocked(scene_name: String, step: int, side: int) -> bool:
	if scene_name != "wind_gust" and scene_name != "swinging_boulder":
		return false
	var clearance := fork_wind_boulder_clearance if side >= 0 \
		else wind_boulder_clearance
	for obstacle in _spawned:
		if not is_instance_valid(obstacle):
			continue
		if side >= 0:
			if obstacle.path_side != side:
				continue
		elif obstacle.path_side >= 0:
			continue
		if scene_name == "wind_gust" and obstacle is SwingingBoulder:
			if absi(step - obstacle.step_number) < clearance:
				return true
		elif scene_name == "swinging_boulder" and obstacle is WindGust:
			if absi(step - obstacle.step_number) < clearance:
				return true
	return false

func _path_range_blocked(index: int, side: int, reserved: Vector2i) -> bool:
	if _segments and _segments.is_range_near_landing(reserved):
		return true
	var min_gap := maxi(0, fork_path_min_gap)
	for obstacle in _spawned:
		if not is_instance_valid(obstacle) or obstacle.path_side != side:
			continue
		if _fork.get_fork_index_at(obstacle.step_number) != index:
			continue
		var existing := obstacle.get_reserved_range()
		# Block true range overlaps and ranges that leave fewer than min_gap
		# empty steps between them.
		if reserved.x <= existing.y + min_gap \
				and existing.x <= reserved.y + min_gap:
			return true
	return false

## Wind zones are four steps wide. Keep fork gusts at least nine steps from any
## other gust (global or path) so a one-lane path never becomes unwinnable.
func _wind_too_close(step: int) -> bool:
	for obstacle in _spawned:
		if not is_instance_valid(obstacle):
			continue
		if not str(obstacle.scene_file_path).ends_with("wind_gust.tscn"):
			continue
		if absi(step - obstacle.step_number) < 9:
			return true
	return false

func _scene_for_name(type_name: String) -> PackedScene:
	for scene in _scenes:
		if _scene_name(scene) == type_name:
			return scene
	return null

func _scene_name(scene: PackedScene) -> String:
	return str(scene.resource_path).get_file().get_basename()

func _rebuild_fork_counts() -> void:
	_fork_obstacle_counts.clear()
	if _fork == null:
		return
	for obstacle in _spawned:
		if not is_instance_valid(obstacle) or obstacle.path_side < 0:
			continue
		var index := _fork.get_fork_index_at(obstacle.step_number)
		if index < 0:
			continue
		var fork: Dictionary = _fork.get_fork(index)
		var key := "safe" if obstacle.path_side == int(fork["safe_side"]) else "risky"
		var counts: Dictionary = _fork_obstacle_counts.get(
			index, {"safe": 0, "risky": 0, "total": 0})
		counts[key] = int(counts[key]) + 1
		counts["total"] = int(counts["total"]) + 1
		_fork_obstacle_counts[index] = counts

## Probe report: per-fork safe/risky obstacle counts plus the exported rules.
func get_fork_obstacle_report() -> Dictionary:
	var report := {
		"fork_frequency": _fork.fork_interval if _fork else 0,
		"path_length": _fork.path_length if _fork else 0,
		"total": 0,
		"safe": 0,
		"risky": 0,
		"per_fork": _fork_obstacle_counts.duplicate(true),
	}
	for index in _fork_obstacle_counts:
		var counts: Dictionary = _fork_obstacle_counts[index]
		report["total"] = int(report["total"]) + int(counts["total"])
		report["safe"] = int(report["safe"]) + int(counts["safe"])
		report["risky"] = int(report["risky"]) + int(counts["risky"])
	report["safe_spacing"] = Vector2i(_fork.safe_spacing_min,
		_fork.safe_spacing_max) if _fork else Vector2i.ZERO
	report["risky_spacing"] = Vector2i(_fork.risky_spacing_min,
		_fork.risky_spacing_max) if _fork else Vector2i.ZERO
	report["safe_types"] = _fork.safe_obstacle_types.duplicate() if _fork else []
	report["risky_types"] = _fork.risky_obstacle_types.duplicate() if _fork else []
	report["entry_clear"] = fork_path_entry_clear
	report["exit_clear"] = fork_path_exit_clear
	report["min_gap"] = fork_path_min_gap
	return report

# --- Reseeding / checkpoint reroll ---------------------------------------

## Full new run: remove everything and use a fresh seed.
func reseed_run() -> void:
	if _segments:
		_segments.clear_for_run()
	_clear_all()
	_rng.randomize()
	run_seed = _rng.seed
	_last_scene_path = ""
	_spawn_from(first_step)

## Save-shrine restart: keep obstacles at/before the checkpoint, reroll after.
func reroll_after(checkpoint_step: int) -> void:
	_clear_after(checkpoint_step)
	_rng.randomize()
	run_seed = _rng.seed
	_last_scene_path = _last_scene_path_at_or_before(checkpoint_step)
	_spawn_from(checkpoint_step + 1)

func _clear_all() -> void:
	for obstacle in _spawned:
		_remove_wet_registration(obstacle)
		if obstacle.scene_file_path == GAP_PATH:
			obstacle.release_gap_step()
		obstacle.queue_free()
	_spawned.clear()
	_gap_ranges.clear()
	_fork_obstacle_counts.clear()
	for step in _committed_split_wet_steps:
		if _section:
			_section.unregister_wet_step(step)
	_committed_split_wet_steps.clear()
	_split_plan_entries.clear()

func _clear_after(step: int) -> void:
	var kept: Array[Obstacle] = []
	for obstacle in _spawned:
		if obstacle.step_number > step:
			_remove_wet_registration(obstacle)
			if obstacle.scene_file_path == GAP_PATH:
				obstacle.release_gap_step()
			obstacle.queue_free()
		else:
			kept.append(obstacle)
	_spawned = kept
	_rebuild_fork_counts()

func _remove_wet_registration(obstacle: Obstacle) -> void:
	if obstacle.scene_file_path != "res://obstacles/wet_step.tscn":
		return
	if _section:
		_section.unregister_wet_step(obstacle.step_number, obstacle.path_side)

func _last_scene_path_at_or_before(step: int) -> String:
	var result := ""
	for obstacle in _spawned:
		if obstacle.step_number <= step:
			result = obstacle.scene_file_path
	return result

# --- Step events / difficulty --------------------------------------------

func on_step_reached(step_count: int) -> void:
	var section := get_section_number(step_count)
	var early_sections := get_section_number(darkness_late_ramp_step)
	var speed_multiplier := 1.0 + section * darkness_speed_per_section
	if section > early_sections:
		speed_multiplier = 1.0 + early_sections * darkness_speed_per_section \
			+ (section - early_sections) * darkness_late_speed_per_section
	if _darkness:
		_darkness.set_height_speed_multiplier(speed_multiplier)
	for obstacle in _spawned:
		obstacle.update_activity(step_count)
		obstacle.on_step_reached(step_count)

func get_section_number(step_count: int) -> int:
	return int(step_count / maxi(1, section_length)) + 1

func reset_obstacles() -> void:
	for obstacle in _spawned:
		obstacle.reset_obstacle()

## Freeze every spawned hazard while a menu or the biome-complete screen is up.
func set_frozen(value: bool) -> void:
	_frozen = value
	_apply_frozen()

func _apply_frozen() -> void:
	for obstacle in _spawned:
		obstacle.process_mode = Node.PROCESS_MODE_DISABLED if _frozen \
			else Node.PROCESS_MODE_INHERIT

# --- Deterministic test hooks (tools/verify_run.gd) -----------------------

## Rebuild one simple obstacle at a landing-safe step without touching the RNG
## or any other planned obstacle. Used by SegmentManager after landings exist.
func relocate_obstacle(old: Obstacle, new_step: int) -> Obstacle:
	if old == null or not is_instance_valid(old):
		return null
	var scene := load(old.scene_file_path) as PackedScene
	if scene == null:
		return null
	var parent := old.get_parent()
	if parent == null:
		return null
	var old_range := old.get_reserved_range()
	var replacement := scene.instantiate() as Obstacle
	replacement.configure(new_step, _context, silhouette_strength,
		silhouette_distance_steps)
	parent.add_child(replacement)
	_spawned.erase(old)
	_reserved_ranges.erase(old_range)
	_reserved_ranges.append(replacement.get_reserved_range())
	_spawned.append(replacement)
	parent.remove_child(old)
	old.queue_free()
	return replacement

## Rebuild the whole plan from a known seed without touching gameplay code.
func debug_prepare_run(seed_value: int, from_step: int) -> void:
	if _segments:
		_segments.clear_for_run()
	_rng = RandomNumberGenerator.new()
	_rng.seed = seed_value
	run_seed = seed_value
	_clear_all()
	# The fork layout must be deterministic before the spawner plans path
	# obstacles, so reseed it from the same value.
	if _refs and _refs.fork:
		_refs.fork.debug_prepare_run(seed_value)
	_last_scene_path = ""
	_spawn_from(from_step)

func get_spawned() -> Array[Obstacle]:
	return _spawned

## Snapshot the completed plan after landing relocation. The RNG stream is not
## touched, so unload/reload recreates exactly these obstacles.
func capture_plan_entries() -> void:
	_plan_entries.clear()
	for obstacle in _spawned:
		if not is_instance_valid(obstacle):
			continue
		var entry := {
			"scene_path": str(obstacle.scene_file_path),
			"step": obstacle.step_number,
			"path_side": obstacle.path_side,
			"target_lane": -1,
			"reserved": obstacle.get_reserved_range(),
			"split_side": int(obstacle.get_meta("split_side", -1)),
		}
		if obstacle is SmallSlidingRock:
			entry["target_lane"] = (obstacle as SmallSlidingRock).target_lane
		if obstacle.path_side >= 0:
			entry["path_center_x"] = obstacle.path_center_x
			entry["path_width"] = obstacle.path_width
		_plan_entries.append(entry)

func get_plan_entries() -> Array[Dictionary]:
	return _plan_entries

func assign_plan_segments(segments: Array[Dictionary]) -> void:
	for entry in _plan_entries:
		var step := int(entry["step"])
		var split_side := int(entry.get("split_side", -1))
		entry["segment_id"] = ""
		for segment in segments:
			if step < int(segment["start"]) or step > int(segment["end"]):
				continue
			var is_split_path := bool(segment.get("split_path", false))
			if is_split_path:
				if split_side != int(segment.get("split_side", -1)):
					continue
			elif split_side >= 0:
				continue
			entry["segment_id"] = str(segment["id"])
			break

func get_plan_entries_for_segment(segment_id: String) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for entry in _plan_entries:
		if str(entry.get("segment_id", "")) == segment_id:
			result.append(entry)
	return result

func get_plan_entries_for_step(segment_id: String,
		step: int) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for entry in get_plan_entries_for_segment(segment_id):
		if int(entry["step"]) == step:
			result.append(entry)
	return result

func is_step_reserved_for_segment(segment_id: String, step: int) -> bool:
	for entry in get_plan_entries_for_segment(segment_id):
		var reserved: Vector2i = entry["reserved"]
		if step >= reserved.x and step <= reserved.y:
			return true
	return false

func get_spawned_for_segment(segment_id: String) -> Array[Obstacle]:
	var result: Array[Obstacle] = []
	for obstacle in _spawned:
		if str(obstacle.get_meta("segment_id", "")) == segment_id:
			result.append(obstacle)
	return result

## Free every instantiated obstacle while keeping the captured plan.
func release_all_spawned() -> void:
	for obstacle in _spawned.duplicate():
		if is_instance_valid(obstacle):
			obstacle.queue_free()
	_spawned.clear()
	_fork_obstacle_counts.clear()

func release_spawned_in_range(from_step: int, to_step: int) -> void:
	for obstacle in _spawned.duplicate():
		if not is_instance_valid(obstacle):
			_spawned.erase(obstacle)
			continue
		if obstacle.step_number >= from_step and obstacle.step_number <= to_step:
			obstacle.queue_free()
			_spawned.erase(obstacle)

func instantiate_plan_entry(entry: Dictionary, parent: Node) -> Obstacle:
	var scene := load(str(entry["scene_path"])) as PackedScene
	if scene == null or parent == null:
		return null
	var obstacle := scene.instantiate() as Obstacle
	obstacle.set_meta("segment_id", str(entry.get("segment_id", "")))
	var split_side := int(entry.get("split_side", -1))
	obstacle.set_meta("split_side", split_side)
	obstacle.configure(int(entry["step"]), _context, silhouette_strength,
		silhouette_distance_steps)
	if int(entry["path_side"]) >= 0:
		obstacle.configure_path(int(entry["path_side"]),
			float(entry["path_center_x"]), float(entry["path_width"]))
	if obstacle is SmallSlidingRock and int(entry["target_lane"]) >= 0:
		(obstacle as SmallSlidingRock).target_lane = int(entry["target_lane"])
	parent.add_child(obstacle)
	_spawned.append(obstacle)
	if split_side >= 0 and str(entry["scene_path"]) == WET_PATH \
			and _section:
		_section.register_wet_step(int(entry["step"]))
		if not _committed_split_wet_steps.has(int(entry["step"])):
			_committed_split_wet_steps.append(int(entry["step"]))
	return obstacle

func rebuild_loaded_fork_counts() -> void:
	_rebuild_fork_counts()

## Probe/remains query: is this step inside any obstacle's reserved range?
func is_step_reserved(step: int) -> bool:
	for reserved in _reserved_ranges:
		if step >= reserved.x and step <= reserved.y:
			return true
	return false
