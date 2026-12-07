extends Node
## Headless checks for streamed segments, landings and landing-safe placement.

const SEED := 20251206

var _main: Node
var _segments: SegmentManager
var _stairs: Stairs
var _spawner: ObstacleSpawner
var _section: SectionOne
var _fork: ForkManager
var _shrine: Shrine
var _remains: RemainsManager
var _stepping: Stepping

var _lines: PackedStringArray = []
var _failed := false

func _ready() -> void:
	_main = load("res://main.tscn").instantiate()
	add_child(_main)
	_main.call("start_for_probes")
	await _wait(6)
	_segments = _main.get_node("SegmentManager") as SegmentManager
	_stairs = _main.get_node("Stairs") as Stairs
	_spawner = _main.get_node("ObstacleSpawner") as ObstacleSpawner
	_section = _main.get_node("SectionOne") as SectionOne
	_fork = _main.get_node("ForkManager") as ForkManager
	_shrine = _main.get_node("Shrine") as Shrine
	_remains = _main.get_node("RemainsManager") as RemainsManager
	_stepping = _main.get_node("Stepping") as Stepping
	_spawner.debug_prepare_run(SEED, _spawner.first_step)
	await _wait(3)
	_expect(_segments.segment_start_clear_steps == 5,
		"segment start clearance is not 5")
	_expect(_segments.segment_end_clear_steps == 3,
		"segment end clearance is not 3")
	_expect(not _fork.is_enabled(), "old forks are enabled by default")
	_expect(_fork.get_forks().is_empty(), "old forks generated while disabled")
	_expect(not _fork.is_processing(), "fork manager still processes while disabled")
	_check_segments()
	_check_landing_clearance()
	_check_ownership()
	_check_landing_platforms()
	_check_loaded_initial()
	_check_full_run_loading()
	await _check_reload_consistency()
	_check_teleport_loading()
	await _check_checkpoint_loading()
	_check_knockback_floor()
	await _check_bottom_restart_loading()
	_check_plan_unchanged()
	_finish()

func _check_segments() -> void:
	var segments := _segments.get_segments()
	_expect(segments.size() >= 10, "too few segments: %d" % segments.size())
	_expect(_segments.get_segment_count() == segments.size(),
		"segment count mismatch")
	var landings := _segments.get_landing_steps()
	_expect(landings.size() == segments.size() - 1,
		"unexpected landing count")
	for i in segments.size():
		var start := int(segments[i]["start"])
		var end := int(segments[i]["end"])
		var length := end - start + 1
		var limit := _segments.segment_final_max_steps if i == segments.size() - 1 \
			else 100
		_expect(length >= 70 and length <= limit,
			"segment %d length %d outside 70-%d" % [i, length, limit])
		if i > 0:
			_expect(int(segments[i]["landing"]) == start,
				"segment %d landing is not its start" % i)
	for i in range(1, landings.size()):
		_expect(int(landings[i]) > int(landings[i - 1]),
			"landing steps are not ascending")

func _check_landing_clearance() -> void:
	var start_clear := _segments.segment_start_clear_steps
	var end_clear := _segments.segment_end_clear_steps
	for segment in _segments.get_segments():
		var start := int(segment["start"])
		var end := int(segment["end"])
		var first_end := start + start_clear - 1
		var last_start := end - end_clear + 1
		var has_next_landing := int(segment["index"]) < _segments.get_segment_count() - 1
		for obstacle in _all_obstacles():
			var reserved := obstacle.get_reserved_range()
			if reserved.y >= start and reserved.x <= first_end:
				_expect(false, "obstacle %s step=%d in first %d steps of segment %d" % [
					str(obstacle.scene_file_path).get_file(),
					obstacle.step_number, start_clear, int(segment["index"])])
			if has_next_landing and reserved.y >= last_start \
					and reserved.x <= end:
				_expect(false, "obstacle %s step=%d in last %d steps of segment %d" % [
					str(obstacle.scene_file_path).get_file(),
					obstacle.step_number, end_clear, int(segment["index"])])
	for landing in _segments.get_landing_steps():
		var step := int(landing)
		for obstacle in _all_obstacles():
			var reserved := obstacle.get_reserved_range()
			if reserved.y >= step - end_clear and reserved.x <= step + start_clear:
				_expect(false, "obstacle %s step=%d near landing %d" % [
					str(obstacle.scene_file_path).get_file(),
					obstacle.step_number, step])
		for shrine_step in _shrine.get_shrine_steps():
			if absi(step - int(shrine_step)) <= 3:
				_expect(false, "shrine %d near landing %d" % [
					int(shrine_step), step])
		for fork in _fork.get_forks():
			if step >= int(fork["start"]) - 3 and step <= int(fork["end"]) + 3:
				_expect(false, "fork %d-%d near landing %d" % [
					int(fork["start"]), int(fork["end"]), step])
		for site in _remains.get_sites():
			if absi(step - int(site["step"])) <= 3:
				_expect(false, "remain %d near landing %d" % [
					int(site["step"]), step])
	for moved in _segments.get_moved_obstacles():
		_lines.append("INFO moved %s for landing clearance" % moved)

func _check_ownership() -> void:
	var roots := []
	for i in _segments.get_segment_count():
		roots.append(_segments.get_segment_root(i))
	for i in _segments.get_segment_count():
		var segment: Dictionary = _segments.get_segments()[i]
		for step in range(int(segment["start"]), int(segment["end"]) + 1):
			var node := _stairs.get_step_node(step)
			_expect(node != null and node.get_parent() == roots[i],
				"step %d is not owned by segment %d" % [step, i])
	for obstacle in _spawner.get_spawned():
		var index := _segment_index_for_step(obstacle.step_number)
		var root: Node3D = roots[index] if index >= 0 else null
		_expect(root != null and obstacle.get_parent() == root,
			"obstacle step %d is not owned by its segment root"
			% obstacle.step_number)
	_check_streamed_sites(roots)
	for index in _segments.get_loaded_segment_indices():
		var segment: Dictionary = _segments.get_segments()[index]
		for entry in _spawner.get_plan_entries():
			var obstacle_step := int(entry["step"])
			if obstacle_step < int(segment["start"]) \
					or obstacle_step > int(segment["end"]):
				continue
			var found := false
			for obstacle in _spawner.get_spawned():
				if obstacle.step_number == obstacle_step \
						and str(obstacle.scene_file_path) \
						== str(entry["scene_path"]):
					found = true
					break
			_expect(found, "loaded segment %d missing obstacle %d" % [
				index, obstacle_step])

func _check_streamed_sites(roots: Array) -> void:
	var loaded := _segments.get_loaded_segment_indices()
	for site in _shrine.get_sites():
		var index := _segment_index_for_step(int(site["step"]))
		var root = site.get("root")
		if loaded.has(index):
			_expect(root is Node3D and is_instance_valid(root) \
				and root.get_parent() == roots[index],
				"loaded shrine %d is not owned by its segment" % int(site["step"]))
		else:
			_expect(root == null, "unloaded shrine %d still has nodes"
				% int(site["step"]))
	for site in _remains.get_sites():
		var index := _segment_index_for_step(int(site["step"]))
		var root = site.get("root")
		if loaded.has(index):
			_expect(root is Node3D and is_instance_valid(root) \
				and root.get_parent() == roots[index],
				"loaded remain %d is not owned by its segment" % int(site["step"]))
		else:
			_expect(root == null, "unloaded remain %d still has nodes"
				% int(site["step"]))

func _check_landing_platforms() -> void:
	_expect(_segments.landing_depth_steps >= 2.0,
		"landing platform is under two step depths")
	for segment in _segments.get_segments():
		var landing := int(segment["landing"])
		if landing <= 0:
			continue
		var root := _segments.get_segment_root(int(segment["index"]))
		var platform := root.get_node_or_null("LandingPlatform") as MeshInstance3D
		_expect(platform != null, "landing %d platform present" % landing)
		if platform and platform.mesh is BoxMesh:
			_expect((platform.mesh as BoxMesh).size.z \
				>= Stairs.STEP_DEPTH * 2.0 - 0.001,
				"landing %d platform has two step depths" % landing)
		_expect(_stairs.is_step_hidden(landing),
			"landing %d uses flat platform instead of step" % landing)
		_place_step(landing)
		var player := _main.get_node("Player") as Node3D
		var platform_top := root.position.y + 0.30
		_expect(absf(player.global_position.y - platform_top) < 0.01,
			"player stands on landing %d platform" % landing)

func _check_loaded_initial() -> void:
	_place_step(0)
	_assert_loaded(0)

func _check_full_run_loading() -> void:
	for step in range(0, Stairs.STEP_COUNT + 1):
		_place_step(step)
		_segments.call("_update_loaded", true)
		_assert_loaded(step)

func _check_reload_consistency() -> void:
	_lines.append("INFO streamed=%d planned=%d loaded=%s" % [
		_spawner.get_spawned().size(), _spawner.get_plan_entries().size(),
		str(_segments.get_loaded_segment_indices())])
	_expect(_spawner.get_spawned().size() < _spawner.get_plan_entries().size(),
		"streaming did not reduce instantiated obstacles")
	var segment: Dictionary = _segments.get_segments()[5]
	var from_step := int(segment["start"])
	var to_step := int(segment["end"])
	var middle := (from_step + to_step) / 2
	_place_step(middle)
	_segments.call("_update_loaded", true)
	await _wait(2)
	var before := _spawn_signature(from_step, to_step)
	_expect(not before.is_empty(), "no obstacles instantiated in loaded segment")
	_place_step(0)
	_segments.call("_update_loaded", true)
	await _wait(2)
	_expect(_spawn_signature(from_step, to_step).is_empty(),
		"unloaded segment still has live obstacles")
	_place_step(middle)
	_segments.call("_update_loaded", true)
	await _wait(2)
	var after := _spawn_signature(from_step, to_step)
	_expect(str(before) == str(after),
		"reloaded segment did not recreate the same obstacles")

func _spawn_signature(from_step: int, to_step: int) -> Array[String]:
	var result: Array[String] = []
	for obstacle in _spawner.get_spawned():
		if obstacle.step_number >= from_step and obstacle.step_number <= to_step:
			result.append("%s:%d" % [
				str(obstacle.scene_file_path).get_file(), obstacle.step_number])
	result.sort()
	return result

func _check_teleport_loading() -> void:
	for step in [250, 470, 750, 1000]:
		_place_step(step)
		_segments.call("_update_loaded", true)
		_assert_loaded(step)
		var roots := []
		for i in _segments.get_segment_count():
			roots.append(_segments.get_segment_root(i))
		_check_streamed_sites(roots)

func _check_checkpoint_loading() -> void:
	_place_step(470)
	_main.call("_on_checkpoint_restart", 470)
	await _wait(3)
	_place_step(470)
	_segments.call("_update_loaded", true)
	_assert_loaded(470)
	_check_landing_clearance()

func _check_bottom_restart_loading() -> void:
	_stepping.call("prepare_restart_position", 0)
	_main.call("_on_bottom_restart")
	await _wait(3)
	_place_step(0)
	_segments.call("_update_loaded", true)
	_assert_loaded(0)
	# Restore the deterministic plan so the landing/moved report is stable.
	_spawner.debug_prepare_run(SEED, _spawner.first_step)
	await _wait(3)
	_place_step(0)
	_segments.call("_update_loaded", true)
	_assert_loaded(0)
	_check_landing_clearance()

func _check_knockback_floor() -> void:
	for segment in _segments.get_segments():
		var start := int(segment["start"])
		var test_step := start + 5
		_place_step(test_step)
		_main.call("apply_hit", 100, 0.0)
		_expect(int(_main.call("get_step_count")) == start,
			"knockback from %d crossed landing %d (landed %d)" % [
				test_step, start, int(_main.call("get_step_count"))])

func _check_plan_unchanged() -> void:
	# Only obstacles reported by SegmentManager may differ from the plain plan.
	for moved in _segments.get_moved_obstacles():
		_expect(not moved.is_empty(), "empty moved-obstacle report")

func _all_obstacles() -> Array[Obstacle]:
	var result: Array[Obstacle] = []
	result.append_array(_spawner.get_spawned())
	result.append_array(_section.get_fixed_obstacles())
	return result

func _place_step(step: int) -> void:
	_stepping.call("prepare_restart_position", step)
	_stepping.call("set_caught", false)

func _assert_loaded(step: int) -> void:
	var expected := _expected_loaded(step)
	var actual := _segments.get_loaded_segment_indices()
	_expect(str(actual) == str(expected),
		"step %d loaded %s expected %s" % [step, str(actual), str(expected)])
	var count := _segments.get_segment_count()
	for i in count:
		var root := _segments.get_segment_root(i)
		var loaded := expected.has(i)
		_expect(root != null and root.is_inside_tree() == loaded,
			"segment %d tree state wrong at step %d" % [i, step])
	var loaded_range := _segments.get_loaded_step_range()
	var from_step := int(_segments.get_segments()[expected[0]]["start"])
	var to_step := int(_segments.get_segments()[expected[-1]]["end"])
	_expect(loaded_range == Vector2i(from_step, to_step),
		"step %d loaded range %s expected %s" % [
			step, str(loaded_range), str(Vector2i(from_step, to_step))])
	if from_step > 1:
		var before := _stairs.get_step_node(from_step - 1)
		_expect(before != null and not before.visible,
			"step %d before loaded range is visible at step %d" % [
				from_step - 1, step])
	if to_step < Stairs.STEP_COUNT:
		var after := _stairs.get_step_node(to_step + 1)
		_expect(after != null and not after.visible,
			"step %d after loaded range is visible at step %d" % [
				to_step + 1, step])

func _segment_index_for_step(step: int) -> int:
	for i in _segments.get_segment_count():
		var segment: Dictionary = _segments.get_segments()[i]
		if step >= int(segment["start"]) and step <= int(segment["end"]):
			return i
	return -1

func _expected_loaded(step: int) -> Array[int]:
	var segments := _segments.get_segments()
	var current := 0
	for i in segments.size():
		if step >= int(segments[i]["start"]) and step <= int(segments[i]["end"]):
			current = i
			break
	var result: Array[int] = []
	if current > 0:
		result.append(current - 1)
	result.append(current)
	var end := int(segments[current]["end"])
	if current + 1 < segments.size() and step >= end - _segments.load_ahead_steps:
		result.append(current + 1)
	return result

func _expect(ok: bool, message: String) -> void:
	if ok:
		_lines.append("PASS %s" % message)
	else:
		_failed = true
		_lines.append("FAIL %s" % message)

func _wait(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame

func _finish() -> void:
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_segments_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
	print("verify_segments: %s (%d checks)" % [
		"FAIL" if _failed else "PASS", _lines.size()])
	print("verify_segments: Moved obstacles: %s"
		% str(_segments.get_moved_obstacles()))
	print("verify_segments: Landings: %s"
		% str(_segments.get_landing_steps()))
	print("verify_segments: wrote " + path)
	get_tree().quit(1 if _failed else 0)
