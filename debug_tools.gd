class_name DebugTools
extends Node
## Debug-only tools: debug-menu panel toggle, the debug label, number-key teleports and
## Arrow Up/Down navigation between climber remains.
##
## Everything here is inert in release builds. Gameplay systems never depend on
## this node; it only reads public state and calls the same reset APIs a normal
## restart uses.

@export_group("References")
@export_node_path("Node") var refs_path: NodePath
@export_node_path("Node") var stepping_path: NodePath
@export_node_path("Node") var lanes_path: NodePath
@export_node_path("Node") var spawner_path: NodePath
@export_node_path("Node") var shrine_path: NodePath
@export_node_path("Node") var section_path: NodePath
@export_node_path("Node") var stamina_path: NodePath
@export_node_path("Node") var darkness_path: NodePath
@export_node_path("Node") var feet_path: NodePath
@export_node_path("Node") var hud_path: NodePath
@export_node_path("Node") var remains_path: NodePath
@export_node_path("Node") var player_input_path: NodePath
@export_node_path("Node") var features_panel_path: NodePath

var _refs: GameRefs
var _stepping: Stepping
var _lanes: Lanes
var _spawner: ObstacleSpawner
var _shrine: Shrine
var _section: SectionOne
var _stamina: Stamina
var _darkness: Darkness
var _feet: Feet
var _hud: HudFeedback
var _remains: RemainsManager
var _player_input: PlayerInput
var _features_panel: PanelContainer
var _camera_fx: CameraFx
var _fov_slider: HSlider
var _preset_select: OptionButton
var _obstacle_select: OptionButton
var _feature_checks: Dictionary = {}
var _apply_button: Button
var _refresh_left := 0.0
var _wind_state := "idle"

const PRESET_LABELS := ["Full", "Legs Lab", "Rhythm", "One Obstacle"]
const PRESET_IDS := ["full", "legs_lab", "rhythm", "one_obstacle"]

func _ready() -> void:
	_refs = get_node_or_null(refs_path) as GameRefs
	_stepping = get_node_or_null(stepping_path) as Stepping
	_lanes = get_node_or_null(lanes_path) as Lanes
	_spawner = get_node_or_null(spawner_path) as ObstacleSpawner
	_shrine = get_node_or_null(shrine_path) as Shrine
	_section = get_node_or_null(section_path) as SectionOne
	_stamina = get_node_or_null(stamina_path) as Stamina
	_darkness = get_node_or_null(darkness_path) as Darkness
	_feet = get_node_or_null(feet_path) as Feet
	_hud = get_node_or_null(hud_path) as HudFeedback
	_remains = get_node_or_null(remains_path) as RemainsManager
	_player_input = get_node_or_null(player_input_path) as PlayerInput
	_features_panel = get_node_or_null(features_panel_path) as PanelContainer
	_camera_fx = get_node_or_null("../CameraFx") as CameraFx
	process_mode = Node.PROCESS_MODE_ALWAYS
	_build_features_panel()
	_refs.debug_panel.process_mode = Node.PROCESS_MODE_ALWAYS
	if _features_panel:
		_features_panel.process_mode = Node.PROCESS_MODE_ALWAYS
		_set_controls_always(_features_panel)
	_refs.debug_panel.visible = false
	_refs.debug_panel.visibility_changed.connect(refresh)
	_refs.debug_panel.visibility_changed.connect(_sync_features_panel_visibility)
	_sync_features_panel_visibility()
	refresh()

func update(delta: float) -> void:
	_refresh_left -= delta
	if _refresh_left <= 0.0:
		_refresh_left = 0.1
		refresh()

func _build_features_panel() -> void:
	if _features_panel == null:
		return
	var box := _features_panel.get_node_or_null("Box") as VBoxContainer
	if box == null:
		return
	for child in box.get_children():
		child.queue_free()
	var title := Label.new()
	title.text = "Features"
	title.add_theme_font_size_override("font_size", 16)
	title.add_theme_color_override("font_color", Color(1.0, 0.82, 0.55, 1))
	box.add_child(title)
	_preset_select = OptionButton.new()
	for i in PRESET_LABELS.size():
		_preset_select.add_item(PRESET_LABELS[i], i)
	_preset_select.item_selected.connect(_on_preset_selected)
	box.add_child(_preset_select)
	var obstacle_label := Label.new()
	obstacle_label.text = "One obstacle type"
	obstacle_label.add_theme_font_size_override("font_size", 12)
	box.add_child(obstacle_label)
	_obstacle_select = OptionButton.new()
	var type_labels := {
		"boulders": "Boulders",
		"falling_rocks": "Falling rocks",
		"sliding_rocks": "Sliding rocks",
		"wind": "Wind",
		"breaking_steps": "Breaking steps",
		"collapsing_stairs": "Collapsing stairs",
		"gaps": "Gaps",
		"wet_steps": "Wet steps",
	}
	for i in Features.OBSTACLE_SWITCHES.size():
		var id: String = Features.OBSTACLE_SWITCHES[i]
		_obstacle_select.add_item(str(type_labels.get(id, id)), i)
	_obstacle_select.item_selected.connect(_on_obstacle_type_selected)
	box.add_child(_obstacle_select)
	var separator := HSeparator.new()
	box.add_child(separator)
	var grid := GridContainer.new()
	grid.columns = 2
	box.add_child(grid)
	for switch_name in Features.SWITCHES:
		var check := CheckBox.new()
		check.text = str(switch_name).capitalize()
		check.add_theme_font_size_override("font_size", 12)
		check.toggled.connect(_on_feature_toggled.bind(str(switch_name)))
		grid.add_child(check)
		_feature_checks[switch_name] = check
	var fov_label := Label.new()
	fov_label.text = "Camera FOV"
	fov_label.add_theme_font_size_override("font_size", 12)
	box.add_child(fov_label)
	_fov_slider = HSlider.new()
	_fov_slider.name = "FovSlider"
	_fov_slider.min_value = 40.0
	_fov_slider.max_value = 110.0
	_fov_slider.step = 1.0
	_fov_slider.custom_minimum_size = Vector2(220, 0)
	if _refs.camera:
		_fov_slider.value = _refs.camera.fov
	_fov_slider.value_changed.connect(_on_fov_changed)
	box.add_child(_fov_slider)
	_apply_button = Button.new()
	_apply_button.text = "Apply & restart"
	_apply_button.add_theme_font_size_override("font_size", 13)
	_apply_button.pressed.connect(_apply_features)
	box.add_child(_apply_button)
	_sync_features_from_engine()

func _sync_features_panel_visibility() -> void:
	if _features_panel:
		_features_panel.visible = _refs.debug_panel.visible
	if _features_panel and _features_panel.visible:
		_sync_features_from_engine()

func _sync_features_from_engine() -> void:
	if _preset_select:
		var preset_index := PRESET_IDS.find(Features.active_preset)
		_preset_select.select(preset_index if preset_index >= 0 else 0)
	if _obstacle_select:
		var type_index := Features.OBSTACLE_SWITCHES.find(
			Features.one_obstacle_type)
		_obstacle_select.select(type_index if type_index >= 0 else 0)
	for switch_name in _feature_checks:
		var check: CheckBox = _feature_checks[switch_name]
		check.button_pressed = Features.is_enabled(str(switch_name))
	_update_obstacle_visibility()

func _selected_preset() -> String:
	if _preset_select == null:
		return "full"
	var index := _preset_select.selected
	return PRESET_IDS[clampi(index, 0, PRESET_IDS.size() - 1)]

func _selected_obstacle_type() -> String:
	if _obstacle_select == null:
		return Features.one_obstacle_type
	var index := _obstacle_select.selected
	return Features.OBSTACLE_SWITCHES[
		clampi(index, 0, Features.OBSTACLE_SWITCHES.size() - 1)]

func _on_preset_selected(_index: int) -> void:
	var state := Features.preset_state(_selected_preset(),
		_selected_obstacle_type())
	for switch_name in _feature_checks:
		(_feature_checks[switch_name] as CheckBox).button_pressed = \
			bool(state.get(switch_name, true))
	_update_obstacle_visibility()

func _on_obstacle_type_selected(_index: int) -> void:
	if _selected_preset() == "one_obstacle":
		_on_preset_selected(_preset_select.selected)

func _update_obstacle_visibility() -> void:
	if _obstacle_select:
		_obstacle_select.visible = _selected_preset() == "one_obstacle"

func _on_feature_toggled(pressed: bool, switch_name: String) -> void:
	Features.set_switch(switch_name, pressed)

func _on_fov_changed(value: float) -> void:
	if _camera_fx:
		_camera_fx.set_manual_fov(value)

func _set_controls_always(node: Node) -> void:
	node.process_mode = Node.PROCESS_MODE_ALWAYS
	for child in node.get_children():
		_set_controls_always(child)

func toggle_debug_menu() -> void:
	if _debug_menu_open():
		_close_debug_menu()
	else:
		_open_debug_menu()

func _debug_menu_open() -> bool:
	return _refs != null and _refs.debug_panel != null \
		and _refs.debug_panel.visible

func _input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	if _debug_menu_open() and event.is_action_pressed("ui_cancel"):
		_close_debug_menu()
		get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed("debug_menu"):
		toggle_debug_menu()
		get_viewport().set_input_as_handled()

func _open_debug_menu() -> void:
	_refs.debug_panel.visible = true
	if _features_panel:
		_features_panel.visible = true
		_sync_features_from_engine()
		if _fov_slider and _refs.camera:
			_fov_slider.set_value_no_signal(_refs.camera.fov)
	_sync_features_panel_visibility()
	get_tree().paused = true
	if _player_input:
		_player_input.release_mouse()
	else:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

func _close_debug_menu() -> void:
	_refs.debug_panel.visible = false
	if _features_panel:
		_features_panel.visible = false
	get_tree().paused = false
	if _player_input:
		_player_input.capture_mouse()
	else:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

func _apply_features() -> void:	
	var preset := _selected_preset()
	var obstacle_type := _selected_obstacle_type()
	Features.apply_preset(preset, obstacle_type)
	for switch_name in Features.SWITCHES:
		var check: CheckBox = _feature_checks.get(switch_name)
		if check == null:
			continue
		if preset == "one_obstacle":
			if switch_name == "obstacles":
				Features.set_switch(switch_name, true)
			elif Features.OBSTACLE_SWITCHES.has(switch_name):
				Features.set_switch(switch_name, switch_name == obstacle_type)
			else:
				Features.set_switch(switch_name, check.button_pressed)
		else:
			Features.set_switch(switch_name, check.button_pressed)
	Features.active_preset = preset
	_sync_features_from_engine()
	_close_debug_menu()
	refresh()
	if _stepping:
		_stepping.restart_run()

# --- Event entry ----------------------------------------------------------

func handle_event(event: InputEvent) -> bool:
	if not OS.is_debug_build() or not (event is InputEventKey) \
			or not event.pressed or event.echo:
		return false
	if event.keycode == KEY_ENTER or event.physical_keycode == KEY_ENTER \
			or event.keycode == KEY_KP_ENTER \
			or event.physical_keycode == KEY_KP_ENTER:
		toggle_debug_menu()
		return true
	return _handle_teleport(event)

func set_wind_state(state: String) -> void:
	if _wind_state == state:
		return
	_wind_state = state
	refresh()

# --- Teleports ------------------------------------------------------------

func _handle_teleport(event: InputEventKey) -> bool:
	if not OS.is_debug_build() or _shrine.is_active():
		return false
	var code := event.keycode
	var physical := event.physical_keycode
	if code == KEY_UP or physical == KEY_UP:
		return _teleport_remain(1)
	if code == KEY_DOWN or physical == KEY_DOWN:
		return _teleport_remain(-1)
	if code == KEY_RIGHT or physical == KEY_RIGHT:
		return _teleport_split(1)
	if code == KEY_LEFT or physical == KEY_LEFT:
		return _teleport_split(-1)
	if code == KEY_T or physical == KEY_T:
		return _replay_tutorial()
	if code == KEY_PAGEUP or physical == KEY_PAGEUP:
		var last_steps := maxi(0, Stairs.STEP_COUNT - 3)
		teleport(last_steps, 0,
			"Teleported to step %d" % last_steps)
		return true
	var top_keys := [KEY_0, KEY_1, KEY_2, KEY_3, KEY_4,
		KEY_5, KEY_6, KEY_7, KEY_8, KEY_9]
	var pad_keys := [KEY_KP_0, KEY_KP_1, KEY_KP_2, KEY_KP_3, KEY_KP_4,
		KEY_KP_5, KEY_KP_6, KEY_KP_7, KEY_KP_8, KEY_KP_9]
	var digit := -1
	for i in 10:
		if code == top_keys[i] or physical == top_keys[i] \
				or code == pad_keys[i] or physical == pad_keys[i]:
			digit = i
			break
	if digit < 0:
		return false
	if digit == 0:
		if event.shift_pressed:
			return false
		teleport(0, 0)
		return true
	var slot := digit
	if event.shift_pressed:
		if digit > 9:
			return false
		slot = 9 + digit
	var steps: Array = _shrine.get_shrine_steps()
	if slot > steps.size():
		return false
	teleport(maxi(0, int(steps[slot - 1]) - 3), slot)
	return true

## T: forget that the tutorial was finished and restart the climb with it.
func _replay_tutorial() -> bool:
	var tutorial := get_parent().get_node_or_null("Tutorial") if get_parent() \
		else null
	if tutorial == null or _stepping == null:
		return false
	tutorial.call("reset_completed")
	_stepping.restart_run()
	if _hud:
		_hud.show_teleport("Tutorial on: restarting the climb")
	return true

## Arrow Up/Down: next/previous remain, teleporting five steps before it.
## The target step (not the remain's own step) is the comparison point, so
## pressing up again from a remain goes to the next remain.
func _teleport_remain(direction: int) -> bool:
	if _remains == null:
		return false
	var sites: Array[Dictionary] = []
	sites.assign(_remains.get_sites())
	if sites.is_empty():
		return false
	sites.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a["step"]) < int(b["step"]))
	var current := _stepping.get_step_count()
	var exact := -1
	for i in sites.size():
		if maxi(0, int(sites[i]["step"]) - 5) == current:
			exact = i
			break
	var chosen: Dictionary = {}
	if direction > 0:
		if exact >= 0:
			if exact + 1 >= sites.size():
				return true
			chosen = sites[exact + 1]
		else:
			for site in sites:
				if int(site["step"]) > current:
					chosen = site
					break
	else:
		if exact >= 0:
			if exact - 1 < 0:
				return true
			chosen = sites[exact - 1]
		else:
			for i in range(sites.size() - 1, -1, -1):
				var site: Dictionary = sites[i]
				if int(site["step"]) < current:
					chosen = site
					break
	if chosen.is_empty():
		return true
	var target := maxi(0, int(chosen["step"]) - 5)
	teleport(target, 0, "Teleported to remains %d (step %d)" % [
		int(chosen["index"]) + 1, target])
	return true

## Arrow Left/Right: previous/next split, teleporting three steps before its
## landing. Split positions come from the run plan, so any number of splits
## works. A chosen split is reset after the teleport, restoring both previews.
func _teleport_split(direction: int) -> bool:
	if _refs == null or _refs.segments == null \
			or not _refs.segments.has_method("get_split_landing_steps"):
		return false
	var landings: Array[int] = []
	landings.assign(_refs.segments.call("get_split_landing_steps"))
	if landings.is_empty():
		return false
	landings.sort()
	var current := _stepping.get_step_count()
	var chosen := -1
	# Standing exactly on a split's teleport target steps to the next/previous
	# split; at the ends this clamps to the same split (stay there).
	var exact := -1
	for i in landings.size():
		if maxi(0, landings[i] - 3) == current:
			exact = i
			break
	if exact >= 0:
		chosen = clampi(exact + direction, 0, landings.size() - 1)
	elif direction > 0:
		for i in landings.size():
			if landings[i] > current:
				chosen = i
				break
		if chosen < 0:
			return true
	else:
		for i in range(landings.size() - 1, -1, -1):
			if landings[i] < current:
				chosen = i
				break
		if chosen < 0:
			return true
	var landing := landings[chosen]
	var target := maxi(0, landing - 3)
	var reset_after := false
	if _refs.segments.has_method("split_needs_reset"):
		reset_after = bool(_refs.segments.call("split_needs_reset", landing))
	teleport(target, 0, "Teleported to split %d (step %d)" % [
		chosen + 1, target])
	if reset_after \
			and _refs.segments.has_method("debug_reset_split_for_landing"):
		_refs.segments.call("debug_reset_split_for_landing", landing)
	return true

func teleport(target_step: int, shrine_slot: int, message := "") -> void:
	# A teleported climb never counts toward the best step.
	var progress := get_parent().get_node_or_null("Progress") if get_parent() \
		else null
	if progress:
		progress.call("mark_debug_climb")
	if _remains:
		_remains.close_reading()
	_stepping.prepare_restart_position(target_step)
	_stamina.reset_stamina()
	_darkness.reset_darkness()
	_section.reset_section()
	_spawner.reset_obstacles()
	_feet.reset_feet()
	_section.on_step_reached(target_step)
	_spawner.on_step_reached(target_step)
	refresh()
	if _shrine:
		_shrine.on_player_teleported(target_step)
	if not message.is_empty():
		_hud.show_teleport(message)
	elif shrine_slot > 0:
		_hud.show_teleport("Teleported to shrine %d (step %d)" \
			% [shrine_slot, target_step])
	else:
		_hud.show_teleport("Teleported to start (step 0)")

# --- Label ----------------------------------------------------------------

func refresh(_a = null, _b = null) -> void:
	if _refs.debug_panel == null or not _refs.debug_panel.visible:
		return
	var run_seed := 0
	if _spawner:
		run_seed = _spawner.run_seed
	var item_names: Array[String] = []
	for item in _refs.upgrades.active_items:
		item_names.append(item.display_name)
	var items := "none" if item_names.is_empty() else ", ".join(item_names)
	var text := "Step: %d / %d\n" % [_stepping.get_step_count(),
		Stairs.STEP_COUNT]
	text += "Lane: %s\n" % _lanes.lane_name(_lanes.get_current_lane())
	text += "Seed: %d\n" % run_seed
	if _player_input and _stepping:
		text += "Mash gap: %.2fs  Repeat: %.2fs  Roll: %.2fs  Rest: %.2fs\n" % [
			_player_input.get_effective_mash_gap(),
			_player_input.get_effective_mash_repeat_window(),
			_player_input.get_effective_roll_window(),
			_stepping.get_effective_rest_free_foot_time()]
		text += "Mashes: %d warnings / %d stumbles\n" % [
			_player_input.get_mash_warning_count(),
			_player_input.get_mash_stumble_count()]
	text += "Active items: %s" % items
	if OS.is_debug_build():
		text += "\n0: start"
		text += "\n1-9: shrine 1-9 (-3)"
		if _shrine:
			var total := _shrine.get_shrine_steps().size()
			if total == 10:
				text += "\nShift+1: shrine 10 (-3)"
			elif total > 9:
				text += "\nShift+1-%d: shrine 10-%d (-3)" % [
					mini(9, total - 9), total]
		text += "\nPgUp: step %d" % maxi(0, Stairs.STEP_COUNT - 3)
		text += "\nT: replay the tutorial"
		text += "\nArrow Up/Down: next/previous remains"
		text += "\nArrow Left/Right: previous/next split (-3)"
		if _remains and _remains.notes_fallback:
			text += "\n[notes fallback]"
		if _refs.trinkets and _refs.trinkets.is_pool_empty():
			text += "\n[trinkets empty]"
	var font := _refs.debug_label.get_theme_font("font")
	var font_size := _refs.debug_label.get_theme_font_size("font_size")
	var max_line_width := 0.0
	var lines := text.split("\n")
	for line in lines:
		max_line_width = maxf(max_line_width,
			font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1.0,
				font_size).x)
	var line_height := font.get_height(font_size) + 2.0
	_refs.debug_panel.offset_right = _refs.debug_panel.offset_left \
		+ max_line_width + 24.0
	_refs.debug_panel.offset_bottom = _refs.debug_panel.offset_top \
		+ line_height * lines.size() + 18.0
	_refs.debug_label.text = text
