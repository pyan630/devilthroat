extends Node
## Debug-menu regression: pause, frozen gameplay, usable controls, FOV.

var _main: MainGame
var _lines: PackedStringArray = []
var _failed := false

func _ready() -> void:
	Features.apply_preset("full")
	_main = load("res://main.tscn").instantiate() as MainGame
	add_child(_main)
	_main.call("start_for_probes")
	await _wait(8)
	var debug := _main.get_node("DebugTools") as DebugTools
	var panel := _main.get_node("UI/DebugPanel") as Control
	var features := _main.get_node("UI/FeaturesPanel") as Control
	var darkness := _main.get_node("DarknessLayer") as Darkness
	var stamina := _main.get_node("Stamina") as Stamina
	var stepping := _main.get_node("Stepping") as Stepping
	var camera := _main.get_node("Player/Head/CameraBob/Camera") as Camera3D
	var camera_fx := _main.get_node("CameraFx") as CameraFx
	_expect(not get_tree().paused, "tree starts paused")
	await _tap_key(KEY_TAB)
	_expect(get_tree().paused, "debug_menu did not pause the tree")
	_expect(panel.visible and features.visible,
		"debug menu / Features section is not visible")
	var d0 := darkness.get_darkness_level()
	var s0 := stamina.get_stamina_value()
	var steps0 := stepping.get_step_count()
	await _wait(60)
	_expect(is_equal_approx(darkness.get_darkness_level(), d0),
		"darkness changed while paused")
	_expect(is_equal_approx(stamina.get_stamina_value(), s0),
		"stamina changed while paused")
	# Step buttons must not climb while the menu is open.
	_send_mouse_button(MOUSE_BUTTON_LEFT, true)
	_send_mouse_button(MOUSE_BUTTON_LEFT, false)
	await _wait(3)
	_expect(stepping.get_step_count() == steps0,
		"step button changed the step count while paused")
	var checks: Dictionary = debug.get("_feature_checks")
	var darkness_check := checks.get("darkness") as CheckBox
	_expect(darkness_check != null, "Features darkness checkbox missing")
	if darkness_check:
		darkness_check.button_pressed = false
		await _wait(2)
		_expect(not Features.is_enabled("darkness"),
			"paused Features checkbox did not change its switch")
	var slider := features.find_child("FovSlider", true, false) as HSlider
	_expect(slider != null, "FOV slider missing")
	if slider:
		slider.value = 100.0
		await _wait(2)
		_expect(absf(camera.fov - 100.0) < 0.01,
			"FOV slider did not change the camera fov")
	await _tap_key(KEY_TAB)
	_expect(not get_tree().paused, "debug_menu did not unpause the tree")
	_expect(not panel.visible and not features.visible,
		"debug menu did not hide on the second press")
	if slider:
		slider.value = 100.0
		await _wait(2)
	camera_fx.play_big_step_bob(0, 0.5)
	await _wait(70)
	_expect(absf(camera.fov - 100.0) < 0.01,
		"FOV kick did not return to the camera's own value")
	_lines.append("INFO fov=%.1f" % camera.fov)
	_finish()

func _tap_key(code: Key) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.physical_keycode = code
	event.pressed = true
	Input.parse_input_event(event)
	await _wait(2)
	var release := event.duplicate() as InputEventKey
	release.pressed = false
	Input.parse_input_event(release)
	await _wait(2)

func _send_mouse_button(button: MouseButton, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = button
	event.pressed = pressed
	Input.parse_input_event(event)

func _wait(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame

func _expect(ok: bool, message: String) -> void:
	if ok:
		return
	_failed = true
	_lines.append("FAIL " + message)

func _finish() -> void:
	get_tree().paused = false
	if _failed:
		_lines.append("verify_debug_menu: FAIL")
	else:
		_lines.append("verify_debug_menu: PASS")
	var out := OS.get_environment("VERIFY_OUT")
	if not out.is_empty():
		var file := FileAccess.open(out, FileAccess.WRITE)
		if file:
			file.store_string("\n".join(_lines))
	print("\n".join(_lines))
	get_tree().quit(1 if _failed else 0)
