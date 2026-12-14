class_name Shrine
extends Node3D
## Shrine manager for the 1200-step biome.
##
## There are ten base shrine heights. Every run shifts each shrine by a
## seed-derived 15-20 steps earlier or later, then enforces a minimum gap. The
## sixth base shrine is the save shrine.

const Stairs := preload("res://stairs.gd")

@export_group("Shrines")
@export var shrine_base_steps: Array[int] = [
	115, 215, 325, 435, 545, 650, 770, 890, 1010, 1130]
@export var shrine_shift_min := 15
@export var shrine_shift_max := 20
@export var shrine_min_gap := 80
@export var shrine_min_step := 95
## No shrine may enter section 1. The first allowed step is this last step plus
## the clearance.
@export var section_one_last_step := 105
@export var section_one_clearance := 5
## The tutorial shrine: always at this step, never shifted, before the
## seed-shifted shrines. 0 turns it off.
@export var tutorial_shrine_step := 40
## Index into shrine_base_steps that holds the save shrine.
@export var save_shrine_index := 5
@export var choice_lock_time := 1.5
@export var save_message_time := 2.0
@export var landing_width := 6.0
@export var darkness_fade_time := 1.0
@export var camera_turn_time := 0.8
@export var confirmation_time := 1.4
## Shrine dressing stays hidden until the player is this many steps away.
@export var shrine_reveal_steps := 4
@export var shrine_reveal_fade := 0.3
## Safety net for a missed exact-step shrine event (big step, knockback,
## teleport): open an unused shrine once the player is at/just past it.
@export var auto_activate_skipped_shrine := true

@export_group("Hidden alcove")
@export var wall_width := 3.4
@export var wall_height := 2.8
@export var wall_offset := 1.15

@export_group("References")
@export_node_path("Node") var refs_path: NodePath
@export_node_path("Node") var camera_fx_path: NodePath

var _refs: GameRefs
var _camera_fx: CameraFx
var _stairs: Stairs
var _player: Node3D
var _camera_bob: Node3D
var _head: Node3D
var _stamina: Stamina
var _darkness: Darkness
var _upgrades: Upgrades
var _trinkets: TrinketManager
var _ui: Control
var _choices_root: Control
var _confirmation: Label
var _title: Label
var _left_name: Label
var _left_desc: Label
var _right_name: Label
var _right_desc: Label

var _sites: Array[Dictionary] = []
var _active := false
var _active_index := -1
var _last_step_event := 0
var _chosen := false
var _choices: Array[ItemData] = []
var _replace_ids: Array[String] = []
var _cleansing_side := -1
var _turn_tween: Tween
var _run_seed := 0
var _current_steps: Array[int] = []

var _locked := false
var _lock_left := 0.0
var _choice_labels: Array[Label] = []

var _checkpoint_saved := false
var _checkpoint_step := 0
var _checkpoint_items: Dictionary = {}
var _save_message_tween: Tween

func _ready() -> void:
	_refs = get_node_or_null(refs_path) as GameRefs
	_camera_fx = get_node_or_null(camera_fx_path) as CameraFx
	_stairs = _refs.stairs
	_player = _refs.player
	_camera_bob = _refs.camera_bob
	_head = _refs.head
	_stamina = _refs.stamina
	_darkness = _refs.darkness
	_upgrades = _refs.upgrades
	_trinkets = _refs.trinkets
	_ui = _refs.shrine_ui

	if _ui:
		_choices_root = _ui.get_node_or_null("Panel/Choices") as Control
		_confirmation = _ui.get_node_or_null("Panel/Confirmation") as Label
		if _choices_root:
			_title = _choices_root.get_node_or_null("Title") as Label
			_left_name = _choices_root.get_node_or_null("LeftName") as Label
			_left_desc = _choices_root.get_node_or_null("LeftDesc") as Label
			_right_name = _choices_root.get_node_or_null("RightName") as Label
			_right_desc = _choices_root.get_node_or_null("RightDesc") as Label
			for label in [_left_name, _left_desc, _right_name, _right_desc]:
				if label:
					_choice_labels.append(label)
		_ui.visible = false

	_prepare_steps(0)
	_build_sites()

## Called by the spawner before a new run's obstacle plan. Rebuilds the ten
## shrine sites at their seed-shifted heights.
func prepare_run(seed_value: int) -> void:
	detach_all_sites()
	_sites.clear()
	_active = false
	_active_index = -1
	_chosen = false
	_locked = false
	_lock_left = 0.0
	_choices.clear()
	_replace_ids.clear()
	_checkpoint_saved = false
	_checkpoint_step = 0
	_checkpoint_items = {}
	_prepare_steps(seed_value)
	_build_sites()

func _prepare_steps(seed_value: int) -> void:
	_run_seed = seed_value
	_current_steps = _generate_shrine_steps(seed_value)
	if has_tutorial_shrine():
		_current_steps.push_front(tutorial_shrine_step)

## True when the fixed tutorial shrine is the first site.
func has_tutorial_shrine() -> bool:
	return tutorial_shrine_step > 0

func _generate_shrine_steps(seed_value: int) -> Array[int]:
	if shrine_base_steps.is_empty():
		return []
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value ^ 0x5A17C0DE
	var shift_min := maxi(0, mini(shrine_shift_min, shrine_shift_max))
	var shift_max := maxi(shift_min, shrine_shift_max)
	for attempt in 256:
		var steps: Array[int] = []
		for base in shrine_base_steps:
			var amount := rng.randi_range(shift_min, shift_max)
			var direction := -1 if rng.randi_range(0, 1) == 0 else 1
			steps.append(int(base) + direction * amount)
		if _valid_shrine_steps(steps):
			return steps
	# The base layout is itself valid (gaps > 80, all after 95).
	var fallback: Array[int] = []
	for base in shrine_base_steps:
		fallback.append(int(base))
	return fallback

func _valid_shrine_steps(steps: Array[int]) -> bool:
	if steps.is_empty():
		return false
	if steps[0] < _minimum_shrine_step():
		return false
	for i in range(1, steps.size()):
		if steps[i] - steps[i - 1] < shrine_min_gap:
			return false
	return steps[steps.size() - 1] <= Stairs.STEP_COUNT

func _minimum_shrine_step() -> int:
	return maxi(shrine_min_step,
		section_one_last_step + section_one_clearance)

func _process(delta: float) -> void:
	if not Features.shrines:
		return
	_update_site_reveals()
	if auto_activate_skipped_shrine and not _active and _player:
		var player_step := roundi(_player.global_position.y / Stairs.STEP_HEIGHT)
		for i in _sites.size():
			var site_step := int(_sites[i]["step"])
			if not bool(_sites[i]["used"]) and player_step >= site_step \
					and player_step - site_step <= shrine_reveal_steps:
				_begin(i)
				break
	if not _active or not _locked:
		return
	_lock_left = maxf(0.0, _lock_left - delta)
	var holding := Input.is_action_pressed("step_left") or Input.is_action_pressed("step_right")
	if _lock_left > 0.0:
		_set_countdown_text(str(ceili(_lock_left)))
	elif holding:
		_set_countdown_text("RELEASE BOTH")
	else:
		_unlock_choices()

# --- Site construction ----------------------------------------------------

func _shrine_steps() -> Array[int]:
	return _current_steps.duplicate()

func get_shrine_steps() -> Array[int]:
	return _shrine_steps()

func get_sites() -> Array[Dictionary]:
	return _sites

## Steps of the shrines that save an in-memory checkpoint.
func get_save_shrine_steps() -> Array[int]:
	var steps: Array[int] = []
	for site in _sites:
		if bool(site["save"]):
			steps.append(int(site["step"]))
	return steps

func next_shrine_step(after_step: int) -> int:
	for site in _sites:
		if int(site["step"]) > after_step:
			return int(site["step"])
	return -1

func _build_sites() -> void:
	var steps := _shrine_steps()
	var save_indices := _save_site_indices(steps)
	for i in steps.size():
		_build_site(i, steps[i], save_indices.has(i))

func _save_site_indices(_steps: Array[int]) -> Array[int]:
	# save_shrine_index counts the seed-shifted shrines only.
	var index := save_shrine_index + (1 if has_tutorial_shrine() else 0)
	if save_shrine_index >= 0 and index < _steps.size():
		return [index]
	return []

func _build_site(index: int, step: int, is_save: bool) -> void:
	_sites.append({
		"index": index,
		"step": step,
		"root": null,
		"cube": null,
		"landing": null,
		"platform": null,
		"lights": [],
		"wall": null,
		"used": false,
		"save": is_save,
		"revealed": false,
		"reveal_tween": null,
	})

func _build_site_nodes(index: int, parent_root: Node3D) -> void:
	var site: Dictionary = _sites[index]
	var step := int(site["step"])
	var is_save := bool(site["save"])
	if site.get("root") != null or _stairs == null \
			or step < 1 or step > _stairs.get_step_count() or parent_root == null:
		return
	var step_node := _stairs.get_step_node(step)
	if step_node == null or not step_node.is_inside_tree():
		return
	var box := step_node.mesh as BoxMesh
	if box == null:
		return
	var top := step_node.position.y + box.size.y * 0.5
	var center_z := step_node.position.z
	var site_root := Node3D.new()
	site_root.name = "ShrineSite%02d" % index
	parent_root.add_child(site_root)

	var rock_material := StandardMaterial3D.new()
	rock_material.albedo_color = Color(0.10, 0.095, 0.085)
	rock_material.roughness = 0.98
	var landing_material := StandardMaterial3D.new()
	landing_material.albedo_color = Color(0.26, 0.24, 0.22)
	landing_material.roughness = 0.95

	var landing_mesh := BoxMesh.new()
	landing_mesh.size = Vector3(
		landing_width + (1.4 if is_save else 0.0), 0.08, 1.1)
	landing_mesh.material = landing_material
	var landing := MeshInstance3D.new()
	landing.mesh = landing_mesh
	landing.position = Vector3(0.0, top - 0.05, center_z)
	site_root.add_child(landing)

	var platform_size := 2.15 if is_save else 1.5
	var platform_mesh := BoxMesh.new()
	platform_mesh.size = Vector3(platform_size, 0.25, platform_size)
	platform_mesh.material = landing_material
	var platform := MeshInstance3D.new()
	platform.mesh = platform_mesh
	platform.position = Vector3(-2.6, top + 0.125, center_z)
	site_root.add_child(platform)

	var cube_size := 0.9 if is_save else 0.6
	var cube_material := StandardMaterial3D.new()
	cube_material.albedo_color = Color(0.16, 0.38, 0.58) if is_save \
		else Color(0.35, 0.23, 0.12)
	cube_material.emission_enabled = true
	cube_material.emission = Color(0.2, 0.55, 0.9) if is_save \
		else Color(0.8, 0.35, 0.1)
	cube_material.emission_energy_multiplier = 0.9
	cube_material.roughness = 0.7
	var cube_mesh := BoxMesh.new()
	cube_mesh.size = Vector3(cube_size, cube_size, cube_size)
	cube_mesh.material = cube_material
	var cube := MeshInstance3D.new()
	cube.mesh = cube_mesh
	cube.position = Vector3(-2.6, top + 0.25 + cube_size * 0.5, center_z)
	site_root.add_child(cube)

	var light := OmniLight3D.new()
	light.position = Vector3(-2.6, top + 1.2, center_z + 0.15)
	light.light_color = Color(0.55, 0.8, 1.0) if is_save else Color(1.0, 0.66, 0.4)
	light.light_energy = 2.6 if is_save else 2.2
	light.omni_range = 4.0
	light.shadow_enabled = true
	site_root.add_child(light)
	var lights: Array[OmniLight3D] = [light]
	if is_save:
		var second_light := OmniLight3D.new()
		second_light.position = Vector3(-2.6, top + 0.9, center_z - 0.65)
		second_light.light_color = Color(0.35, 0.62, 0.95)
		second_light.light_energy = 1.4
		second_light.omni_range = 3.0
		second_light.shadow_enabled = true
		site_root.add_child(second_light)
		lights.append(second_light)

	var wall_mesh := BoxMesh.new()
	wall_mesh.size = Vector3(wall_width, wall_height, 0.6)
	wall_mesh.material = rock_material
	var wall := MeshInstance3D.new()
	wall.mesh = wall_mesh
	wall.position = Vector3(-2.6, top + wall_height * 0.5, center_z + wall_offset)
	wall.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	site_root.add_child(wall)

	var base_energies: Array[float] = []
	for entry_light in lights:
		base_energies.append(entry_light.light_energy)
		entry_light.visible = false
		entry_light.light_energy = 0.0
	platform.visible = false
	cube.visible = false
	platform.transparency = 1.0
	cube.transparency = 1.0
	site["base_energies"] = base_energies
	site["revealed"] = false
	site["root"] = site_root
	site["cube"] = cube
	site["landing"] = landing
	site["platform"] = platform
	site["lights"] = lights
	site["wall"] = wall

## Segment streaming: build shrine nodes only while their segment is loaded.
func attach_sites_in_range(from_step: int, to_step: int,
		segment_root: Node3D) -> void:
	for i in _sites.size():
		var site: Dictionary = _sites[i]
		var step := int(site["step"])
		if step < from_step or step > to_step:
			continue
		_build_site_nodes(i, segment_root)

func detach_sites_in_range(from_step: int, to_step: int) -> void:
	for site in _sites:
		var step := int(site["step"])
		if step < from_step or step > to_step:
			continue
		var site_root = site.get("root")
		if site_root is Node3D and is_instance_valid(site_root):
			site_root.queue_free()
		site["root"] = null
		site["cube"] = null
		site["landing"] = null
		site["platform"] = null
		site["lights"] = []
		site["wall"] = null

func detach_all_sites() -> void:
	detach_sites_in_range(1, Stairs.STEP_COUNT)

func _update_site_reveals() -> void:
	if _player == null:
		return
	var player_step := roundi(_player.global_position.y / Stairs.STEP_HEIGHT)
	for site in _sites:
		var root = site.get("root")
		if not (root is Node3D) or not is_instance_valid(root) \
				or not root.is_inside_tree():
			continue
		var reveal := absi(player_step - int(site["step"])) \
			<= shrine_reveal_steps
		if reveal != bool(site.get("revealed", false)):
			_set_site_reveal(site, reveal)

func _set_site_reveal(site: Dictionary, reveal: bool) -> void:
	var tween = site.get("reveal_tween")
	if tween is Tween and tween.is_valid():
		tween.kill()
	site["revealed"] = reveal
	var cube = site.get("cube")
	var platform = site.get("platform")
	var lights: Array = site.get("lights", [])
	if not reveal:
		if cube is GeometryInstance3D and is_instance_valid(cube):
			cube.visible = false
			cube.transparency = 1.0
		if platform is GeometryInstance3D and is_instance_valid(platform):
			platform.visible = false
			platform.transparency = 1.0
		for light in lights:
			if light is OmniLight3D and is_instance_valid(light):
				light.visible = false
				light.light_energy = 0.0
		return
	if cube is GeometryInstance3D and is_instance_valid(cube):
		cube.visible = true
		cube.transparency = 1.0
	if platform is GeometryInstance3D and is_instance_valid(platform):
		platform.visible = true
		platform.transparency = 1.0
	for light in lights:
		if light is OmniLight3D and is_instance_valid(light):
			light.visible = true
			light.light_energy = 0.0
	var fade := create_tween()
	site["reveal_tween"] = fade
	fade.tween_method(_apply_site_reveal_fade.bind(site), 0.0, 1.0,
		maxf(0.01, shrine_reveal_fade))

func _apply_site_reveal_fade(t: float, site: Dictionary) -> void:
	var cube = site.get("cube")
	var platform = site.get("platform")
	if cube is GeometryInstance3D and is_instance_valid(cube):
		cube.transparency = 1.0 - t
	if platform is GeometryInstance3D and is_instance_valid(platform):
		platform.transparency = 1.0 - t
	var lights: Array = site.get("lights", [])
	var base: Array = site.get("base_energies", [])
	for i in mini(lights.size(), base.size()):
		var light = lights[i]
		if light is OmniLight3D and is_instance_valid(light):
			light.light_energy = float(base[i]) * t

func _site_index_at(step: int) -> int:
	for i in _sites.size():
		if int(_sites[i]["step"]) == step:
			return i
	return -1

# --- Flow -----------------------------------------------------------------

func is_active() -> bool:
	return _active

func is_locked() -> bool:
	return _locked

func is_chosen() -> bool:
	return _chosen

func get_choices() -> Array[ItemData]:
	return _choices

func has_checkpoint() -> bool:
	return _checkpoint_saved

func checkpoint_step() -> int:
	return _checkpoint_step

func checkpoint_items() -> Dictionary:
	return _checkpoint_items

## Called by main.gd after a step lands.
func on_player_teleported(step_count: int) -> void:
	_last_step_event = step_count

func on_step_reached(step_count: int) -> void:
	if not Features.shrines:
		return
	_last_step_event = step_count
	if _active:
		return
	var index := _site_index_at(step_count)
	if index < 0 or bool(_sites[index]["used"]):
		return
	_begin(index)

func _begin(index: int) -> void:
	if not Features.shrines or not Features.items:
		return
	if _player == null or _camera_bob == null or _upgrades == null:
		return
	var shrine_step := int(_sites[index]["step"])
	_upgrades.prepare_offers(_run_seed, shrine_step, 2)
	var drawn: Array[ItemData] = _upgrades.get_offer_choices()
	if drawn.is_empty():
		push_error("[SHRINE] No item choices available; shrine will not lock")
		return
	_active = true
	_active_index = index
	_chosen = false
	_locked = true
	_lock_left = choice_lock_time
	_sites[index]["used"] = true
	_cleansing_side = -1
	_replace_ids.clear()
	for i in drawn.size():
		_replace_ids.append(_upgrades.get_offer_replacement(i))
	if _trinkets and drawn.size() >= 2 \
			and _trinkets.should_offer_cleansing(
				int(_sites[index]["step"]), get_shrine_steps()):
		_cleansing_side = mini(
			_trinkets.get_random_cleansing_side(), drawn.size() - 1)

	var site_cube: MeshInstance3D = _sites[index]["cube"]
	var cube_x := site_cube.global_position.x if site_cube else 0.0
	_refs.events.shrine_entered.emit(int(_sites[index]["step"]), cube_x)
	_stamina.reset_stamina()
	_darkness.fade_to_zero(darkness_fade_time)

	_choices.assign(drawn)
	_update_choice_text()
	if _ui:
		_ui.visible = true
	if _choices_root:
		_choices_root.visible = true
	if _confirmation:
		_confirmation.visible = false
	_set_choice_brightness(false)
	_set_countdown_text(str(ceili(choice_lock_time)))
	if _title:
		_title.visible = true
	_turn_to_site(_sites[index])

func choose(side: int) -> void:
	if not Features.shrines or not Features.items:
		return
	if not _active or _chosen or _locked:
		return
	var choice_count := maxi(_choices.size(), _cleansing_side + 1)
	if side < 0 or side >= choice_count:
		return

	_chosen = true
	var site: Dictionary = _sites[_active_index]
	var is_cleansing := side == _cleansing_side
	var cleansing_name := ""
	var chosen_item: ItemData = null
	if is_cleansing:
		var trinket := _trinkets.get_active_trinket() if _trinkets else null
		cleansing_name = trinket.display_name if trinket else "trinket"
		if _trinkets:
			_trinkets.cleanse()
			_trinkets.mark_cleansing_used()
		_cleansing_side = -1
	else:
		chosen_item = _choices[side]
		var replace_id := ""
		if side < _replace_ids.size():
			replace_id = _replace_ids[side]
		if not replace_id.is_empty():
			var lost := _upgrades.get_item_by_id(replace_id)
			if _upgrades.replace_item(chosen_item, replace_id):
				_confirmation.text = "%s lost, %s gained" % [
					lost.display_name if lost else replace_id,
					chosen_item.display_name]
			else:
				_upgrades.add_item(chosen_item)
				_confirmation.text = "GOT: %s\n%s" % [
					chosen_item.display_name, chosen_item.description]
		else:
			_upgrades.add_item(chosen_item)
			_confirmation.text = "GOT: %s\n%s" % [
				chosen_item.display_name, chosen_item.description]

	if _choices_root:
		_choices_root.visible = false
	if _confirmation:
		_confirmation.visible = true
		if is_cleansing:
			_confirmation.text = "CLEANSED: %s\nRestored to INTACT" % cleansing_name

	_turn_back()
	await get_tree().create_timer(confirmation_time).timeout

	var is_save: bool = bool(site["save"])
	if is_save:
		_save_checkpoint(site)
		if _confirmation:
			_confirmation.text = "Progress saved\nCheckpoint at step %d" % int(site["step"])
		await get_tree().create_timer(save_message_time).timeout

	if _ui:
		_ui.visible = false
	_cleansing_side = -1
	_replace_ids.clear()
	# Force a level forward view before the player regains control.
	_refs.events.shrine_finished.emit()
	_active = false
	_locked = false
	if _upgrades:
		_upgrades.recharge_shrine()
	if _stamina:
		_stamina.reset_stamina()
	if _darkness:
		_darkness.reset_darkness()

func _update_choice_text() -> void:
	_set_choice_text(0, _left_name, _left_desc)
	_set_choice_text(1, _right_name, _right_desc)

func _set_choice_text(side: int, name_label: Label, desc_label: Label) -> void:
	if name_label == null or desc_label == null:
		return
	if side == _cleansing_side:
		name_label.text = "Cleansing"
		desc_label.text = "Restore your trinket"
		return
	if side < _choices.size():
		var item := _choices[side]
		var replacement := ""
		if side < _replace_ids.size():
			replacement = _replace_ids[side]
		if not replacement.is_empty():
			var lost := _upgrades.get_item_by_id(replacement) if _upgrades else null
			name_label.text = "%s (replaces %s)" % [
				item.display_name, lost.display_name if lost else replacement]
		else:
			name_label.text = item.display_name
		desc_label.text = item.description
	else:
		name_label.text = ""
		desc_label.text = ""

func get_cleansing_side() -> int:
	return _cleansing_side

func get_choice_replacements() -> Array[String]:
	return _replace_ids.duplicate()

func get_run_seed() -> int:
	return _run_seed

func get_confirmation_text() -> String:
	return _confirmation.text if _confirmation else ""

func _set_countdown_text(text: String) -> void:
	if _title == null:
		return
	_title.text = "SHRINE - UNLOCKING IN %s" % text if text.is_valid_int() \
		else "SHRINE - %s" % text

func _unlock_choices() -> void:
	if _choices.is_empty():
		push_error("[SHRINE] Cannot unlock with no item choices; releasing shrine")
		if _ui:
			_ui.visible = false
		_active = false
		_locked = false
		_turn_back()
		return
	_locked = false
	if _title:
		_title.text = "SHRINE - CHOOSE ONE"
	_set_choice_brightness(true)

func _set_choice_brightness(active: bool) -> void:
	var modulation := Color(1, 1, 1, 1) if active else Color(0.4, 0.4, 0.4, 0.55)
	for label in _choice_labels:
		label.modulate = modulation

# --- Save shrine ----------------------------------------------------------

func _save_checkpoint(site: Dictionary) -> void:
	_checkpoint_saved = true
	_checkpoint_step = int(site["step"])
	_checkpoint_items = _upgrades.make_save_state()
	_refs.events.debug_refresh_requested.emit()

## Full new-run reset (bottom respawn).
func reset_shrine() -> void:
	_turn_tween = null
	_active = false
	_active_index = -1
	_chosen = false
	_locked = false
	_lock_left = 0.0
	_last_step_event = 0
	_choices.clear()
	_replace_ids.clear()
	_checkpoint_saved = false
	_checkpoint_step = 0
	_checkpoint_items = {}
	for site in _sites:
		site["used"] = false
	if _ui:
		_ui.visible = false
	if _choices_root:
		_choices_root.visible = false
	if _confirmation:
		_confirmation.visible = false
	if _camera_bob:
		_camera_bob.rotation.y = 0.0
		_camera_bob.rotation.x = 0.0
		_camera_bob.rotation.z = 0.0

## Checkpoint respawn: shrines up to the checkpoint are already used.
func prepare_checkpoint_restart(step: int) -> void:
	_active = false
	_active_index = -1
	_chosen = false
	_locked = false
	_lock_left = 0.0
	_choices.clear()
	_replace_ids.clear()
	for site in _sites:
		site["used"] = int(site["step"]) <= step
	if _ui:
		_ui.visible = false
	if _camera_bob:
		_camera_bob.rotation.y = 0.0
		_camera_bob.rotation.x = 0.0
		_camera_bob.rotation.z = 0.0

# --- Camera turn ----------------------------------------------------------

func _turn_to_site(site: Dictionary) -> void:
	var cube: MeshInstance3D = site["cube"]
	if cube == null:
		return
	var to := cube.global_position - _camera_bob.global_position
	var horizontal := Vector2(to.x, to.z).length()
	var world_yaw := atan2(-to.x, -to.z)
	var world_pitch := atan2(to.y, maxf(0.001, horizontal))
	var bob_yaw := wrapf(world_yaw - _player.rotation.y, -PI, PI)
	# Aim at the cube center with a level horizon. The pitch is downward
	# because the cube sits below the camera.
	var bob_pitch := clampf(world_pitch - _head.rotation.x,
		deg_to_rad(-30.0), deg_to_rad(-3.0))

	if _turn_tween and _turn_tween.is_valid():
		_turn_tween.kill()
	_turn_tween = create_tween()
	_turn_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_turn_tween.tween_property(_camera_bob, "rotation:y", bob_yaw, camera_turn_time)
	_turn_tween.parallel().tween_property(_camera_bob, "rotation:x", bob_pitch, camera_turn_time)
	# Explicitly level the horizon even if a step/slip/shake left roll behind.
	_turn_tween.parallel().tween_property(_camera_bob, "rotation:z", 0.0, camera_turn_time)

func _turn_back() -> void:
	if _camera_bob == null:
		return
	if _camera_fx:
		_camera_fx.clear_shake()
	if _turn_tween and _turn_tween.is_valid():
		_turn_tween.kill()
	_turn_tween = create_tween()
	_turn_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_turn_tween.tween_property(_camera_bob, "rotation:y", 0.0, camera_turn_time)
	_turn_tween.parallel().tween_property(_camera_bob, "rotation:x", 0.0, camera_turn_time)
	_turn_tween.parallel().tween_property(_camera_bob, "rotation:z", 0.0, camera_turn_time)
