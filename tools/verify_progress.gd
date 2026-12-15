extends Node
## Progress and reading safety: A/D keys, the save file (best step and the
## carried trinket), trinkets that stay, crack rules, broken trinkets, the
## keep-or-take choice, reading protection and the best-step highlight.
## Each case starts a fresh game. Waits use game time (sum of frame deltas),
## so this works with and without --fixed-fps. It saves only to its own file
## (user://verify_progress_test.cfg) and deletes it at the end.
## Exit code 0 = all cases pass.

const TEST_SAVE := "user://verify_progress_test.cfg"

var _main: MainGame
var _fails := 0
var _cases := 0

func _ready() -> void:
	_delete_save()
	await _case_a_d_keys()
	await _case_save_file()
	await _case_trinket_stays()
	await _case_crack_rules()
	await _case_broken_blocks()
	await _case_keep_or_take(true)
	await _case_keep_or_take(false)
	await _case_reading_freeze()
	await _case_after_reading()
	await _case_best_step()
	_delete_save()
	print("")
	print("VERIFY_PROGRESS %s (%d of %d cases failed)"
		% ["PASS" if _fails == 0 else "FAIL", _fails, _cases])
	get_tree().quit(0 if _fails == 0 else 1)

# --- cases ------------------------------------------------------------------

## A and D step like the left and right buttons; both held is a brace.
func _case_a_d_keys() -> void:
	await _fresh_game()
	var start := _main.get_step_count()
	await _key(KEY_A)
	var after_a := _main.get_step_count()
	await _key(KEY_D)
	var after_d := _main.get_step_count()
	_press_key(KEY_A, true)
	_press_key(KEY_D, true)
	await _wait(0.8)
	var braced := _main.is_bracing()
	_press_key(KEY_A, false)
	_press_key(KEY_D, false)
	await _wait(0.4)
	_expect("A and D keys", after_a == start + 1 and after_d == start + 2
		and braced, "steps %d -> %d -> %d, A+D braced %s" % [
			start, after_a, after_d, braced])

## The best step and the carried trinket survive a new session.
func _case_save_file() -> void:
	await _fresh_game(true)
	var progress := _main.get_node("Progress")
	var trinkets := _trinkets()
	trinkets.debug_equip("ember_heart")
	trinkets.debug_set_state(0, TrinketManager.State.CRACKED)
	progress.call("save_progress")
	progress.call("report_step", 321)
	# A new best reaches the disk by itself within a few seconds (the editor's
	# Stop button ends the game without a normal quit).
	await _wait(2.5)
	var on_disk := ConfigFile.new()
	var saved_alone := on_disk.load(TEST_SAVE) == OK \
		and int(on_disk.get_value("climb", "best_step", 0)) == 321
	await _fresh_game(true)
	var loaded_best := int(_main.get_node("Progress").call("get_best_step"))
	var held := _trinkets().get_active_trinket()
	var state := _trinkets().get_active_state()
	_expect("save file", saved_alone and loaded_best == 321 and held != null
		and str(held.id) == "ember_heart" and state == TrinketManager.State.CRACKED,
		"saved without quitting %s, best %d, trinket %s, state %s" % [
			saved_alone, loaded_best,
			str(held.id) if held else "-", _trinkets().get_state_name(state)])

## The trinket stays exactly as it is through a catch and a bottom restart,
## and through a save-shrine restart.
func _case_trinket_stays() -> void:
	await _fresh_game()
	var trinkets := _trinkets()
	trinkets.debug_equip("old_compass")
	trinkets.debug_set_state(0, TrinketManager.State.SLIGHTLY_CRACKED)
	_main.call("_on_bottom_restart")
	await _wait(0.2)
	var after_bottom := trinkets.has_trinket() \
		and trinkets.get_active_state() == TrinketManager.State.SLIGHTLY_CRACKED
	var save_steps: Array = _main.get_node("Shrine").call("get_save_shrine_steps")
	_main.call("_on_checkpoint_restart", int(save_steps[0]))
	await _wait(0.2)
	var after_checkpoint := trinkets.has_trinket() \
		and trinkets.get_active_state() == TrinketManager.State.SLIGHTLY_CRACKED
	_expect("trinket stays", after_bottom and after_checkpoint
		and trinkets.get_slot_count() == 1,
		"after bottom restart %s, after save-shrine restart %s, slots %d" % [
			after_bottom, after_checkpoint, trinkets.get_slot_count()])

## Default 10%; hits and slips crack it, stumbles never do.
func _case_crack_rules() -> void:
	await _fresh_game()
	var trinkets := _trinkets()
	var default_ok := is_equal_approx(trinkets.crack_chance, 0.1)
	trinkets.debug_equip("old_compass")
	trinkets.crack_chance = 1.0
	for i in 5:
		trinkets.try_crack("stumble")
	var after_stumbles := trinkets.get_active_state()
	_main.force_stumble(0)
	await _wait(0.8)
	var after_real_stumble := trinkets.get_active_state()
	trinkets.try_crack("slip")
	var after_slip := trinkets.get_active_state()
	trinkets.try_crack("hit")
	var after_hit := trinkets.get_active_state()
	_expect("crack rules", default_ok
		and after_stumbles == TrinketManager.State.INTACT
		and after_real_stumble == TrinketManager.State.INTACT
		and after_slip == TrinketManager.State.SLIGHTLY_CRACKED
		and after_hit == TrinketManager.State.CRACKED,
		"default 10%% %s; states after stumbles %d/%d, slip %d, hit %d" % [
			default_ok, after_stumbles, after_real_stumble, after_slip, after_hit])

## A broken trinket blocks a new one: the note opens, nothing is offered.
func _case_broken_blocks() -> void:
	await _fresh_game()
	var trinkets := _trinkets()
	var remains := _remains()
	trinkets.debug_equip("old_compass")
	trinkets.debug_set_state(0, TrinketManager.State.BROKEN)
	var site := remains.get_trinket_site_index()
	await _near_site(site)
	remains.debug_open_reading(site)
	await _wait(0.2)
	var opened: bool = _darkness().is_reading_mode()
	var waiting := remains.is_swap_waiting()
	_main.call("_unhandled_input", _action("step_left", true))
	await _wait(0.1)
	var choosing := remains.is_choosing_trinket()
	var same := trinkets.get_active_trinket() != null \
		and str(trinkets.get_active_trinket().id) == "old_compass" \
		and trinkets.get_active_state() == TrinketManager.State.BROKEN
	_expect("broken trinket blocks", site >= 0 and opened and not waiting
		and not choosing and same,
		"site %d, note open %s, swap offered %s, choice %s, still broken compass %s"
		% [site, opened, waiting, choosing, same])

## Carrying a trinket: the note offers another; the step press opens the
## choice, which waits the shrine's unlock time; then keep or take.
func _case_keep_or_take(take: bool) -> void:
	await _fresh_game()
	var trinkets := _trinkets()
	var remains := _remains()
	trinkets.debug_equip("old_compass")
	trinkets.debug_set_state(0, TrinketManager.State.CRACKED)
	var site := remains.get_trinket_site_index()
	await _near_site(site)
	remains.debug_open_reading(site)
	await _wait(0.2)
	var waiting := remains.is_swap_waiting()
	var step_before := _main.get_step_count()
	_main.call("_unhandled_input", _action("step_left", true))
	_main.call("_unhandled_input", _action("step_left", false))
	await _wait(0.1)
	var choosing := remains.is_choosing_trinket()
	var no_step := _main.get_step_count() == step_before
	var choice: Node = _main.get_node("UI/TrinketChoice")
	var shown: bool = choice.visible and String(choice.call("get_title_text")) \
		.begins_with("TRINKET - UNLOCKING")
	# Too early: the choice is still locked.
	_main.call("_unhandled_input", _action("step_right", true))
	_main.call("_unhandled_input", _action("step_right", false))
	await _wait(0.2)
	var still_locked := remains.is_choosing_trinket() \
		and str(trinkets.get_active_trinket().id) == "old_compass"
	await _wait(1.5)
	var side := "step_right" if take else "step_left"
	_main.call("_unhandled_input", _action(side, true))
	_main.call("_unhandled_input", _action(side, false))
	await _wait(1.5)
	var held := trinkets.get_active_trinket()
	var held_ok := held != null and (str(held.id) != "old_compass" if take
		else str(held.id) == "old_compass")
	var state_ok := trinkets.get_active_state() == (TrinketManager.State.INTACT
		if take else TrinketManager.State.CRACKED)
	var closed: bool = not remains.is_choosing_trinket() and not choice.visible
	var taken := bool(remains.get_sites()[site]["trinket_taken"])
	_expect("keep or take: %s" % ("take" if take else "keep"),
		waiting and choosing and no_step and shown and still_locked and held_ok
		and state_ok and closed and taken,
		"offered %s, choice open %s (no step %s, shown %s, locked early %s), "
		% [waiting, choosing, no_step, shown, still_locked]
		+ "holding %s %s, closed %s, site used %s" % [
			str(held.id) if held else "-",
			trinkets.get_state_name(trinkets.get_active_state()), closed, taken])

## While reading, darkness at 70% or more stops rising; below it still rises
## slowly.
func _case_reading_freeze() -> void:
	await _fresh_game(false, true)
	var darkness := _darkness()
	var remains := _remains()
	await _near_site(0)
	remains.debug_open_reading(0)
	var opened: bool = darkness.is_reading_mode()
	darkness.set("_darkness", 0.8)
	await _wait(6.0)
	var high := darkness.get_darkness_level()
	var caught := _main.is_caught()
	darkness.set("_darkness", 0.3)
	await _wait(3.0)
	var low := darkness.get_darkness_level()
	_expect("reading freezes darkness at 70%",
		bool(opened) and absf(high - 0.8) < 0.001 and not caught and low > 0.3,
		"reading %s; from 0.80: %.3f after 6 s (caught %s); from 0.30: %.3f after 3 s" % [
			opened, high, caught, low])

## After a note: the darkness waits 2 s, and the next step can't stumble
## (same foot) or slip (wet step).
func _case_after_reading() -> void:
	await _fresh_game(false, true)
	var darkness := _darkness()
	var remains := _remains()
	var stepping: Node = _main.get_node("Stepping")
	await _near_site(0)
	await _click(0)
	var step := _main.get_step_count()
	_main.get_node("SectionOne").call("register_wet_step", step)
	stepping.set("wet_slip_chance", 1.0)
	stepping.set("wet_normal_slip_interval", 99.0)
	remains.debug_open_reading(0)
	await _wait(0.5)
	darkness.set("_darkness", 0.5)
	# Same foot again, on a wet step, right away: closes the note.
	await _click(0)
	var stepped := _main.get_step_count() == step + 1
	var stumbles := int(stepping.call("get_stumble_count")) \
		if stepping.has_method("get_stumble_count") else 0
	var dark_after_step := darkness.get_darkness_level()
	await _wait(1.0)
	var held := darkness.get_darkness_level()
	await _wait(3.0)
	var later := darkness.get_darkness_level()
	_expect("after reading: no stumble, no slip, darkness waits",
		stepped and stumbles == 0 and absf(held - dark_after_step) < 0.001
		and later > held,
		"same-foot wet step taken %s, stumbles %d, darkness %.3f -> %.3f at 1 s "
		% [stepped, stumbles, dark_after_step, held]
		+ "-> %.3f at 4 s" % later)

## The step number bounces and turns yellow when it reaches the best step;
## a teleported climb doesn't count.
func _case_best_step() -> void:
	await _fresh_game()
	var progress := _main.get_node("Progress")
	progress.call("report_step", 3)
	_main.call("_on_bottom_restart")
	await _wait(0.3)
	var number: Label = _main.get_node("UI/StepNumber")
	var target := int(number.call("get_target"))
	await _click(0)
	await _click(1)
	var before := bool(number.call("is_record"))
	_main.press_foot(0)
	await _wait(0.05)
	_main.release_foot(0)
	var bounced := false
	var t := 0.0
	while t < 1.2:
		t += await _frame()
		bounced = bounced or number.scale.x > 1.1
	var yellow := number.get_theme_color("font_color").b < 0.5
	var record := bool(number.call("is_record"))
	var best := int(progress.call("get_best_step"))
	# A teleport makes it a debug climb: no new best from it.
	_main.debug_teleport(40, 0)
	await _wait(0.3)
	await _click(1)
	var debug_best := int(progress.call("get_best_step"))
	_expect("best step bounce", target == 3 and not before and bounced
		and yellow and record and best == 3 and debug_best == 3,
		"target %d, record before %s, bounced %s, yellow %s, best %d, "
		% [target, before, bounced, yellow, best]
		+ "best after teleported climb %d" % debug_best)

# --- helpers ----------------------------------------------------------------

func _trinkets() -> TrinketManager:
	return _main.get_node("TrinketManager")

func _remains() -> RemainsManager:
	return _main.get_node("RemainsManager")

func _darkness() -> Darkness:
	return _main.get_node("DarknessLayer")

func _fresh_game(saving := false, darkness_on := false) -> void:
	if _main:
		_main.queue_free()
		await _frame()
		await _frame()
	Engine.time_scale = 1.0
	Features.apply_preset("full")
	Features.darkness = darkness_on
	seed(515151)
	_main = load("res://main.tscn").instantiate()
	var progress := _main.get_node("Progress")
	progress.set("persist", saving)
	progress.set("persist_when_headless", saving)
	progress.set("save_path", TEST_SAVE)
	_main.get_node("Tutorial").set("prompt_mode", 2)
	add_child(_main)
	await _frame()
	_main.start_for_probes()
	await _wait(0.3)

## Stand two steps below a remains site, so its body is built and readable.
func _near_site(index: int) -> void:
	var site_step := int(_remains().get_sites()[index]["step"])
	_main.debug_teleport(maxi(0, site_step - 2), 0)
	await _wait(0.4)

func _action(action: String, pressed: bool) -> InputEventAction:
	var event := InputEventAction.new()
	event.action = action
	event.pressed = pressed
	return event

func _press_key(code: Key, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.physical_keycode = code
	event.pressed = pressed
	Input.parse_input_event(event)

func _key(code: Key) -> void:
	_press_key(code, true)
	await _wait(0.05)
	_press_key(code, false)
	await _wait(0.6)

func _click(foot: int) -> void:
	_main.press_foot(foot)
	await _wait(0.05)
	_main.release_foot(foot)
	await _wait(0.6)

func _frame() -> float:
	await get_tree().process_frame
	return get_process_delta_time()

func _wait(seconds: float) -> void:
	var t := 0.0
	while t < seconds:
		t += await _frame()

func _delete_save() -> void:
	if FileAccess.file_exists(TEST_SAVE):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_SAVE))

func _expect(label: String, ok: bool, detail: String) -> void:
	_cases += 1
	if not ok:
		_fails += 1
	print("%-44s %s  %s" % [label, "ok  " if ok else "FAIL", detail])
