extends Node
## Renders a normal step to PNG frames for visual comparison (not part of game).

const PRESS_FRAME := 10
const RELEASE_FRAME := 14
const LAST_FRAME := 45

var _main: Node
var _dir := ""
var _frame := 0

func _ready() -> void:
	_dir = OS.get_environment("CAPTURE_DIR")
	if _dir.is_empty():
		_dir = "user://capture"
	DirAccess.make_dir_recursive_absolute(_dir)
	_main = load("res://main.tscn").instantiate()
	_main.get_node("ObstacleSpawner").set("enabled", false)
	add_child(_main)
	if _main.has_method("start_for_probes"):
		_main.call("start_for_probes")
	_main.get_node("UI/DebugPanel").visible = false
	DisplayServer.window_set_size(Vector2i(960, 540))
	await get_tree().process_frame
	# Look down so the boots are on screen, matching how the bug is inspected.
	_main.get_node("Player/Head").rotation.x = deg_to_rad(-55.0)
	while _frame <= LAST_FRAME:
		_frame += 1
		if _frame == PRESS_FRAME:
			_send_mouse(true)
		if _frame == RELEASE_FRAME:
			_send_mouse(false)
		await get_tree().process_frame
		if _frame >= PRESS_FRAME - 2:
			await RenderingServer.frame_post_draw
			var image := get_viewport().get_texture().get_image()
			image.save_png("%s/f%03d.png" % [_dir, _frame])
	print("capture_step: wrote frames to ", _dir)
	get_tree().quit()

func _send_mouse(pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.pressed = pressed
	event.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
	event.position = Vector2(480, 270)
	event.global_position = event.position
	_main._unhandled_input(event)
