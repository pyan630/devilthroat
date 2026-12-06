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

@export_group("Fork frequency")
## Nominal spacing between fork starts.
@export var fork_interval := 100
@export var first_fork_step := 100
## Every path is this many steps long; both paths share the same count.
@export var path_length := 20
## No fork step may be within this many steps of a shrine.
@export var shrine_clearance := 10
## Minimum empty steps between two fork ranges.
@export var fork_gap := 10
## Keep the summit safe: no fork may end this close to the top step.
@export var summit_margin := 20
## How far the look angle must leave straight ahead to pick a side from CENTER.
@export var center_look_deadzone_deg := 0.5

@export_group("Path geometry")
## Physical width of one path. The stairs are 2.6 m wide.
@export var path_width := 1.14
## X offset of a path's lane from the staircase centre.
@export var path_lane_offset := 0.68
@export var wall_width := 0.24
@export var wall_height := 2.4
@export var wall_color := Color(0.10, 0.095, 0.085)
@export var path_color := Color(0.56, 0.55, 0.53)
@export var pit_color := Color(0.008, 0.007, 0.006)

@export_group("Treasure")
@export var treasure_size := 0.34
@export var treasure_color := Color(0.95, 0.62, 0.18)
@export var treasure_emission := Color(1.0, 0.52, 0.12)
@export var treasure_light_energy := 1.15
@export var treasure_light_range := 6.0
@export var treasure_light_color := Color(1.0, 0.56, 0.22)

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

var run_seed := 0

var _refs: GameRefs
var _stairs: Stairs
var _shrine: Shrine
var _lanes: Node
var _upgrades: Upgrades
var _events: GameEvents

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
	_rng.randomize()
	run_seed = _rng.seed
	_rebuild()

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
		var fork := {
			"index": index,
			"start": start,
			"end": end,
			"path_length": path_length,
			"safe_side": safe_side,
			"risky_side": 1 - safe_side,
			"left_type": PathType.SAFE if safe_side == Side.LEFT else PathType.RISKY,
			"right_type": PathType.SAFE if safe_side == Side.RIGHT else PathType.RISKY,
			"collected": false,
		}
		_forks.append(fork)
		index += 1
		last_end = end
		target += maxi(1, fork_interval)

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

func get_side_lane(side: int) -> int:
	return int(Side.LEFT) if side == Side.LEFT else int(Side.RIGHT) * 2

func get_side_center_x(side: int) -> float:
	return -path_lane_offset if side == Side.LEFT else path_lane_offset

func get_side_name(side: int) -> String:
	return "LEFT" if side == Side.LEFT else "RIGHT"

func get_path_lane_count() -> int:
	# The fork splits the three-lane staircase around a central wall: each path
	# keeps one navigable lane (the outer LEFT/RIGHT lane).
	return 1

# --- Active fork / side ---------------------------------------------------

func is_path_locked() -> bool:
	return _active_index >= 0

func get_active_index() -> int:
	return _active_index

func get_active_side() -> int:
	return _active_side

func get_active_lane() -> int:
	return get_side_lane(_active_side)

func get_active_fork() -> Dictionary:
	if _active_index < 0 or _active_index >= _forks.size():
		return {}
	return _forks[_active_index]

## Choose the lane for a step and lock the path when the step enters a fork.
## Returns {} when the step is outside every fork.
func resolve_step(from_step: int, to_step: int, aim_lane: int,
		yaw_deg: float) -> Dictionary:
	if _active_index >= 0 and _active_index < _forks.size():
		var active: Dictionary = _forks[_active_index]
		if to_step <= int(active["end"]) + 1:
			return {
				"side": _active_side,
				"lane": get_side_lane(_active_side),
				"entered": false,
			}
	for i in _forks.size():
		var fork: Dictionary = _forks[i]
		var start := int(fork["start"])
		if to_step >= start and from_step < start:
			var side := _side_from_aim(aim_lane, yaw_deg)
			_active_index = i
			_active_side = side
			_entered_emitted = false
			return {
				"side": side,
				"lane": get_side_lane(side),
				"entered": true,
			}
	# Landing inside a fork without a resolved entrance (teleport or a probe).
	if _active_index < 0:
		var index := get_fork_index_at(to_step)
		if index >= 0:
			var side := _side_from_aim(aim_lane, yaw_deg)
			_active_index = index
			_active_side = side
			_entered_emitted = false
			return {
				"side": side,
				"lane": get_side_lane(side),
				"entered": true,
			}
	return {}

## Re-sync the locked path after a teleport, restart or knockback. Emits no
## events; the next landed step reports the entry normally.
func sync_to_step(step: int) -> void:
	var previous_index := _active_index
	var previous_side := _active_side
	_clear_active()
	var index := get_fork_index_at(step)
	if index < 0:
		return
	_active_index = index
	# A hit, knockback or debug teleport that stays inside the same fork keeps
	# the chosen path. Jumping to a different fork re-derives the side.
	if index == previous_index and previous_side >= 0:
		_active_side = previous_side
		_entered_emitted = true
		return
	var lane := int(_lanes.get_current_lane()) if _lanes else 1
	var side := _side_for_lane(lane)
	if side < 0:
		var yaw := float(_lanes.get_yaw_degrees()) if _lanes else 0.0
		side = _side_from_aim(lane, yaw)
	_active_side = side
	# The player is already inside the path after a teleport; the flow signal
	# was emitted when they first entered.
	_entered_emitted = true

## Probe/test hook: lock a fork to a specific side without emitting events.
func debug_force_active_side(index: int, side: int) -> void:
	if index < 0 or index >= _forks.size():
		return
	_active_index = index
	_active_side = clampi(side, Side.LEFT, Side.RIGHT)
	_entered_emitted = true

func _side_from_aim(aim_lane: int, yaw_deg: float) -> int:
	if aim_lane <= Side.LEFT:
		return Side.LEFT
	if aim_lane >= Side.RIGHT + 1:
		return Side.RIGHT
	if yaw_deg > center_look_deadzone_deg:
		return Side.LEFT
	if yaw_deg < -center_look_deadzone_deg:
		return Side.RIGHT
	# Looking straight in the CENTER lane defaults to the left path.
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
			_try_collect_treasure(_active_index, step)
		if step > int(fork["end"]):
			if _events:
				_events.fork_exited.emit()
			_clear_active()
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
				side = _side_from_aim(lane, yaw)
			_active_side = side
			_entered_emitted = true
			_emit_entered()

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
			_set_treasure_visible(fork, true)
	_clear_active()
	sync_to_step(step)

func _try_collect_treasure(index: int, step: int) -> void:
	var fork: Dictionary = _forks[index]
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
	_set_treasure_visible(fork, false)
	if _events:
		_events.treasure_collected.emit(step, str(item.id))

# --- Geometry -------------------------------------------------------------

func _clear_geometry() -> void:
	for entry in _surfaces.values():
		var surface: Node = entry.get("surface")
		var pit: Node = entry.get("pit")
		if surface and is_instance_valid(surface):
			surface.queue_free()
		if pit and is_instance_valid(pit):
			pit.queue_free()
	_surfaces.clear()
	_surface_hidden.clear()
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

	for fork in _forks:
		var start := int(fork["start"])
		var end := int(fork["end"])
		for step in range(start, end + 1):
			var step_node := _stairs.get_child(step - 1) as MeshInstance3D
			if step_node == null or not (step_node.mesh is BoxMesh):
				continue
			var step_box := step_node.mesh as BoxMesh
			var top := _step_top(step_node)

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

		_build_treasure(fork)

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
	ledge_mesh.size = Vector3(path_width + 0.26, 0.10, Stairs.STEP_DEPTH + 0.16)
	ledge_mesh.material = ledge_material
	var ledge := MeshInstance3D.new()
	ledge.name = "TreasureLedge%03d" % end
	ledge.mesh = ledge_mesh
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
	_geometry_root.add_child(cube)
	cube.position = Vector3(x, top + 0.10 + treasure_size * 0.5, z)

	var light := OmniLight3D.new()
	light.name = "TreasureGlow%03d" % end
	light.light_color = treasure_light_color
	light.light_energy = treasure_light_energy
	light.omni_range = treasure_light_range
	light.shadow_enabled = false
	_geometry_root.add_child(light)
	light.position = Vector3(x, top + 1.0, z + 0.15)

	fork["cube"] = cube
	fork["light"] = light
	fork["ledge"] = ledge

func _set_treasure_visible(fork: Dictionary, visible: bool) -> void:
	var cube: Node = fork.get("cube")
	var light: Node = fork.get("light")
	if cube and is_instance_valid(cube):
		(cube as MeshInstance3D).visible = visible
	if light and is_instance_valid(light):
		(light as OmniLight3D).visible = visible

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
	for fork in _forks:
		if int(fork["safe_side"]) == Side.LEFT:
			safe_left += 1
		else:
			safe_right += 1
	return {
		"fork_frequency": fork_interval,
		"path_length": path_length,
		"fork_count": _forks.size(),
		"safe_left": safe_left,
		"safe_right": safe_right,
	}
