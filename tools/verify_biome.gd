extends Node
## Headless 1000-step biome checks: stairs, shrines, save shrines, teleports,
## difficulty cap and latest-checkpoint restart.

var _main: Node
var _shrine: Node
var _spawner: Node
var _darkness: Node
var _stamina: Node
var _upgrades: Node
var _refs: Node
var _debug: Node

var _failed := false

func _ready() -> void:
	seed(848484)
	_main = load("res://main.tscn").instantiate()
	_main.get_node("ObstacleSpawner").set("enabled", false)
	add_child(_main)
	if _main.has_method("start_for_probes"):
		_main.call("start_for_probes")
	_main.get_node("UI/DebugPanel").visible = false
	_shrine = _main.get_node("Shrine")
	_spawner = _main.get_node("ObstacleSpawner")
	_darkness = _main.get_node("DarknessLayer")
	_stamina = _main.get_node("Stamina")
	_upgrades = _main.get_node("Upgrades")
	_refs = _main.get_node("GameRefs")
	_debug = _main.get_node("DebugTools")
	await _wait(10)

	_check_stairs()
	_check_shrines()
	await _check_save_shrines()
	_check_difficulty_cap()
	_check_teleports()

	print("verify_biome: %s" % ("PASS" if not _failed else "FAIL"))
	get_tree().quit(1 if _failed else 0)

func _check_stairs() -> void:
	var stairs := _main.get_node("Stairs")
	_expect(stairs.get_child_count() == 1000,
		"stairs count %d" % stairs.get_child_count())

func _check_shrines() -> void:
	var steps: Array = _shrine.call("get_shrine_steps")
	var expected := [50, 120, 190, 260, 330, 400, 470,
		540, 610, 680, 750, 820, 890, 960]
	_expect(str(steps) == str(expected), "shrine steps %s" % str(steps))
	var targets: Array = _shrine.get("save_shrine_target_steps")
	_expect(str(targets) == str([500]),
		"save targets %s" % str(targets))
	var save_steps: Array[int] = []
	for site in _shrine.get("_sites"):
		if bool(site["save"]):
			save_steps.append(int(site["step"]))
	_expect(str(save_steps) == str([470]),
		"save shrine steps %s" % str(save_steps))

func _check_save_shrines() -> void:
	# Before the single save shrine, a death always returns to the bottom.
	_main.debug_teleport(300, 0)
	_main.restart_after_caught()
	await _wait(10)
	_expect(_main.get_step_count() == 0,
		"pre-save restart landed at %d" % _main.get_step_count())

	# The former save shrines near 250/750 are now normal shrines.
	for step in [260, 750]:
		_main.debug_teleport(step, 0)
		_shrine.call("on_step_reached", step)
		await _wait(10)
		_expect(bool(_shrine.call("is_active")),
			"shrine did not open at %d" % step)
		await _wait(100)
		_expect(not bool(_shrine.call("is_locked")),
			"shrine stayed locked at %d" % step)
		_shrine.call("choose", 0)
		await _wait(260)
		_expect(not bool(_shrine.call("has_checkpoint")),
			"normal shrine %d created a checkpoint" % step)
		_expect(int(_shrine.call("checkpoint_step")) == 0,
			"normal shrine %d checkpoint step is %d" %
			[step, int(_shrine.call("checkpoint_step"))])

	# The one save shrine is the shrine nearest 500: step 470.
	_main.debug_teleport(470, 0)
	_shrine.call("on_step_reached", 470)
	await _wait(10)
	_expect(bool(_shrine.call("is_active")),
		"save shrine did not open at 470")
	await _wait(100)
	_expect(not bool(_shrine.call("is_locked")),
		"save shrine stayed locked at 470")
	_shrine.call("choose", 0)
	await _wait(260)
	_expect(int(_shrine.call("checkpoint_step")) == 470,
		"checkpoint after 470 is %d" %
		int(_shrine.call("checkpoint_step")))
	_main.restart_after_caught()
	await _wait(10)
	_expect(_main.get_step_count() == 470,
		"restart after save 470 landed at %d" % _main.get_step_count())
	_main.restart_after_caught()
	await _wait(10)
	_expect(_main.get_step_count() == 470,
		"latest restart landed at %d" % _main.get_step_count())

func _check_difficulty_cap() -> void:
	_expect(int(_spawner.get("difficulty_cap_step")) == 500,
		"density cap is not 500")
	_expect(int(_spawner.get("darkness_late_ramp_step")) == 500,
		"late darkness ramp does not start at 500")
	_expect(absf(float(_spawner.get("darkness_late_speed_per_section")) - 0.04)
		< 0.0001, "late darkness rate is not 0.04")
	_spawner.call("on_step_reached", 500)
	var speed_500 := float(_darkness.call("get_effective_rise_speed"))
	_spawner.call("on_step_reached", 1000)
	var speed_1000 := float(_darkness.call("get_effective_rise_speed"))
	var base := float(_darkness.get("rise_speed"))
	_expect(absf(speed_500 / base - 1.64) < 0.001,
		"step-500 darkness multiplier %.3f" % (speed_500 / base))
	_expect(absf(speed_1000 / base - 1.92) < 0.01,
		"step-1000 darkness multiplier %.3f" % (speed_1000 / base))
	_expect(speed_1000 > speed_500, "late darkness did not increase")

func _check_teleports() -> void:
	var shrine_steps: Array = _shrine.call("get_shrine_steps")
	var keys := [KEY_1, KEY_2, KEY_3, KEY_4, KEY_5,
		KEY_6, KEY_7, KEY_8, KEY_9]
	for slot in range(1, shrine_steps.size() + 1):
		var shift := slot > 9
		var digit := slot if not shift else slot - 9
		var key := int(keys[digit - 1])
		var event := InputEventKey.new()
		event.keycode = key
		event.physical_keycode = key
		event.pressed = true
		event.shift_pressed = shift
		var handled := bool(_debug.call("_handle_teleport", event))
		var expected := int(shrine_steps[slot - 1]) - 3
		_expect(handled and _main.get_step_count() == expected,
			"teleport shrine %d (shift=%s) -> %d, expected %d" %
			[slot, str(shift), _main.get_step_count(), expected])

	var items_before: int = _upgrades.get("active_items").size()
	_stamina.set("_stamina", 10.0)
	_darkness.set("_darkness", 0.5)
	var page_up := InputEventKey.new()
	page_up.keycode = KEY_PAGEUP
	page_up.physical_keycode = KEY_PAGEUP
	page_up.pressed = true
	var handled := bool(_debug.call("_handle_teleport", page_up))
	_expect(handled and _main.get_step_count() == 997,
		"PgUp -> %d (handled=%s)" % [_main.get_step_count(), str(handled)])
	_expect(_upgrades.get("active_items").size() == items_before,
		"PgUp lost items")
	_expect(absf(float(_stamina.call("get_stamina_value"))
		- float(_stamina.call("get_effective_max_stamina"))) < 0.01,
		"PgUp did not reset stamina")
	_expect(absf(float(_darkness.call("get_darkness_level"))) < 0.001,
		"PgUp did not reset darkness")
	var teleport_text := _refs.get("teleport_text") as Label
	_expect(teleport_text != null and teleport_text.visible
		and teleport_text.text.contains("997"), "PgUp message missing")
	var panel := _main.get_node("UI/DebugPanel") as Control
	panel.visible = true
	_debug.call("refresh")
	var debug_label := _main.get_node("UI/DebugPanel/DebugLabel") as Label
	_expect(debug_label.text.contains("PgUp"), "PgUp missing from debug panel")
	panel.visible = false

func _expect(condition: bool, message: String) -> void:
	if condition:
		return
	_failed = true
	push_error("verify_biome: " + message)

func _wait(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame
