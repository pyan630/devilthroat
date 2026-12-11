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
	await _check_buffer_two_steps()
	await _check_buffer_two_clicks()
	await _check_too_fast_warning()
	await _check_too_fast_stumble()
	await _check_too_fast_repeat_reset()
	await _check_too_fast_free_foot()
	await _check_roll()
	await _check_anchor_roll()
	await _check_brace()
	await _check_brace_timing()
	await _check_anchor_instant_brace()
	await _check_three_step_chain()
	await _check_stumble_and_rest()
	await _check_press_during_stumble()
	await _check_held_big_step()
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

func _check_buffer_two_steps() -> void:
	await _new_main()
	await _tap(0, 1)
	await _wait(6)
	await _tap(1, 1)
	# The debug panel should report the most recent buffered press.
	_panel.visible = true
	_debug.call("refresh")
	await _wait(2)
	var label := _panel.get_node("DebugLabel") as Label
	_expect(_input.is_buffered(), "R tap was not buffered during L's step")
	_expect(label.text.contains("Buffered: R"),
		"debug panel did not show the buffered press")
	_expect(label.text.contains("Buffer:"), "debug panel lacks buffer values")
	_panel.visible = false
	await _wait(45)
	_expect(_stepping.get_step_count() == 2,
		"buffer did not produce a second step (step=%d)" \
		% _stepping.get_step_count())
	_expect(_stepping.get_stumble_count() == 0,
		"buffered second step counted as a stumble")
	await _drop_main()

func _check_buffer_two_clicks() -> void:
	await _new_main()
	await _tap(0, 1)
	await _tap(1, 1)
	await _tap(0, 1)
	_expect(_input.get_buffered_feet() == [1, 0],
		"two early clicks were not buffered in order")
	await _wait(60)
	_expect(_stepping.get_step_count() == 3,
		"buffer of two produced %d steps instead of 3" \
		% _stepping.get_step_count())
	_expect(_stepping.get_stumble_count() == 0,
		"buffer of two caused a stumble")
	_expect(_input.get_too_fast_warning_count() == 0,
		"buffer of two warned without a third click")
	await _drop_main()

func _check_too_fast_warning() -> void:
	await _new_main()
	await _tap(0, 1)
	await _tap(1, 1)
	await _tap(0, 1)
	await _tap(1, 1) # third early click: too fast
	_expect(_input.get_buffered_feet() == [1, 0],
		"too-fast click changed the buffered pair")
	_expect(_input.get_too_fast_warning_count() == 1,
		"too-fast click did not increment the warning counter")
	_expect(_stepping.get_last_foot() == -1,
		"too-fast warning did not free the next foot")
	_panel.visible = true
	_debug.call("refresh")
	await _wait(2)
	var label := _panel.get_node("DebugLabel") as Label
	_expect(label.text.contains("Buffered: R, L"),
		"debug panel did not show buffer contents R, L")
	_expect(label.text.contains("Too fast: 1"),
		"debug panel did not count the too-fast warning")
	_panel.visible = false
	await _wait(60)
	_expect(_stepping.get_step_count() == 3,
		"too-fast warning disrupted the buffered steps")
	_expect(_stepping.get_stumble_count() == 0,
		"a single too-fast warning caused a stumble")
	await _drop_main()

func _check_too_fast_stumble() -> void:
	await _new_main()
	await _tap(0, 1)
	await _tap(1, 1)
	await _tap(0, 1)
	await _tap(1, 1) # warning
	await _tap(0, 1) # second too-fast inside 1.0 s
	await _wait(60)
	_expect(_stepping.get_stumble_count() == 1,
		"second too-fast click was not a real stumble")
	_expect(_input.get_too_fast_warning_count() == 2,
		"second too-fast click was not counted")
	_expect(not _input.is_buffered(),
		"second too-fast click did not clear the buffer")
	await _drop_main()

func _check_too_fast_repeat_reset() -> void:
	await _new_main()
	await _tap(0, 1)
	await _tap(1, 1)
	await _tap(0, 1)
	await _tap(1, 1) # warning one
	await _wait(90) # more than too_fast_repeat_window
	await _tap(1, 1) # start a fresh step
	await _tap(0, 1)
	await _tap(1, 1)
	await _tap(0, 1) # warning two, outside the repeat window
	_expect(_input.get_too_fast_warning_count() == 2,
		"second warning outside the repeat window was not counted")
	_expect(_stepping.get_stumble_count() == 0,
		"warnings 1.5 s apart became a stumble")
	await _drop_main()

func _check_too_fast_free_foot() -> void:
	await _new_main()
	await _tap(0, 1)
	await _tap(0, 1) # buffered, same as the current step foot
	await _tap(1, 1) # second buffered click
	await _tap(0, 1) # too fast, frees the next foot
	await _wait(60)
	_expect(_stepping.get_step_count() == 3,
		"same-foot buffered step was not allowed after a warning")
	_expect(_stepping.get_stumble_count() == 0,
		"next step after a warning still stumbled")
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

func _check_three_step_chain() -> void:
	await _new_main()
	await _tap(0, 1)
	await _wait(6)
	await _tap(1, 1)
	await _wait(20)
	await _tap(0, 1)
	await _wait(45)
	_expect(_stepping.get_step_count() == 3,
		"three-click chain produced %d steps" \
		% _stepping.get_step_count())
	_expect(_stepping.get_stumble_count() == 0,
		"three-click chain caused a stumble")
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
	_expect(not _input.is_buffered(),
		"press during a stumble left a buffer")
	await _drop_main()

func _check_held_big_step() -> void:
	await _new_main()
	await _tap(0, 1)
	await _wait(3)
	_main.press_foot(1)
	await _wait(20)
	await _wait(30)
	_main.release_foot(1)
	await _wait(30)
	_expect(_stepping.get_step_count() == 3,
		"held second foot did not become a big step (step=%d)" \
		% _stepping.get_step_count())
	_expect(_stepping.get_stumble_count() == 0,
		"held second foot stumbled")
	await _drop_main()

func _check_input_assist_off() -> void:
	await _new_main(false)
	await _tap(0, 1)
	await _wait(6)
	await _tap(1, 1)
	await _wait(45)
	_expect(_stepping.get_step_count() == 1,
		"input_assist off still buffered a second step")
	_expect(is_equal_approx(_input.get_effective_input_buffer_time(), 0.0),
		"input_assist off left a buffer time")
	_expect(is_equal_approx(_input.get_effective_roll_window(), 0.0),
		"input_assist off left a roll window")
	_expect(is_equal_approx(_stepping.get_effective_rest_free_foot_time(), 0.0),
		"input_assist off left a rest-free window")
	_expect(is_equal_approx(_input.input_buffer_time, 0.0) \
		and is_equal_approx(_input.roll_window, 0.0) \
		and is_equal_approx(_stepping.rest_free_foot_time, 0.0),
		"input_assist off did not zero the three exports")
	_expect(_input.input_buffer_size == 0,
		"input_assist off left the buffer size enabled")
	_expect(is_equal_approx(_input.too_fast_repeat_window, 0.0),
		"input_assist off left the too-fast window enabled")
	await _drop_main()
	await _new_main(false)
	await _tap(0, 1)
	await _wait(3)
	_main.press_foot(1)
	await _wait(30)
	_main.release_foot(1)
	await _wait(10)
	_expect(_stepping.get_step_count() == 1,
		"input_assist off still carried a held step press across a step")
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
