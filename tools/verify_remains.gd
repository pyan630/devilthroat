extends Node
## Headless regression harness for climber remains, notes, the biome trinket
## and the shrine cleansing option.

const SEED := 20251206
const EXPECTED_NOTES: Array[String] = [
	"Don't stop. It only comes closer when you stop.",
	"The wet stone took my lantern. Slow steps, slow steps.",
	"I saw light above. I swear I saw it.",
]

var _main: Node
var _spawner: ObstacleSpawner
var _remains: RemainsManager
var _trinkets: TrinketManager
var _shrine: Shrine
var _fork: ForkManager
var _note: Label
var _trinket_ui: TrinketUI
var _debug: DebugTools
var _stamina: Stamina
var _darkness: Darkness

var _lines: PackedStringArray = []
var _failed := false

func _ready() -> void:
	seed(SEED)
	_main = load("res://main.tscn").instantiate()
	add_child(_main)
	_main.call("start_for_probes")
	_spawner = _main.get_node("ObstacleSpawner") as ObstacleSpawner
	_remains = _main.get_node("RemainsManager") as RemainsManager
	_trinkets = _main.get_node("TrinketManager") as TrinketManager
	_shrine = _main.get_node("Shrine") as Shrine
	_fork = _main.get_node("ForkManager") as ForkManager
	_note = _main.get_node("UI/ClimberNote") as Label
	_trinket_ui = _main.get_node("UI/TrinketUI") as TrinketUI
	_debug = _main.get_node("DebugTools") as DebugTools
	_stamina = _main.get_node("Stamina") as Stamina
	_darkness = _main.get_node("DarknessLayer") as Darkness
	_spawner.debug_prepare_run(SEED, _spawner.first_step)
	await _wait(4)
	_check_plan()
	await _check_notes()
	await _check_pickup()
	_check_effects()
	await _check_cleansing()
	await _check_catch_rules()
	await _check_debug_remains()
	_finish()

func _check_plan() -> void:
	var sites := _remains.get_sites()
	_expect(sites.size() == 3, "expected 3 remains, got %d" % sites.size())
	var targets := [220, 520, 820]
	var used_steps: Array[int] = []
	var trinket_count := 0
	for i in sites.size():
		var site: Dictionary = sites[i]
		var step := int(site["step"])
		used_steps.append(step)
		_expect(absi(step - int(targets[i])) <= 30,
			"remain %d step %d outside target %d +/-30" % [i, step, targets[i]])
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
	_expect(is_equal_approx(_trinkets.crack_chance, 0.2),
		"default crack chance is not 20%")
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

func _check_notes() -> void:
	var site := _pick_test_site(false)
	if site.is_empty():
		_expect(false, "no non-trinket remain to test notes")
		return
	_main.call("debug_teleport", int(site["step"]) - 2, 0)
	_activate_site_side(site)
	await _wait(3)
	_expect(_note.visible, "note did not appear within 2 steps")
	_expect(_note.text == str(site["note"]), "wrong note text: %s" % _note.text)
	_main.call("debug_teleport", int(site["step"]) + 3, 0)
	await _wait(3)
	_expect(_note.visible, "note disappeared before 3 steps past")
	_main.call("debug_teleport", int(site["step"]) + 4, 0)
	await _wait(30)
	_expect(not _note.visible, "note stayed past 3 steps")

func _check_pickup() -> void:
	_trinkets.reset_run()
	var site := _pick_test_site(true)
	if site.is_empty():
		_expect(false, "no trinket remain to test pickup")
		return
	_main.call("debug_teleport", int(site["step"]) - 1, 0)
	_activate_site_side(site)
	await _wait(3)
	_expect(_trinkets.has_trinket(), "trinket was not picked up automatically")
	_expect(_trinkets.get_active_state() == TrinketManager.State.INTACT,
		"new trinket is not intact")
	_expect(_trinkets.get_slot_count() == 1, "unexpected trinket slot count")
	_expect(_trinket_ui.visible, "trinket diamond UI is not visible")
	var found_label := _main.get_node_or_null("UI/TreasureNotice/Title") as Label
	_expect(found_label != null
		and found_label.text.begins_with("Found trinket:"),
		"pickup notice did not say Found trinket")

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
	for expected_state in [1, 2, 3, 4, 4]:
		_trinkets.try_crack("probe")
		_expect(_trinkets.get_active_state() == expected_state,
			"crack stage expected %d got %d" % [expected_state,
			_trinkets.get_active_state()])
		if expected_state == 1:
			_expect(notice_label != null
				and notice_label.text.ends_with("cracked"),
				"crack notice missing")
		elif expected_state == 3:
			_expect(notice_label != null
				and notice_label.text.ends_with("leaking dark energy"),
				"very-cracked notice missing")
		elif expected_state == 4:
			_expect(notice_label != null
				and notice_label.text.ends_with("broke"),
				"broken notice missing")
	_expect(_trinket_ui._shatter_time > 0.0, "broken diamond did not shatter")

func _check_cleansing() -> void:
	_trinkets.crack_chance = 1.0
	_trinkets.reset_run()
	_trinkets.debug_equip("old_compass")
	_trinkets.debug_set_state(0, TrinketManager.State.BROKEN)
	_shrine.reset_shrine()
	_trinkets.debug_force_cleansing_target(260)
	_main.call("debug_teleport", 260, 0)
	_shrine.call("on_step_reached", 260)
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

	_trinkets.try_crack("probe")
	_main.call("debug_teleport", 330, 0)
	_shrine.call("on_step_reached", 330)
	await _wait(110)
	_expect(int(_shrine.call("get_cleansing_side")) < 0,
		"cleansing appeared a second time")
	_shrine.call("choose", 0)
	await _wait(260)

	_trinkets.reset_run()
	_trinkets.debug_equip("old_compass")
	_trinkets.debug_force_cleansing_target(400)
	_main.call("debug_teleport", 400, 0)
	_shrine.call("on_step_reached", 400)
	await _wait(110)
	_expect(int(_shrine.call("get_cleansing_side")) < 0,
		"cleansing appeared without a cracked trinket")
	_shrine.call("choose", 0)
	await _wait(260)

	# An offer that is declined still counts as this run's one appearance.
	_trinkets.reset_run()
	_trinkets.debug_equip("old_compass")
	_trinkets.debug_set_state(0, TrinketManager.State.BROKEN)
	_trinkets.debug_force_cleansing_target(540)
	_main.call("debug_teleport", 540, 0)
	_shrine.call("on_step_reached", 540)
	await _wait(110)
	var offered_side := int(_shrine.call("get_cleansing_side"))
	_expect(offered_side >= 0, "cleansing did not appear before decline test")
	_shrine.call("choose", 0 if offered_side != 0 else 1)
	await _wait(260)
	_trinkets.debug_force_cleansing_target(610)
	_main.call("debug_teleport", 610, 0)
	_shrine.call("on_step_reached", 610)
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
	_main.call("_on_checkpoint_restart", 470)
	await _wait(3)
	_expect(_trinkets.has_trinket(), "trinket was lost on a save-shrine catch")
	_expect(_trinkets.get_active_state() == TrinketManager.State.SLIGHTLY_CRACKED,
		"save-shrine catch did not crack the trinket once")
	_main.call("_on_bottom_restart")
	await _wait(3)
	_expect(not _trinkets.has_trinket(),
		"pre-save catch did not lose the trinket")
	_expect(_remains.get_site_count() == 3,
		"bottom restart did not rebuild three remains")
	var new_trinket_sites := 0
	for i in _remains.get_site_count():
		if _remains.has_trinket_site(i):
			new_trinket_sites += 1
	_expect(new_trinket_sites == 1,
		"bottom restart did not leave exactly one trinket remain")

func _check_debug_remains() -> void:
	_trinkets.reset_run()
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
	for expected in ["0: start", "1-9: shrine 1-9 (-3)",
			"Shift+1-5: shrine 10-14 (-3)", "PgUp: step 997",
			"Arrow Up/Down: next/previous remains"]:
		_expect(rows.has(expected), "debug panel missing row: %s" % expected)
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
