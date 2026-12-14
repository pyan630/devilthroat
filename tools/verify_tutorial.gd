extends Node
## Tutorial: the fixed shrine, the shifted section 1, the tutorial obstacle
## (every kind: held still, slow motion, always hits, gentle) and the prompts.
## Each case starts a fresh game. Waits use game time (sum of frame deltas),
## so this works with and without --fixed-fps. The saved "tutorial finished"
## flag is put back exactly as it was. Exit code 0 = all cases pass.

const SAVE_PATH := "user://tutorial.cfg"

var _main: MainGame
var _fails := 0
var _cases := 0
var _saved_bytes := PackedByteArray()
var _had_save := false

func _ready() -> void:
	_had_save = FileAccess.file_exists(SAVE_PATH)
	if _had_save:
		_saved_bytes = FileAccess.get_file_as_bytes(SAVE_PATH)
	await _case_layout()
	await _case_headless_not_guided()
	for kind in ["ROCK", "BOULDER", "SLIDING ROCK"]:
		await _case_guided_hit(kind)
	await _case_unguided_hit()
	await _case_prompts_and_darkness_wait()
	await _case_brace_and_lane_prompts()
	await _case_completion_saved()
	_restore_save()
	print("")
	print("VERIFY_TUTORIAL %s (%d of %d cases failed)"
		% ["PASS" if _fails == 0 else "FAIL", _fails, _cases])
	get_tree().quit(0 if _fails == 0 else 1)

# --- cases ------------------------------------------------------------------

## The tutorial shrine is first at its fixed step; section 1 and the random
## content start after the tutorial.
func _case_layout() -> void:
	await _fresh_game(false)
	var shrine: Node = _main.get_node("Shrine")
	var steps: Array = shrine.call("get_shrine_steps")
	var tutorial := _tutorial()
	var end_step := int(tutorial.get("tutorial_end_step"))
	var section: Node = _main.get_node("SectionOne")
	var spawner: Node = _main.get_node("ObstacleSpawner")
	var fixed_ok := int(section.get("break_step")) > end_step \
		and int(section.get("boulder_step")) > end_step \
		and int(section.get("rock_step")) > end_step \
		and int(spawner.get("first_step")) > end_step
	var tutorial_shrine := int(shrine.get("tutorial_shrine_step"))
	var shrine_ok := steps.size() == 11 and int(steps[0]) == tutorial_shrine \
		and int(steps[1]) > end_step
	var save_steps: Array = shrine.call("get_save_shrine_steps")
	var save_ok := save_steps.size() == 1 and int(save_steps[0]) != tutorial_shrine
	_expect("layout", fixed_ok and shrine_ok and save_ok,
		"shrines %s, save %s, break %d boulder %d rock %d spawner %d" % [
			str(steps.slice(0, 3)), str(save_steps), int(section.get("break_step")),
			int(section.get("boulder_step")), int(section.get("rock_step")),
			int(spawner.get("first_step"))])
	# Walking up to the tutorial shrine opens it.
	_main.debug_teleport(tutorial_shrine - 1, 0)
	await _wait(0.3)
	await _click(0)
	await _wait(0.5)
	var opened := bool(shrine.call("is_active"))
	_expect("tutorial shrine opens", opened,
		"step %d, shrine active %s" % [_main.get_step_count(), opened])

## Tests and bots run headless: the default mode never guides them.
func _case_headless_not_guided() -> void:
	await _fresh_game(false, false, 0)
	var tutorial := _tutorial()
	_expect("headless not guided", not bool(tutorial.call("is_guided"))
		and String(tutorial.call("get_prompt_text")).is_empty(),
		"guided %s, prompt '%s'" % [tutorial.call("is_guided"),
			tutorial.call("get_prompt_text")])

## Guided: the player is held still, time slows down before the impact, the
## hit always lands, takes no stamina and adds no darkness.
func _case_guided_hit(kind: String) -> void:
	await _fresh_game(true)
	var tutorial := _tutorial()
	tutorial.call("set_obstacle_kind", kind)
	var hit_step := int(tutorial.get("hit_step"))
	var stepping: Node = _main.get_node("Stepping")
	var stamina: Stamina = _main.get_node("Stamina")
	var darkness: Darkness = _main.get_node("DarknessLayer")
	var feedback: Node = _main.get_node("HitFeedback")
	_main.debug_teleport(hit_step - 1, 0)
	await _wait(0.3)
	await _click(0)
	var on_hit_step := _main.get_step_count() == hit_step
	var obstacle: Node = tutorial.call("get_obstacle")
	var locked := bool(stepping.get("step_lock"))
	# Step buttons do nothing while the obstacle comes.
	await _click(1)
	var held := _main.get_step_count() == hit_step
	var stamina_before := stamina.get_stamina_value()
	var dark_before := darkness.get_darkness_level()
	var slowmo_seen := false
	var min_scale := 1.0
	var hit := false
	var t := 0.0
	while t < 8.0:
		t += await _frame()
		if bool(tutorial.call("is_slowmo_active")):
			slowmo_seen = true
			min_scale = minf(min_scale, Engine.time_scale)
		if _main.get_step_count() < hit_step:
			hit = true
			break
	var tag := String(feedback.call("get_last_hit_kind"))
	await _wait(2.0)
	var knock := int(tutorial.get("hit_knockback"))
	var landed := _main.get_step_count()
	var stamina_after := stamina.get_stamina_value()
	var dark_after := darkness.get_darkness_level()
	var unlocked := not bool(stepping.get("step_lock")) \
		and not bool(stepping.get("gentle_hits")) \
		and is_equal_approx(Engine.time_scale, 1.0)
	await _click(1)
	var climbs_again := _main.get_step_count() == landed + 1
	_expect("guided hit: %s" % kind,
		on_hit_step and obstacle != null and locked and held and slowmo_seen
		and hit and tag == kind and landed == hit_step - knock
		and stamina_after >= stamina_before - 0.01
		and dark_after <= dark_before + 0.001 and unlocked and climbs_again,
		"spawned %s, locked %s held %s, slowmo %s (scale %.2f), hit %s '%s' at "
		% [obstacle != null, locked, held, slowmo_seen, min_scale, hit, tag]
		+ "%.1fs, landed %d, stamina %.1f->%.1f, dark %.3f->%.3f, unlocked %s, climbs %s"
		% [t, landed, stamina_before, stamina_after, dark_before, dark_after,
			unlocked, climbs_again])

## Unguided (every later run): the obstacle is still there and gentle, but
## nothing holds the player or slows time.
func _case_unguided_hit() -> void:
	await _fresh_game(false)
	var tutorial := _tutorial()
	tutorial.call("set_obstacle_kind", "ROCK")
	var hit_step := int(tutorial.get("hit_step"))
	var stepping: Node = _main.get_node("Stepping")
	var stamina: Stamina = _main.get_node("Stamina")
	_main.debug_teleport(hit_step - 1, 0)
	await _wait(0.3)
	await _click(0)
	var obstacle: Node = tutorial.call("get_obstacle")
	var locked := bool(stepping.get("step_lock"))
	var stamina_before := stamina.get_stamina_value()
	var slowmo := false
	var hit := false
	var t := 0.0
	while t < 5.0:
		t += await _frame()
		slowmo = slowmo or not is_equal_approx(Engine.time_scale, 1.0) \
			and bool(tutorial.call("is_slowmo_active"))
		if _main.get_step_count() < hit_step:
			hit = true
			break
	await _wait(1.0)
	_expect("unguided obstacle",
		obstacle != null and not locked and not slowmo and hit
		and stamina.get_stamina_value() >= stamina_before - 0.01,
		"spawned %s, locked %s, slowmo %s, hit %s (standing still), stamina %.1f->%.1f"
		% [obstacle != null, locked, slowmo, hit, stamina_before,
			stamina.get_stamina_value()])

## Guided prompts follow the climb, and the darkness waits for the first step.
func _case_prompts_and_darkness_wait() -> void:
	await _fresh_game(true, true)
	var tutorial := _tutorial()
	var darkness: Darkness = _main.get_node("DarknessLayer")
	await _wait(3.0)
	var start_prompt := String(tutorial.call("get_prompt_text"))
	var dark_waiting := darkness.get_darkness_level()
	await _click(0)
	await _wait(2.0)
	var dark_after_step := darkness.get_darkness_level()
	await _click(1)
	await _click(0)
	await _click(1)
	await _wait(0.2)
	var keep_prompt := String(tutorial.call("get_prompt_text"))
	_main.debug_teleport(10, 0)
	await _wait(0.2)
	await _click(0)
	await _wait(0.2)
	var big_prompt := String(tutorial.call("get_prompt_text"))
	var label: Label = _main.get_node_or_null("UI/TutorialPrompt")
	await _wait(0.6)
	var label_ok := label != null and label.text == big_prompt \
		and label.modulate.a > 0.9
	_expect("prompts follow the climb",
		start_prompt.findn("left foot") >= 0 and keep_prompt.findn("darkness") >= 0
		and big_prompt.findn("big step") >= 0 and label_ok,
		"start '%s' / after 4 '%s' / at 11 '%s', label ok %s" % [
			start_prompt.replace("\n", " "), keep_prompt,
			big_prompt.replace("\n", " "), label_ok])
	_expect("darkness waits for the first step",
		dark_waiting <= 0.001 and dark_after_step > 0.001,
		"darkness %.3f after 3 s standing, %.3f 2 s after the first step"
		% [dark_waiting, dark_after_step])
	# A stumble gets its own prompt.
	await _click(0)
	await _wait(0.1)
	_main.call("force_stumble", 0)
	await _wait(0.2)
	var stumble_prompt := String(tutorial.call("get_prompt_text"))
	_expect("stumble prompt", stumble_prompt.findn("rhythm") >= 0,
		"'%s'" % stumble_prompt)

## After the shrine: the brace prompt until the player braces, then the lane
## prompt until a step changes lane. A shrine moving the player is no lane
## change.
func _case_brace_and_lane_prompts() -> void:
	await _fresh_game(true)
	var tutorial := _tutorial()
	var lanes: Lanes = _main.get_node("Lanes")
	# Past the tutorial shrine (a skipped shrine within 4 steps would open).
	var shrine_step := int(_main.get_node("Shrine").get("tutorial_shrine_step"))
	_main.debug_teleport(shrine_step + 5, 0)
	await _wait(0.2)
	_main.get_node("GameEvents").emit_signal("shrine_finished")
	await _click(0)
	await _wait(0.2)
	var brace_prompt := String(tutorial.call("get_prompt_text"))
	_main.press_foot(0)
	_main.press_foot(1)
	await _wait(0.8)
	var braced := _main.is_bracing()
	_main.release_foot(0)
	_main.release_foot(1)
	await _wait(0.6)
	var after_brace := String(tutorial.call("get_prompt_text"))
	var lane_prompt := after_brace
	lanes.set_look_yaw_degrees(-45.0)
	await _wait(0.1)
	await _click(1)
	lanes.set_look_yaw_degrees(0.0)
	await _wait(0.3)
	var after_lane := String(tutorial.call("get_prompt_text"))
	_expect("brace and lane prompts",
		brace_prompt.findn("brace") >= 0 and braced
		and lane_prompt.findn("lanes") >= 0 and after_lane.findn("lanes") < 0,
		"'%s' -> braced %s -> '%s' / '%s' -> lane %d -> '%s'" % [
			brace_prompt, braced, after_brace, lane_prompt,
			lanes.get_current_lane(), after_lane])

## Reaching the end of the tutorial on a guided run saves it; the next fresh
## run (default mode, with a display) would not be guided. reset_completed()
## turns it back on.
func _case_completion_saved() -> void:
	await _fresh_game(true)
	var tutorial := _tutorial()
	tutorial.call("reset_completed")
	var end_step := int(tutorial.get("tutorial_end_step"))
	_main.debug_teleport(end_step - 1, 0)
	await _wait(0.3)
	await _click(0)
	await _wait(0.3)
	var done := bool(tutorial.call("is_completed"))
	var config := ConfigFile.new()
	var saved := config.load(SAVE_PATH) == OK \
		and bool(config.get_value("tutorial", "completed", false))
	var end_prompt := String(tutorial.call("get_prompt_text"))
	tutorial.call("reset_completed")
	var reset_ok := not bool(tutorial.call("is_completed"))
	_expect("completion saved", done and saved and reset_ok
		and end_prompt.findn("own") >= 0,
		"completed %s, saved %s, end prompt '%s', reset %s" % [
			done, saved, end_prompt, reset_ok])

# --- helpers ----------------------------------------------------------------

func _tutorial() -> Node:
	return _main.get_node("Tutorial")

## mode: 0 = first run (default), 1 = always guided, 2 = never guided.
func _fresh_game(guided: bool, darkness_on := false, mode := -1) -> void:
	if _main:
		_main.queue_free()
		await _frame()
		await _frame()
	Engine.time_scale = 1.0
	Features.apply_preset("full")
	Features.darkness = darkness_on
	seed(424242)
	_main = load("res://main.tscn").instantiate()
	# Decide guidance before the tutorial's _ready runs.
	_main.get_node("Tutorial").set("prompt_mode",
		mode if mode >= 0 else (1 if guided else 2))
	add_child(_main)
	await _frame()
	_main.start_for_probes()
	await _wait(0.3)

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

func _restore_save() -> void:
	if _had_save:
		var file := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
		if file:
			file.store_buffer(_saved_bytes)
	elif FileAccess.file_exists(SAVE_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH))

func _expect(label: String, ok: bool, detail: String) -> void:
	_cases += 1
	if not ok:
		_fails += 1
	print("%-36s %s  %s" % [label, "ok  " if ok else "FAIL", detail])
