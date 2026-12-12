extends Node
## Input-assist probe with exact frame timings (60 Hz).

const SEED := 20251206
const WAIT_STEP := 18

var _main: MainGame
var _stepping: Stepping
var _input: PlayerInput
var _debug: DebugTools
var _panel: Control
var _lines: PackedStringArray = []
var _failed := false

func _ready() -> void:
	await _check_interrupt()
	await _check_press_late_release()
	await _check_press_big_charge()
	await _check_press_early_warning()
	await _check_early_mash()
	await _check_mash_stumble()
	await _check_mash_warning_spacing()
	await _check_big_step_mash()
	await _check_rhythmic_fast_holds()
	await _check_mash_gap_repeat()
	await _check_roll()
	await _check_anchor_roll()
	await _check_brace()
	await _check_brace_timing()
	await _check_anchor_instant_brace()
	await _check_stumble_and_rest()
	await _check_press_during_stumble()
	await _check_input_assist_off()
	_finish()

func _new_main(assist := true) -> void:
	Features.apply_preset("legs_lab")
	Features.input_assist = assist
	Features.stumbles = true
	_main = load("res://main.tscn").instantiate() as MainGame
	add_child(_main)
	_main.call("start_for_probes")
	await _wait(5)
	_stepping = _main.get_node("Stepping") as Stepping
	_input = _main.get_node("PlayerInput") as PlayerInput
	_debug = _main.get_node("DebugTools") as DebugTools
	_panel = _main.get_node("UI/DebugPanel") as Control
	var spawner := _main.get_node("ObstacleSpawner") as ObstacleSpawner
	spawner.debug_prepare_run(SEED, spawner.first_step)
	await _wait(5)
	_main.call("debug_teleport", 0, 0)
	await _wait(3)

func _drop_main() -> void:
	if _main:
		remove_child(_main)
		_main.queue_free()
	await _wait(2)

func _check_interrupt() -> void:
	await _new_main()
	await _tap(0, 1)
	await _wait(9) # ~0.15 s into L's step
	await _tap(1, 1)
	await _wait(30)
	_expect(_stepping.get_step_count() == 2,
		"late click did not interrupt and start a second step (step=%d)" \
		% _stepping.get_step_count())
	_expect(_stepping.get_stumble_count() == 0,
		"late click interrupted into a stumble")
	_expect(_input.get_mash_warning_count() == 0,
		"late click was mashed")
	await _drop_main()

func _check_press_late_release() -> void:
	await _new_main()
	await _tap(0, 1)
	await _wait(14) # press ~0.23 s into L's step
	_main.press_foot(1)
	_expect(_stepping.get_step_count() == 1,
		"late press did not act immediately on press")
	await _wait(2) # release after L's natural step end
	_main.release_foot(1)
	await _wait(30)
	_expect(_stepping.get_step_count() == 2,
		"late press released after the step was dropped (step=%d)" \
		% _stepping.get_step_count())
	_expect(_input.get_mash_warning_count() == 0,
		"late press was mashed")
	_expect(_stepping.get_stumble_count() == 0,
		"late press stumbled")
	await _drop_main()

func _check_press_big_charge() -> void:
	await _new_main()
	await _tap(0, 1)
	await _wait(9) # press ~0.15 s into L's step
	_main.press_foot(1)
	await _wait(24) # > big-step hold time
	_main.release_foot(1)
	await _wait(30)
	_expect(_stepping.get_step_count() == 3,
		"late held press did not become a big step (step=%d)" \
		% _stepping.get_step_count())
	_expect(_input.get_mash_warning_count() == 0,
		"late held press was mashed")
	_expect(_stepping.get_stumble_count() == 0,
		"late held press stumbled")
	await _drop_main()

func _check_press_early_warning() -> void:
	await _new_main()
	await _tap(0, 1)
	await _wait(3) # press ~0.05 s into L's step
	_main.press_foot(1)
	_expect(_input.get_mash_warning_count() == 1,
		"early press did not warn on press")
	_expect(_stepping.get_step_count() == 1,
		"early press produced a step")
	await _wait(30) # L's step ends
	_main.release_foot(1)
	await _wait(10)
	_expect(_stepping.get_step_count() == 1,
		"early press released after the step still stepped")
	_expect(_stepping.get_stumble_count() == 0,
		"single early press stumbled")
	await _drop_main()

func _check_early_mash() -> void:
	await _new_main()
	await _tap(0, 1)
	await _wait(1)
	await _tap(1, 1) # ~0.03-0.05 s into L's step
	_expect(_stepping.get_step_count() == 1,
		"early click produced a step")
	_expect(_input.get_mash_warning_count() == 1,
		"early click did not produce a mash warning")
	_expect(_stepping.get_stumble_count() == 0,
		"first mash caused a stumble")
	_panel.visible = true
	_debug.call("refresh")
	await _wait(2)
	var label := _panel.get_node("DebugLabel") as Label
	_expect(label.text.contains("Mash gap:"),
		"debug panel does not show mash_gap")
	_expect(label.text.contains("Repeat:"),
		"debug panel does not show mash_repeat_window")
	_expect(label.text.contains("Mashes: 1 warnings / 0 stumbles"),
		"debug panel does not show mash counters")
	_panel.visible = false
	await _wait(30) # L's step finishes
	await _tap(0, 1) # same foot is free after the mash warning
	await _wait(30)
	_expect(_stepping.get_step_count() == 2,
		"step after a mash warning did not start")
	_expect(_stepping.get_stumble_count() == 0,
		"step after a mash warning stumbled")
	await _drop_main()

func _check_mash_stumble() -> void:
	await _new_main()
	await _tap(0, 1)
	await _wait(1)
	await _tap(1, 1) # warning
	await _wait(1)
	await _tap(0, 1) # second mash within 1.0 s
	await _wait(30)
	_expect(_input.get_mash_warning_count() == 1,
		"second mash was counted as another warning")
	_expect(_input.get_mash_stumble_count() == 1,
		"second mash was not a real stumble")
	_expect(_stepping.get_stumble_count() == 1,
		"second mash did not apply the normal stumble")
	await _drop_main()

func _check_mash_warning_spacing() -> void:
	await _new_main()
	await _tap(0, 1)
	await _wait(1)
	await _tap(1, 1) # warning one
	await _wait(90) # 1.5 s
	await _tap(0, 1) # a fresh step
	await _wait(3)
	await _tap(1, 1) # warning two, outside the repeat window
	_expect(_input.get_mash_warning_count() == 2,
		"second warning outside the repeat window was not counted")
	_expect(_input.get_mash_stumble_count() == 0,
		"warnings 1.5 s apart became a stumble")
	_expect(_stepping.get_stumble_count() == 0,
		"warnings 1.5 s apart caused a stumble")
	await _drop_main()

func _check_big_step_mash() -> void:
	await _new_main()
	_main.press_foot(0)
	await _wait(30)
	_main.release_foot(0) # charged big step
	await _wait(3)
	await _tap(1, 1)
	await _wait(30)
	_expect(_input.get_mash_warning_count() == 0,
		"normal-gap press during a big step warned")
	_expect(_stepping.get_stumble_count() == 0,
		"press during a big step stumbled")
	_expect(_stepping.get_step_count() == 2,
		"big step was interrupted or replaced")
	await _drop_main()

func _check_rhythmic_fast_holds() -> void:
	await _new_main()
	for i in 20:
		var foot := i % 2
		_main.press_foot(foot)
		await _wait(9) # 0.15 s hold
		_main.release_foot(foot)
		await _wait(6) # next press 0.25 s after the previous press
	await _wait(30)
	_expect(_stepping.get_step_count() == 20,
		"rhythmic 0.25 s presses produced %d steps" \
		% _stepping.get_step_count())
	_expect(_input.get_mash_warning_count() == 0,
		"rhythmic 0.25 s presses mashed")
	_expect(_stepping.get_stumble_count() == 0,
		"rhythmic 0.25 s presses stumbled")
	await _drop_main()

func _check_mash_gap_repeat() -> void:
	await _new_main()
	await _tap(0, 1)
	await _wait(4) # second press 0.083 s after the first press
	_main.press_foot(1)
	_expect(_input.get_mash_warning_count() == 1,
		"0.08 s-spaced press did not warn")
	_expect(_stepping.get_stumble_count() == 0,
		"first 0.08 s-spaced press stumbled")
	await _wait(1)
	_main.release_foot(1)
	await _wait(3)
	_main.press_foot(0) # another press inside mash_repeat_window
	_expect(_stepping.get_stumble_count() == 1,
		"repeated 0.08 s-spaced press did not stumble")
	await _wait(1)
	_main.release_foot(0)
	await _drop_main()

func _check_roll() -> void:
	await _new_main()
	_main.press_foot(0)
	await _wait(3)
	_main.press_foot(1)
	await _wait(5)
	_main.release_foot(0)
	await _wait(1)
	_main.release_foot(1)
	await _wait(45)
	_expect(_stepping.get_step_count() == 2,
		"roll did not produce two steps (step=%d)" \
		% _stepping.get_step_count())
	_expect(_stepping.get_stumble_count() == 0, "roll counted as a stumble")
	_expect(not _input.is_bracing(), "roll started a brace")
	_expect(_input.get_mash_warning_count() == 0, "roll mashed")
	await _drop_main()

func _check_anchor_roll() -> void:
	await _new_main()
	Features.items = true
	var upgrades := _main.get_node("Upgrades") as Upgrades
	upgrades.add_item(load("res://items/anchor_boots.tres") as ItemData)
	_main.press_foot(0)
	await _wait(3)
	_main.press_foot(1)
	await _wait(5)
	_main.release_foot(0)
	await _wait(1)
	_main.release_foot(1)
	await _wait(45)
	_expect(_stepping.get_step_count() == 2,
		"instant-brace roll did not produce two steps (step=%d)" \
		% _stepping.get_step_count())
	_expect(not _input.is_bracing(), "instant-brace roll latched a brace")
	await _drop_main()

func _check_brace() -> void:
	await _new_main()
	_main.press_foot(0)
	await _wait(2)
	_main.press_foot(1)
	await _wait(20)
	_expect(_input.is_bracing(), "holding both buttons did not brace")
	_expect(_stepping.get_step_count() == 0,
		"holding both buttons produced a step")
	_main.release_foot(0)
	_main.release_foot(1)
	await _wait(5)
	_expect(not _input.is_bracing(), "brace latch stayed after release")
	await _drop_main()

func _check_brace_timing() -> void:
	await _new_main()
	_main.press_foot(0)
	_main.press_foot(1)
	await _wait(8)
	_expect(_input.is_bracing(),
		"both buttons did not brace within 0.14 s")
	_expect(_stepping.get_step_count() == 0,
		"brace timing check produced a step")
	_main.release_foot(0)
	_main.release_foot(1)
	await _drop_main()

	await _new_main()
	# A longer roll window must delay activation until the window expires.
	_input.roll_window = 0.30
	_main.press_foot(0)
	_main.press_foot(1)
	await _wait(8)
	_expect(not _input.is_bracing(),
		"brace activated before max(roll_window, brace_windup)")
	await _wait(12)
	_expect(_input.is_bracing(),
		"brace did not activate after max(roll_window, brace_windup)")
	_main.release_foot(0)
	_main.release_foot(1)
	await _drop_main()

func _check_anchor_instant_brace() -> void:
	await _new_main()
	Features.items = true
	var upgrades := _main.get_node("Upgrades") as Upgrades
	upgrades.add_item(load("res://items/anchor_boots.tres") as ItemData)
	_main.press_foot(0)
	_main.press_foot(1)
	_expect(_input.is_bracing(),
		"Anchor Boots brace was not active on the same frame")
	_main.release_foot(0)
	_main.release_foot(1)
	await _drop_main()

func _check_stumble_and_rest() -> void:
	await _new_main()
	_expect(is_equal_approx(_stepping.get_effective_rest_free_foot_time(), 1.5),
		"rest-free-foot export is not 1.5 s")
	await _tap(0, 1)
	await _wait(36)
	await _tap(0, 1)
	await _wait(20)
	_expect(_stepping.get_step_count() == 1,
		"same foot after 0.6 s still stepped")
	_expect(_stepping.get_stumble_count() == 1,
		"same foot after 0.6 s did not stumble")
	await _wait(120)
	await _tap(0, 1)
	await _wait(30)
	_expect(_stepping.get_step_count() == 2,
		"same foot after 2 s did not step")
	_expect(_stepping.get_stumble_count() == 1,
		"same foot after a rest still stumbled")
	await _drop_main()

func _check_press_during_stumble() -> void:
	await _new_main()
	await _tap(0, 1)
	await _wait(36)
	await _tap(0, 1)
	await _wait(2)
	_expect(_stepping.get_state() == 2, "stumble did not start")
	var before := _stepping.get_step_count()
	_main.press_foot(1)
	await _wait(2)
	_main.release_foot(1)
	await _wait(30)
	_expect(_stepping.get_step_count() == before,
		"press during a stumble caused a step")
	await _drop_main()

func _check_input_assist_off() -> void:
	await _new_main(false)
	await _tap(0, 1)
	await _wait(1)
	await _tap(1, 1)
	await _wait(45)
	_expect(_stepping.get_step_count() == 1,
		"input_assist off interrupted a step")
	_expect(is_equal_approx(_input.get_effective_mash_gap(), 0.0),
		"input_assist off left mash_gap")
	_expect(is_equal_approx(_input.get_effective_mash_repeat_window(), 0.0),
		"input_assist off left mash_repeat_window")
	_expect(is_equal_approx(_input.get_effective_roll_window(), 0.0),
		"input_assist off left a roll window")
	_expect(is_equal_approx(_stepping.get_effective_rest_free_foot_time(), 0.0),
		"input_assist off left a rest-free window")
	_expect(_input.get_mash_warning_count() == 0,
		"input_assist off mashed a click")
	_expect(is_equal_approx(_input.mash_gap, 0.0) \
		and is_equal_approx(_input.mash_repeat_window, 0.0) \
		and is_equal_approx(_input.roll_window, 0.0),
		"input_assist off did not zero the input exports")
	await _drop_main()

func _tap(foot: int, frames: int) -> void:
	_main.press_foot(foot)
	await _wait(frames)
	_main.release_foot(foot)

func _wait(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame

func _expect(ok: bool, message: String) -> void:
	if ok:
		_lines.append("PASS %s" % message)
	else:
		_failed = true
		_lines.append("FAIL %s" % message)
		print("verify_input_buffer: FAIL - %s" % message)

func _finish() -> void:
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_input_buffer_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
	print("verify_input_buffer: %s (%d checks)" % [
		"FAIL" if _failed else "PASS", _lines.size()])
	print("verify_input_buffer: wrote " + path)
	get_tree().quit(1 if _failed else 0)
