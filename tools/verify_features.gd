extends Node
## Feature-switch probe.
##
## Builds a fresh run for each preset, records the split plan and obstacle plan,
## climbs 100 alternating steps, and verifies that switched-off systems stay
## off. The full obstacle plan is compared against the pre-switch main baseline.

const SEED := 20251206
const FULL_PLAN_COUNT := 179
const FULL_PLAN_HASH := \
	"c0d6275a4fe92aa3cfad3ba34eb86e94ae547676ae6466a6413ea9036993ff67"
const PRESETS := ["full", "legs_lab", "rhythm", "one_obstacle"]
const CLIMB_STEPS := 100
const STEP_WAIT_FRAMES := 30

var _lines: PackedStringArray = []
var _failed := false
var _full_splits: Array[int] = []

func _ready() -> void:
	seed(SEED)
	for preset in PRESETS:
		await _run_preset(preset)
	await _check_feature_ui()
	_finish()

func _run_preset(preset: String) -> void:
	Features.apply_preset(preset, "boulders")
	var main := load("res://main.tscn").instantiate() as MainGame
	add_child(main)
	main.call("start_for_probes")
	await _wait(6)
	var spawner := main.get_node("ObstacleSpawner") as ObstacleSpawner
	var segments := main.get_node("SegmentManager") as SegmentManager
	var darkness := main.get_node("DarknessLayer") as Darkness
	var stamina := main.get_node("Stamina") as Stamina
	var remains := main.get_node("RemainsManager") as RemainsManager
	var shrine := main.get_node("Shrine") as Shrine
	var upgrades := main.get_node("Upgrades") as Upgrades
	var meters := main.get_node("UI/MeterBars") as MeterBars
	var whisper := main.get_node("UI/WhisperText") as Label
	spawner.debug_prepare_run(SEED, spawner.first_step)
	await _wait(6)
	var entries: Array[Dictionary] = spawner.get_plan_entries().duplicate(true)
	var plan_types: Dictionary = {}
	for entry in entries:
		var key := str(entry.get("scene_path", "")).get_file().get_basename()
		plan_types[key] = int(plan_types.get(key, 0)) + 1
	var splits := segments.get_split_landing_steps()
	if preset == "full":
		_full_splits = splits.duplicate()
		_expect(entries.size() == FULL_PLAN_COUNT,
			"full obstacle plan count changed: %d" % entries.size())
		_expect(_plan_hash(entries) == FULL_PLAN_HASH,
			"full obstacle plan changed for seed %d" % SEED)
		_expect(segments.get_segment_turn_angles().any(
			func(a): return absf(float(a)) > 0.001),
			"full preset has no turns")
	else:
		_expect(splits == _full_splits,
			"%s split landings differ from full: %s vs %s" % [
				preset, str(splits), str(_full_splits)])
	_expect(splits.size() == 3,
		"%s did not generate three splits" % preset)

	# Clear live hazards for the movement pass. The plan and split checks above
	# use the real preset plan; rebuilding with obstacles off keeps the split
	# layout but lets a naive alternating-foot probe actually climb 100 steps.
	var obstacle_master := Features.obstacles
	if obstacle_master:
		Features.obstacles = false
		spawner.debug_prepare_run(SEED, spawner.first_step)
		await _wait(6)
		_expect(segments.get_split_landing_steps() == splits,
			"%s movement rebuild moved the splits" % preset)

	# Climb with live obstacles cleared; the real plan/splits were checked above.
	main.call("debug_teleport", 0, 0)
	await _wait(4)
	var climbed := await _climb(main)
	_expect(climbed >= CLIMB_STEPS,
		"%s only climbed %d steps" % [preset, climbed])
	_expect(not main.is_caught(), "%s was caught while climbing" % preset)

	# Switched-off checks.
	if not obstacle_master:
		_expect(entries.is_empty(), "%s spawned obstacles while off" % preset)
	else:
		if preset == "one_obstacle":
			for key in plan_types:
				_expect(key == "swinging_boulder",
					"%s spawned an unselected obstacle type %s" % [preset, key])
		for switch_name in Features.OBSTACLE_SWITCHES:
			if not Features.is_enabled(switch_name):
				var scene_key := _switch_scene_name(switch_name)
				_expect(not plan_types.has(scene_key),
					"%s spawned disabled type %s" % [preset, scene_key])
	if not Features.darkness:
		_expect(is_equal_approx(darkness.get_darkness_level(), 0.0),
			"%s had darkness while off" % preset)
		_expect(not main.is_caught(), "%s was caught while darkness was off" % preset)
	if not Features.stamina:
		_expect(is_equal_approx(stamina.get_stamina_value(),
			stamina.get_effective_max_stamina()),
			"%s spent stamina while stamina was off" % preset)
	if not Features.stumbles:
		var step_before := int(main.call("get_step_count"))
		var last_foot := int(main.call("get_last_foot"))
		main.call("request_step", last_foot if last_foot >= 0 else 0, false)
		await _wait(8)
		_expect(int(main.call("get_step_count")) == step_before,
			"%s moved on a repeated foot with stumbles off" % preset)
	if not Features.shrines:
		_expect(not bool(shrine.call("is_active")),
			"%s opened a shrine while shrines were off" % preset)
		_expect(int(shrine.call("checkpoint_step")) == 0,
			"%s created a shrine checkpoint while shrines were off" % preset)
	if not Features.items:
		_expect(upgrades.active_items.is_empty(),
			"%s held items while items were off" % preset)
	if not Features.remains_and_trinkets:
		_expect(remains.get_site_count() == 0,
			"%s created remains while off" % preset)
		_expect(not (main.get_node("TrinketManager") as TrinketManager).has_trinket(),
			"%s gained a trinket while remains were off" % preset)
	if not Features.whispers:
		_expect(not whisper.visible, "%s showed a whisper while off" % preset)
	if not Features.turns:
		for angle in segments.get_segment_turn_angles():
			_expect(absf(float(angle)) < 0.001,
				"%s turned the world while turns were off" % preset)
	if not Features.camera_effects:
		var camera_fx := main.get_node("CameraFx") as CameraFx
		var bob := main.get_node("Player/Head/CameraBob") as Node3D
		camera_fx.call("play_step_bob", 0, 0.2, 0.0, false)
		await _wait(3)
		_expect(bob.position.length() < 0.001
			and bob.rotation.length() < 0.001,
			"%s ran camera bob while camera effects were off" % preset)
	if not Features.hud_meters:
		_expect(not meters.visible, "%s kept HUD meters while off" % preset)

	_lines.append("INFO preset=%s climbed=%d entries=%d splits=%s" % [
		preset, climbed, entries.size(), str(splits)])
	Features.obstacles = obstacle_master
	remove_child(main)
	main.queue_free()
	await _wait(2)

func _climb(main: MainGame) -> int:
	var best := 0
	var foot := 0
	var attempts := 0
	var shrine := main.get_node("Shrine") as Shrine
	while best < CLIMB_STEPS and attempts < 220 and not main.is_caught():
		if shrine.is_active():
			if not shrine.is_locked():
				shrine.choose(0)
			await _wait(20)
			continue
		attempts += 1
		var before := int(main.call("get_step_count"))
		main.call("request_step", foot, false)
		var guard := 0
		while guard < 100 and (int(main.call("get_state")) != 0 \
				or int(main.call("get_step_count")) == before):
			guard += 1
			await _wait(1)
		best = maxi(best, int(main.call("get_step_count")))
		foot = 1 - foot
		await _wait(STEP_WAIT_FRAMES)
	return best

func _check_feature_ui() -> void:
	Features.apply_preset("full")
	var main := load("res://main.tscn").instantiate() as MainGame
	add_child(main)
	main.call("start_for_probes")
	await _wait(6)
	var debug := main.get_node("DebugTools") as DebugTools
	var panel := main.get_node("UI/DebugPanel") as Control
	var features := main.get_node("UI/FeaturesPanel") as Control
	var enter := InputEventKey.new()
	enter.keycode = KEY_ENTER
	enter.physical_keycode = KEY_ENTER
	enter.pressed = true
	debug.call("handle_event", enter)
	await _wait(2)
	_expect(panel.visible and features.visible,
		"debug Features section did not follow the panel toggle")
	var box := features.get_node_or_null("Box") as Node
	_expect(box != null and box.get_child_count() >= 7,
		"Features panel is missing its controls")
	if box:
		var preset_select := box.get_child(1) as OptionButton
		_expect(preset_select != null and preset_select.item_count == 4,
			"Features preset dropdown is missing presets")
		var checks := 0
		for child in box.get_children():
			if child is GridContainer:
				checks += (child as GridContainer).get_child_count()
		_expect(checks == Features.SWITCHES.size(),
			"Features panel has %d switch checkboxes instead of %d" % [
				checks, Features.SWITCHES.size()])
	debug.call("toggle_debug_menu")
	remove_child(main)
	main.queue_free()
	await _wait(1)

func _wait(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame

func _plan_hash(entries: Array[Dictionary]) -> String:
	var parts: Array[String] = []
	for entry in entries:
		parts.append("%s|%d|%d|%d,%d|%d" % [
			str(entry.get("scene_path", "")).get_file(),
			int(entry.get("step", 0)),
			int(entry.get("path_side", -1)),
			int(entry.get("reserved", Vector2i.ZERO).x),
			int(entry.get("reserved", Vector2i.ZERO).y),
			int(entry.get("split_side", -1)),
		])
	return ";".join(parts).sha256_text()

func _switch_scene_name(switch_name: String) -> String:
	match switch_name:
		"breaking_steps":
			return "breaking_step"
		"boulders":
			return "swinging_boulder"
		"falling_rocks":
			return "falling_rock"
		"sliding_rocks":
			return "small_sliding_rock"
		"wind":
			return "wind_gust"
		"collapsing_stairs":
			return "collapsing_stairs"
		"gaps":
			return "gap"
		"wet_steps":
			return "wet_step"
	return ""

func _expect(ok: bool, message: String) -> void:
	if ok:
		_lines.append("PASS %s" % message)
	else:
		_failed = true
		_lines.append("FAIL %s" % message)
		print("verify_features: FAIL - %s" % message)

func _finish() -> void:
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_features_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
	print("verify_features: %s (%d checks)" % [
		"FAIL" if _failed else "PASS", _lines.size()])
	print("verify_features: wrote " + path)
	get_tree().quit(1 if _failed else 0)
