extends Node
## Headless title/pause menu probe.

var _main: Node
var _start: Node
var _darkness: Node
var _stamina: Node
var _clock: Node
var _section: Node
var _spawner: Node
var _failed := false

func _ready() -> void:
	seed(616161)
	_main = load("res://main.tscn").instantiate()
	add_child(_main)
	_start = _main.get_node("StartScreen")
	_darkness = _main.get_node("DarknessLayer")
	_stamina = _main.get_node("Stamina")
	_clock = _main.get_node("RunClock")
	_section = _main.get_node("SectionOne")
	_spawner = _main.get_node("ObstacleSpawner")
	await _wait(8)

	_expect(bool(_start.get("visible")), "start screen not visible")
	_expect(str(_start.call("get_title_text"))
		== "Climbing Through Devil's Throat", "wrong title")
	_expect(str(_start.call("get_primary_text")).contains("Start"),
		"start hint missing")
	_expect(bool(_start.call("get_quit_visible"))
		== (not OS.has_feature("web")), "quit visibility")
	_expect(not bool(_darkness.is_processing()), "darkness running")
	_expect(not bool(_stamina.is_processing()), "stamina running")
	_expect(absf(float(_clock.call("get_elapsed_time"))) < 0.01,
		"clock running")
	var panel := _main.get_node("UI/DebugPanel") as Control
	var panel_before := panel.visible
	var menu_key := InputEventKey.new()
	menu_key.keycode = KEY_ENTER
	menu_key.physical_keycode = KEY_ENTER
	menu_key.pressed = true
	_main.call("_unhandled_input", menu_key)
	_expect(panel.visible != panel_before, "debug menu did not work on title")
	_main.call("_unhandled_input", menu_key)
	for obstacle in _section.call("get_fixed_obstacles"):
		_expect(obstacle.process_mode == Node.PROCESS_MODE_DISABLED,
			"obstacle running")

	# Holding a button through the delay must not unlock the menu.
	Input.action_press("step_left")
	await _wait(35)
	_expect(not bool(_start.call("is_ready_for_input")),
		"start unlocked while button held")
	Input.action_release("step_left")
	await _wait(5)
	_expect(bool(_start.call("is_ready_for_input")), "start never unlocked")

	_send("step_left")
	# The fade lasts 0.8 s. Try the opposite button during the second half,
	# after the ordinary delay would have re-enabled the menu.
	await _wait(40)
	_expect(not bool(_start.call("is_ready_for_input")),
		"start screen re-enabled during the start fade")
	_expect(bool(_start.call("is_selection_locked")),
		"start selection was not locked")
	_expect(not bool(_start.call("get_quit_visible")),
		"quit hint stayed enabled after selecting play")
	_send("step_right")
	await _wait(40)
	_expect(not bool(_start.get("visible")), "start screen did not close")
	_expect(_main.get_step_count() == 0, "run did not start at step 0")
	_expect(bool(_darkness.is_processing()), "darkness stayed frozen")
	_expect(bool(_stamina.is_processing()), "stamina stayed frozen")
	_expect(float(_clock.call("get_elapsed_time")) > 0.05,
		"clock did not start")

	_send("ui_cancel")
	await _wait(5)
	_expect(bool(_start.get("visible")), "pause screen not visible")
	_expect(str(_start.call("get_title_text")) == "PAUSED", "wrong pause title")
	_expect(str(_start.call("get_primary_text")).contains("Resume"),
		"resume hint missing")
	_expect(str(_start.call("get_secondary_text")).contains("Back to start"),
		"back hint missing")
	_expect(not bool(_darkness.is_processing()), "darkness ran in pause")

	await _wait(20)
	_send("step_left")
	await _wait(5)
	_expect(not bool(_start.get("visible")), "pause did not resume")
	_expect(bool(_darkness.is_processing()), "darkness not restored")

	var old_seed := int(_spawner.get("run_seed"))
	_send("ui_cancel")
	await _wait(20)
	_send("step_right")
	await _wait(10)
	_expect(bool(_start.get("visible")), "back did not show start screen")
	_expect(str(_start.call("get_title_text"))
		== "Climbing Through Devil's Throat", "wrong returned title")
	_expect(_main.get_step_count() == 0, "back did not reset to step 0")
	_expect(bool(_start.call("get_quit_visible")),
		"quit hint not restored on the returned title")
	_expect(not bool(_darkness.is_processing()), "world not frozen at start")
	_expect(absf(float(_clock.call("get_elapsed_time"))) < 0.05,
		"clock not reset")
	_expect(int(_spawner.get("run_seed")) != old_seed, "seed not refreshed")

	var page_up := InputEventKey.new()
	page_up.keycode = KEY_PAGEUP
	page_up.physical_keycode = KEY_PAGEUP
	page_up.pressed = true
	_main.call("_unhandled_input", page_up)
	_expect(_main.get_step_count() == Stairs.STEP_COUNT - 3,
		"debug PgUp did not work at title")

	print("verify_start_screen: %s" % ("PASS" if not _failed else "FAIL"))
	get_tree().quit(1 if _failed else 0)

func _send(action: String) -> void:
	var event := InputEventAction.new()
	event.action = action
	event.pressed = true
	_main.call("_unhandled_input", event)

func _expect(condition: bool, message: String) -> void:
	if condition:
		return
	_failed = true
	push_error("verify_start_screen: " + message)
	print("verify_start_screen: FAIL - " + message)

func _wait(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame
