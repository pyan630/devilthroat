extends Node
## Random obstacle spawner for the 500-step biome.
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
	preload("res://obstacles/gap.tscn"),
	preload("res://obstacles/wet_step.tscn"),
	preload("res://obstacles/wind_gust.tscn"),
	preload("res://obstacles/collapsing_stairs.tscn"),
]

@export_group("Spawner")
@export var enabled := true
@export var first_step := 55
@export var last_step := 500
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

const WET_PATH := "res://obstacles/wet_step.tscn"

@export_group("Difficulty")
@export var section_length := 70
@export_range(0.0, 1.0, 0.01) var darkness_speed_per_section := 0.08

@export_group("References")
@export var main_path: NodePath
@export var stairs_path: NodePath
@export var upgrades_path: NodePath
@export var right_arrow_path: NodePath
@export var top_arrow_path: NodePath
@export var shrine_path: NodePath
@export var darkness_path: NodePath

@export_group("Obstacle silhouettes")
@export_range(0.0, 1.0, 0.01) var silhouette_strength := 0.16
@export_range(0, 12, 1) var silhouette_distance_steps := 6

var run_seed := 0
var _rng := RandomNumberGenerator.new()
var _main: Node
var _stairs: Node3D
var _upgrades: Node
var _right_arrow: Label
var _top_arrow: Label
var _shrine: Node
var _darkness: Node
var _spawned: Array[Node] = []
var _scenes: Array[PackedScene] = []
var _last_scene_path := ""
var _shrine_steps: Array[int] = []
var _covered_until := -1
var _reserved_ranges: Array[Vector2i] = []

func _ready() -> void:
	_rng.randomize()
	run_seed = _rng.seed
	_main = get_node_or_null(main_path)
	_stairs = get_node_or_null(stairs_path) as Node3D
	_upgrades = get_node_or_null(upgrades_path)
	_right_arrow = get_node_or_null(right_arrow_path) as Label
	_top_arrow = get_node_or_null(top_arrow_path) as Label
	_shrine = get_node_or_null(shrine_path)
	_darkness = get_node_or_null(darkness_path)
	if _shrine:
		_shrine_steps.assign(_shrine.call("get_shrine_steps"))
	_scenes = obstacle_scenes if not obstacle_scenes.is_empty() else DEFAULT_SCENES
	if enabled:
		spawn_plan.call_deferred()

# --- Plan / spawning ------------------------------------------------------

func spawn_plan() -> void:
	_spawn_from(first_step)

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
	for obstacle in _spawned:
		_reserved_ranges.append(obstacle.call("get_reserved_range"))

	for step in _build_plan(from_step):
		if step <= _covered_until or _in_reserved(step):
			continue
		var scene := _pick_scene(step)
		if scene == null:
			continue
		var is_wet := scene.resource_path == WET_PATH
		if is_wet and _wet_fit_length(step) < wet_run_min:
			scene = _pick_scene(step, WET_PATH)
			if scene == null:
				continue
			is_wet = false
		if is_wet:
			var run_length := mini(_rng.randi_range(wet_run_min, wet_run_max), _wet_fit_length(step))
			var placed := _place_wet_run(scene, step, run_length, parent)
			if placed > 0:
				_last_scene_path = scene.resource_path
				_covered_until = step + placed - 1
				_reserved_ranges.append(Vector2i(step, step + placed - 1))
			continue
		var obstacle := scene.instantiate()
		obstacle.call("configure",
			step, _main, _stairs, _upgrades, _right_arrow, _top_arrow,
			silhouette_strength, silhouette_distance_steps)
		parent.add_child(obstacle)
		_spawned.append(obstacle)
		_reserved_ranges.append(_scene_range_at(obstacle, step))
		_last_scene_path = scene.resource_path

func _build_plan(from_step: int) -> Array[int]:
	var steps: Array[int] = []
	var step := maxi(from_step, first_step)
	while step <= last_step:
		if _near_shrine(step):
			step += 1
			continue
		steps.append(step)
		var t := clampf(float(step - first_step) / maxf(1.0, float(last_step - first_step)), 0.0, 1.0)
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
		var probe := scene.instantiate()
		var min_step := int(probe.get("min_spawn_step"))
		probe.set("step_number", step)
		var reserved: Vector2i = probe.call("get_reserved_range") \
			if probe.has_method("get_reserved_range") else Vector2i(step, step)
		probe.free()
		if min_step > step:
			continue
		if scene.resource_path == _last_scene_path:
			continue
		if _range_blocked(reserved):
			continue
		eligible.append(scene)
	if eligible.is_empty():
		return null
	return eligible[_rng.randi_range(0, eligible.size() - 1)]

func _scene_range_at(instance: Node, step: int) -> Vector2i:
	if instance.has_method("get_reserved_range"):
		return instance.call("get_reserved_range")
	return Vector2i(step, step)

func _range_blocked(reserved: Vector2i) -> bool:
	for existing in _reserved_ranges:
		if reserved.x <= existing.y and existing.x <= reserved.y:
			return true
	for step in range(reserved.x, reserved.y + 1):
		if _near_shrine(step):
			return true
	return false

func _in_reserved(step: int) -> bool:
	for reserved in _reserved_ranges:
		if step >= reserved.x and step <= reserved.y:
			return true
	return false

func _wet_fit_length(start_step: int) -> int:
	var length := 0
	for offset in wet_run_max:
		var step := start_step + offset
		if step > last_step or _near_shrine(step) or _in_reserved(step):
			break
		length += 1
	return length

func _place_wet_run(scene: PackedScene, start_step: int, length: int, parent: Node) -> int:
	var placed := 0
	for offset in length:
		var wet := scene.instantiate()
		wet.call("configure",
			start_step + offset, _main, _stairs, _upgrades, _right_arrow, _top_arrow,
			silhouette_strength, silhouette_distance_steps)
		parent.add_child(wet)
		_spawned.append(wet)
		placed += 1
	return placed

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
		obstacle.queue_free()
	_spawned.clear()

func _clear_after(step: int) -> void:
	var kept: Array[Node] = []
	for obstacle in _spawned:
		if int(obstacle.get("step_number")) > step:
			_remove_wet_registration(obstacle)
			obstacle.queue_free()
		else:
			kept.append(obstacle)
	_spawned = kept

func _remove_wet_registration(obstacle: Node) -> void:
	if obstacle.scene_file_path != "res://obstacles/wet_step.tscn":
		return
	var section := _main.get_node_or_null("SectionOne") if _main else null
	if section:
		section.get("wet_step_indices").erase(int(obstacle.get("step_number")))

func _last_scene_path_at_or_before(step: int) -> String:
	var result := ""
	for obstacle in _spawned:
		if int(obstacle.get("step_number")) <= step:
			result = obstacle.scene_file_path
	return result

# --- Step events / difficulty --------------------------------------------

func on_step_reached(step_count: int) -> void:
	var section := get_section_number(step_count)
	if _darkness:
		_darkness.call("set_height_speed_multiplier",
			1.0 + section * darkness_speed_per_section)
	for obstacle in _spawned:
		obstacle.call("on_step_reached", step_count)

func get_section_number(step_count: int) -> int:
	return int(step_count / maxi(1, section_length)) + 1

func reset_obstacles() -> void:
	for obstacle in _spawned:
		obstacle.call("reset_obstacle")
