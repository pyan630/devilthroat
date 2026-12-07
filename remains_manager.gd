class_name RemainsManager
extends Node3D
## Three climber remains per run, their notes and the single trinket pickup.
##
## Remains are planned after the obstacle plan is built, so the existing
## obstacle placement for a seed never changes. Each site sits on a side ledge
## beside the stairs (or beside one fork path), is visible only inside the
## spotlight, and shows its editable note when the player passes.

const Stairs := preload("res://stairs.gd")
const DATA_PATH := "res://data/climber_notes.json"
const FALLBACK_NOTES: Array[String] = [
	"Don't stop. It only comes closer when you stop.",
	"The wet stone took my lantern. Slow steps, slow steps.",
	"I saw light above. I swear I saw it.",
]

@export_group("Remains")
## Three sites, roughly quarter/half/three-quarter height.
@export var remain_target_steps: Array[int] = [250, 550, 950]
@export var remain_jitter_steps := 30
@export var shrine_clearance := 5
## Keep the side ledge clear of the widened fork transitions.
@export var fork_clearance := 5
@export var remain_min_spacing := 8
@export var note_near_steps := 2
@export var note_trail_steps := 3

@export_group("References")
@export_node_path("Node") var main_path: NodePath
@export_node_path("Node") var refs_path: NodePath
@export_node_path("Node") var stairs_path: NodePath
@export_node_path("Node") var spawner_path: NodePath
@export_node_path("Node") var fork_path: NodePath
@export_node_path("Node") var shrine_path: NodePath
@export_node_path("Node") var trinkets_path: NodePath
@export_node_path("Node") var hud_path: NodePath
@export_node_path("Node") var segments_path: NodePath

var _main: Node
var _refs: GameRefs
var _stairs: Stairs
var _spawner: ObstacleSpawner
var _fork: ForkManager
var _shrine: Shrine
var _trinkets: TrinketManager
var _hud: HudFeedback
var _segments: SegmentManager

var _rng := RandomNumberGenerator.new()
## Trinket-site choice has its own stream so remain placement cannot change it.
var _trinket_site_rng := RandomNumberGenerator.new()
var run_seed := 0
var notes_fallback := false
var notes_warning := ""
var _notes: Array[String] = []
var _sites: Array[Dictionary] = []
var _planned := false
var _trinket_site_index := -1
var _active_note_index := -1
var _active_note_text := ""

func _ready() -> void:
	_main = get_node_or_null(main_path)
	_refs = get_node_or_null(refs_path) as GameRefs
	_stairs = get_node_or_null(stairs_path) as Stairs
	_spawner = get_node_or_null(spawner_path) as ObstacleSpawner
	_fork = get_node_or_null(fork_path) as ForkManager
	_shrine = get_node_or_null(shrine_path) as Shrine
	_trinkets = get_node_or_null(trinkets_path) as TrinketManager
	_hud = get_node_or_null(hud_path) as HudFeedback
	_segments = get_node_or_null(segments_path) as SegmentManager
	_load_notes()
	if _refs and _refs.events:
		_refs.events.obstacles_planned.connect(_on_obstacles_planned)

func _load_notes() -> void:
	_notes.clear()
	notes_fallback = false
	notes_warning = ""
	# Resource loading is export-safe; FileAccess on a plain .json can hit the
	# exported ".remap" name. Godot imports JSON as a JSON resource.
	var resource: Resource = null
	if ResourceLoader.exists(DATA_PATH):
		resource = load(DATA_PATH)
	if resource == null:
		_use_notes_fallback("climber_notes.json could not be loaded")
		return
	if not resource is JSON:
		_use_notes_fallback("climber_notes.json is not a JSON resource")
		return
	var data = (resource as JSON).data
	if not data is Array:
		_use_notes_fallback("climber_notes.json does not contain an array")
		return
	for entry in data:
		if entry is Dictionary:
			var text := str(entry.get("text", ""))
			if not text.is_empty():
				_notes.append(text)
		elif entry is String:
			if not entry.is_empty():
				_notes.append(entry)
	if _notes.is_empty():
		_use_notes_fallback("climber_notes.json has no valid note entries")

func _use_notes_fallback(reason: String) -> void:
	notes_fallback = true
	notes_warning = reason
	push_warning("[Remains] %s; using built-in fallback notes." % reason)
	_notes.assign(FALLBACK_NOTES)

# --- Planning -------------------------------------------------------------

func _on_obstacles_planned(seed_value: int, from_step: int) -> void:
	var first_step := int(_spawner.first_step) if _spawner else 55
	if not _planned or from_step <= first_step:
		_rebuild_sites(seed_value)
	else:
		_revalidate_sites()
	# The segment manager may already have chosen this run's permanent split
	# landings during the same signal. Keep remains off their wide platforms.
	if _segments and _segments.has_method("get_split_landing_steps"):
		var landings: Array[int] = []
		landings.assign(_segments.call("get_split_landing_steps"))
		if not landings.is_empty():
			revalidate_for_splits(landings, maxi(0, _segments.split_content_clearance))

func debug_prepare_run(seed_value: int) -> void:
	_rebuild_sites(seed_value)

func _rebuild_sites(seed_value: int) -> void:
	_rng = RandomNumberGenerator.new()
	_rng.seed = seed_value
	_trinket_site_rng = RandomNumberGenerator.new()
	_trinket_site_rng.seed = seed_value ^ 0x7A17E
	if _trinkets:
		_trinkets.seed_run(seed_value)
	run_seed = seed_value
	_clear_site_nodes()
	_sites.clear()
	_planned = true
	var used: Array[int] = []
	for i in remain_target_steps.size():
		var target := int(remain_target_steps[i])
		var step := _find_site_step(target, used)
		if step < 0:
			continue
		used.append(step)
		var fork_index := _fork.get_fork_index_at(step) if _fork else -1
		var side := int(_rng.randi_range(0, 1))
		var fork_side := -1
		if fork_index >= 0:
			fork_side = side
			side = fork_side
		var note := _notes[i % _notes.size()]
		_sites.append({
			"index": i,
			"target": target,
			"step": step,
			"side": side,
			"fork_index": fork_index,
			"fork_side": fork_side,
			"note": note,
			"trinket_taken": false,
			"root": null,
			"trinket_node": null,
		})
	_assign_trinket_site()
	# Keep the plan reproducible when called again with the same seed.
	if _segments and _segments.has_method("get_split_landing_steps"):
		var landings: Array[int] = []
		landings.assign(_segments.call("get_split_landing_steps"))
		if not landings.is_empty():
			revalidate_for_splits(landings, maxi(0, _segments.split_content_clearance))
	if _segments and _segments.is_built():
		_segments.refresh_remains_content()

func _revalidate_sites() -> void:
	if _sites.is_empty():
		return
	var used: Array[int] = []
	for i in _sites.size():
		var site: Dictionary = _sites[i]
		var step := int(site["step"])
		if _site_step_needs_move(step):
			var moved := _find_site_step(step, used)
			if moved >= 0:
				step = moved
				site["step"] = step
				site["fork_index"] = _fork.get_fork_index_at(step) \
					if _fork else -1
				if int(site["fork_index"]) >= 0:
					var fork_side := int(_rng.randi_range(0, 1))
					site["fork_side"] = fork_side
					site["side"] = fork_side
				else:
					site["fork_index"] = -1
					site["fork_side"] = -1
		used.append(step)
	# SegmentManager rebuilds only the loaded site visuals after the reroll.

func _site_step_needs_move(step: int) -> bool:
	if _spawner and _spawner.is_step_reserved(step):
		return true
	if _shrine and _near_shrine(step):
		return true
	if _segments and _segments.is_step_near_landing(step):
		return true
	if _near_split(step):
		return true
	return step < 1 or step > Stairs.STEP_COUNT

## Split landings have no side ledge; keep every remain clear of all of them.
var _split_landings: Array[int] = []
var _split_clearance := 5

func _near_split(step: int) -> bool:
	for landing in _split_landings:
		if absi(step - int(landing)) <= _split_clearance:
			return true
	return false

## Called by SegmentManager once the permanent split landings for this run are
## chosen, before segment roots are built.
func revalidate_for_splits(landings: Array[int], clearance: int) -> void:
	_split_landings = landings.duplicate()
	_split_clearance = maxi(0, clearance)
	if _sites.is_empty():
		return
	var used: Array[int] = []
	for i in _sites.size():
		var site: Dictionary = _sites[i]
		var step := int(site["step"])
		if _near_split(step) or _site_step_needs_move(step):
			var moved := _find_site_step(int(site["target"]), used)
			if moved >= 0:
				step = moved
				site["step"] = step
				site["fork_index"] = _fork.get_fork_index_at(step) \
					if _fork else -1
				if int(site["fork_index"]) >= 0:
					var fork_side := int(_rng.randi_range(0, 1))
					site["fork_side"] = fork_side
					site["side"] = fork_side
				else:
					site["fork_index"] = -1
					site["fork_side"] = -1
		used.append(step)

func _find_site_step(target: int, used: Array[int]) -> int:
	# Prefer a normal side ledge outside forks, so the single trinket is
	# always reachable. Fall back to a fork path when necessary.
	for require_outside in [true, false]:
		for attempt in 320:
			var candidate := target + _rng.randi_range(
				-remain_jitter_steps, remain_jitter_steps)
			if _valid_site_step(candidate, used, require_outside):
				return candidate
	# Deterministic safety net: nearest free step to the target.
	for radius in range(0, 81):
		for sign in [1, -1]:
			var candidate: int = target + int(sign) * radius
			if _valid_site_step(candidate, used, false):
				return candidate
	return -1

func _valid_site_step(step: int, used: Array[int],
		require_outside_fork: bool) -> bool:
	if step < 2 or step > Stairs.STEP_COUNT - 1:
		return false
	if _near_shrine(step):
		return false
	if _spawner and _spawner.is_step_reserved(step):
		return false
	if _segments and _segments.is_step_near_landing(step):
		return false
	if _near_split(step):
		return false
	for other in used:
		if absi(step - int(other)) < remain_min_spacing:
			return false
	if _fork:
		var inside_fork := _fork.is_fork_step(step)
		if require_outside_fork and inside_fork:
			return false
		# A normal side ledge next to a widened transition can intrude on the
		# widened tread, so keep those steps free. Inside a fork the ledge is
		# placed beside that path instead.
		if not inside_fork and _fork.is_near_fork(step, fork_clearance):
			return false
	return true

func _near_shrine(step: int) -> bool:
	if _shrine == null:
		return false
	for shrine_step in _shrine.get_shrine_steps():
		if absi(step - int(shrine_step)) <= shrine_clearance:
			return true
	return false

func _assign_trinket_site() -> void:
	_trinket_site_index = -1
	if _sites.is_empty():
		return
	var reachable: Array[int] = []
	for i in _sites.size():
		if int(_sites[i]["fork_index"]) < 0:
			reachable.append(i)
	var candidates := reachable if not reachable.is_empty() else range(_sites.size())
	_trinket_site_index = int(candidates[
		_trinket_site_rng.randi_range(0, candidates.size() - 1)])

# --- Site visuals ---------------------------------------------------------

## Segment streaming: build visual nodes only while their segment is loaded.
func attach_sites_in_range(from_step: int, to_step: int,
		segment_root: Node3D) -> void:
	for i in _sites.size():
		var site: Dictionary = _sites[i]
		var step := int(site["step"])
		if step < from_step or step > to_step:
			continue
		_build_site_node(i, segment_root)

func detach_sites_in_range(from_step: int, to_step: int) -> void:
	for site in _sites:
		var step := int(site["step"])
		if step < from_step or step > to_step:
			continue
		var root = site.get("root")
		if root is Node3D and is_instance_valid(root):
			root.queue_free()
		site["root"] = null
		site["trinket_node"] = null

func detach_all_sites() -> void:
	_clear_site_nodes()

func _build_site_node(index: int, parent_root: Node3D) -> void:
	var site: Dictionary = _sites[index]
	var step := int(site["step"])
	if parent_root == null:
		return
	if step < 1 or step > _stairs.get_step_count():
		return
	var step_node := _stairs.get_step_node(step)
	if step_node == null or not step_node.is_inside_tree() \
			or not (step_node.mesh is BoxMesh):
		return
	var step_box := step_node.mesh as BoxMesh
	var top := step_node.position.y + step_box.size.y * 0.5
	var z := step_node.position.z
	var side := int(site["side"])
	var side_sign := -1.0 if side == 0 else 1.0
	var fork_index := int(site["fork_index"])
	var ledge_x := side_sign * (Stairs.STEP_WIDTH * 0.5 + 0.45)
	if fork_index >= 0 and _fork:
		ledge_x = side_sign * (_fork.get_side_center_x(side) \
			+ _fork.path_width * 0.5 + 0.5)

	var root := Node3D.new()
	root.name = "Remain%02d" % index
	parent_root.add_child(root)
	root.position = Vector3(ledge_x, top, z)
	root.visible = false

	var wood_material := _material(Color(0.13, 0.105, 0.08), 0.95)
	var cloth_material := _material(Color(0.18, 0.16, 0.13), 0.96)
	var skin_material := _material(Color(0.28, 0.22, 0.17), 0.95)
	var metal_material := _material(Color(0.07, 0.065, 0.06), 0.9)

	var ledge_mesh := BoxMesh.new()
	ledge_mesh.size = Vector3(0.85, 0.12, 0.85)
	ledge_mesh.material = wood_material
	var ledge := MeshInstance3D.new()
	ledge.mesh = ledge_mesh
	ledge.position = Vector3(0.0, 0.06, 0.0)
	ledge.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	root.add_child(ledge)

	# Slumped torso and head.
	var body_mesh := BoxMesh.new()
	body_mesh.size = Vector3(0.34, 0.52, 0.28)
	body_mesh.material = cloth_material
	var body := MeshInstance3D.new()
	body.mesh = body_mesh
	body.position = Vector3(-side_sign * 0.04, 0.38, 0.02)
	body.rotation.z = -side_sign * deg_to_rad(18.0)
	root.add_child(body)

	var head_mesh := SphereMesh.new()
	head_mesh.radius = 0.16
	head_mesh.height = 0.32
	head_mesh.material = skin_material
	var head := MeshInstance3D.new()
	head.mesh = head_mesh
	head.position = Vector3(-side_sign * 0.08, 0.66, 0.04)
	root.add_child(head)

	for leg_side in [-1.0, 1.0]:
		var leg_mesh := BoxMesh.new()
		leg_mesh.size = Vector3(0.11, 0.34, 0.15)
		leg_mesh.material = cloth_material
		var leg := MeshInstance3D.new()
		leg.mesh = leg_mesh
		leg.position = Vector3(leg_side * 0.1, 0.16, 0.12)
		leg.rotation.x = deg_to_rad(18.0)
		root.add_child(leg)

	var arm_mesh := BoxMesh.new()
	arm_mesh.size = Vector3(0.1, 0.32, 0.11)
	arm_mesh.material = skin_material
	var arm := MeshInstance3D.new()
	arm.mesh = arm_mesh
	arm.position = Vector3(side_sign * 0.22, 0.38, 0.12)
	arm.rotation.z = side_sign * deg_to_rad(28.0)
	root.add_child(arm)

	# Broken lantern, with a dim amber glass pane.
	var lantern_mesh := BoxMesh.new()
	lantern_mesh.size = Vector3(0.18, 0.2, 0.18)
	lantern_mesh.material = metal_material
	var lantern := MeshInstance3D.new()
	lantern.mesh = lantern_mesh
	lantern.position = Vector3(side_sign * 0.28, 0.2, 0.22)
	lantern.rotation.z = side_sign * deg_to_rad(24.0)
	root.add_child(lantern)
	var glass_material := _material(Color(0.42, 0.22, 0.06), 0.6)
	glass_material.emission_enabled = true
	glass_material.emission = Color(0.9, 0.45, 0.1)
	glass_material.emission_energy_multiplier = 0.35
	var glass_mesh := BoxMesh.new()
	glass_mesh.size = Vector3(0.1, 0.12, 0.1)
	glass_mesh.material = glass_material
	var glass := MeshInstance3D.new()
	glass.mesh = glass_mesh
	glass.position = Vector3(side_sign * 0.28, 0.2, 0.22)
	root.add_child(glass)

	var trinket_node: MeshInstance3D = null
	if index == _trinket_site_index and not bool(site["trinket_taken"]):
		var trinket_material := _material(Color(0.95, 0.72, 0.25), 0.35)
		trinket_material.emission_enabled = true
		trinket_material.emission = Color(1.0, 0.62, 0.18)
		trinket_material.emission_energy_multiplier = 1.4
		var trinket_mesh := BoxMesh.new()
		trinket_mesh.size = Vector3.ONE * 0.17
		trinket_mesh.material = trinket_material
		trinket_node = MeshInstance3D.new()
		trinket_node.mesh = trinket_mesh
		trinket_node.position = Vector3(side_sign * 0.16, 0.5, 0.25)
		trinket_node.rotation = Vector3(deg_to_rad(45.0), deg_to_rad(45.0), 0.0)
		root.add_child(trinket_node)

	site["root"] = root
	site["trinket_node"] = trinket_node

func _material(color: Color, roughness: float) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = roughness
	return material

func _clear_site_nodes() -> void:
	for site in _sites:
		var root = site.get("root")
		if root and is_instance_valid(root):
			root.queue_free()
		site["root"] = null
		site["trinket_node"] = null
	_active_note_index = -1
	_active_note_text = ""

# --- Per-frame note / pickup / spotlight ---------------------------------

func _process(_delta: float) -> void:
	if _sites.is_empty() or _main == null:
		return
	var player_step := int(_main.get_step_count())
	for i in _sites.size():
		var site: Dictionary = _sites[i]
		var root = site.get("root")
		if root is Node3D and is_instance_valid(root) and root.is_inside_tree():
			root.visible = _site_side_visible(site) \
				and _is_in_spotlight(root.global_position)
		if _trinkets and i == _trinket_site_index \
				and not bool(site["trinket_taken"]) \
				and root is Node3D and is_instance_valid(root) \
				and root.is_inside_tree() \
				and _site_side_visible(site) \
				and absi(player_step - int(site["step"])) <= note_near_steps:
			if _trinkets.equip_random():
				site["trinket_taken"] = true
				var node = site.get("trinket_node")
				if node is Node3D and is_instance_valid(node):
					node.visible = false
	_update_note(player_step)

func _update_note(player_step: int) -> void:
	var best := -1
	var best_distance := 1 << 30
	for i in _sites.size():
		var site: Dictionary = _sites[i]
		var distance := player_step - int(site["step"])
		if distance < -note_near_steps or distance > note_trail_steps:
			continue
		if not _site_side_visible(site):
			continue
		if absi(distance) < best_distance:
			best_distance = absi(distance)
			best = i
	if best < 0:
		_active_note_index = -1
		_active_note_text = ""
		if _hud:
			_hud.hide_note()
		return
	var site: Dictionary = _sites[best]
	var text := str(site["note"])
	_active_note_index = best
	_active_note_text = text
	# show_note is a no-op while the same note is visible, but it restores the
	# note after a restart/debug teleport hid every HUD element.
	if _hud:
		_hud.show_note(text)

func _site_side_visible(site: Dictionary) -> bool:
	var fork_index := int(site["fork_index"])
	if fork_index < 0 or _fork == null:
		return true
	return _fork.get_active_index() == fork_index \
		and _fork.get_active_side() == int(site["fork_side"])

func _is_in_spotlight(world_position: Vector3) -> bool:
	var spotlight: SpotLight3D = _refs.spotlight if _refs else null
	return Lighting.is_in_spotlight(spotlight, world_position)

# --- Probe API ------------------------------------------------------------

func get_sites() -> Array[Dictionary]:
	return _sites

func get_site_count() -> int:
	return _sites.size()

func get_trinket_site_index() -> int:
	return _trinket_site_index

func get_notes() -> Array[String]:
	return _notes

func get_active_note_text() -> String:
	return _active_note_text

func has_trinket_site(index: int) -> bool:
	return index == _trinket_site_index
