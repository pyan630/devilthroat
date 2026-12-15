extends Node
## Headless regression harness for climber remains, notes, the biome trinket
## and the shrine cleansing option.

const SEED := 20251206
const EXPECTED_NOTES: Array[String] = [
	"Don't stop. It only comes closer when you stop.\n\nI counted the steps between breaths. When I stopped, it was already at my back. Keep moving, even when your legs shake.",
	"The wet stone took my lantern. Slow steps, slow steps.\n\nI tried to run. The stair opened under me and the dark poured in. Feel each step before you trust it.",
	"I saw light above. I swear I saw it.\n\nMaybe it was the summit. Maybe it was the thing wearing the summit's face. If you find this note, you are close. Don't look down.",
]
const EXPECTED_TEASERS: Array[String] = [
	"A body lies here, clutching a note...",
	"Another climber, curled beside a dead lantern...",
	"A third body waits in the dark, a note in hand...",
]

var _main: Node
var _spawner: ObstacleSpawner
var _remains: RemainsManager
var _trinkets: TrinketManager
var _shrine: Shrine
var _fork: ForkManager
var _note: Label
var _trinket_ui: TrinketUI
var _effect_label: Label
var _debug: DebugTools
var _stamina: Stamina
var _darkness: Darkness
var _stepping: Stepping
var _upgrades: Upgrades

var _lines: PackedStringArray = []
var _failed := false

func _ready() -> void:
	seed(SEED)
	_main = load("res://main.tscn").instantiate()
	add_child(_main)
	_main.call("start_for_probes")
	_spawner = _main.get_node("ObstacleSpawner") as ObstacleSpawner
	(_main.get_node("SegmentManager") as SegmentManager) \
		.stream_all_content_for_debug = true
	_remains = _main.get_node("RemainsManager") as RemainsManager
	_trinkets = _main.get_node("TrinketManager") as TrinketManager
	_shrine = _main.get_node("Shrine") as Shrine
	_shrine.auto_activate_skipped_shrine = false
	_fork = _main.get_node("ForkManager") as ForkManager
	_note = _main.get_node("UI/ClimberNote") as Label
	_trinket_ui = _main.get_node("UI/TrinketUI") as TrinketUI
	_effect_label = _main.get_node("UI/TrinketEffect") as Label
	_debug = _main.get_node("DebugTools") as DebugTools
	_stamina = _main.get_node("Stamina") as Stamina
	_darkness = _main.get_node("DarknessLayer") as Darkness
	_stepping = _main.get_node("Stepping") as Stepping
	_upgrades = _main.get_node("Upgrades") as Upgrades
	_spawner.debug_prepare_run(SEED, _spawner.first_step)
	await _wait(4)
	_check_plan()
	_check_spotlight_helper()
	await _check_seed_site_repro()
	await _check_notes()
	await _check_pickup()
	_check_effects()
	_check_rng_isolation()
	await _check_cleansing()
	await _check_catch_rules()
	await _check_debug_remains()
	_finish()

func _check_plan() -> void:
	var sites := _remains.get_sites()
	_expect(sites.size() == 3, "expected 3 remains, got %d" % sites.size())
	var targets: Array = _remains.get("remain_target_steps")
	var used_steps: Array[int] = []
	var trinket_count := 0
	for i in sites.size():
		var site: Dictionary = sites[i]
		var step := int(site["step"])
		_lines.append("SITE index=%d step=%d side=%d fork=%d trinket=%s" % [
			i, step, int(site["side"]), int(site["fork_index"]),
			str(_remains.has_trinket_site(i))])
		used_steps.append(step)
		_expect(absi(step - int(targets[i])) <= 80,
			"remain %d step %d outside target %d +/-80" % [
				i, step, targets[i]])
		for shrine_step in _shrine.get_shrine_steps():
			_expect(absi(step - int(shrine_step)) > 5,
				"remain %d step %d near shrine %d" % [i, step, shrine_step])
		_expect(not _spawner.is_step_reserved(step),
			"remain %d step %d inside obstacle range" % [i, step])
		if _remains.has_trinket_site(i):
			trinket_count += 1
		_expect(str(site["note"]) == EXPECTED_NOTES[i % EXPECTED_NOTES.size()],
			"remain %d note mismatch: %s" % [i, str(site["note"])])
	_expect(trinket_count == 1, "expected exactly one trinket remain, got %d" % trinket_count)
	_expect(_trinkets.trinket_pool.size() == 3,
		"expected 3 trinket resources, got %d" % _trinkets.trinket_pool.size())
	_expect(is_equal_approx(_trinkets.crack_chance, 0.1),
		"default crack chance is not 10%")
	_expect(load("res://data/climber_notes.json") is JSON,
		"notes JSON did not load as a resource")
	_expect(_remains.get_notes().size() >= 3,
		"notes did not load from data file")
	for site in sites:
		var root = site.get("root")
		_expect(root is Node3D and not root.visible,
			"remain visible outside the spotlight at start")
	for note in EXPECTED_NOTES:
		_expect(_remains.get_notes().has(note), "missing note: %s" % note)
	for i in EXPECTED_TEASERS.size():
		_expect(_remains.get_note_teaser(i) == EXPECTED_TEASERS[i],
			"missing teaser: %s" % EXPECTED_TEASERS[i])
	for trinket in _trinkets.trinket_pool:
		for state in 5:
			var text := trinket.get_effect_text(state)
			_expect(not text.is_empty() and text != "No effect text",
				"%s state %d has no effect text" % [trinket.id, state])

func _check_spotlight_helper() -> void:
	var spotlight := _main.get_node("Lighting/Spotlight") as SpotLight3D
	var forward := -spotlight.global_transform.basis.z
	_expect(Lighting.is_in_spotlight(spotlight,
		spotlight.global_position + forward), "spotlight helper missed near point")
	_expect(not Lighting.is_in_spotlight(spotlight,
		spotlight.global_position + forward * (spotlight.spot_range + 2.0)),
		"spotlight helper accepted far point")
	_expect(not Lighting.is_in_spotlight(null, Vector3.ZERO),
		"spotlight helper accepted a null light")

func _check_seed_site_repro() -> void:
	var first := _site_signature()
	_remains.debug_prepare_run(SEED)
	await _wait(1)
	var second := _site_signature()
	_expect(str(first) == str(second),
		"same seed produced different trinket sites")
	_expect(_remains.get_trinket_site_index() == int(
		second.get("trinket_site", -1)), "trinket site signature mismatch")

func _site_signature() -> Dictionary:
	var steps: Array[int] = []
	var sides: Array[int] = []
	var forks: Array[int] = []
	for site in _remains.get_sites():
		steps.append(int(site["step"]))
		sides.append(int(site["side"]))
		forks.append(int(site["fork_index"]))
	return {
		"steps": steps,
		"sides": sides,
		"forks": forks,
		"trinket_site": _remains.get_trinket_site_index(),
	}

func _check_notes() -> void:
	var site := _pick_test_site(false)
	if site.is_empty():
		_expect(false, "no non-trinket remain to test notes")
		return
	_force_step(int(site["step"]) - 2)
	_activate_site_side(site)
	await _wait(3)
	_expect(_note.visible, "teaser did not appear within 2 steps")
	_expect(_note.text == str(site["teaser"]),
		"wrong teaser text: %s" % _note.text)
	_expect(_note.text != str(site["note"]),
		"teaser showed the full note")
	_force_step(int(site["step"]) + 4)
	await _wait(30)
	_expect(not _note.visible, "teaser stayed past 3 steps")

func _check_pickup() -> void:
	_trinkets.reset_run()
	var site := _pick_test_site(true)
	if site.is_empty():
		_expect(false, "no trinket remain to test pickup")
		return
	var index := int(site["index"])
	_force_step(int(site["step"]) - 1)
	_activate_site_side(site)
	await _wait(3)
	_expect(not _trinkets.has_trinket(),
		"trinket was picked up automatically")
	_expect(_remains.debug_open_reading(index),
		"could not open the trinket body's note")
	await _wait(2)
	_expect(_trinkets.has_trinket(), "reading did not pick up the trinket")
	_expect(_trinkets.get_active_state() == TrinketManager.State.INTACT,
		"new trinket is not intact")
	_expect(_trinkets.get_slot_count() == 1, "unexpected trinket slot count")
	_expect(_trinket_ui.visible, "trinket diamond UI is not visible")
	var active := _trinkets.get_active_trinket()
	var intact_effect := active.get_effect_text(TrinketManager.State.INTACT)
	_expect(_effect_label.text == intact_effect,
		"effect label does not show the intact effect")
	var found_label := _main.get_node_or_null("UI/TreasureNotice/Title") as Label
	var found_desc := _main.get_node_or_null("UI/TreasureNotice/Description") as Label
	_expect(not _main.get_node("UI/TreasureNotice").visible,
		"trinket notice appeared while the note was open")
	await _wait(8)
	var redraw_before := _trinket_ui.redraw_count
	await _wait(10)
	var pulse_redraws := _trinket_ui.redraw_count - redraw_before
	_expect(pulse_redraws > 0 and pulse_redraws < 10,
		"pulse animation redrew every frame")
	_trinkets.debug_set_state(0, TrinketManager.State.CRACKED)
	await _wait(6)
	var static_before := _trinket_ui.redraw_count
	await _wait(10)
	_expect(_trinket_ui.redraw_count == static_before,
		"static diamond kept redrawing")
	_remains.close_reading()
	await _wait(2)
	_expect(found_label != null
		and found_label.text == "Found trinket: %s" % active.display_name,
		"pickup notice did not name the trinket after closing")
	_expect(found_desc != null and found_desc.text.contains(intact_effect),
		"pickup notice missing the intact effect text")

func _check_effects() -> void:
	_expect(_trinkets.debug_equip("old_compass"), "could not equip Old Compass")
	for i in 5:
		_trinkets.debug_set_state(0, i)
		_expect(is_equal_approx(_trinkets.get_warning_bonus(),
			[1.0, 0.6, 0.0, -0.5, -1.0][i]),
			"Old Compass warning value state %d" % i)

	_expect(_trinkets.debug_equip("ember_heart"), "could not equip Ember Heart")
	for i in 5:
		_trinkets.debug_set_state(0, i)
		_expect(is_equal_approx(_trinkets.get_darkness_rise_multiplier(),
			[0.85, 0.92, 1.0, 1.08, 1.15][i]),
			"Ember Heart darkness value state %d" % i)

	_expect(_trinkets.debug_equip("climbers_rope"), "could not equip Climber's Rope")
	_trinkets.debug_set_state(0, 0)
	var first := _trinkets.handle_gap_fall(80, 3)
	_expect(bool(first["ignore"]), "rope did not ignore first gap in section")
	var second := _trinkets.handle_gap_fall(81, 3)
	_expect(not bool(second["ignore"]), "rope ignored two gaps in one section")
	_trinkets.debug_set_state(0, 1)
	_expect(not bool(_trinkets.handle_gap_fall(150, 3)["ignore"]),
		"rope ignored the wrong section")
	_expect(bool(_trinkets.handle_gap_fall(220, 3)["ignore"]),
		"rope did not ignore every second section")
	_trinkets.debug_set_state(0, 2)
	_expect(not bool(_trinkets.handle_gap_fall(290, 3)["ignore"]),
		"cracked rope still ignored a gap")
	_trinkets.debug_set_state(0, 3)
	_expect(int(_trinkets.handle_gap_fall(360, 3)["steps_back"]) == 5,
		"very cracked rope did not add 2 steps")
	_trinkets.debug_set_state(0, 4)
	_expect(int(_trinkets.handle_gap_fall(430, 3)["steps_back"]) == 7,
		"broken rope did not add 4 steps")

	# Integration: the first gap in section 1 does nothing; the second knocks back.
	_trinkets.debug_equip("climbers_rope")
	_main.call("debug_teleport", 80, 0)
	var before_gap: int = int(_main.call("get_step_count"))
	_main.call("apply_gap_fall", 3, 0.0)
	_expect(_main.call("get_step_count") == before_gap,
		"rope did not ignore the real first gap fall")
	_main.call("apply_gap_fall", 3, 0.0)
	_expect(int(_main.call("get_step_count")) == int(before_gap) - 3,
		"second real gap fall did not push back")

	_trinkets.crack_chance = 1.0
	_trinkets.debug_equip("old_compass")
	_trinkets.debug_set_state(0, 0)
	_main.call("apply_hit", 0, 0.0)
	_expect(_trinkets.get_active_state() == TrinketManager.State.SLIGHTLY_CRACKED,
		"a hit did not roll a trinket crack")

	_trinkets.debug_equip("old_compass")
	_trinkets.crack_chance = 1.0
	var notice_label := _main.get_node_or_null("UI/TreasureNotice/Title") as Label
	var notice_desc := _main.get_node_or_null("UI/TreasureNotice/Description") as Label
	var effect_texts := [
		"Warnings come 1 s earlier", "Warnings come 0.6 s earlier",
		"No effect anymore",
		"Leaking dark energy: warnings come 0.5 s later",
		"Cursed: warnings come 1 s later",
	]
	for expected_state in [1, 2, 3, 4, 4]:
		_trinkets.try_crack("probe")
		var state := _trinkets.get_active_state()
		_expect(state == expected_state,
			"crack stage expected %d got %d" % [expected_state, state])
		if expected_state <= 4:
			_expect(_effect_label.text == effect_texts[state],
				"effect label did not follow crack state %d" % state)
		if expected_state == 1:
			_expect(notice_label != null
				and notice_label.text.contains("cracked")
				and notice_desc != null
				and notice_desc.text == effect_texts[state],
				"crack notice missing state/effect")
		elif expected_state == 3:
			_expect(notice_label != null
				and notice_label.text.contains("very cracked")
				and notice_desc != null
				and notice_desc.text == effect_texts[state],
				"very-cracked notice missing state/effect")
			_expect(notice_label.modulate.is_equal_approx(
				TrinketManager.TINT_VERY_CRACKED),
				"very-cracked notice is not purple")
		elif expected_state == 4:
			_expect(notice_label != null
				and notice_label.text.contains("broke")
				and notice_desc != null
				and notice_desc.text == effect_texts[state],
				"broken notice missing state/effect")
			_expect(notice_label.modulate.is_equal_approx(
				TrinketManager.TINT_BROKEN),
				"broken notice is not red")
	_expect(_trinket_ui._shatter_time > 0.0, "broken diamond did not shatter")
	_expect(_effect_label.text == effect_texts[TrinketManager.State.BROKEN],
		"effect label did not show the broken effect")
	var obstacles := _spawner.get_spawned()
	if not obstacles.is_empty():
		var obstacle: Obstacle = obstacles[0]
		_expect(is_equal_approx(obstacle.minimum_warning_time, 0.5),
			"minimum warning time is not 0.5 s")
		_expect(is_equal_approx(obstacle.final_warning_time(1.4), 0.5),
			"cursed warning time was not clamped to 0.5 s")
		_expect(is_equal_approx(obstacle.final_warning_time(-10.0), 0.5),
			"deeply cursed warning time was not clamped")

func _check_rng_isolation() -> void:
	# Shrine item offers use the global RNG. Trinket selection and crack rolls
	# must not consume it, so the same global seed yields the same offer.
	seed(SEED)
	var before_offer := _draw_choice_ids()
	seed(SEED)
	_trinkets.seed_run(SEED)
	_trinkets.reset_run()
	_expect(_trinkets.equip_random(), "RNG isolation could not equip a trinket")
	_trinkets.crack_chance = 1.0
	_trinkets.try_crack("rng")
	_trinkets.try_crack("rng")
	var after_offer := _draw_choice_ids()
	_expect(str(before_offer) == str(after_offer),
		"trinket operations changed shrine item offers")

	_trinkets.seed_run(SEED)
	_trinkets.reset_run()
	_expect(_trinkets.equip_random(), "seed replay could not equip a trinket")
	var first_name := str(_trinkets.get_active_trinket().id)
	_trinkets.try_crack("seed")
	_trinkets.try_crack("seed")
	var first_state := _trinkets.get_active_state()
	_trinkets.seed_run(SEED)
	_trinkets.reset_run()
	_expect(_trinkets.equip_random(), "seed replay 2 could not equip a trinket")
	_expect(str(_trinkets.get_active_trinket().id) == first_name,
		"same seed picked a different trinket")
	_trinkets.try_crack("seed")
	_trinkets.try_crack("seed")
	_expect(_trinkets.get_active_state() == first_state,
		"same seed produced different crack rolls")
	_trinkets.reset_run()
	_trinkets.crack_chance = 0.2

func _draw_choice_ids() -> Array[String]:
	var ids: Array[String] = []
	for item in _upgrades.draw_choices(2):
		ids.append(str(item.id))
	return ids

func _check_cleansing() -> void:
	var shrine_steps := _shrine.get_shrine_steps()
	var first_step := int(shrine_steps[1])
	var second_step := int(shrine_steps[2])
	var no_crack_step := int(shrine_steps[3])
	var decline_step := int(shrine_steps[4])
	var second_decline_step := int(shrine_steps[6])
	_trinkets.crack_chance = 1.0
	_trinkets.reset_run()
	_trinkets.debug_equip("old_compass")
	_trinkets.debug_set_state(0, TrinketManager.State.BROKEN)
	_shrine.reset_shrine()
	_trinkets.debug_force_cleansing_target(first_step)
	_main.call("debug_teleport", first_step, 0)
	_shrine.call("on_step_reached", first_step)
	await _wait(110)
	_expect(bool(_shrine.call("is_active")), "cleansing shrine did not open")
	var cleansing_side := int(_shrine.call("get_cleansing_side"))
	_expect(cleansing_side >= 0, "cleansing did not appear for a broken trinket")
	expect_choice_name(cleansing_side, "Cleansing")
	_shrine.call("choose", cleansing_side)
	await _wait(260)
	_expect(_trinkets.get_active_state() == TrinketManager.State.INTACT,
		"cleansing did not restore the trinket")
	_expect(_trinkets.is_cleansing_used(), "cleansing was not marked used")
	_expect(_trinkets.is_cleansing_offered(), "cleansing offer was not recorded")
	var cleanse_title := _main.get_node("UI/TreasureNotice/Title") as Label
	var cleanse_desc := _main.get_node("UI/TreasureNotice/Description") as Label
	_expect(cleanse_title.text == "Your Old Compass is restored:",
		"cleansing notice title missing")
	_expect(cleanse_desc.text
		== "Warnings come 1 s earlier", "cleansing notice effect missing")

	_trinkets.try_crack("probe")
	_main.call("debug_teleport", second_step, 0)
	_shrine.call("on_step_reached", second_step)
	await _wait(110)
	_expect(int(_shrine.call("get_cleansing_side")) < 0,
		"cleansing appeared a second time")
	_shrine.call("choose", 0)
	await _wait(260)

	_trinkets.reset_run()
	_trinkets.debug_equip("old_compass")
	_trinkets.debug_force_cleansing_target(no_crack_step)
	_main.call("debug_teleport", no_crack_step, 0)
	_shrine.call("on_step_reached", no_crack_step)
	await _wait(110)
	_expect(int(_shrine.call("get_cleansing_side")) < 0,
		"cleansing appeared without a cracked trinket")
	_shrine.call("choose", 0)
	await _wait(260)

	# An offer that is declined still counts as this run's one appearance.
	_trinkets.reset_run()
	_trinkets.debug_equip("old_compass")
	_trinkets.debug_set_state(0, TrinketManager.State.BROKEN)
	_trinkets.debug_force_cleansing_target(decline_step)
	_main.call("debug_teleport", decline_step, 0)
	_shrine.call("on_step_reached", decline_step)
	await _wait(110)
	var offered_side := int(_shrine.call("get_cleansing_side"))
	_expect(offered_side >= 0, "cleansing did not appear before decline test")
	_shrine.call("choose", 0 if offered_side != 0 else 1)
	await _wait(260)
	_trinkets.debug_force_cleansing_target(second_decline_step)
	_main.call("debug_teleport", second_decline_step, 0)
	_shrine.call("on_step_reached", second_decline_step)
	await _wait(110)
	_expect(int(_shrine.call("get_cleansing_side")) < 0,
		"declined cleansing appeared again")
	_shrine.call("choose", 0)
	await _wait(260)

func expect_choice_name(side: int, expected: String) -> void:
	var root := _main.get_node_or_null("UI/ShrineUI")
	if root == null:
		_expect(false, "missing shrine UI")
		return
	var panel := root.get_node_or_null("Panel/Choices")
	if panel == null:
		_expect(false, "missing shrine choices")
		return
	var label := panel.get_node_or_null(
		"LeftName" if side == 0 else "RightName") as Label
	_expect(label != null and label.text == expected,
		"cleansing label was %s" % (label.text if label else "<null>"))

func _check_catch_rules() -> void:
	_trinkets.reset_run()
	_trinkets.debug_equip("old_compass")
	_main.call("_on_checkpoint_restart",
		int(_shrine.get_save_shrine_steps()[0]))
	await _wait(3)
	_expect(_trinkets.has_trinket(), "trinket was lost on a save-shrine catch")
	_expect(_trinkets.get_active_state() == TrinketManager.State.INTACT,
		"save-shrine catch changed the trinket's state")
	_main.call("_on_bottom_restart")
	await _wait(3)
	_expect(_trinkets.has_trinket()
		and _trinkets.get_active_state() == TrinketManager.State.INTACT,
		"bottom restart did not keep the trinket as it was")
	_expect(_remains.get_site_count() == 3,
		"bottom restart did not rebuild three remains")
	var new_trinket_sites := 0
	for i in _remains.get_site_count():
		if _remains.has_trinket_site(i):
			new_trinket_sites += 1
	_expect(new_trinket_sites == 1,
		"bottom restart did not leave exactly one trinket remain")

func _check_debug_remains() -> void:
	# Put the world back on a known seed so an obstacle at a teleport target
	# cannot knock the player off the remain boundary being tested.
	_spawner.debug_prepare_run(SEED, _spawner.first_step)
	await _wait(2)
	_trinkets.debug_prepare_run(SEED)
	_trinkets.debug_equip("old_compass")
	_main.call("debug_teleport", 0, 0)
	_stamina.set("_stamina", 10.0)
	_darkness.set("_darkness", 0.5)
	var sites := _remains.get_sites()
	sites.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a["step"]) < int(b["step"]))
	if sites.size() != 3:
		_expect(false, "debug remains needs three sites")
		return
	var targets: Array[int] = []
	for site in sites:
		targets.append(int(site["step"]) - 5)

	var up := _key_event(KEY_UP)
	_expect(bool(_debug.call("handle_event", up)), "Arrow Up was not handled")
	_expect(int(_main.call("get_step_count")) == targets[0],
		"Arrow Up did not reach the first remain")
	_expect(_trinkets.has_trinket(), "Arrow Up lost the trinket")
	_expect(absf(float(_stamina.call("get_stamina_value"))
		- float(_stamina.call("get_effective_max_stamina"))) < 0.01,
		"Arrow Up did not reset stamina")
	_expect(absf(float(_darkness.call("get_darkness_level"))) < 0.001,
		"Arrow Up did not reset darkness")
	var message := _main.get_node("UI/TeleportText") as Label
	_expect(message.visible and message.text.contains("remains 1")
		and message.text.contains(str(targets[0])),
		"Arrow Up message missing: %s" % message.text)

	_expect(bool(_debug.call("handle_event", _key_event(KEY_UP))),
		"second Arrow Up was not handled")
	_expect(int(_main.call("get_step_count")) == targets[1],
		"Arrow Up did not reach the second remain")
	_expect(bool(_debug.call("handle_event", _key_event(KEY_UP))),
		"third Arrow Up was not handled")
	_expect(int(_main.call("get_step_count")) == targets[2],
		"Arrow Up did not reach the third remain")
	_expect(bool(_debug.call("handle_event", _key_event(KEY_UP))),
		"Arrow Up past the third remain was not consumed")
	_expect(int(_main.call("get_step_count")) == targets[2],
		"Arrow Up moved past the third remain")

	_expect(bool(_debug.call("handle_event", _key_event(KEY_DOWN))),
		"Arrow Down was not handled")
	_expect(int(_main.call("get_step_count")) == targets[1],
		"Arrow Down did not reach the second remain")
	_expect(bool(_debug.call("handle_event", _key_event(KEY_DOWN))),
		"second Arrow Down was not handled")
	_expect(int(_main.call("get_step_count")) == targets[0],
		"Arrow Down did not reach the first remain")
	_expect(bool(_debug.call("handle_event", _key_event(KEY_DOWN))),
		"Arrow Down below the first remain was not consumed")
	_expect(int(_main.call("get_step_count")) == targets[0],
		"Arrow Down moved below the first remain")

	var panel := _main.get_node("UI/DebugPanel") as Control
	var label := _main.get_node("UI/DebugPanel/DebugLabel") as Label
	panel.visible = true
	_debug.call("refresh")
	var rows := label.text.split("\n")
	var shrine_count := _shrine.get_shrine_steps().size()
	var shift_rows := "Shift+1: shrine 10 (-3)" if shrine_count == 10 \
		else "Shift+1-%d: shrine 10-%d (-3)" % [
			mini(9, shrine_count - 9), shrine_count]
	for expected in ["0: start", "1-9: shrine 1-9 (-3)",
			shift_rows, "PgUp: step %d" % (Stairs.STEP_COUNT - 3),
			"Arrow Up/Down: next/previous remains"]:
		_expect(rows.has(expected), "debug panel missing row: %s" % expected)
	_remains.notes_fallback = true
	_debug.call("refresh")
	_expect(label.text.contains("[notes fallback]"),
		"debug panel missing notes fallback marker")
	_remains.notes_fallback = false
	_trinkets.pool_empty = true
	_debug.call("refresh")
	_expect(label.text.contains("[trinkets empty]"),
		"debug panel missing empty trinket marker")
	_trinkets.pool_empty = false
	_debug.call("refresh")
	panel.visible = false

func _key_event(key: int) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = key
	event.physical_keycode = key
	event.pressed = true
	return event

func _pick_test_site(want_trinket: bool) -> Dictionary:
	for site in _remains.get_sites():
		if bool(_remains.has_trinket_site(int(site["index"]))) == want_trinket \
				and int(site["fork_index"]) < 0:
			return site
	for site in _remains.get_sites():
		if bool(_remains.has_trinket_site(int(site["index"]))) == want_trinket:
			return site
	return {}

func _force_step(step: int) -> void:
	_main.call("debug_teleport", step, 0)
	# A debug teleport can land on an obstacle and be knocked back; probes that
	# need an exact position re-apply the safe restart position without hazards.
	if int(_main.call("get_step_count")) != step:
		_stepping.call("prepare_restart_position", step)

func _activate_site_side(site: Dictionary) -> void:
	var fork_index := int(site["fork_index"])
	if fork_index >= 0:
		_fork.call("debug_force_active_side", fork_index,
			int(site["fork_side"]))

func _expect(ok: bool, message: String) -> void:
	if ok:
		_lines.append("PASS %s" % message)
	else:
		_failed = true
		_lines.append("FAIL %s" % message)
		print("verify_remains: FAIL - %s" % message)

func _wait(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame

func _finish() -> void:
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_remains_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
	print("verify_remains: %s (%d checks)" % [
		"FAIL" if _failed else "PASS", _lines.size()])
	print("verify_remains: wrote " + path)
	get_tree().quit(1 if _failed else 0)
