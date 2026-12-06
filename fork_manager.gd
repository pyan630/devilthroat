class_name ForkManager
extends Node3D
## Path forks for the 1000-step biome.
##
## Every ~100 steps (never within `shrine_clearance` of a shrine) the full-width
## staircase splits into two narrow paths around a rock wall. The player picks a
## side with the normal lane system at the entrance; the choice is locked until
## both paths rejoin at the same height. One path is SAFE (step obstacles only),
## the other RISKY (full obstacle pool, tight spacing) and ends in a glowing
## treasure cube that grants one free random shrine-pool item.
##
## The fork plan is generated from the run seed before ObstacleSpawner plans its
## obstacles. Geometry is cosmetic: the Stairs meshes are untouched, so probes
## and the foot animation outside forks stay identical. Each fork step gets a
## pair of `PathSurface` meshes (one per path) that obstacles can hide for
## path-local gaps, breaking steps and collapses.

const Stairs := preload("res://stairs.gd")

enum Side { LEFT, RIGHT }
enum PathType { SAFE, RISKY }

## Each split path has two lanes: inner and outer.
const PATH_LANE_COUNT := 2

@export_group("Fork frequency")
## Nominal spacing between fork starts.
@export var fork_interval := 100
@export var first_fork_step := 100
## Every path is this many steps long; both paths share the same count.
@export var path_length := 35
## No fork step may be within this many steps of a shrine.
@export var shrine_clearance := 10
## Minimum empty steps between two fork ranges.
@export var fork_gap := 10
## Keep the summit safe: no fork may end this close to the top step.
@export var summit_margin := 20
## How far the look angle must leave straight ahead to pick a side from CENTER.
@export var center_look_deadzone_deg := 0.5

@export_group("Path geometry")
## One path lane is the same width as the main staircase lanes.
@export var path_lane_width := 0.8
@export var wall_width := 0.30
@export var wall_height := 2.4
## Steps on each side used to widen smoothly into the fork and narrow back.
@export var widen_steps := 5
@export var wall_color := Color(0.10, 0.095, 0.085)
@export var path_color := Color(0.56, 0.55, 0.53)
@export var pit_color := Color(0.008, 0.007, 0.006)

@export_group("Treasure")
@export var treasure_size := 0.34
@export var treasure_color := Color(0.95, 0.62, 0.18)
@export var treasure_emission := Color(1.0, 0.52, 0.12)
## The ledge and cube stay hidden until the player is this close to the end of
## the risky path. There is no glow or other hint from the fork itself.
@export var treasure_reveal_steps := 3
@export var treasure_flash_energy := 4.5
@export var treasure_flash_range := 3.5
@export var treasure_flash_color := Color(1.0, 0.62, 0.2)

@export_group("Risky-path resting spot")
## Some risky paths end in a resting spot instead of a treasure.
@export_range(0.0, 1.0, 0.01) var rest_spot_chance := 0.35
@export var rest_spot_radius := 0.55
@export var rest_spot_height := 0.06
@export var rest_spot_light_energy := 0.8
@export var rest_spot_light_range := 2.5
@export var rest_spot_light_color := Color(1.0, 0.68, 0.38)

@export_group("SAFE path rules")
## Clearance between safe-path obstacles, in steps.
@export var safe_spacing_min := 6
@export var safe_spacing_max := 10
## Only step obstacles: breaking step, gap and wet steps.
@export var safe_obstacle_types: Array[String] = [
	"breaking_step", "gap", "wet_step",
]

@export_group("RISKY path rules")
## Tight spacing: an obstacle every 2-4 steps.
@export var risky_spacing_min := 2
@export var risky_spacing_max := 4
## The full obstacle pool is allowed on the risky path.
@export var risky_obstacle_types: Array[String] = [
	"breaking_step", "swinging_boulder", "falling_rock",
	"small_sliding_rock", "gap", "wet_step", "wind_gust",
	"collapsing_stairs",
]
## Chance that a risky-path obstacle is deliberately combined with the next
## obstacle type (wet then gap, wind then sliding rock).
@export_range(0.0, 1.0, 0.01) var risky_combo_chance := 0.5

@export_group("References")
@export_node_path("Node") var refs_path: NodePath
@export_node_path("Node") var stairs_path: NodePath
@export_node_path("Node") var shrine_path: NodePath
@export_node_path("Node") var lanes_path: NodePath
@export_node_path("Node") var upgrades_path: NodePath
@export_node_path("Node") var events_path: NodePath
@export_node_path("Node") var hud_path: NodePath

var run_seed := 0

var _refs: GameRefs
var _stairs: Stairs
var _shrine: Shrine
var _lanes: Node
var _upgrades: Upgrades
var _events: GameEvents
var _hud: HudFeedback

## Derived geometry (refreshed from the exported lane width before each build).
var path_width := 1.6
var path_center := 0.95
var path_inner_x := 0.55
var path_outer_x := 1.35
var fork_total_width := 3.5

var _rng := RandomNumberGenerator.new()
var _forks: Array[Dictionary] = []
var _active_index := -1
var _active_side := -1
var _entered_emitted := false

var _geometry_root: Node3D
## step * 2 + side -> {"surface": MeshInstance3D, "pit": MeshInstance3D}
var _surfaces: Dictionary = {}
## Number of owners currently hiding each path surface. Ref counting lets a
## replaced obstacle release its own hide without uncovering a new obstacle's
## gap on the same step.
var _surface_hidden: Dictionary = {}
## Side wings that widen the marked steps around each fork.
var _wing_nodes: Array[Node] = []
var _flash_tweens: Array[Tween] = []
var _flash_lights: Array[Node] = []
## Incremented whenever the fork geometry is rebuilt. Old obstacles that are
## still queued for deletion use this to avoid touching the new surfaces.
var generation := 0

func _ready() -> void:
	_refs = get_node_or_null(refs_path) as GameRefs
	_stairs = get_node_or_null(stairs_path) as Stairs
	_shrine = get_node_or_null(shrine_path) as Shrine
	_lanes = get_node_or_null(lanes_path) as Node
	_upgrades = get_node_or_null(upgrades_path) as Upgrades
	_events = get_node_or_null(events_path) as GameEvents
	_hud = get_node_or_null(hud_path) as HudFeedback
	# Keep the fork lanes exactly as wide as the main staircase lanes.
	if _lanes:
		var main_lane_width = _lanes.get("lane_width")
		if main_lane_width != null:
			path_lane_width = float(main_lane_width)
	_refresh_dimensions()
	_rng.randomize()
	run_seed = _rng.seed
	_rebuild()

func _process(_delta: float) -> void:
	# Resting spots only become visible when the player's spotlight reaches
	# them, and only while the player is actually inside that risky path.
	if _forks.is_empty():
		return
	for i in _forks.size():
		var fork: Dictionary = _forks[i]
		if str(fork.get("reward_type", "")) != "rest":
			continue
		var stone = fork.get("stone")
		var light = fork.get("rest_light")
		var show := false
		if not bool(fork.get("rest_used", false)) \
				and _active_index == i \
				and _active_side == int(fork["risky_side"]) \
				and stone is Node3D and is_instance_valid(stone):
			show = _is_in_spotlight(stone.global_position)
		if stone is Node3D and is_instance_valid(stone):
			stone.visible = show
		if light is OmniLight3D and is_instance_valid(light):
			light.visible = show

func _is_in_spotlight(world_position: Vector3) -> bool:
	var spotlight: SpotLight3D = _refs.spotlight if _refs else null
	if spotlight == null:
		return false
	var local := spotlight.to_local(world_position)
	var distance := local.length()
	if distance > spotlight.spot_range:
		return false
	if distance < 0.01:
		return true
	var angle := rad_to_deg(local.normalized().angle_to(Vector3(0.0, 0.0, -1.0)))
	return angle <= spotlight.spot_angle

func _refresh_dimensions() -> void:
	path_width = path_lane_width * float(PATH_LANE_COUNT)
	path_center = wall_width * 0.5 + path_width * 0.5
	path_inner_x = wall_width * 0.5 + path_lane_width * 0.5
	path_outer_x = wall_width * 0.5 + path_lane_width \
		* (float(PATH_LANE_COUNT) - 0.5)
	fork_total_width = path_width * 2.0 + wall_width

# --- Plan -----------------------------------------------------------------

func _rebuild() -> void:
	generation += 1
	_plan_forks()
	_build_geometry()
	_clear_active()

func get_generation() -> int:
	return generation

func _plan_forks() -> void:
	_forks.clear()
	var shrine_steps: Array[int] = []
	if _shrine and _shrine.has_method("get_shrine_steps"):
		shrine_steps.assign(_shrine.get_shrine_steps())
	var target := first_fork_step
	var last_end := -1000
	var index := 0
	while target <= Stairs.STEP_COUNT:
		var start := _find_start(target, last_end, shrine_steps)
		if start < 0:
			target += maxi(1, fork_interval)
			continue
		var end := start + path_length - 1
		var safe_side := _rng.randi_range(0, 1)
		var has_rest := _rng.randf() < rest_spot_chance
		var fork := {
			"index": index,
			"start": start,
			"end": end,
			"path_length": path_length,
			"safe_side": safe_side,
			"risky_side": 1 - safe_side,
			"left_type": PathType.SAFE if safe_side == Side.LEFT else PathType.RISKY,
			"right_type": PathType.SAFE if safe_side == Side.RIGHT else PathType.RISKY,
			"reward_type": "rest" if has_rest else "treasure",
			"collected": false,
			"rest_used": false,
		}
		_forks.append(fork)
		index += 1
		last_end = end
		target += maxi(1, fork_interval)
	_ensure_reward_mix()

## Guarantee at least one of each reward when the chance sits strictly between
## 0 and 1, so both endings can be seen in a normal run.
func _ensure_reward_mix() -> void:
	if _forks.is_empty():
		return
	var rest_count := 0
	for fork in _forks:
		if str(fork["reward_type"]) == "rest":
			rest_count += 1
	if rest_spot_chance > 0.0 and rest_count == 0:
		_forks[_rng.randi_range(0, _forks.size() - 1)]["reward_type"] = "rest"
		rest_count += 1
	if rest_spot_chance < 1.0 and rest_count == _forks.size():
		_forks[_rng.randi_range(0, _forks.size() - 1)]["reward_type"] = "treasure"

## Nearest valid start to `target`, preferring forward on a tie. Returns -1 if
## the whole interval is blocked.
func _find_start(target: int, last_end: int, shrine_steps: Array[int]) -> int:
	var radius := maxi(1, fork_interval)
	for delta in radius + 1:
		if delta == 0:
			if _is_valid_start(target, last_end, shrine_steps):
				return target
			continue
		for candidate in [target + delta, target - delta]:
			if _is_valid_start(candidate, last_end, shrine_steps):
				return candidate
	return -1

func _is_valid_start(start: int, last_end: int, shrine_steps: Array[int]) -> bool:
	if start < 20 \
			or start + path_length - 1 > Stairs.STEP_COUNT - summit_margin:
		return false
	if last_end >= 0 and start <= last_end + fork_gap:
		return false
	var end := start + path_length - 1
	for shrine_step in shrine_steps:
		if shrine_step >= start - shrine_clearance \
				and shrine_step <= end + shrine_clearance:
			return false
	return true

# --- Public plan queries --------------------------------------------------

func get_forks() -> Array[Dictionary]:
	return _forks

func get_fork_count() -> int:
	return _forks.size()

func get_fork(index: int) -> Dictionary:
	if index < 0 or index >= _forks.size():
		return {}
	return _forks[index]

func get_fork_index_at(step: int) -> int:
	for i in _forks.size():
		var fork: Dictionary = _forks[i]
		if step >= int(fork["start"]) and step <= int(fork["end"]):
			return i
	return -1

func get_fork_index_starting_at(step: int) -> int:
	for i in _forks.size():
		if int(_forks[i]["start"]) == step:
			return i
	return -1

func get_next_fork(step: int) -> Dictionary:
	for fork in _forks:
		if int(fork["start"]) >= step:
			return fork
	return {}

func is_fork_step(step: int) -> bool:
	return get_fork_index_at(step) >= 0

func is_near_fork(step: int, clearance: int) -> bool:
	for fork in _forks:
		if step >= int(fork["start"]) - clearance \
				and step <= int(fork["end"]) + clearance:
			return true
	return false

func range_overlaps_fork(reserved: Vector2i, clearance: int) -> bool:
	for fork in _forks:
		if reserved.x <= int(fork["end"]) + clearance \
				and reserved.y >= int(fork["start"]) - clearance:
			return true
	return false

func get_path_rules(path_type: int) -> Dictionary:
	if path_type == PathType.SAFE:
		return {
			"spacing_min": safe_spacing_min,
			"spacing_max": safe_spacing_max,
			"obstacle_types": safe_obstacle_types,
		}
	return {
		"spacing_min": risky_spacing_min,
		"spacing_max": risky_spacing_max,
		"obstacle_types": risky_obstacle_types,
	}

## Inner lane index for both paths. Entry always lands on the inner lane.
func get_entry_lane() -> int:
	return 1

func get_path_lane_count() -> int:
	return PATH_LANE_COUNT

func get_path_lanes(side: int) -> Array[int]:
	var lanes: Array[int] = []
	if side == Side.LEFT:
		lanes.append(0)
		lanes.append(1)
	else:
		lanes.append(1)
		lanes.append(2)
	return lanes

func is_lane_in_path(side: int, lane: int) -> bool:
	return lane == _clamp_path_lane(side, lane)

func _clamp_path_lane(side: int, lane: int) -> int:
	if side == Side.LEFT:
		return maxi(0, mini(lane, 1))
	return maxi(1, mini(lane, 2))

## World X for a lane inside a path. LEFT uses lanes 0/1 (outer/inner) and
## RIGHT uses lanes 1/2 (inner/outer).
func get_path_lane_x(side: int, lane: int) -> float:
	var path_lane := _clamp_path_lane(side, lane)
	if side == Side.LEFT:
		return -path_outer_x if path_lane == 0 else -path_inner_x
	return path_outer_x if path_lane == 2 else path_inner_x

## Look-to-change-lane inside a path. Looking outward moves to the outer lane;
## looking inward moves to the inner lane.
func get_path_lane_for_look(side: int, current_lane: int,
		yaw_deg: float) -> int:
	var path_lane := _clamp_path_lane(side, current_lane)
	if yaw_deg > center_look_deadzone_deg:
		return 0 if side == Side.LEFT else 1
	if yaw_deg < -center_look_deadzone_deg:
		return 1 if side == Side.LEFT else 2
	return path_lane

func get_path_lane_name(side: int, lane: int) -> String:
	var path_lane := _clamp_path_lane(side, lane)
	var is_outer := (side == Side.LEFT and path_lane == 0) \
		or (side == Side.RIGHT and path_lane == 2)
	return get_side_name(side) + " " + ("OUTER" if is_outer else "INNER")

func get_side_center_x(side: int) -> float:
	return -path_center if side == Side.LEFT else path_center

func get_side_name(side: int) -> String:
	return "LEFT" if side == Side.LEFT else "RIGHT"

# --- Active fork / side ---------------------------------------------------

func is_path_locked() -> bool:
	return _active_index >= 0

func get_active_index() -> int:
	return _active_index

func get_active_side() -> int:
	return _active_side

func get_active_lane() -> int:
	return _clamp_path_lane(_active_side, get_entry_lane())

func get_active_fork() -> Dictionary:
	if _active_index < 0 or _active_index >= _forks.size():
		return {}
	return _forks[_active_index]

## Choose the side at the entrance from the lane the player is standing in.
## CENTER uses the look direction; straight ahead defaults to LEFT. The entry
## step lands on the inner lane. Once inside, `aim_lane` selects inner/outer.
func resolve_step(from_step: int, to_step: int, current_lane: int,
		aim_lane: int, yaw_deg: float) -> Dictionary:
	if _active_index >= 0 and _active_index < _forks.size():
		var active: Dictionary = _forks[_active_index]
		if to_step <= int(active["end"]) + 1:
			return {
				"side": _active_side,
				"lane": _clamp_path_lane(_active_side, aim_lane),
				"entered": false,
			}
	for i in _forks.size():
		var fork: Dictionary = _forks[i]
		var start := int(fork["start"])
		if to_step >= start and from_step < start:
			var side := _side_from_current(current_lane, yaw_deg)
			_active_index = i
			_active_side = side
			_entered_emitted = false
			return {
				"side": side,
				"lane": get_entry_lane(),
				"entered": true,
			}
	# Landing inside a fork without a resolved entrance (teleport or a probe).
	if _active_index < 0:
		var index := get_fork_index_at(to_step)
		if index >= 0:
			var side := _side_from_current(current_lane, yaw_deg)
			_active_index = index
			_active_side = side
			_entered_emitted = false
			return {
				"side": side,
				"lane": get_entry_lane(),
				"entered": true,
			}
	return {}

## Preview X for the target outline/charging foot just before the path locks.
## Returns NAN when the target is a normal full-width step.
func get_preview_lane_offset(target_step: int, current_lane: int,
		aim_lane: int, yaw_deg: float) -> float:
	if _active_index >= 0 and _active_index < _forks.size():
		return get_path_lane_x(_active_side,
			_clamp_path_lane(_active_side, aim_lane))
	var index := get_fork_index_at(target_step)
	if index >= 0:
		var side := _side_from_current(current_lane, yaw_deg)
		return get_path_lane_x(side, get_entry_lane())
	return NAN

## Re-sync the locked path after a teleport, restart or knockback. Emits no
## events; the next landed step reports the entry normally.
func sync_to_step(step: int) -> void:
	var previous_index := _active_index
	var previous_side := _active_side
	_clear_active()
	var index := get_fork_index_at(step)
	if index < 0:
		_update_treasure_reveal(step)
		return
	_active_index = index
	# A hit, knockback or debug teleport that stays inside the same fork keeps
	# the chosen path. Jumping to a different fork re-derives the side.
	if index == previous_index and previous_side >= 0:
		_active_side = previous_side
		_entered_emitted = true
		_keep_current_lane_valid(step)
		return
	var lane := int(_lanes.get_current_lane()) if _lanes else 1
	var side := _side_for_lane(lane)
	if side < 0:
		var yaw := float(_lanes.get_yaw_degrees()) if _lanes else 0.0
		side = _side_from_current(lane, yaw)
	_active_side = side
	# The player is already inside the path after a teleport; the flow signal
	# was emitted when they first entered.
	_entered_emitted = true
	_keep_current_lane_valid(step)

func _keep_current_lane_valid(step: int) -> void:
	if _lanes == null or _active_side < 0:
		return
	var lane := _clamp_path_lane(_active_side,
		int(_lanes.get_current_lane()))
	_lanes.set_current_lane(lane)
	_update_treasure_reveal(step)

## Probe/test hook: lock a fork to a specific side without emitting events.
func debug_force_active_side(index: int, side: int) -> void:
	if index < 0 or index >= _forks.size():
		return
	_active_index = index
	_active_side = clampi(side, Side.LEFT, Side.RIGHT)
	_entered_emitted = true
	_keep_current_lane_valid(int(_forks[index]["start"]))

## Side from the lane the player is standing in at the entrance. CENTER reads
## the look direction and defaults LEFT when looking straight.
func _side_from_current(current_lane: int, yaw_deg: float) -> int:
	if current_lane <= Side.LEFT:
		return Side.LEFT
	if current_lane >= Side.RIGHT + 1:
		return Side.RIGHT
	if yaw_deg > center_look_deadzone_deg:
		return Side.LEFT
	if yaw_deg < -center_look_deadzone_deg:
		return Side.RIGHT
	return Side.LEFT

func _side_for_lane(lane: int) -> int:
	if lane <= Side.LEFT:
		return Side.LEFT
	if lane >= Side.RIGHT + 1:
		return Side.RIGHT
	return -1

func _clear_active() -> void:
	_active_index = -1
	_active_side = -1
	_entered_emitted = false

# --- Step flow ------------------------------------------------------------

## Connected to GameEvents.step_taken by Main.
func on_step_reached(step: int) -> void:
	if _active_index >= 0 and _active_index < _forks.size():
		var fork: Dictionary = _forks[_active_index]
		if step >= int(fork["start"]) and not _entered_emitted:
			_entered_emitted = true
			_emit_entered()
		if step >= int(fork["end"]):
			_try_reward(_active_index, step)
		if step > int(fork["end"]):
			if _events:
				_events.fork_exited.emit()
			_clear_active()
			_update_treasure_reveal(step)
			return
	# A step that lands inside a fork without a resolved entrance (teleport).
	if _active_index < 0:
		var index := get_fork_index_at(step)
		if index >= 0:
			_active_index = index
			var lane := int(_lanes.get_current_lane()) if _lanes else 1
			var side := _side_for_lane(lane)
			if side < 0:
				var yaw := float(_lanes.get_yaw_degrees()) if _lanes else 0.0
				side = _side_from_current(lane, yaw)
			_active_side = side
			_entered_emitted = true
			_keep_current_lane_valid(step)
			_emit_entered()
	_update_treasure_reveal(step)

func _emit_entered() -> void:
	if _events:
		_events.fork_entered.emit(get_side_name(_active_side))

## Full new run: fresh seed, fresh fork layout.
func reseed_run() -> void:
	_rng.randomize()
	run_seed = _rng.seed
	_rebuild()

## Deterministic probe hook.
func debug_prepare_run(seed_value: int) -> void:
	_rng = RandomNumberGenerator.new()
	_rng.seed = seed_value
	run_seed = seed_value
	_rebuild()

## Restart in place (bottom restart or checkpoint). Treasures at or after the
## restart step become available again.
func reset_for_restart(step: int) -> void:
	for fork in _forks:
		if int(fork["end"]) > step:
			fork["collected"] = false
			fork["flashing"] = false
			fork["rest_used"] = false
			_set_treasure_visible(fork, false)
			_set_rest_visible(fork, false)
	_clear_active()
	sync_to_step(step)

func _try_reward(index: int, step: int) -> void:
	var fork: Dictionary = _forks[index]
	if str(fork.get("reward_type", "treasure")) == "rest":
		_try_rest_spot(index, step)
	else:
		_try_collect_treasure(index, step)

func _try_rest_spot(index: int, step: int) -> void:
	var fork: Dictionary = _forks[index]
	if bool(fork.get("rest_used", false)):
		return
	if _active_side != int(fork["risky_side"]):
		return
	if step < int(fork["end"]):
		return
	fork["rest_used"] = true
	_set_rest_visible(fork, false)
	if _refs:
		if _refs.stamina:
			_refs.stamina.reset_stamina()
		if _refs.darkness:
			_refs.darkness.reset_darkness()
	if _hud:
		_hud.show_rest()
	if _events:
		_events.rest_spot_reached.emit(step)

func _try_collect_treasure(index: int, step: int) -> void:
	var fork: Dictionary = _forks[index]
	if str(fork.get("reward_type", "treasure")) != "treasure":
		return
	if bool(fork.get("collected", false)):
		return
	if _active_side != int(fork["risky_side"]):
		return
	if step < int(fork["end"]):
		return
	if _upgrades == null:
		return
	var choices: Array[ItemData] = _upgrades.draw_choices(1)
	if choices.is_empty():
		return
	var item: ItemData = choices[0]
	_upgrades.add_item(item)
	fork["collected"] = true
	fork["flashing"] = true
	_flash_chest(fork)
	if _hud:
		_hud.show_treasure(item.display_name, item.description)
	if _events:
		_events.treasure_collected.emit(step, str(item.id))

## The ledge/cube stays invisible until the player is inside the risky path and
## close to its end, so both paths look identical from the fork.
func _update_treasure_reveal(step: int) -> void:
	for i in _forks.size():
		var fork: Dictionary = _forks[i]
		if str(fork.get("reward_type", "treasure")) != "treasure":
			continue
		if bool(fork.get("collected", false)):
			if not bool(fork.get("flashing", false)):
				_set_treasure_visible(fork, false)
			continue
		var reveal := false
		if _active_index == i and _active_side == int(fork["risky_side"]):
			reveal = step >= int(fork["end"]) - treasure_reveal_steps
		_set_treasure_visible(fork, reveal)

func _flash_chest(fork: Dictionary) -> void:
	var cube: MeshInstance3D = fork.get("cube")
	var ledge: Node3D = fork.get("ledge")
	var material: StandardMaterial3D = fork.get("cube_material")
	if cube == null or not is_instance_valid(cube):
		return
	# The chest is normally hidden until the reveal; make sure the pickup flash
	# is visible even if a big stride skipped the reveal step.
	var ledge_was_visible := ledge != null and is_instance_valid(ledge) \
		and ledge.visible
	if ledge and is_instance_valid(ledge):
		ledge.visible = true
	cube.visible = true
	cube.scale = Vector3.ONE
	if material:
		material.emission_energy_multiplier = 5.5
	var light := OmniLight3D.new()
	light.light_color = treasure_flash_color
	light.light_energy = treasure_flash_energy
	light.omni_range = treasure_flash_range
	light.shadow_enabled = false
	add_child(light)
	light.global_position = cube.global_position + Vector3(0.0, 0.2, 0.0)
	_flash_lights.append(light)
	var light_tween := create_tween()
	_register_flash_tween(light_tween)
	light_tween.tween_property(light, "light_energy", 0.0, 0.35)
	light_tween.tween_callback(light.queue_free)
	var flash := create_tween()
	_register_flash_tween(flash)
	flash.tween_property(cube, "scale", Vector3.ONE * 1.65, 0.10)
	flash.parallel().tween_property(cube, "rotation:y",
		cube.rotation.y + PI, 0.10)
	flash.tween_property(cube, "scale", Vector3.ONE * 0.01, 0.22)
	flash.tween_callback(_finish_treasure_flash.bind(fork,
		ledge_was_visible))

func _register_flash_tween(tween: Tween) -> void:
	_flash_tweens.append(tween)

func _finish_treasure_flash(fork: Dictionary, ledge_was_visible: bool) -> void:
	fork["flashing"] = false
	var cube = fork.get("cube")
	var ledge = fork.get("ledge")
	var material = fork.get("cube_material")
	if cube is MeshInstance3D and is_instance_valid(cube):
		cube.visible = false
		cube.scale = Vector3.ONE
	if ledge is Node3D and is_instance_valid(ledge):
		ledge.visible = ledge_was_visible
	if material is StandardMaterial3D:
		material.emission_energy_multiplier = 1.6

# --- Geometry -------------------------------------------------------------

func _clear_geometry() -> void:
	for tween in _flash_tweens:
		if tween and tween.is_valid():
			tween.kill()
	_flash_tweens.clear()
	for light in _flash_lights:
		if light and is_instance_valid(light):
			light.queue_free()
	_flash_lights.clear()
	for entry in _surfaces.values():
		var surface: Node = entry.get("surface")
		var pit: Node = entry.get("pit")
		if surface and is_instance_valid(surface):
			surface.queue_free()
		if pit and is_instance_valid(pit):
			pit.queue_free()
	_surfaces.clear()
	_surface_hidden.clear()
	for wing in _wing_nodes:
		if wing and is_instance_valid(wing):
			wing.queue_free()
	_wing_nodes.clear()
	if _geometry_root and is_instance_valid(_geometry_root):
		_geometry_root.queue_free()
	_geometry_root = Node3D.new()
	_geometry_root.name = "ForkGeometry"
	add_child(_geometry_root)

func _build_geometry() -> void:
	_clear_geometry()
	if _stairs == null:
		return

	var wall_material := StandardMaterial3D.new()
	wall_material.albedo_color = wall_color
	wall_material.roughness = 0.98
	var wall_mesh := BoxMesh.new()
	wall_mesh.size = Vector3(wall_width, wall_height, Stairs.STEP_DEPTH + 0.02)
	wall_mesh.material = wall_material

	var path_material := StandardMaterial3D.new()
	path_material.albedo_color = path_color
	path_material.roughness = 0.9
	var surface_mesh := BoxMesh.new()
	surface_mesh.size = Vector3(path_width, 0.012, Stairs.STEP_DEPTH - 0.006)
	surface_mesh.material = path_material

	var void_material := StandardMaterial3D.new()
	void_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	void_material.albedo_color = pit_color
	var void_mesh := BoxMesh.new()
	void_mesh.size = Vector3(path_width, 0.006, Stairs.STEP_DEPTH - 0.006)
	void_mesh.material = void_material

	var wing_material := StandardMaterial3D.new()
	wing_material.albedo_color = Stairs.STEP_COLOR
	wing_material.roughness = 0.9

	for fork in _forks:
		var start := int(fork["start"])
		var end := int(fork["end"])
		# Smooth width ramp into and out of the split.
		for k in range(1, widen_steps + 1):
			var t := float(widen_steps - k + 1) / float(widen_steps + 1)
			var width := lerpf(Stairs.STEP_WIDTH, fork_total_width, t)
			var before := start - k
			if before >= 1:
				_add_step_wings(before, width, wing_material)
			var after := end + k
			if after <= Stairs.STEP_COUNT:
				_add_step_wings(after, width, wing_material)

		for step in range(start, end + 1):
			var step_node := _stairs.get_child(step - 1) as MeshInstance3D
			if step_node == null or not (step_node.mesh is BoxMesh):
				continue
			var step_box := step_node.mesh as BoxMesh
			var top := _step_top(step_node)
			_add_step_wings(step, fork_total_width, wing_material)

			var wall := MeshInstance3D.new()
			wall.name = "ForkWall%03d" % step
			wall.mesh = wall_mesh
			wall.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			_geometry_root.add_child(wall)
			wall.position = Vector3(
				0.0, top + wall_height * 0.5, step_node.global_position.z)

			for side in 2:
				var x := get_side_center_x(side)
				var local_y := step_box.size.y * 0.5
				var pit := MeshInstance3D.new()
				pit.name = "ForkPit%03d_%d" % [step, side]
				pit.mesh = void_mesh
				pit.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				pit.position = Vector3(x, local_y + 0.003, 0.0)
				pit.visible = true
				step_node.add_child(pit)

				var surface := MeshInstance3D.new()
				surface.name = "ForkPath%03d_%d" % [step, side]
				surface.mesh = surface_mesh
				surface.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				surface.position = Vector3(x, local_y + 0.007, 0.0)
				surface.visible = true
				step_node.add_child(surface)
				_surfaces[step * 2 + side] = {"surface": surface, "pit": pit}

		_build_reward(fork)

## Add symmetric side wings to one existing step. The base Stairs mesh stays
## untouched (so non-fork probes are unchanged); the wings supply the extra
## walkable/visible width for the two-lane paths and their ramps.
func _add_step_wings(step: int, width: float,
		material: StandardMaterial3D) -> void:
	if width <= Stairs.STEP_WIDTH + 0.001:
		return
	var step_node := _stairs.get_child(step - 1) as MeshInstance3D
	if step_node == null or not (step_node.mesh is BoxMesh):
		return
	var step_box := step_node.mesh as BoxMesh
	var wing_width := (width - Stairs.STEP_WIDTH) * 0.5
	for direction in [-1.0, 1.0]:
		var mesh := BoxMesh.new()
		mesh.size = Vector3(wing_width, step_box.size.y, Stairs.STEP_DEPTH)
		mesh.material = material
		var wing := MeshInstance3D.new()
		wing.name = "ForkWing%03d_%s" % [
			step, "L" if direction < 0.0 else "R"]
		wing.mesh = mesh
		wing.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		wing.position = Vector3(
			direction * (Stairs.STEP_WIDTH * 0.5 + wing_width * 0.5), 0.0, 0.0)
		step_node.add_child(wing)
		_wing_nodes.append(wing)

func _build_reward(fork: Dictionary) -> void:
	if str(fork.get("reward_type", "treasure")) == "rest":
		_build_rest_spot(fork)
	else:
		_build_treasure(fork)

func _build_rest_spot(fork: Dictionary) -> void:
	var end := int(fork["end"])
	var step_node := _stairs.get_child(end - 1) as MeshInstance3D
	if step_node == null:
		return
	var top := _step_top(step_node)
	var side := int(fork["risky_side"])
	var x := get_side_center_x(side)
	var z := step_node.global_position.z

	var stone_material := StandardMaterial3D.new()
	stone_material.albedo_color = Color(0.24, 0.22, 0.19)
	stone_material.roughness = 0.98
	var stone_mesh := CylinderMesh.new()
	stone_mesh.top_radius = rest_spot_radius
	stone_mesh.bottom_radius = rest_spot_radius
	stone_mesh.height = rest_spot_height
	stone_mesh.radial_segments = 14
	stone_mesh.material = stone_material
	var stone := MeshInstance3D.new()
	stone.name = "RestStone%03d" % end
	stone.mesh = stone_mesh
	stone.visible = false
	stone.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	_geometry_root.add_child(stone)
	stone.position = Vector3(x, top + rest_spot_height * 0.5, z)

	var light := OmniLight3D.new()
	light.name = "RestGlow%03d" % end
	light.light_color = rest_spot_light_color
	light.light_energy = rest_spot_light_energy
	light.omni_range = rest_spot_light_range
	light.shadow_enabled = false
	light.visible = false
	_geometry_root.add_child(light)
	light.position = Vector3(x, top + 0.65, z)

	fork["stone"] = stone
	fork["rest_light"] = light
	fork["rest_used"] = false

func _build_treasure(fork: Dictionary) -> void:
	var end := int(fork["end"])
	var step_node := _stairs.get_child(end - 1) as MeshInstance3D
	if step_node == null:
		return
	var top := _step_top(step_node)
	var side := int(fork["risky_side"])
	var x := get_side_center_x(side)
	var z := step_node.global_position.z

	var ledge_material := StandardMaterial3D.new()
	ledge_material.albedo_color = Color(0.20, 0.17, 0.13)
	ledge_material.roughness = 0.95
	var ledge_mesh := BoxMesh.new()
	ledge_mesh.size = Vector3(path_width, 0.10, Stairs.STEP_DEPTH + 0.16)
	ledge_mesh.material = ledge_material
	var ledge := MeshInstance3D.new()
	ledge.name = "TreasureLedge%03d" % end
	ledge.mesh = ledge_mesh
	ledge.visible = false
	_geometry_root.add_child(ledge)
	ledge.position = Vector3(x, top + 0.05, z)

	var cube_material := StandardMaterial3D.new()
	cube_material.albedo_color = treasure_color
	cube_material.emission_enabled = true
	cube_material.emission = treasure_emission
	cube_material.emission_energy_multiplier = 1.6
	cube_material.roughness = 0.45
	var cube_mesh := BoxMesh.new()
	cube_mesh.size = Vector3.ONE * treasure_size
	cube_mesh.material = cube_material
	var cube := MeshInstance3D.new()
	cube.name = "TreasureCube%03d" % end
	cube.mesh = cube_mesh
	cube.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	cube.visible = false
	_geometry_root.add_child(cube)
	cube.position = Vector3(x, top + 0.10 + treasure_size * 0.5, z)

	fork["cube"] = cube
	fork["cube_material"] = cube_material
	fork["ledge"] = ledge
	fork["flashing"] = false

func _set_treasure_visible(fork: Dictionary, visible: bool) -> void:
	var cube = fork.get("cube")
	var ledge = fork.get("ledge")
	if cube is MeshInstance3D and is_instance_valid(cube):
		cube.visible = visible
	if ledge is MeshInstance3D and is_instance_valid(ledge):
		ledge.visible = visible

func _set_rest_visible(fork: Dictionary, visible: bool) -> void:
	var stone = fork.get("stone")
	var light = fork.get("rest_light")
	if stone is MeshInstance3D and is_instance_valid(stone):
		stone.visible = visible
	if light is OmniLight3D and is_instance_valid(light):
		light.visible = visible

func _step_top(step_node: MeshInstance3D) -> float:
	var box := step_node.mesh as BoxMesh
	if box == null:
		return step_node.global_position.y
	return step_node.global_position.y + box.size.y * 0.5

# --- Path surfaces (used by path-confined obstacles) ----------------------

func get_path_surface(step: int, side: int) -> MeshInstance3D:
	var entry: Dictionary = _surfaces.get(step * 2 + side, {})
	if entry.is_empty():
		return null
	var surface: MeshInstance3D = entry.get("surface")
	if surface and is_instance_valid(surface):
		return surface
	return null

func set_path_surface_visible(step: int, side: int, visible: bool) -> void:
	var key := step * 2 + side
	var count := int(_surface_hidden.get(key, 0))
	if visible:
		count = maxi(0, count - 1)
	else:
		count += 1
	if count <= 0:
		_surface_hidden.erase(key)
	else:
		_surface_hidden[key] = count
	var surface := get_path_surface(step, side)
	if surface:
		surface.visible = count <= 0

func get_path_surface_visible(step: int, side: int) -> bool:
	var surface := get_path_surface(step, side)
	return surface != null and surface.visible

# --- Probe report ---------------------------------------------------------

func get_metrics() -> Dictionary:
	var safe_left := 0
	var safe_right := 0
	var rest_count := 0
	var treasure_count := 0
	for fork in _forks:
		if int(fork["safe_side"]) == Side.LEFT:
			safe_left += 1
		else:
			safe_right += 1
		if str(fork["reward_type"]) == "rest":
			rest_count += 1
		else:
			treasure_count += 1
	return {
		"fork_frequency": fork_interval,
		"path_length": path_length,
		"fork_count": _forks.size(),
		"path_lane_count": PATH_LANE_COUNT,
		"path_lane_width": path_lane_width,
		"path_width": path_width,
		"fork_total_width": fork_total_width,
		"widen_steps": widen_steps,
		"safe_left": safe_left,
		"safe_right": safe_right,
		"rest_rewards": rest_count,
		"treasure_rewards": treasure_count,
	}
