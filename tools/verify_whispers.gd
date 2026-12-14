extends Node
## Headless regression harness for the darkness whispers.

const SEED := 20251206

var _main: Node
var _spawner: ObstacleSpawner
var _fork: ForkManager
var _whispers: WhisperManager
var _hud: HudFeedback
var _label: Label
var _stamina: Stamina
var _darkness: Darkness

var _lines: PackedStringArray = []
var _failed := false

func _ready() -> void:
	_main = load("res://main.tscn").instantiate()
	add_child(_main)
	_main.call("start_for_probes")
	await _wait(6)
	_spawner = _main.get_node("ObstacleSpawner") as ObstacleSpawner
	_fork = _main.get_node("ForkManager") as ForkManager
	_whispers = _main.get_node("WhisperManager") as WhisperManager
	_hud = _main.get_node("HudFeedback") as HudFeedback
	_label = _main.get_node("UI/WhisperText") as Label
	_stamina = _main.get_node("Stamina") as Stamina
	_darkness = _main.get_node("DarknessLayer") as Darkness
	_spawner.debug_prepare_run(SEED, _spawner.first_step)
	await _wait(3)
	_check_data()
	_expect(is_equal_approx(_whispers.fork_chance, 0.50),
		"fork whisper chance is not 0.50")
	_expect(is_equal_approx(_whispers.obstacle_chance, 0.40),
		"obstacle whisper chance is not 0.40")
	_expect(is_equal_approx(_whispers.low_stamina_chance, 0.32),
		"low-stamina whisper chance is not 0.32")
	_expect(is_equal_approx(_whispers.darkness_chance, 0.32),
		"darkness whisper chance is not 0.32")
	_expect(is_equal_approx(_whispers.stumble_chance, 0.45),
		"stumble whisper chance is not 0.45")
	_expect(not _whispers.fork_whispers_enabled,
		"fork whisper trigger is not disabled by default")
	_expect(_whispers.global_min_interval >= 12.0,
		"default whisper interval is below 12 s")
	_check_fork_ratio()
	_check_fork_triggers_and_cooldowns()
	_check_obstacle_trigger()
	_check_menu_block()
	await _check_notice_wait()
	await _check_other_triggers()
	_finish()

func _check_data() -> void:
	_expect(_whispers.has_data(), "whisper data did not load")
	_expect(not _whispers.is_data_fallback(), "whisper data used fallback")
	var groups: Dictionary = _whispers.get("_groups")
	for group in ["fork", "obstacle", "low_stamina", "darkness", "stumble"]:
		_expect(groups.has(group) and not groups[group].is_empty(),
			"missing whisper group: %s" % group)
	for entry in groups.get("fork", []):
		_expect(not str(entry.get("id", "")).is_empty(), "fork line missing id")
		_expect(not str(entry.get("text", "")).is_empty(), "fork line missing text")
		_expect(str(entry.get("text", "")).contains("{side}")
			or str(entry.get("text", "")).contains("{Side}"),
			"fork line has no side placeholder")
		_expect(entry.has("audio"), "fork audio field missing")
	for entry in groups.get("obstacle", []):
		_expect(not str(entry.get("id", "")).is_empty(), "obstacle line missing id")
		_expect(not str(entry.get("obstacle_type", "")).is_empty(),
			"obstacle line missing obstacle_type")
		_expect(entry.has("audio"), "obstacle audio field missing")

func _check_fork_ratio() -> void:
	_whispers.debug_prepare_run(SEED)
	var truthful := 0
	var lies := 0
	var wrong_side := 0
	for i in 1200:
		var line: Dictionary = _whispers.debug_choose_fork(0, 1)
		if line.is_empty():
			_expect(false, "fork selector returned no line")
			return
		if str(line["text"]).contains("{"):
			_expect(false, "fork text still has a placeholder")
		if bool(line["truthful"]):
			truthful += 1
			if int(line["side"]) != 0:
				wrong_side += 1
		else:
			lies += 1
			if int(line["side"]) != 1:
				wrong_side += 1
	var lie_ratio := float(lies) / float(truthful + lies)
	_expect(lie_ratio > 0.70 and lie_ratio < 0.80,
		"fork lie ratio %.3f is not about 75%%" % lie_ratio)
	_expect(wrong_side == 0, "truth/lie side mapping is wrong")
	_expect(truthful > 0 and lies > 0, "fork selector never produced both outcomes")

func _check_fork_triggers_and_cooldowns() -> void:
	_whispers.debug_prepare_run(SEED)
	_whispers.fork_chance = 1.0
	_whispers.fork_cooldown = 2.0
	_whispers.global_min_interval = 0.0
	_hud.hide_all()
	_expect(_whispers.debug_try_fork(0, 1), "first debug fork did not show")
	_expect(_whispers.is_active(), "whisper is not active")
	_expect(_label.visible, "whisper label is not visible")
	_expect(_label.text.contains("left") or _label.text.contains("right"),
		"whisper text did not name a side")
	_expect(_label.get_theme_font_size("font_size") == 22,
		"whisper font is not 20% smaller")
	_expect((_label.anchor_top + _label.anchor_bottom) * 0.5 >= 0.70,
		"whisper was not moved lower on screen")
	var color := _label.get_theme_color("font_color")
	_expect(color.b > color.r and color.a > 0.0,
		"whisper is not purple/transparent")
	_expect(not _whispers.debug_try_fork(0, 1),
		"a second whisper overlapped the first")
	_whispers.debug_hide_active()
	_whispers.debug_advance_time(1.0)
	_expect(not _whispers.debug_try_fork(0, 1),
		"per-trigger cooldown did not block")
	_whispers.debug_advance_time(1.1)
	_expect(_whispers.debug_try_fork(0, 1),
		"per-trigger cooldown did not expire")
	_whispers.debug_hide_active()

	_whispers.debug_prepare_run(SEED)
	_whispers.fork_chance = 1.0
	_whispers.fork_cooldown = 0.0
	_whispers.global_min_interval = 2.0
	_expect(_whispers.debug_try_fork(0, 1), "global cooldown first whisper failed")
	_whispers.debug_hide_active()
	_whispers.debug_advance_time(1.0)
	_expect(not _whispers.debug_try_fork(0, 1),
		"global cooldown did not block")
	_whispers.debug_advance_time(1.1)
	_expect(_whispers.debug_try_fork(0, 1),
		"global cooldown did not expire")
	_whispers.debug_hide_active()

	# Fork whispers are parked for Phase 3 even though their data stays present.
	_whispers.debug_prepare_run(SEED)
	_whispers.fork_chance = 1.0
	_whispers.fork_cooldown = 0.0
	_whispers.global_min_interval = 0.0
	_whispers.call("_check_fork", 300)
	_expect(not _whispers.is_active(),
		"fork whisper fired while the fork trigger is disabled")

func _check_obstacle_trigger() -> void:
	var target: Obstacle = null
	# Loaded obstacles near the start: spawned ones, then section 1's fixed ones
	# (the whisper manager watches both).
	var candidates: Array[Obstacle] = []
	candidates.append_array(_spawner.get_spawned())
	candidates.append_array(
		(_main.get_node("SectionOne") as SectionOne).get_fixed_obstacles())
	for obstacle in candidates:
		if obstacle.path_side < 0:
			target = obstacle
			break
	if target == null:
		_expect(false, "no global obstacle available for whisper trigger")
		return
	_whispers.debug_prepare_run(SEED)
	_whispers.fork_chance = 0.0
	_whispers.obstacle_chance = 1.0
	_whispers.obstacle_cooldown = 0.0
	_whispers.global_min_interval = 0.0
	_whispers.call("_on_step_taken", target.step_number - 2)
	_expect(_whispers.is_active(), "obstacle step hook did not whisper")
	_expect(not _whispers.get_active_text().is_empty(),
		"obstacle whisper has no text")
	_whispers.debug_hide_active()

func _check_menu_block() -> void:
	var start := _main.get_node("StartScreen") as StartScreen
	var biome := _main.get_node("BiomeComplete") as BiomeComplete
	_whispers.debug_prepare_run(SEED)
	_whispers.fork_chance = 1.0
	_whispers.fork_cooldown = 0.0
	_whispers.global_min_interval = 0.0
	start.visible = true
	_expect(not _whispers.debug_try_fork(0, 1),
		"whisper appeared on the start screen")
	start.visible = false
	biome.visible = true
	_expect(not _whispers.debug_try_fork(0, 1),
		"whisper appeared on biome complete")
	biome.visible = false

func _check_notice_wait() -> void:
	_whispers.debug_prepare_run(SEED)
	_whispers.fork_chance = 1.0
	_whispers.fork_cooldown = 0.0
	_whispers.global_min_interval = 0.0
	_hud.show_slip()
	_expect(_hud.has_blocking_notice(), "real notice did not block")
	_expect(_whispers.debug_try_fork(0, 1),
		"fork trigger could not be queued behind a notice")
	_expect(not _whispers.is_active(),
		"whisper appeared while a real notice was visible")
	await _wait(70)
	_expect(_whispers.is_active(),
		"whisper did not appear after the real notice left")
	_whispers.debug_hide_active()

func _check_other_triggers() -> void:
	for group in ["low_stamina", "darkness", "stumble"]:
		_whispers.debug_prepare_run(SEED)
		_whispers.fork_chance = 0.0
		_whispers.obstacle_chance = 0.0
		_whispers.global_min_interval = 0.0
		_expect(_whispers.debug_try_simple(group),
			"%s trigger did not show a whisper" % group)
		_expect(_whispers.is_active(), "%s whisper was not active" % group)
		_whispers.debug_hide_active()

	# Actual low-stamina and darkness conditions.
	_whispers.debug_prepare_run(SEED)
	_whispers.fork_chance = 0.0
	_whispers.obstacle_chance = 0.0
	_whispers.low_stamina_chance = 1.0
	_whispers.low_stamina_cooldown = 0.0
	_whispers.darkness_chance = 0.0
	_whispers.global_min_interval = 0.0
	_stamina.set("_stamina", 0.0)
	await _wait(40)
	_expect(_whispers.is_active(), "low-stamina condition did not whisper")
	_whispers.debug_hide_active()

	_whispers.debug_prepare_run(SEED)
	_whispers.fork_chance = 0.0
	_whispers.obstacle_chance = 0.0
	_whispers.low_stamina_chance = 0.0
	_whispers.darkness_chance = 1.0
	_whispers.darkness_cooldown = 0.0
	_whispers.global_min_interval = 0.0
	_darkness.set("_darkness", 0.7)
	await _wait(40)
	_expect(_whispers.is_active(), "darkness condition did not whisper")
	_whispers.debug_hide_active()
	_darkness.reset_darkness()
	_stamina.reset_stamina()

func _expect(ok: bool, message: String) -> void:
	if ok:
		_lines.append("PASS %s" % message)
	else:
		_failed = true
		_lines.append("FAIL %s" % message)
		print("verify_whispers: FAIL - %s" % message)

func _wait(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame

func _finish() -> void:
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_whispers_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
	print("verify_whispers: %s (%d checks)" % [
		"FAIL" if _failed else "PASS", _lines.size()])
	print("verify_whispers: wrote " + path)
	get_tree().quit(1 if _failed else 0)
