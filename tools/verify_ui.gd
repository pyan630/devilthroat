extends Node
## HUD visibility probe: trinket UI/item boxes appear only after their first
## pickup, debug panel starts hidden, and the caught screen dims the HUD while
## keeping the centre prompt visible.

const SEED := 20251206

var _main: MainGame
var _upgrades: Upgrades
var _trinkets: TrinketManager
var _trinket_ui: TrinketUI
var _effect: Label
var _debug: DebugTools
var _debug_panel: Control
var _controls: Control
var _meters: Control
var _stamina_bar: ProgressBar
var _darkness_label: Label
var _dim: ColorRect
var _caught_ui: Control
var _caught_label: Label
var _caught_hint: Label
var _darkness: Darkness

var _lines: PackedStringArray = []
var _failed := false

func _ready() -> void:
	seed(SEED)
	_main = load("res://main.tscn").instantiate() as MainGame
	add_child(_main)
	_main.call("start_for_probes")
	await _wait(6)
	_upgrades = _main.get_node("Upgrades") as Upgrades
	_trinkets = _main.get_node("TrinketManager") as TrinketManager
	_trinket_ui = _main.get_node("UI/TrinketUI") as TrinketUI
	_effect = _main.get_node("UI/TrinketEffect") as Label
	_debug = _main.get_node("DebugTools") as DebugTools
	_debug_panel = _main.get_node("UI/DebugPanel") as Control
	_controls = _main.get_node("UI/ControlsLabel") as Control
	_meters = _main.get_node("UI/MeterBars") as Control
	_stamina_bar = _main.get_node("UI/StaminaBar") as ProgressBar
	_darkness_label = _main.get_node("UI/DarknessLabel") as Label
	_dim = _main.get_node("UI/CaughtDim") as ColorRect
	_caught_ui = _main.get_node("CaughtLayer/CaughtUI") as Control
	_caught_label = _main.get_node("CaughtLayer/CaughtUI/CaughtLabel") as Label
	_caught_hint = _main.get_node("CaughtLayer/CaughtUI/CaughtHint") as Label
	_darkness = _main.get_node("DarknessLayer") as Darkness
	await _check_initial_hidden()
	await _check_debug_panel()
	await _check_item_first()
	await _check_trinket_first()
	await _check_restore()
	await _check_caught()
	_finish()

func _check_initial_hidden() -> void:
	_expect(not _debug_panel.visible,
		"debug panel is visible at startup")
	_expect(not _trinket_ui.visible,
		"trinket UI is visible before any pickup")
	_expect(not _trinket_ui.is_trinket_visible(),
		"trinket diamond is visible before a trinket")
	_expect(not _trinket_ui.is_item_slots_visible(),
		"item boxes are visible before an item")
	_expect(not _effect.visible, "trinket effect text is visible at startup")
	_expect(is_equal_approx(_trinket_ui.modulate.a, 0.0),
		"hidden trinket UI is not fully transparent")

func _check_debug_panel() -> void:
	var enter := InputEventKey.new()
	enter.keycode = KEY_ENTER
	enter.physical_keycode = KEY_ENTER
	enter.pressed = true
	_expect(bool(_debug.call("handle_event", enter)),
		"Enter was not consumed by debug tools")
	_expect(_debug_panel.visible, "Enter did not show the debug panel")
	_expect(_controls.visible and _meters.visible,
		"debug panel toggle changed the bars/control hints")
	var label := _debug_panel.get_node("DebugLabel") as Label
	_expect(not label.text.contains("Enter"),
		"debug panel mentions Enter")
	_expect(bool(_debug.call("handle_event", enter)),
		"second Enter was not consumed")
	_expect(not _debug_panel.visible, "Enter did not hide the debug panel")

func _check_item_first() -> void:
	_expect(_upgrades.add_item(_upgrades.item_pool[0]),
		"could not add the first shrine item")
	await _wait(2)
	_expect(_trinket_ui.visible, "item boxes did not appear after an item")
	_expect(_trinket_ui.is_item_slots_visible(),
		"item boxes are not marked visible")
	_expect(not _trinket_ui.is_trinket_visible(),
		"trinket diamond appeared with an item but no trinket")
	_expect(not _effect.visible,
		"trinket effect text appeared with an item but no trinket")
	var first_alpha := _trinket_ui.modulate.a
	_expect(first_alpha > 0.0 and first_alpha <= 1.0,
		"item boxes did not fade in")
	await _wait(20)
	_expect(is_equal_approx(_trinket_ui.modulate.a, 1.0),
		"item box fade did not finish")
	_upgrades.reset_upgrades()
	await _wait(3)
	_expect(not _trinket_ui.visible,
		"item boxes stayed after the item reset")
	_expect(not _trinket_ui.is_item_slots_visible(),
		"item boxes still report visible after reset")
	_expect(is_equal_approx(_trinket_ui.modulate.a, 0.0),
		"item boxes did not hide fully")

func _check_trinket_first() -> void:
	_expect(_trinkets.debug_equip("old_compass"),
		"could not equip the first trinket")
	await _wait(2)
	_expect(_trinket_ui.visible, "trinket diamond did not appear")
	_expect(_trinket_ui.is_trinket_visible(),
		"trinket diamond is not marked visible")
	_expect(not _trinket_ui.is_item_slots_visible(),
		"item boxes appeared with a trinket but no item")
	_expect(_effect.visible, "trinket effect text did not appear")
	_expect(not _effect.text.is_empty() and _effect.text != "No trinket",
		"trinket effect text is missing")
	_expect(_trinket_ui.modulate.a > 0.0 and _trinket_ui.modulate.a <= 1.0,
		"trinket UI did not fade in")
	await _wait(20)
	_expect(is_equal_approx(_trinket_ui.modulate.a, 1.0),
		"trinket fade did not finish")
	_trinkets.reset_run()
	await _wait(3)
	_expect(not _trinket_ui.visible,
		"trinket UI stayed after the trinket reset")
	_expect(not _trinket_ui.is_trinket_visible(),
		"trinket diamond still reports visible after reset")
	_expect(not _effect.visible,
		"trinket effect text stayed after the trinket reset")

func _check_restore() -> void:
	_expect(_upgrades.add_item(_upgrades.item_pool[0]), "restore setup item failed")
	_expect(_trinkets.debug_equip("old_compass"), "restore setup trinket failed")
	await _wait(20)
	var save := _upgrades.make_save_state()
	_upgrades.reset_upgrades()
	_trinkets.reset_run()
	await _wait(3)
	_expect(not _trinket_ui.visible, "UI did not hide before restore")
	_upgrades.restore_save_state(save)
	_trinkets.debug_equip("old_compass")
	await _wait(20)
	_expect(_trinket_ui.visible and _trinket_ui.is_item_slots_visible(),
		"checkpoint restore did not restore the item boxes")
	_expect(_trinket_ui.is_trinket_visible() and _effect.visible,
		"checkpoint restore did not restore the trinket UI")

func _check_caught() -> void:
	# Keep both groups visible and open the debug panel, then catch the player.
	_expect(_debug_panel.visible == false, "debug panel not hidden pre-caught")
	var enter := InputEventKey.new()
	enter.keycode = KEY_ENTER
	enter.physical_keycode = KEY_ENTER
	enter.pressed = true
	_debug.call("handle_event", enter)
	_expect(_debug_panel.visible, "could not open debug panel for caught test")
	_darkness.call("_set_caught")
	await _wait(40)
	_expect(_dim.visible, "caught HUD dim is not visible")
	_expect(_dim.get_dim_alpha() >= 0.88,
		"caught HUD dim did not reach ~90%% (alpha %.3f)" % _dim.get_dim_alpha())
	_expect(_caught_ui.visible, "caught centre UI is not visible")
	_expect(_caught_label.text == "CAUGHT", "CAUGHT text is missing")
	_expect(_caught_hint.text == "Press any step button to restart",
		"restart prompt is missing")
	var caught_layer := _main.get_node("CaughtLayer") as CanvasLayer
	_expect(caught_layer.layer > 2,
		"caught centre is not above the HUD layer")
	_expect(_dim.z_index >= 10, "caught dim is not above the HUD")
	# HUD elements remain alive behind the dim, not hidden.
	_expect(_controls.visible and _meters.visible and _trinket_ui.visible
		and _debug_panel.visible,
		"HUD elements were hidden instead of dimmed")
	_main.restart_after_caught()
	await _wait(45)
	_expect(not _dim.visible or _dim.get_dim_alpha() < 0.01,
		"caught HUD dim did not fade back after restart")
	_expect(not _caught_ui.visible, "caught centre UI stayed after restart")
	_expect(_controls.visible and _meters.visible,
		"bars/control hints did not return after restart")
	# Bottom restart clears the run's items/trinket, so the groups hide again.
	_expect(not _trinket_ui.visible,
		"bottom restart left the trinket/item UI visible")
	_expect(not _trinket_ui.is_item_slots_visible()
		and not _trinket_ui.is_trinket_visible(),
		"bottom restart did not reset the HUD visibility groups")

func _wait(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame

func _expect(ok: bool, message: String) -> void:
	if ok:
		_lines.append("PASS %s" % message)
	else:
		_failed = true
		_lines.append("FAIL %s" % message)
		print("verify_ui: FAIL - %s" % message)

func _finish() -> void:
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_ui_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
	print("verify_ui: %s (%d checks)" % [
		"FAIL" if _failed else "PASS", _lines.size()])
	print("verify_ui: wrote " + path)
	get_tree().quit(1 if _failed else 0)
