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

@export_group("Obstacle silhouettes")
@export_range(0.0, 1.0, 0.01) var silhouette_strength := 0.16
@export_range(0, 12, 1) var silhouette_distance_steps := 6

var run_seed := 0
var _rng := RandomNumberGenerator.new()
var _main: GameHost
var _refs: GameRefs
var _section: SectionOne
var _context: HazardContext
var _stairs: Stairs
var _upgrades: Upgrades
var _right_arrow: WarningCurves
var _top_arrow: WarningCurves
var _shrine: Shrine
var _darkness: Darkness
var _spawned: Array[Obstacle] = []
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

func _ready() -> void:
	_rng.randomize()
	run_seed = _rng.seed
	_main = get_node_or_null(main_path) as GameHost
	_refs = get_node_or_null(refs_path) as GameRefs
	_section = get_node_or_null(section_path) as SectionOne
	_stairs = _refs.stairs
	_upgrades = _refs.upgrades
	_right_arrow = _refs.warning_curves
	_top_arrow = _refs.warning_curves
	_shrine = get_node_or_null(shrine_path) as Shrine
	_darkness = _refs.darkness
	_context = HazardContext.new()
	_context.main = _main
	_context.stairs = _stairs
	_context.upgrades = _upgrades
	_context.warning_curves = _refs.warning_curves
	_context.spotlight = _refs.spotlight
	_context.wind_notice = _refs.wind_notice
	_context.wind_timer = _refs.wind_timer
	_context.is_step_wet = _section.is_step_wet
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
	var parent := get_node_or_null(spawn_parent_path)
	if parent == null:
		parent = get_parent()
	if parent == null:
		return
	_covered_until = -1
	_reserved_ranges.clear()
	_gap_ranges.clear()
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

	# Wake the obstacles that are already close to the player (a checkpoint reroll
	# spawns next to them) and keep the distant ones asleep.
	var player_step := _main.get_step_count() if _main else 0
	for obstacle in _spawned:
		obstacle.update_activity(player_step)
	_apply_frozen()

func _place_plan_step(step: int, parent: Node) -> void:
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
		if _near_shrine(step):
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

func _range_blocked(reserved: Vector2i) -> bool:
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
	return false

## A candidate gap must also keep its own clearance free of obstacles that
## were already placed before it.
func _gap_clearance_blocked(step: int) -> bool:
	if absi(step - _nearest_shrine(step)) <= gap_shrine_clearance:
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
		if step > limit_step or _near_shrine(step) or _in_reserved(step) \
				or _step_in_gap_clearance(step):
			break
		length += 1
	return length

func _place_wet_run(scene: PackedScene, start_step: int, length: int, parent: Node) -> int:
	var placed := 0
	for offset in length:
		var step := start_step + offset
		var step_node := _stairs.get_child(step - 1) as MeshInstance3D \
			if _stairs and step >= 1 else null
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

# --- Reseeding / checkpoint reroll ---------------------------------------

## Full new run: remove everything and use a fresh seed.
func reseed_run() -> void:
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

func _remove_wet_registration(obstacle: Obstacle) -> void:
	if obstacle.scene_file_path != "res://obstacles/wet_step.tscn":
		return
	if _section:
		_section.unregister_wet_step(obstacle.step_number)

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

## Rebuild the whole plan from a known seed without touching gameplay code.
func debug_prepare_run(seed_value: int, from_step: int) -> void:
	_rng = RandomNumberGenerator.new()
	_rng.seed = seed_value
	run_seed = seed_value
	_clear_all()
	_last_scene_path = ""
	_spawn_from(from_step)

func get_spawned() -> Array[Obstacle]:
	return _spawned
