extends Node
## Climber-remain reading probe: visible body/lantern, teaser, look + stand
## reading, slow darkness/stamina, step closing, trinket search and calm spots.

const SEED := 20251206

var _main: MainGame
var _remains: RemainsManager
var _spawner: ObstacleSpawner
var _trinkets: TrinketManager
var _darkness: Darkness
var _stamina: Stamina
var _lanes: Lanes
var _stepping: Stepping
var _debug: DebugTools
var _shrine: Shrine
var _fork: ForkManager
var _note: Label
var _panel: Control
var _panel_body: Label
var _lines: PackedStringArray = []
var _failed := false

func _ready() -> void:
	seed(SEED)
	_main = load("res://main.tscn").instantiate() as MainGame
	add_child(_main)
	_main.call("start_for_probes")
	(_main.get_node("SegmentManager") as SegmentManager) \
		.stream_all_content_for_debug = true
	_remains = _main.get_node("RemainsManager") as RemainsManager
	_spawner = _main.get_node("ObstacleSpawner") as ObstacleSpawner
	_trinkets = _main.get_node("TrinketManager") as TrinketManager
	_darkness = _main.get_node("DarknessLayer") as Darkness
	_stamina = _main.get_node("Stamina") as Stamina
	_lanes = _main.get_node("Lanes") as Lanes
	_stepping = _main.get_node("Stepping") as Stepping
	_debug = _main.get_node("DebugTools") as DebugTools
	_shrine = _main.get_node("Shrine") as Shrine
	_fork = _main.get_node("ForkManager") as ForkManager
	_note = _main.get_node("UI/ClimberNote") as Label
	_panel = _main.get_node("UI/ReadingPanel") as Control
	_panel_body = _main.get_node("UI/ReadingPanel/Panel/Margin/Body") as Label
	_spawner.debug_prepare_run(SEED, _spawner.first_step)
	await _wait(6)
	_check_plan_and_visuals()
	await _check_teaser()
	await _check_look_and_still_reading()
	await _check_reading_distances()
	await _check_slow_mo()
	await _check_step_closes()
	await _check_trinket_search()
	_check_debug_enter()
	_finish()

# --- Plan / body ----------------------------------------------------------

func _check_plan_and_visuals() -> void:
	var sites := _remains.get_sites()
	_expect(sites.size() == 3, "expected 3 remains, got %d" % sites.size())
	var body_sizes: Array[Vector3] = []
	for site in sites:
		var step := int(site["step"])
		var calm := int(_remains.get("calm_clearance"))
		_expect(not _spawner.has_obstacle_within(step, calm),
			"remain at %d has an obstacle inside the calm zone" % step)
		var root = site.get("root")
		_expect(root is Node3D and is_instance_valid(root),
			"remain at %d has no body root" % step)
		if not (root is Node3D):
			continue
		_expect(not (root as Node3D).visible,
			"remain at %d is visible from far away" % step)
		var body := (root as Node3D).get_node_or_null("Body") as MeshInstance3D
		var head := (root as Node3D).get_node_or_null("Head") as MeshInstance3D
		var lantern := (root as Node3D).get_node_or_null("Lantern") as MeshInstance3D
		var light := (root as Node3D).get_node_or_null("LanternLight") as OmniLight3D
		_expect(body != null and body.mesh is BoxMesh,
			"remain at %d has no cube body" % step)
		_expect(head != null and head.mesh is BoxMesh,
			"remain at %d has no cube head" % step)
		_expect(lantern != null and lantern.mesh is BoxMesh,
			"remain at %d has no lantern cube" % step)
		_expect(light != null and light.omni_range <= 3.0
			and light.light_energy <= 0.5,
			"remain at %d lantern is not weak and short-range" % step)
		if body and head:
			_expect(body.position.y < head.position.y,
				"head is not on top of the body at %d" % step)
			var body_box := body.mesh as BoxMesh
			var head_box := head.mesh as BoxMesh
			_expect(body_box.size.x > head_box.size.x
				and body_box.size.y > head_box.size.y,
				"body is not larger than the head at %d" % step)
			body_sizes.append(body_box.size)
		_expect(site.get("trinket_node") == null,
			"remain at %d still shows a trinket marker" % step)
	for i in range(1, body_sizes.size()):
		_expect(body_sizes[i].distance_to(body_sizes[0]) < 0.001,
			"remains do not all use the same body size")

func _pick_site(want_trinket: bool) -> Dictionary:
	for site in _remains.get_sites():
		if bool(_remains.has_trinket_site(int(site["index"]))) == want_trinket \
				and int(site["fork_index"]) < 0:
			return site
	for site in _remains.get_sites():
		if bool(_remains.has_trinket_site(int(site["index"]))) == want_trinket:
			return site
	return {}

func _activate_site(site: Dictionary) -> void:
	var fork_index := int(site["fork_index"])
	if fork_index >= 0:
		_fork.call("debug_force_active_side", fork_index,
			int(site["fork_side"]))

func _force_step(step: int) -> void:
	_main.call("debug_teleport", maxi(0, step), 0)
	if int(_main.call("get_step_count")) != step:
		_stepping.call("prepare_restart_position", step)
	await _wait(2)

func _clear_wind_warnings() -> void:
	for obstacle in _spawner.get_spawned():
		if obstacle is WindGust:
			obstacle.call("_reset_obstacle")
	_main.get_node("GameEvents").wind_state_changed.emit("idle")
	await _wait(1)

# --- Teaser ---------------------------------------------------------------

func _check_teaser() -> void:
	_trinkets.reset_run()
	var site := _pick_site(false)
	if site.is_empty():
		_expect(false, "no non-trinket body for the teaser test")
		return
	var index := int(site["index"])
	await _force_step(int(site["step"]) - 2)
	_activate_site(site)
	await _wait(3)
	_expect(_note.visible, "teaser did not appear within %d steps" \
		% int(_remains.get("teaser_steps")))
	_expect(_note.text == str(site["teaser"]),
		"teaser text was %s" % _note.text)
	_expect(_note.text != str(site["note"]),
		"passing showed the full note instead of the teaser")
	_expect(not _trinkets.has_trinket(),
		"a nearby body automatically gave the trinket")
	_expect(_remains.get_active_note_text() == str(site["teaser"]),
		"active teaser text is wrong")
	var root = site.get("root")
	_expect(root is Node3D and (root as Node3D).visible,
		"body did not become visible within reveal range")
	await _force_step(int(site["step"]) + int(_remains.get("teaser_steps")) + 1)
	await _wait(30)
	_expect(not _note.visible, "teaser stayed after walking past")
	_expect(not _trinkets.has_trinket(),
		"walking past a trinket body still picked it up")
	_expect(not bool(site["searched"]), "walking past marked the body searched")

# --- Reading requires look + standing still ------------------------------

func _check_look_and_still_reading() -> void:
	var site := _pick_site(false)
	if site.is_empty():
		_expect(false, "no body for the reading test")
		return
	var index := int(site["index"])
	var side := int(site["side"])
	_expect(int(_remains.get("read_distance_steps")) == 4,
		"reading range is not four steps")
	_expect(float(_remains.get("read_look_dot")) >= 0.84,
		"reading look cone is too wide")
	var camera := _main.get_node("Player/Head/CameraBob/Camera") as Camera3D
	# Two, three and four steps before, straight ahead: never opens.
	for lead in [4, 3, 2]:
		await _force_step(int(site["step"]) - lead)
		_activate_site(site)
		await _wait(3)
		_lanes.aim_at_point(camera.global_position + Vector3(0.0, 0.0, -10.0))
		await _wait(70)
		_expect(not _remains.is_reading(),
			"straight ahead %d steps early opened the note" % lead)
	# Level with the body, still straight ahead: never opens.
	await _force_step(int(site["step"]))
	_activate_site(site)
	await _wait(3)
	_lanes.aim_at_point(camera.global_position + Vector3(0.0, 0.0, -10.0))
	await _wait(80)
	_expect(not _remains.is_reading(),
		"straight ahead while level opened the note")
	_expect(_note.text != str(_remains.get("read_hint_text")),
		"straight ahead showed the reading hint")
	# Level with the body, looking toward the other side: never opens.
	var other_x := 10.0 if side == 0 else -10.0
	_lanes.aim_at_point(camera.global_position + Vector3(other_x, 0.0, -10.0))
	await _wait(80)
	_expect(not _remains.is_reading(),
		"looking toward the other side opened the note")
	# Other-side look at four steps and level is also inert.
	for lead in [4, 0]:
		await _force_step(int(site["step"]) - lead)
		_activate_site(site)
		await _wait(3)
		_lanes.aim_at_point(camera.global_position + Vector3(other_x, 0.0, -10.0))
		await _wait(70)
		_expect(not _remains.is_reading(),
			"other-side look opened the note at %d steps" % lead)
	# Turn toward its side while level: hint first, then the note after 1 s.
	await _force_step(int(site["step"]))
	_activate_site(site)
	await _wait(3)
	_lanes.aim_at_point(_remains.get_site_world_position(index))
	await _wait(5)
	_expect(not _remains.is_reading(),
		"reading opened before the standstill delay")
	_expect(_note.visible and _note.text == str(_remains.get("read_hint_text")),
		"reading hint did not appear when level and looking at the body")
	await _wait(25)
	_expect(not _remains.is_reading(),
		"reading opened before the standstill delay")
	await _wait(55)
	_expect(_remains.is_reading(), "looking + standing still did not open the note")
	_expect(_panel.visible, "reading panel is not visible")
	_expect(_panel_body.text == str(site["note"]),
		"reading panel did not show the full note")
	_expect(_panel_body.text.contains("\n"),
		"reading panel did not allow a multi-line note")
	_expect(not _note.visible, "teaser stayed visible under the reading panel")
	_expect(_remains.get_reading_index() == index,
		"reading opened the wrong body")
	_remains.close_reading()
	await _wait(2)

# --- Reading distance -----------------------------------------------------

func _check_reading_distances() -> void:
	var site := _pick_site(false)
	if site.is_empty():
		return
	var index := int(site["index"])
	var max_distance := int(_remains.get("read_distance_steps"))
	_expect(max_distance == 4, "reading distance is not four steps")
	for lead in [4, 3, 2, 1, 0]:
		await _force_step(int(site["step"]) - lead)
		_activate_site(site)
		await _wait(25)
		_lanes.aim_at_point(_remains.get_site_world_position(index))
		await _wait(70)
		_expect(_remains.is_reading(),
			"turned toward the body did not read at %d steps" % lead)
		_expect(_panel.visible and _remains.get_reading_index() == index,
			"reading panel did not open at %d steps" % lead)
		_remains.close_reading()
		await _wait(25)

# --- Slow-mo darkness / stamina / audio ----------------------------------

func _check_slow_mo() -> void:
	var site := _pick_site(false)
	if site.is_empty():
		return
	await _force_step(int(site["step"]) - 1)
	_activate_site(site)
	var panel_opened := _remains.debug_open_reading(int(site["index"]))
	_expect(panel_opened, "could not open a body for slow-mo checks")
	await _wait(2)
	_expect(_darkness.is_reading_mode(), "darkness did not enter reading mode")
	_expect(is_equal_approx(_darkness.get_reading_pulse_scale(),
		float(_remains.get("reading_pulse_scale"))),
		"vignette pulse did not slow down")
	var normal_rise := _darkness.get_base_rise_speed()
	_expect(is_equal_approx(float(_remains.get("reading_darkness_scale")),
		0.15), "reading darkness scale is not 15%")
	_expect(is_equal_approx(_darkness.get_effective_rise_speed(),
		normal_rise * float(_remains.get("reading_darkness_scale"))),
		"darkness reading rise is not 15% of normal")
	_expect(_stamina.is_reading_mode(), "stamina did not enter reading mode")
	_expect(is_equal_approx(_stamina.get_effective_regen_rate(), 0.0),
		"stamina still regenerates while reading")
	var dread := _main.get_node("DarknessLayer/DreadPlayer") as AudioStreamPlayer
	var breath := _main.get_node("Stamina/BreathPlayer") as AudioStreamPlayer
	if dread:
		_expect(is_equal_approx(dread.pitch_scale,
			float(_remains.get("reading_audio_pitch"))),
			"dread drone did not slow down while reading")
	if breath:
		_expect(is_equal_approx(breath.pitch_scale,
			float(_remains.get("reading_audio_pitch"))),
			"breathing did not slow down while reading")
	_stamina.set("_stamina", 40.0)
	_stamina.set("_time_since_step", 999.0)
	await _wait(30)
	_expect(is_equal_approx(float(_stamina.get_stamina_value()), 40.0),
		"stamina value changed while reading")
	_remains.close_reading()
	await _wait(2)
	_expect(not _darkness.is_reading_mode(), "darkness stayed in reading mode")
	_expect(not _stamina.is_reading_mode(), "stamina stayed in reading mode")
	_expect(_stamina.get_effective_regen_rate() > 0.0,
		"stamina regeneration did not resume")

# --- Any step closes the note --------------------------------------------

func _check_step_closes() -> void:
	_trinkets.reset_run()
	var site := _pick_site(false)
	if site.is_empty():
		return
	await _force_step(int(site["step"]) - 2)
	_activate_site(site)
	_expect(_remains.debug_open_reading(int(site["index"])),
		"could not open a note for the step-close test")
	await _wait(2)
	var start_step := int(_main.call("get_step_count"))
	_main.call("request_step", 0, false)
	var guard := 0
	while int(_main.call("get_step_count")) == start_step and guard < 180:
		guard += 1
		await _wait(1)
	await _wait(30)
	_expect(not _remains.is_reading(), "taking a step did not close the note")
	_expect(not _panel.visible, "reading panel stayed after a step")
	_expect(not _darkness.is_reading_mode(), "slow darkness stayed after a step")
	_expect(not _stamina.is_reading_mode(), "slow stamina stayed after a step")

# --- Trinket only by reading ---------------------------------------------

func _check_trinket_search() -> void:
	_trinkets.reset_run()
	var site := _pick_site(true)
	if site.is_empty():
		_expect(false, "no trinket body")
		return
	var index := int(site["index"])
	await _force_step(int(site["step"]) - 2)
	_activate_site(site)
	await _wait(3)
	_expect(not _trinkets.has_trinket(),
		"trinket was gained before the body was read")
	var hud := _main.get_node("HudFeedback") as HudFeedback
	var found_title := _main.get_node("UI/TreasureNotice/Title") as Label
	var found_desc := _main.get_node("UI/TreasureNotice/Description") as Label
	var slip := _main.get_node("UI/SlipText") as Label
	var whisper := _main.get_node("UI/WhisperText") as Label
	var wind := _main.get_node("UI/WindNotice") as Label
	# A whisper that was already on screen is cleared when reading starts.
	whisper.visible = true
	_expect(_remains.debug_open_reading(index),
		"could not open the trinket body")
	await _wait(2)
	_expect(_trinkets.has_trinket(),
		"reading the body did not give its trinket")
	_expect(bool(site["searched"]), "reading did not mark the body searched")
	_expect(bool(site["trinket_taken"]), "trinket body was not marked taken")
	# While the note is open, the panel must be the only note text.
	_expect(_panel.visible, "reading panel is not visible")
	_expect(not _main.get_node("UI/TreasureNotice").visible,
		"trinket notice appeared while the note was open")
	_expect(not found_title.text.begins_with("Found trinket:"),
		"trinket title was populated while the note was open")
	_expect(not slip.visible, "SLIP! notice stayed over the reading panel")
	_expect(not whisper.visible, "whisper stayed over the reading panel")
	_expect(not wind.visible, "wind notice stayed over the reading panel")
	for obstacle in _spawner.get_spawned():
		if obstacle is WindGust:
			var wind_notice := obstacle.get("_notice") as Label
			if wind_notice:
				wind_notice.visible = true
				obstacle.call("_update_notice", true, false)
				_expect(not wind_notice.visible,
					"wind notice ignored the reading panel")
			break
	_expect(not _note.visible, "teaser stayed over the reading panel")
	_expect(not _panel_body.text.contains("Found trinket:"),
		"reading panel mixed the trinket notice into the note")
	# Other notice APIs must stay out of the reading area.
	hud.show_slip()
	hud.show_treasure("Wrong", "Wrong")
	hud.show_note("Wrong")
	await _wait(2)
	_expect(not slip.visible and not _main.get_node("UI/TreasureNotice").visible
		and not _note.visible,
		"another notice appeared over the reading panel")
	var trinket := _trinkets.get_active_trinket()
	var effect := trinket.get_effect_text(_trinkets.get_active_state()) \
		if trinket else ""
	var held_name := str(trinket.id) if trinket else ""
	# Taking a step closes the note; only then does the reveal appear.
	await _clear_wind_warnings()
	var start_step := int(_main.call("get_step_count"))
	_main.call("request_step", 1, false)
	var guard := 0
	while int(_main.call("get_step_count")) == start_step and guard < 180:
		guard += 1
		await _wait(1)
	await _wait(10)
	_expect(not _remains.is_reading(), "step did not close the trinket note")
	_expect(not _panel.visible, "reading panel stayed after the trinket step")
	_expect(_main.get_node("UI/TreasureNotice").visible,
		"trinket reveal did not appear after the note closed")
	var expected_title := ""
	if trinket:
		expected_title = "Found trinket: %s" % trinket.display_name
	_expect(trinket != null and found_title.text == expected_title,
		"trinket reveal title is %s" % found_title.text)
	_expect(not effect.is_empty() and found_desc.text.contains(effect),
		"trinket reveal is missing the effect text")
	_expect(trinket != null and found_desc.text.contains(trinket.description),
		"trinket reveal is missing the flavor text")
	# Safety warning wins over the trinket reveal.
	var safety_wind: Node = null
	for obstacle in _spawner.get_spawned():
		if obstacle is WindGust:
			safety_wind = obstacle
			break
	if safety_wind:
		safety_wind.call("_enter_warning")
		await _wait(2)
		_expect(not _main.get_node("UI/TreasureNotice").visible,
			"trinket reveal stayed up when a wind warning started")
		_expect(not bool(hud.get("_trinket_reveal_active")),
			"trinket reveal lock survived the wind warning")
		safety_wind.call("_update_notice", true, false)
		_expect(wind.visible, "wind warning was hidden by the trinket reveal")
		# A new reveal cannot start while the safety warning is active.
		hud.show_trinket_found("Safety", "flavor", "effect")
		await _wait(1)
		_expect(not _main.get_node("UI/TreasureNotice").visible,
			"trinket reveal started during a safety warning")
		safety_wind.call("_reset_obstacle")
	else:
		hud.notify_safety_warning()
		await _wait(2)
		_expect(not _main.get_node("UI/TreasureNotice").visible,
			"trinket reveal stayed up when a safety warning started")
	_main.get_node("GameEvents").wind_state_changed.emit("idle")
	hud.clear_safety_warning()
	await _wait(2)
	await _clear_wind_warnings()
	# Non-safety notices are not delayed by the trinket reveal; only the reading
	# panel may delay them.
	hud.show_trinket_found(trinket.display_name, trinket.description, effect)
	await _wait(1)
	_expect(_main.get_node("UI/TreasureNotice").visible,
		"could not re-show the trinket reveal")
	hud.show_treasure("Item notice", "item description")
	await _wait(1)
	_expect(found_title.text == "Found: Item notice",
		"non-safety item notice was delayed by the trinket reveal")
	_expect(not bool(hud.get("_trinket_reveal_active")),
		"replaced trinket reveal kept the notice lock")
	# Re-reading the same body cannot search it twice or replace the trinket.
	await _force_step(int(site["step"]) - 1)
	_activate_site(site)
	_expect(_remains.debug_open_reading(index),
		"could not re-open the searched body")
	await _wait(2)
	_expect(_trinkets.has_trinket() and str(_trinkets.get_active_trinket().id)
		== held_name, "re-reading replaced or lost the trinket")
	_expect(_panel.visible, "re-read body did not open its note")
	_remains.close_reading()

# --- Debug panel Enter ----------------------------------------------------

func _check_debug_enter() -> void:
	var panel := _main.get_node("UI/DebugPanel") as PanelContainer
	var label := panel.get_node("DebugLabel") as Label
	var controls := _main.get_node("UI/ControlsLabel") as Control
	var meters := _main.get_node("UI/MeterBars") as Control
	panel.visible = true
	var enter := InputEventKey.new()
	enter.keycode = KEY_ENTER
	enter.physical_keycode = KEY_ENTER
	enter.pressed = true
	_expect(bool(_debug.call("handle_event", enter)),
		"Enter was not handled by debug tools")
	_expect(not panel.visible, "Enter did not hide the debug panel")
	_expect(controls.visible and meters.visible,
		"debug toggle hid the control hints or meter bars")
	_expect(not label.text.contains("Enter"),
		"debug panel mentions the Enter shortcut")
	_expect(bool(_debug.call("handle_event", enter)),
		"second Enter was not handled")
	_expect(panel.visible, "Enter did not show the debug panel again")
	panel.visible = false
	if bool(_debug.call("_debug_menu_open")):
		_debug.call("toggle_debug_menu")

# --- Finish ---------------------------------------------------------------

func _expect(ok: bool, message: String) -> void:
	if ok:
		_lines.append("PASS %s" % message)
	else:
		_failed = true
		_lines.append("FAIL %s" % message)
		print("verify_reading: FAIL - %s" % message)

func _wait(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame

func _finish() -> void:
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_reading_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
	print("verify_reading: %s (%d checks)" % [
		"FAIL" if _failed else "PASS", _lines.size()])
	print("verify_reading: wrote " + path)
	get_tree().quit(1 if _failed else 0)
