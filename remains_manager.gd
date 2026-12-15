class_name RemainsManager
extends Node3D
## Three climber remains per run, their notes and the single trinket search.
##
## Remains are planned after the obstacle plan is built, so the existing
## obstacle placement for a seed never changes. Each site is a simple cube body
## with a lantern on a side ledge beside the stairs (or beside one fork path).
## The body is hidden until the player is close; passing shows a teaser, while
## looking at it and standing still opens the full note and searches the body.

const Stairs := preload("res://stairs.gd")
const DATA_PATH := "res://data/climber_notes.json"
const FALLBACK_NOTES: Array[Dictionary] = [
	{
		"teaser": "A body lies here, clutching a note...",
		"text": "Don't stop. It only comes closer when you stop.",
	},
	{
		"teaser": "Another climber, curled beside a dead lantern...",
		"text": "The wet stone took my lantern. Slow steps, slow steps.",
	},
	{
		"teaser": "A third body waits in the dark, a note in hand...",
		"text": "I saw light above. I swear I saw it.",
	},
]

@export_group("Remains")
## Three sites, roughly quarter/half/three-quarter height.
@export var remain_target_steps: Array[int] = [305, 605, 990]
@export var remain_jitter_steps := 30
@export var shrine_clearance := 5
## Keep the side ledge clear of the widened fork transitions.
@export var fork_clearance := 5
@export var remain_min_spacing := 8
## Never place a body inside an obstacle's reservation, or within this many
## steps of one. Bodies belong in calm stretches.
@export var calm_clearance := 4

@export_group("Body reveal and teaser")
## Bodies stay completely hidden until the player is this close.
@export var reveal_steps := 4
## The teaser line appears at this distance.
@export var teaser_steps := 3

@export_group("Reading")
## How many steps before the body a note may be opened.
@export var read_distance_steps := 4
## Camera forward dot needed to count as "clearly facing" the body.
@export_range(0.0, 1.0, 0.01) var read_look_dot := 0.85
## Seconds of looking + standing still before the note opens.
@export var read_stand_time := 1.0
## Shown while level with a body and looking toward it.
@export var read_hint_text := "Hold still to read"
## Darkness keeps rising at this fraction of its normal speed while reading.
@export_range(0.0, 1.0, 0.01) var reading_darkness_scale := 0.15
## The vignette pulse runs at this fraction of its normal speed.
@export_range(0.0, 1.0, 0.01) var reading_pulse_scale := 0.3
## Stamina regeneration while reading. 0 = stopped; set higher to slow it down.
@export_range(0.0, 1.0, 0.01) var reading_stamina_regen_scale := 0.0
## Audio pitch while reading (the "slow-mo" drone/breath).
@export_range(0.25, 1.0, 0.01) var reading_audio_pitch := 0.72
## Darkness at or above this level stops rising completely while reading,
## so reading can never get you caught.
@export_range(0.0, 1.0, 0.01) var reading_freeze_level := 0.7
## After a note closes, the darkness waits this long before rising again.
@export_range(0.0, 10.0, 0.1) var after_read_darkness_hold := 2.0

@export_group("References")
@export_node_path("Node") var main_path: NodePath
@export_node_path("Node") var refs_path: NodePath
@export_node_path("Node") var lanes_path: NodePath
@export_node_path("Node") var whispers_path: NodePath
@export_node_path("Node") var stairs_path: NodePath
@export_node_path("Node") var spawner_path: NodePath
@export_node_path("Node") var fork_path: NodePath
@export_node_path("Node") var shrine_path: NodePath
@export_node_path("Node") var trinkets_path: NodePath
@export_node_path("Node") var hud_path: NodePath
@export_node_path("Node") var segments_path: NodePath
## Keep-or-take choice shown when a trinket is found while one is carried.
@export_node_path("Control") var trinket_choice_path: NodePath

var _main: Node
var _refs: GameRefs
var _lanes: Lanes
var _whispers: Node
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
var _notes: Array[Dictionary] = []
var _sites: Array[Dictionary] = []
var _planned := false
var _trinket_site_index := -1
var _active_note_index := -1
var _active_note_text := ""
var _last_player_step := -1
var _still_time := 0.0
var _candidate_index := -1
var _reading := false
var _reading_index := -1
var _read_cooldown := 0.0
var _pending_trinket_notice: Dictionary = {}
## A trinket offered at this reading while another one is carried.
var _pending_swap: TrinketData = null
var _swap_site := -1
var _choosing := false
var _trinket_choice: Node

func _ready() -> void:
	_main = get_node_or_null(main_path)
	_refs = get_node_or_null(refs_path) as GameRefs
	_lanes = get_node_or_null(lanes_path) as Lanes
	_whispers = get_node_or_null(whispers_path)
	_stairs = get_node_or_null(stairs_path) as Stairs
	_spawner = get_node_or_null(spawner_path) as ObstacleSpawner
	_fork = get_node_or_null(fork_path) as ForkManager
	_shrine = get_node_or_null(shrine_path) as Shrine
	_trinkets = get_node_or_null(trinkets_path) as TrinketManager
	_hud = get_node_or_null(hud_path) as HudFeedback
	_segments = get_node_or_null(segments_path) as SegmentManager
	_trinket_choice = get_node_or_null(trinket_choice_path)
	if _trinket_choice and _trinket_choice.has_signal("chosen"):
		_trinket_choice.connect("chosen", _on_swap_chosen)
	_load_notes()
	if _refs and _refs.events:
		_refs.events.step_taken.connect(_on_step_taken)
		_refs.events.restarted.connect(_on_restarted)
		_refs.events.caught.connect(_on_caught)
		_refs.events.shrine_entered.connect(_on_shrine_entered)
		_refs.events.safety_warning.connect(_on_safety_warning)
	var stepping := _main.get_node_or_null("Stepping") if _main else null
	if stepping and stepping.has_signal("step_started"):
		stepping.connect("step_started", _on_step_started)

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
			var teaser := str(entry.get("teaser", ""))
			if not text.is_empty():
				if teaser.is_empty():
					teaser = "A body lies here, clutching a note..."
				_notes.append({"text": text, "teaser": teaser})
		elif entry is String:
			if not entry.is_empty():
				_notes.append({
					"text": entry,
					"teaser": "A body lies here, clutching a note...",
				})
	if _notes.is_empty():
		_use_notes_fallback("climber_notes.json has no valid note entries")

func _use_notes_fallback(reason: String) -> void:
	notes_fallback = true
	notes_warning = reason
	push_warning("[Remains] %s; using built-in fallback notes." % reason)
	_notes.assign(FALLBACK_NOTES.duplicate(true))

# --- Planning -------------------------------------------------------------

func plan_for_run(seed_value: int) -> void:
	_sync_split_state()
	_rebuild_sites(seed_value)

func revalidate_after_checkpoint() -> void:
	_sync_split_state()
	_revalidate_sites()

## Planning must not read split landings from a previous run. SegmentManager
## builds the current plan before this pass runs.
func _sync_split_state() -> void:
	if _segments and _segments.has_method("get_split_landing_steps"):
		var landings: Array[int] = []
		landings.assign(_segments.call("get_split_landing_steps"))
		_split_landings = landings
		_split_clearance = maxi(0, _segments.split_content_clearance)
	else:
		_split_landings.clear()
		_split_clearance = 5

func debug_prepare_run(seed_value: int) -> void:
	plan_for_run(seed_value)

func _rebuild_sites(seed_value: int) -> void:
	if not Features.remains_and_trinkets:
		_clear_site_nodes()
		_sites.clear()
		_planned = true
		_trinket_site_index = -1
		return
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
		var note_entry: Dictionary = _notes[i % _notes.size()]
		var note := str(note_entry.get("text", ""))
		var teaser := str(note_entry.get("teaser", ""))
		_sites.append({
			"index": i,
			"target": target,
			"step": step,
			"side": side,
			"fork_index": fork_index,
			"fork_side": fork_side,
			"note": note,
			"teaser": teaser,
			"searched": false,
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
	if _spawner and _spawner.has_obstacle_within(step, calm_clearance):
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
	if _spawner and _spawner.has_obstacle_within(step, calm_clearance):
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
	# Every site is on a fork path: any of them will do.
	var candidates: Array[int] = reachable
	if candidates.is_empty():
		for i in _sites.size():
			candidates.append(i)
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
	for i in _sites.size():
		var site: Dictionary = _sites[i]
		var step := int(site["step"])
		if step < from_step or step > to_step:
			continue
		if _reading and _reading_index == i:
			close_reading(false)
		var root = site.get("root")
		if is_instance_valid(root) and root is Node3D:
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

	# One big cube for the body, one small cube for the head. All three bodies
	# are deliberately identical; the trinket body has no visible marker.
	var body_mesh := BoxMesh.new()
	body_mesh.size = Vector3(0.46, 0.58, 0.34)
	body_mesh.material = cloth_material
	var body := MeshInstance3D.new()
	body.name = "Body"
	body.mesh = body_mesh
	body.position = Vector3(-side_sign * 0.04, 0.35, 0.02)
	body.rotation.z = -side_sign * deg_to_rad(16.0)
	body.rotation.x = deg_to_rad(8.0)
	root.add_child(body)

	var head_mesh := BoxMesh.new()
	head_mesh.size = Vector3(0.24, 0.24, 0.24)
	head_mesh.material = skin_material
	var head := MeshInstance3D.new()
	head.name = "Head"
	head.mesh = head_mesh
	head.position = Vector3(-side_sign * 0.09, 0.72, 0.05)
	head.rotation.z = -side_sign * deg_to_rad(22.0)
	head.rotation.x = deg_to_rad(7.0)
	root.add_child(head)

	# A tiny lantern with a very weak, short-range warm light. The body only
	# becomes visible near the player, so this never reads from far away.
	var lantern_mesh := BoxMesh.new()
	lantern_mesh.size = Vector3(0.16, 0.18, 0.16)
	lantern_mesh.material = metal_material
	var lantern := MeshInstance3D.new()
	lantern.name = "Lantern"
	lantern.mesh = lantern_mesh
	lantern.position = Vector3(side_sign * 0.3, 0.17, 0.22)
	lantern.rotation.z = side_sign * deg_to_rad(22.0)
	root.add_child(lantern)
	var glass_material := _material(Color(0.42, 0.22, 0.06), 0.6)
	glass_material.emission_enabled = true
	glass_material.emission = Color(0.9, 0.45, 0.1)
	glass_material.emission_energy_multiplier = 0.35
	var glass_mesh := BoxMesh.new()
	glass_mesh.size = Vector3(0.09, 0.11, 0.09)
	glass_mesh.material = glass_material
	var glass := MeshInstance3D.new()
	glass.name = "LanternGlass"
	glass.mesh = glass_mesh
	glass.position = lantern.position
	root.add_child(glass)

	var lantern_light := OmniLight3D.new()
	lantern_light.name = "LanternLight"
	lantern_light.position = lantern.position + Vector3(0.0, 0.08, 0.0)
	lantern_light.light_color = Color(1.0, 0.55, 0.22)
	lantern_light.light_energy = 0.28
	lantern_light.omni_range = 2.4
	lantern_light.omni_attenuation = 1.8
	lantern_light.shadow_enabled = false
	root.add_child(lantern_light)

	site["root"] = root
	site["trinket_node"] = null
	site["body"] = body
	site["head"] = head
	site["lantern"] = lantern
	site["lantern_light"] = lantern_light

func _material(color: Color, roughness: float) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = roughness
	return material

func _clear_site_nodes() -> void:
	close_reading(false)
	for site in _sites:
		var root = site.get("root")
		if is_instance_valid(root):
			root.queue_free()
		site["root"] = null
		site["trinket_node"] = null
	_active_note_index = -1
	_active_note_text = ""

# --- Per-frame reveal, teaser and reading --------------------------------

func _process(delta: float) -> void:
	if not Features.remains_and_trinkets:
		return
	if _sites.is_empty() or _main == null:
		return
	var player_step := int(_main.get_step_count())
	_update_site_visibility(player_step)
	if _read_cooldown > 0.0:
		_read_cooldown = maxf(0.0, _read_cooldown - delta)
	if _reading or _choosing:
		return
	if player_step != _last_player_step:
		_last_player_step = player_step
		_still_time = 0.0
		_candidate_index = -1
	_update_teaser(player_step)
	_update_reading_candidate(delta, player_step)

func _update_site_visibility(player_step: int) -> void:
	for site in _sites:
		var root = site.get("root")
		if not (root is Node3D) or not is_instance_valid(root) \
				or not root.is_inside_tree():
			continue
		var near := absi(player_step - int(site["step"])) <= reveal_steps
		root.visible = near and _site_side_visible(site)
		var light = site.get("lantern_light")
		if light is OmniLight3D and is_instance_valid(light):
			(light as OmniLight3D).visible = root.visible

func _update_teaser(player_step: int) -> void:
	if _hud == null:
		return
	var best := -1
	var best_distance := 1 << 30
	for i in _sites.size():
		var site: Dictionary = _sites[i]
		var before := int(site["step"]) - player_step
		var distance := absi(before)
		if distance > teaser_steps and (before < 0 or before > read_distance_steps):
			continue
		if not _site_side_visible(site):
			continue
		if distance < best_distance:
			best_distance = distance
			best = i
	if best < 0:
		_active_note_index = -1
		_active_note_text = ""
		_hud.hide_note()
		return
	var site: Dictionary = _sites[best]
	_active_note_index = best
	var before := int(site["step"]) - player_step
	if before >= 0 and before <= read_distance_steps \
			and _looks_toward_site(site) and _looking_at_site(site):
		_active_note_text = read_hint_text
	elif absi(before) <= teaser_steps:
		_active_note_text = str(site.get("teaser", ""))
	else:
		_active_note_index = -1
		_active_note_text = ""
		_hud.hide_note()
		return
	_hud.show_note(_active_note_text)

func _update_reading_candidate(delta: float, player_step: int) -> void:
	if _read_cooldown > 0.0:
		_still_time = 0.0
		_candidate_index = -1
		return
	var index := _read_candidate(player_step)
	if index < 0:
		_still_time = 0.0
		_candidate_index = -1
		return
	var site: Dictionary = _sites[index]
	if index != _candidate_index:
		_candidate_index = index
		_still_time = 0.0
	if int(_main.get_state()) != 0:
		_still_time = 0.0
		return
	if not _looks_toward_site(site):
		_still_time = 0.0
		return
	if not _looking_at_site(site):
		_still_time = 0.0
		return
	_still_time += delta
	if _still_time >= read_stand_time:
		_open_reading(index)

func _read_candidate(player_step: int) -> int:
	var best := -1
	var best_distance := 1 << 30
	for i in _sites.size():
		var site: Dictionary = _sites[i]
		var before := int(site["step"]) - player_step
		if before < 0 or before > read_distance_steps:
			continue
		if not _site_side_visible(site):
			continue
		if before < best_distance:
			best_distance = before
			best = i
	return best

## The player must deliberately turn past the lane deadzone toward the side
## the body sits on. Straight ahead and the opposite side never qualify.
func _looks_toward_site(site: Dictionary) -> bool:
	if _refs == null or _refs.player == null:
		return false
	var deadzone := 15.0
	if _lanes:
		deadzone = _lanes.lane_look_deadzone_deg
	var yaw_deg := rad_to_deg(_refs.player.rotation.y)
	if int(site["side"]) == 0:
		return yaw_deg > deadzone
	return yaw_deg < -deadzone

func _looking_at_site(site: Dictionary) -> bool:
	var root = site.get("root")
	var camera: Camera3D = _refs.camera if _refs else null
	if camera == null or not is_instance_valid(root) or not (root is Node3D):
		return false
	var to := (root as Node3D).global_position - camera.global_position
	if to.length_squared() < 0.0001:
		return false
	var forward := -camera.global_transform.basis.z
	return forward.dot(to.normalized()) >= read_look_dot

func _open_reading(index: int) -> void:
	if _reading or index < 0 or index >= _sites.size():
		return
	var site: Dictionary = _sites[index]
	var root = site.get("root")
	if not (root is Node3D) or not is_instance_valid(root):
		return
	_reading = true
	_reading_index = index
	_still_time = 0.0
	_candidate_index = index
	_pending_trinket_notice.clear()
	site["searched"] = true
	if _refs and _refs.reading_panel:
		_refs.reading_panel.visible = true
	if _refs and _refs.reading_text:
		_refs.reading_text.text = str(site.get("note", ""))
	_hide_other_notices()
	_active_note_index = index
	_active_note_text = str(site.get("note", ""))
	_set_reading_effects(true)
	# The step that closes the note never stumbles or slips.
	_forgive_next_step()
	_pending_swap = null
	_swap_site = -1
	if _trinkets and has_trinket_site(index) and not bool(site["trinket_taken"]) \
			and _trinkets.has_trinket():
		if _trinkets.is_carried_broken():
			# A broken trinket won't let go: no new one until it is cleansed.
			site["trinket_taken"] = true
			var held := _trinkets.get_active_trinket()
			_pending_trinket_notice = {
				"broken": true,
				"name": held.display_name if held else "trinket",
			}
		else:
			# Keep or take: offered once the player presses a step button.
			_pending_swap = _trinkets.pick_offer()
			_swap_site = index if _pending_swap else -1
	elif _trinkets and has_trinket_site(index) and not bool(site["trinket_taken"]):
		var gained := _trinkets.equip_random(-1, false)
		site["trinket_taken"] = true
		if gained:
			var trinket := _trinkets.get_active_trinket()
			if trinket:
				_pending_trinket_notice = {
					"name": trinket.display_name,
					"description": trinket.description,
					"effect": trinket.get_effect_text(
						_trinkets.get_active_state()),
				}

func _hide_other_notices() -> void:
	if _hud:
		_hud.hide_note_immediately()
	if _refs:
		if _refs.slip_text:
			_refs.slip_text.visible = false
		if _refs.teleport_text:
			_refs.teleport_text.visible = false
		if _refs.treasure_notice:
			_refs.treasure_notice.visible = false
		if _refs.wind_notice:
			_refs.wind_notice.visible = false
		if _refs.wind_timer:
			_refs.wind_timer.visible = false
	if _whispers and _whispers.has_method("_hide_active"):
		_whispers.call("_hide_active")

func close_reading(show_pending_notice := true) -> void:
	if not _reading:
		return
	_reading = false
	_reading_index = -1
	_still_time = 0.0
	_candidate_index = -1
	_read_cooldown = 0.35
	if _refs and _refs.reading_panel:
		_refs.reading_panel.visible = false
	_set_reading_effects(false)
	_pending_swap = null
	_swap_site = -1
	if show_pending_notice:
		_hold_darkness_after_reading()
	var pending := _pending_trinket_notice.duplicate()
	_pending_trinket_notice.clear()
	if show_pending_notice and not pending.is_empty() and _hud:
		if pending.has("broken"):
			_hud.show_trinket_state(
				"Your broken %s won't let go:" % str(pending["name"]),
				"Only a shrine's cleansing can free it.",
				TrinketManager.TINT_BROKEN)
		else:
			_hud.show_trinket_found(str(pending["name"]),
				str(pending["description"]), str(pending["effect"]))

# --- Keep or take a trinket ------------------------------------------------

## True while a note offering a second trinket is open: the next step press
## opens the keep-or-take choice instead of stepping.
func is_swap_waiting() -> bool:
	return _reading and _pending_swap != null

func is_choosing_trinket() -> bool:
	return _choosing

## Called by main.gd on a step press while is_swap_waiting().
func begin_swap_choice() -> void:
	if not is_swap_waiting() or _trinket_choice == null or _trinkets == null:
		return
	var offer := _pending_swap
	var site_index := _swap_site
	var held := _trinkets.get_active_trinket()
	var held_state := _trinkets.get_active_state()
	# The note closes; the reading effects (slow darkness) stay on while the
	# player chooses.
	_reading = false
	_reading_index = -1
	_still_time = 0.0
	_candidate_index = -1
	if _refs and _refs.reading_panel:
		_refs.reading_panel.visible = false
	_pending_swap = offer
	_swap_site = site_index
	_choosing = true
	_trinket_choice.call("open",
		"%s (%s)" % [held.display_name, _trinkets.get_state_name(held_state)],
		"%s\n%s" % [held.description, held.get_effect_text(held_state)],
		offer.display_name,
		"%s\n%s" % [offer.description, offer.get_effect_text(
			TrinketManager.State.INTACT)])

## Choose without the UI (tests, probes): 0 keep, 1 take.
func choose_swap(side: int) -> void:
	if _choosing and _trinket_choice:
		_trinket_choice.call("choose", side)

func _on_swap_chosen(take_new: bool) -> void:
	if not _choosing:
		return
	if take_new and _trinkets and _pending_swap:
		_trinkets.take_trinket(_pending_swap)
	if _swap_site >= 0 and _swap_site < _sites.size():
		_sites[_swap_site]["trinket_taken"] = true
	_end_swap(true)

func _end_swap(finished: bool) -> void:
	_choosing = false
	_pending_swap = null
	_swap_site = -1
	_read_cooldown = 0.35
	if _trinket_choice and not finished:
		_trinket_choice.call("cancel")
	_set_reading_effects(false)
	if finished:
		_forgive_next_step()
		_hold_darkness_after_reading()

# --- After reading -------------------------------------------------------------

## The next step after a note can't stumble or slip.
func _forgive_next_step() -> void:
	var stepping := _main.get_node_or_null("Stepping") if _main else null
	if stepping and stepping.has_method("forgive_next_step"):
		stepping.call("forgive_next_step")

## The darkness waits a moment after a note closes.
func _hold_darkness_after_reading() -> void:
	if _refs and _refs.darkness and _refs.darkness.has_method("hold_rise"):
		_refs.darkness.call("hold_rise", after_read_darkness_hold)

## Probe hook: open this body's note as if the player had looked and waited.
func debug_open_reading(index: int) -> bool:
	if index < 0 or index >= _sites.size() or _reading:
		return false
	_open_reading(index)
	return _reading

func _set_reading_effects(enabled: bool) -> void:
	if _refs == null:
		return
	if _refs.darkness:
		_refs.darkness.set_reading_mode(enabled, reading_darkness_scale,
			reading_pulse_scale, reading_audio_pitch)
		if _refs.darkness.has_method("set_reading_freeze_level"):
			_refs.darkness.call("set_reading_freeze_level", reading_freeze_level)
	if _refs.stamina:
		_refs.stamina.set_reading_mode(enabled, reading_stamina_regen_scale,
			reading_audio_pitch)

func _on_step_started(step_count: int) -> void:
	_close_reading_for_event()
	_last_player_step = step_count
	_still_time = 0.0

func _on_step_taken(step_count: int) -> void:
	_close_reading_for_event()
	_last_player_step = step_count
	_still_time = 0.0

func _on_restarted(_at_checkpoint: bool, _step: int) -> void:
	_close_reading_for_event(false)
	if _choosing:
		_end_swap(false)
	_last_player_step = -1
	_still_time = 0.0

func _on_caught() -> void:
	_close_reading_for_event(false)
	if _choosing:
		_end_swap(false)

func _on_shrine_entered(_step: int, _cube_x: float) -> void:
	_close_reading_for_event(false)

func _on_safety_warning() -> void:
	_close_reading_for_event(false)

func _close_reading_for_event(show_pending_notice := true) -> void:
	if _reading:
		close_reading(show_pending_notice)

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

func get_note_count() -> int:
	return _notes.size()

func get_note_text(index: int) -> String:
	if index < 0 or index >= _notes.size():
		return ""
	return str(_notes[index].get("text", ""))

func get_note_teaser(index: int) -> String:
	if index < 0 or index >= _notes.size():
		return ""
	return str(_notes[index].get("teaser", ""))

func get_notes() -> Array[String]:
	var texts: Array[String] = []
	for entry in _notes:
		texts.append(str(entry.get("text", "")))
	return texts

func get_active_note_text() -> String:
	return _active_note_text

func is_reading() -> bool:
	return _reading

func get_reading_index() -> int:
	return _reading_index

func get_still_time() -> float:
	return _still_time

func get_candidate_index() -> int:
	return _candidate_index

func get_site_world_position(index: int) -> Vector3:
	if index < 0 or index >= _sites.size():
		return Vector3.ZERO
	var root = _sites[index].get("root")
	if root is Node3D and is_instance_valid(root):
		return (root as Node3D).global_position
	return Vector3.ZERO

func has_trinket_site(index: int) -> bool:
	return index == _trinket_site_index
