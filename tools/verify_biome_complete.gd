extends Node
## Headless biome-complete screen probe.

var _main: Node
var _biome: Node
var _spawner: Node
var _darkness: Node
var _stamina: Node
var _section: Node
var _failed := false

func _ready() -> void:
	seed(737373)
	_main = load("res://main.tscn").instantiate()
	_main.get_node("ObstacleSpawner").set("enabled", false)
	add_child(_main)
	if _main.has_method("start_for_probes"):
		_main.call("start_for_probes")
	_biome = _main.get_node("BiomeComplete")
	_spawner = _main.get_node("ObstacleSpawner")
	_darkness = _main.get_node("DarknessLayer")
	_stamina = _main.get_node("Stamina")
	_section = _main.get_node("SectionOne")
	await _wait(5)

	var old_seed := int(_spawner.get("run_seed"))
	_main.debug_teleport(Stairs.STEP_COUNT - 1, 0)
	await _wait(5)
	_main.press_foot(0)
	await _wait(4)
	_main.release_foot(0)
	for i in 120:
		await get_tree().process_frame
		if bool(_main.call("is_biome_complete")):
			break
	_expect(bool(_main.call("is_biome_complete")), "biome did not complete")
	_expect(bool(_biome.get("visible")), "screen not visible")
	_expect(str(_biome.call("get_title_text"))
		== "You climbed out of the first biome!", "wrong title")
	var summary := str(_biome.call("get_summary_text"))
	_expect(summary.contains("Time:") and summary.contains("Stumbles:")
		and summary.contains("Hits taken:")
		and summary.contains("Items collected:"), "summary missing fields")
	_expect(str(_biome.call("get_play_hint_text"))
		.contains("Play again"), "play hint missing")
	_expect(bool(_biome.call("get_quit_visible"))
		== (not OS.has_feature("web")), "quit visibility")
	_expect(not bool(_darkness.is_processing()), "darkness still processing")
	_expect(not bool(_stamina.is_processing()), "stamina still processing")
	for obstacle in _section.call("get_fixed_obstacles"):
		_expect(obstacle.process_mode == Node.PROCESS_MODE_DISABLED,
			"fixed obstacle not frozen")
	for obstacle in _spawner.call("get_spawned"):
		_expect(obstacle.process_mode == Node.PROCESS_MODE_DISABLED,
			"spawned obstacle not frozen")
	await _wait(10)
	_expect(not bool(_biome.call("is_ready_for_input")),
		"input ready too early")
	_send("step_left")
	await _wait(2)
	_expect(bool(_main.call("is_biome_complete")),
		"input reacted before the delay")
	await _wait(70)
	_expect(bool(_biome.call("is_ready_for_input")), "input never unlocked")
	_send("step_left")
	await _wait(5)
	_expect(not bool(_main.call("is_biome_complete")), "screen did not close")
	_expect(_main.get_step_count() == 0, "play again did not start at step 0")
	_expect(not bool(_biome.get("visible")), "screen still visible")
	_expect(int(_spawner.get("run_seed")) != old_seed, "seed did not change")
	_expect(bool(_darkness.is_processing()), "darkness stayed frozen")
	_expect(bool(_stamina.is_processing()), "stamina stayed frozen")
	_expect(float(_main.call("get_elapsed_time")) < 1.0, "clock did not reset")
	var stepping := _main.get_node("Stepping")
	_expect(int(stepping.call("get_stumble_count")) == 0
		and int(stepping.call("get_hit_count")) == 0,
		"run stats did not reset")
	for obstacle in _section.call("get_fixed_obstacles"):
		_expect(obstacle.process_mode == Node.PROCESS_MODE_INHERIT,
			"fixed obstacle stayed frozen")

	print("verify_biome_complete: %s" % ("PASS" if not _failed else "FAIL"))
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
	push_error("verify_biome_complete: " + message)
	print("verify_biome_complete: FAIL - " + message)

func _wait(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame
