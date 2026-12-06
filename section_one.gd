class_name SectionOne
extends Node3D
## Section 1 fixed layout.
##
## The break (15), boulder (28) and rock (40) are instances of the same reusable
## obstacle scenes used by ObstacleSpawner. The gap is no longer fixed here; it
## is a random spawner obstacle from step 90 onward. Silhouette, warning arrows,
## beeps and spotlight gating live in the obstacle base.

const BreakScene := preload("res://obstacles/breaking_step.tscn")
const BoulderScene := preload("res://obstacles/swinging_boulder.tscn")
const RockScene := preload("res://obstacles/falling_rock.tscn")

@export_group("Breaking step")
@export var break_step := 15
@export var break_drop_delay := 1.2
@export var break_knockback := 5
@export var break_stamina_loss := 30.0
@export var break_restore_delay := 0.6

@export_group("Swinging boulder")
@export var boulder_step := 28
@export var boulder_swing_period := 3.6
@export var boulder_swing_angle_deg := 60.0
@export var boulder_rope_length := 4.0
@export var boulder_hit_angle_deg := 10.0
@export var boulder_warning_lead := 1.5
@export var boulder_knockback := 5
@export var boulder_stamina_loss := 25.0

@export_group("Falling rock")
@export var rock_step := 40
@export var rock_trigger_range := 3
@export var rock_fall_delay := 1.4
@export var rock_fall_time := 1.4
@export var rock_pebble_count := 16
@export var rock_pebble_size := 0.065
@export var rock_hang_height := 6.0
@export var rock_knockback := 5
@export var rock_stamina_loss := 30.0

@export_group("Obstacle silhouettes")
@export_range(0.0, 1.0, 0.01) var silhouette_strength := 0.16
@export_range(0, 12, 1) var silhouette_distance_steps := 6

@export_group("Wet steps")
## Steps that count as wet for the big-step slip check.
@export var wet_step_indices: Array[int] = []

@export_group("Warnings")
@export var beep_hz := 880.0
@export var beep_duration := 0.12

@export_group("References")
@export var main_path: NodePath
@export var stairs_path: NodePath
@export var upgrades_path: NodePath
@export var right_arrow_path: NodePath
@export var top_arrow_path: NodePath

var _main: GameHost
var _stairs: Stairs
var _upgrades: Upgrades
var _right_arrow: WarningCurves
var _top_arrow: WarningCurves
var _fixed_obstacles: Array[Obstacle] = []

func _ready() -> void:
	_main = get_node_or_null(main_path) as GameHost
	_stairs = get_node_or_null(stairs_path) as Stairs
	_upgrades = get_node_or_null(upgrades_path) as Upgrades
	_right_arrow = get_node_or_null(right_arrow_path) as WarningCurves
	_top_arrow = get_node_or_null(top_arrow_path) as WarningCurves

	_spawn_breaking_step()
	_spawn_boulder()
	_spawn_rock()

func _spawn_breaking_step() -> void:
	var obstacle := BreakScene.instantiate() as BreakingStep
	obstacle.break_drop_delay = break_drop_delay
	obstacle.break_knockback = break_knockback
	obstacle.break_stamina_loss = break_stamina_loss
	obstacle.break_restore_delay = break_restore_delay
	_configure_fixed(obstacle, break_step)

func _spawn_boulder() -> void:
	var obstacle := BoulderScene.instantiate() as SwingingBoulder
	obstacle.boulder_swing_period = boulder_swing_period
	obstacle.boulder_swing_angle_deg = boulder_swing_angle_deg
	obstacle.boulder_rope_length = boulder_rope_length
	obstacle.boulder_hit_angle_deg = boulder_hit_angle_deg
	obstacle.boulder_warning_lead = boulder_warning_lead
	obstacle.boulder_knockback = boulder_knockback
	obstacle.boulder_stamina_loss = boulder_stamina_loss
	_configure_fixed(obstacle, boulder_step)

func _spawn_rock() -> void:
	var obstacle := RockScene.instantiate() as FallingRock
	obstacle.rock_trigger_range = rock_trigger_range
	obstacle.rock_fall_delay = rock_fall_delay
	obstacle.rock_fall_time = rock_fall_time
	obstacle.rock_pebble_count = rock_pebble_count
	obstacle.rock_pebble_size = rock_pebble_size
	obstacle.rock_hang_height = rock_hang_height
	obstacle.rock_knockback = rock_knockback
	obstacle.rock_stamina_loss = rock_stamina_loss
	_configure_fixed(obstacle, rock_step)

func _configure_fixed(obstacle: Obstacle, step: int) -> void:
	obstacle.beep_hz = beep_hz
	obstacle.beep_duration = beep_duration
	obstacle.configure(
		step, _main, _stairs, _upgrades, _right_arrow, _top_arrow,
		silhouette_strength, silhouette_distance_steps)
	add_child(obstacle)
	_fixed_obstacles.append(obstacle)

## Called by main.gd after a step animation lands.
func on_step_reached(step_count: int) -> void:
	for obstacle in _fixed_obstacles:
		obstacle.update_activity(step_count)
		obstacle.on_step_reached(step_count)

## Big-step wetness hook. The same list drives both behavior and visuals.
func is_step_wet(step_number: int) -> bool:
	return wet_step_indices.has(step_number)

func register_wet_step(step_number: int) -> void:
	if not wet_step_indices.has(step_number):
		wet_step_indices.append(step_number)

func unregister_wet_step(step_number: int) -> void:
	wet_step_indices.erase(step_number)

## Restore all fixed hazard state after a full restart.
func reset_section() -> void:
	for obstacle in _fixed_obstacles:
		obstacle.reset_obstacle()

## Read-only view for the headless regression harness.
func get_fixed_obstacles() -> Array[Obstacle]:
	return _fixed_obstacles
