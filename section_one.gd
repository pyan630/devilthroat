class_name SectionOne
extends Node3D
## Section 1 fixed layout.
##
## Steps 0-55 are the tutorial (see tutorial.gd); section 1 starts after it.
## The break (70), boulder (83) and rock (95) are instances of the same reusable
## obstacle scenes used by ObstacleSpawner. The gap is no longer fixed here; it
## is a random spawner obstacle from step 145 onward. Silhouette, warning arrows,
## beeps and spotlight gating live in the obstacle base.

const BreakScene := preload("res://obstacles/breaking_step.tscn")
const BoulderScene := preload("res://obstacles/swinging_boulder.tscn")
const RockScene := preload("res://obstacles/falling_rock.tscn")

@export_group("Breaking step")
@export var break_step := 70
@export var break_drop_delay := 1.2
@export var break_knockback := 5
@export var break_stamina_loss := 30.0
@export var break_restore_delay := 0.6

@export_group("Swinging boulder")
@export var boulder_step := 83
@export var boulder_swing_period := 3.6
@export var boulder_swing_angle_deg := 60.0
@export var boulder_rope_length := 4.0
@export var boulder_warning_lead := 1.5
@export var boulder_knockback := 5
@export var boulder_stamina_loss := 25.0

@export_group("Falling rock")
@export var rock_step := 95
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
## Path-local wet steps: step -> side bitmask (1 = LEFT, 2 = RIGHT). A step may
## be wet on both paths; it is only wet while the player is on that side.
var wet_step_sides: Dictionary = {}

@export_group("Warnings")
@export var beep_hz := 880.0
@export var beep_duration := 0.12

@export_group("References")
@export_node_path("Node") var main_path: NodePath
@export_node_path("Node") var refs_path: NodePath

var _main: GameHost
var _refs: GameRefs
var _fork: ForkManager
var _context: HazardContext
var _fixed_obstacles: Array[Obstacle] = []
var _segment_loaded := true
var _frozen := false
var _planning_full := false
var _spawn_root: Node3D

func _ready() -> void:
	_main = get_node_or_null(main_path) as GameHost
	_refs = get_node_or_null(refs_path) as GameRefs
	_fork = _refs.fork as ForkManager
	_context = HazardContext.new()
	_context.main = _main
	_context.stairs = _refs.stairs
	_context.upgrades = _refs.upgrades
	_context.warning_curves = _refs.warning_curves
	_context.spotlight = _refs.spotlight
	_context.wind_notice = _refs.wind_notice
	_context.wind_timer = _refs.wind_timer
	if _refs.has_method("is_notice_priority_active"):
		_context.notices_blocked = Callable(_refs, "is_notice_priority_active")
	if _refs.has_method("on_safety_warning"):
		_context.safety_warning = Callable(_refs, "on_safety_warning")
		_context.safety_clear = Callable(_refs, "on_safety_clear")
	_context.fork = _fork
	_context.is_step_wet = is_step_wet
	_context.is_step_wet_for_side = is_step_wet_for_side

	_planning_full = true
	_spawn_breaking_step()
	_spawn_boulder()
	_spawn_rock()
	_planning_full = false

func _spawn_breaking_step() -> void:
	if not _planning_full \
			and (not Features.obstacles or not Features.breaking_steps):
		return
	var obstacle := BreakScene.instantiate() as BreakingStep
	obstacle.break_drop_delay = break_drop_delay
	obstacle.break_knockback = break_knockback
	obstacle.break_stamina_loss = break_stamina_loss
	obstacle.break_restore_delay = break_restore_delay
	_configure_fixed(obstacle, break_step)

func _spawn_boulder() -> void:
	if not _planning_full \
			and (not Features.obstacles or not Features.boulders):
		return
	var obstacle := BoulderScene.instantiate() as SwingingBoulder
	obstacle.boulder_swing_period = boulder_swing_period
	obstacle.boulder_swing_angle_deg = boulder_swing_angle_deg
	obstacle.boulder_rope_length = boulder_rope_length
	obstacle.boulder_warning_lead = boulder_warning_lead
	obstacle.boulder_knockback = boulder_knockback
	obstacle.boulder_stamina_loss = boulder_stamina_loss
	_configure_fixed(obstacle, boulder_step)

func _spawn_rock() -> void:
	if not _planning_full \
			and (not Features.obstacles or not Features.falling_rocks):
		return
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
		step, _context, silhouette_strength, silhouette_distance_steps)
	if _spawn_root and is_instance_valid(_spawn_root):
		_spawn_root.add_child(obstacle)
	else:
		add_child(obstacle)
	_fixed_obstacles.append(obstacle)

## Add a one-off obstacle (the tutorial hit) at `step`. It is not one of the
## fixed obstacles: segments and whispers ignore it, and the caller frees it.
func spawn_extra_obstacle(obstacle: Obstacle, step: int) -> void:
	obstacle.beep_hz = beep_hz
	obstacle.beep_duration = beep_duration
	obstacle.configure(
		step, _context, silhouette_strength, silhouette_distance_steps)
	add_child(obstacle)
	if _frozen:
		obstacle.process_mode = Node.PROCESS_MODE_DISABLED

## Called by main.gd after a step animation lands.
func set_segment_loaded(value: bool) -> void:
	_segment_loaded = value
	for obstacle in _fixed_obstacles:
		if is_instance_valid(obstacle):
			obstacle.process_mode = Node.PROCESS_MODE_DISABLED \
				if value == false or _frozen else Node.PROCESS_MODE_INHERIT

func clear_fixed_obstacles() -> void:
	for obstacle in _fixed_obstacles:
		if is_instance_valid(obstacle):
			obstacle.queue_free()
	_fixed_obstacles.clear()

## Remove handcrafted obstacles that are switched off after the split plan has
## been chosen from the full layout.
func apply_feature_filter() -> void:
	for obstacle in _fixed_obstacles.duplicate():
		var name := str(obstacle.scene_file_path).get_file().get_basename()
		var keep := Features.obstacles
		if keep:
			match name:
				"breaking_step":
					keep = Features.breaking_steps
				"swinging_boulder":
					keep = Features.boulders
				"falling_rock":
					keep = Features.falling_rocks
		if keep:
			continue
		_fixed_obstacles.erase(obstacle)
		obstacle.queue_free()

func rebuild_fixed_obstacles(root: Node3D = null) -> void:
	clear_fixed_obstacles()
	_spawn_root = root
	_spawn_breaking_step()
	_spawn_boulder()
	_spawn_rock()
	_spawn_root = null
	for obstacle in _fixed_obstacles:
		obstacle.process_mode = Node.PROCESS_MODE_DISABLED \
			if _frozen or not _segment_loaded else Node.PROCESS_MODE_INHERIT

func on_step_reached(step_count: int) -> void:
	if not _segment_loaded:
		return
	for obstacle in _fixed_obstacles:
		if is_instance_valid(obstacle):
			obstacle.update_activity(step_count)
			obstacle.on_step_reached(step_count)

## Big-step wetness hook. The same list drives both behavior and visuals.
## A path-local wet step only counts while the player is on that side of the
## fork wall.
func is_step_wet(step_number: int) -> bool:
	if wet_step_sides.has(step_number):
		if _fork == null or _fork.get_active_side() < 0:
			return false
		return (int(wet_step_sides[step_number]) \
			& (1 << _fork.get_active_side())) != 0
	return wet_step_indices.has(step_number)

func is_step_wet_for_side(step_number: int, side: int) -> bool:
	if side >= 0:
		return (int(wet_step_sides.get(step_number, 0)) & (1 << side)) != 0
	return wet_step_indices.has(step_number)

func register_wet_step(step_number: int, side: int = -1) -> void:
	if side >= 0:
		wet_step_sides[step_number] = int(wet_step_sides.get(step_number, 0)) \
			| (1 << side)
		return
	if not wet_step_indices.has(step_number):
		wet_step_indices.append(step_number)

func unregister_wet_step(step_number: int, side: int = -1) -> void:
	if side >= 0:
		var bits := int(wet_step_sides.get(step_number, 0)) & ~(1 << side)
		if bits == 0:
			wet_step_sides.erase(step_number)
		else:
			wet_step_sides[step_number] = bits
		return
	wet_step_indices.erase(step_number)

## Restore all fixed hazard state after a full restart.
func reset_section() -> void:
	if not _segment_loaded:
		return
	for obstacle in _fixed_obstacles:
		if is_instance_valid(obstacle):
			obstacle.reset_obstacle()

## Freeze the fixed hazards while the biome-complete screen is up.
func set_frozen(value: bool) -> void:
	_frozen = value
	# One-off extra obstacles (the tutorial hit) live directly under this node.
	for child in get_children():
		if child is Obstacle and not _fixed_obstacles.has(child):
			child.process_mode = Node.PROCESS_MODE_DISABLED if value \
				else Node.PROCESS_MODE_INHERIT
	if not _segment_loaded:
		return
	for obstacle in _fixed_obstacles:
		if is_instance_valid(obstacle):
			obstacle.process_mode = Node.PROCESS_MODE_DISABLED if value \
				else Node.PROCESS_MODE_INHERIT

## Highest step that holds a fixed section-1 obstacle. Segment 0 must reach
## past it, because the fixed obstacles only load with segment 0.
func get_last_fixed_step() -> int:
	return maxi(break_step, maxi(boulder_step, rock_step))

## Read-only view for the headless regression harness.
func get_fixed_obstacles() -> Array[Obstacle]:
	return _fixed_obstacles
