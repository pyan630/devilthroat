extends Node
## Focused shrine activation regression: every shrine, normal step, big step
## past it, and teleport next to it.

const SEED := 9131947461605326967

var _main: Node
var _shrine: Shrine
var _segments: SegmentManager
var _spawner: ObstacleSpawner
var _events: GameEvents
var _stepping: Stepping

var _lines: PackedStringArray = []
var _failed := false
var _straight_checked := false
var _turned_checked := false

func _ready() -> void:
	_main = load("res://main.tscn").instantiate()
	add_child(_main)
	_main.call("start_for_probes")
	await _wait(6)
	_shrine = _main.get_node("Shrine") as Shrine
	_segments = _main.get_node("SegmentManager") as SegmentManager
	_spawner = _main.get_node("ObstacleSpawner") as ObstacleSpawner
	_events = _main.get_node("GameEvents") as GameEvents
	_stepping = _main.get_node("Stepping") as Stepping
	# Deterministic layout: the run has both straight and turned shrine
	# segments even when the biome/segment random seed changes.
	_spawner.debug_prepare_run(SEED, _spawner.first_step)
	await _wait(4)
	_segments.stream_all_content_for_debug = true
	_segments.call("_update_loaded", true)
	await _wait(2)
	for site in _shrine.get_sites():
		var step := int(site["step"])
		await _check_scenario(site, "normal", step, step, false)
		await _check_scenario(site, "big", step + 1, step + 1, false)
		await _check_scenario(site, "teleport", step + 4, step + 4, true)
	_expect(_straight_checked, "no shrine was tested in a straight segment")
	_expect(_turned_checked, "no shrine was tested in a turned segment")
	_finish()

func _check_scenario(site: Dictionary, name: String, start_step: int,
		event_step: int, teleport: bool) -> void:
	_shrine.reset_shrine()
	var segment_id := _segments.get_step_segment_id(event_step)
	var segment := _segments.get_segment_by_id(segment_id)
	var turned := absf(_segments.get_segment_angle_degrees(
		int(segment.get("index", 0)))) > 0.01
	if turned:
		_turned_checked = true
	else:
		_straight_checked = true
	_stepping.prepare_restart_position(start_step)
	await _wait(1)
	if teleport:
		_main.call("debug_teleport", event_step, 0)
	else:
		_events.step_taken.emit(event_step)
	await _wait(2)
	var index := int(site["index"])
	_expect(_shrine.is_active(),
		"shrine %d did not open (%s, turned=%s)" % [int(site["step"]),
			name, str(turned)])
	_expect(bool(_shrine.get_sites()[index]["used"]),
		"shrine %d was not marked used (%s)" % [int(site["step"]), name])
	if _shrine.is_active():
		_shrine.reset_shrine()
		_events.shrine_finished.emit()
		await _wait(1)

func _expect(ok: bool, message: String) -> void:
	if ok:
		_lines.append("PASS %s" % message)
	else:
		_failed = true
		_lines.append("FAIL %s" % message)
		print("verify_shrines: FAIL - %s" % message)

func _wait(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame

func _finish() -> void:
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_shrines_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
	print("verify_shrines: %s (%d checks)" % [
		"FAIL" if _failed else "PASS", _lines.size()])
	print("verify_shrines: wrote " + path)
	get_tree().quit(1 if _failed else 0)
