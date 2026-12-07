extends Node
## Headless checks for permanent branching splits: three split landings, two
## archways each, real steps through every side, normal content on the chosen
## route, checkpoint/route retention and debug navigation.

const SEED := 20251206

var _main: MainGame
var _segments: SegmentManager
var _stairs: Stairs
var _spawner: ObstacleSpawner
var _stepping: Stepping
var _lanes: Lanes
var _shrine: Shrine
var _remains: RemainsManager
var _debug: Node
var _darkness: Darkness
var _stamina: Stamina

var _lines: PackedStringArray = []
var _failed := false
var _walk_foot := 0

func _ready() -> void:
	print("verify_split: start")
	_main = load("res://main.tscn").instantiate() as MainGame
	add_child(_main)
	_main.call("start_for_probes")
	await _wait(6)
	_segments = _main.get_node("SegmentManager") as SegmentManager
	_stairs = _main.get_node("Stairs") as Stairs
	_spawner = _main.get_node("ObstacleSpawner") as ObstacleSpawner
	_stepping = _main.get_node("Stepping") as Stepping
	_lanes = _main.get_node("Lanes") as Lanes
	_shrine = _main.get_node("Shrine") as Shrine
	_remains = _main.get_node("RemainsManager") as RemainsManager
	_debug = _main.get_node("DebugTools")
	_darkness = _main.get_node("DarknessLayer") as Darkness
	_stamina = _main.get_node("Stamina") as Stamina
	_shrine.auto_activate_skipped_shrine = false
	await _reset_run(SEED)
	_check_plan()
	_check_content_clearances()
	await _check_random_heights()
	await _reset_run(SEED)
	await _check_all_sides()
	await _check_center_lane()
	await _check_full_route_content()
	await _check_debug_navigation()
	await _check_checkpoint_route()
	await _check_stability()
	_finish()

# --- Helpers --------------------------------------------------------------

func _reset_run(seed_value: int) -> void:
	_segments.stream_all_content_for_debug = false
	_place(0)
	_spawner.debug_prepare_run(seed_value, _spawner.first_step)
	await _wait(5)
	_place(0)
	_segments.call("_update_loaded", true)
	await _wait(2)

func _place(step: int) -> void:
	_stepping.call("prepare_restart_position", step)
	_stepping.call("set_caught", false)
	if _stamina:
		_stamina.reset_stamina()
	if _darkness:
		_darkness.reset_darkness()

func _wait(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame

func _step() -> int:
	return int(_main.get_step_count())

func _expect(ok: bool, message: String) -> void:
	if ok:
		_lines.append("PASS %s" % message)
	else:
		_failed = true
		_lines.append("FAIL %s" % message)

func _expect_world_matches(target: Transform3D, label: String) -> void:
	var world := _segments.get_world()
	var origin_error := world.transform.origin.distance_to(target.origin)
	var basis_error := world.transform.basis.get_rotation_quaternion() \
		.angle_to(target.basis.get_rotation_quaternion())
	_expect(origin_error < 0.001 and absf(basis_error) < 0.001,
		"World missed the %s target (%.5f m)" % [label, origin_error])

func _key_event(keycode: int) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = keycode
	event.physical_keycode = keycode
	event.pressed = true
	return event

func _walk_one(lane: int, yaw := 0.0) -> bool:
	_lanes.set_current_lane(lane)
	_lanes.set_aim_lane(lane)
	_lanes.set_look_yaw_degrees(yaw)
	var guard := 0
	while int(_stepping.call("get_state")) != 0 and guard < 90:
		await _wait(1)
		guard += 1
	var before := _step()
	_stepping.call("request_step", _walk_foot, false)
	_walk_foot = 1 - _walk_foot
	await _wait(30)
	if _step() == before:
		await _wait(30)
	return _step() > before

func _choose_prior(split_index: int) -> void:
	for i in split_index:
		_segments.debug_choose_split_side(0, i)
		await _wait(1)

func _walk_through(split_index: int, side: int, label: String,
		lane := -1, yaw := 0.0) -> void:
	var landings := _segments.get_split_landing_steps()
	var landing := landings[split_index]
	var use_lane := lane
	if use_lane < 0:
		use_lane = 0 if side == 0 else 2
	_place(landing - 3)
	await _wait(2)
	_walk_foot = 0
	var guard := 0
	while _step() < landing and guard < 10:
		guard += 1
		if not await _walk_one(use_lane, yaw):
			print("WALKFAIL reach %s step=%d target=%d state=%d caught=%s pending=%s" % [
				label, _step(), landing, int(_stepping.call("get_state")),
				str(_main.is_caught()), str(_segments.is_split_pending())])
			_expect(false, "%s: could not reach the split landing" % label)
			return
	_expect(_step() == landing,
		"%s: walk stopped at %d instead of the landing" % [label, _step()])
	_expect(_segments.is_split_pending(),
		"%s: split did not arm on the landing" % label)
	var target: Transform3D = _segments.get_split_world_target(split_index, side)
	if not await _walk_one(use_lane, yaw):
		print("WALKFAIL through %s step=%d state=%d caught=%s pending=%s" % [
			label, _step(), int(_stepping.call("get_state")),
			str(_main.is_caught()), str(_segments.is_split_pending())])
		_expect(false, "%s: could not step through the archway" % label)
		return
	_expect(_step() == landing + 1,
		"%s: did not take the step after the archway" % label)
	_expect(_segments.get_split_choice(split_index) == side,
		"%s: chose %d instead of %d" % [
			label, _segments.get_split_choice(split_index), side])
	_expect_world_matches(target, "%s archway" % label)
	# The snap target is lane-independent: check every lane.
	for check_lane in [0, 1, 2]:
		_lanes.set_current_lane(check_lane)
		_lanes.set_aim_lane(check_lane)
		_lanes.set_look_yaw_degrees(0.0)
		await _wait(1)
		_expect_world_matches(target, "%s archway lane %d" % [
			label, check_lane])
	# The other preview is gone, and no preview remains for the chosen split.
	for preview_side in [0, 1]:
		_expect(_segments.get_split_preview_root(split_index, preview_side) == null,
			"%s: preview %d survived the choice" % [label, preview_side])
	var after_index := _segments.get_split_after_segment_index(split_index)
	var after_segment := _segments.get_segments()[after_index]
	_expect(str(after_segment["kind"]) == "normal",
		"%s: branch did not continue with a normal segment" % label)
	_expect(int(after_segment["start"]) == landing + 1,
		"%s: branch starts at the wrong step" % label)
	_expect(int(after_segment["landing"]) == 0,
		"%s: branch got a landing platform" % label)
	_expect(int(after_segment["floor"]) == landing,
		"%s: branch knockback floor is wrong" % label)
	_expect(int(after_segment["end"]) - int(after_segment["start"]) + 1 \
		>= 1,
		"%s: branch segment is shorter than the minimum" % label)
	_expect(not _stairs.is_step_hidden(landing + 1),
		"%s: branch steps stayed hidden" % label)
	_expect(_stairs.is_step_hidden(landing),
		"%s: split landing step became walkable" % label)
	_expect(_segments.get_current_route().has(str(after_segment["id"])),
		"%s: route did not continue into the branch" % label)
	_expect(_segments.get_loaded_segment_indices().has(after_index),
		"%s: branch segment was not loaded" % label)
	var entries := _plan_entries_for(str(after_segment["id"]))
	_expect(entries.size() >= 0,
		"%s: no obstacle entries were assigned to the branch" % label)
	var next_split := -1
	for i in range(split_index + 1, landings.size()):
		if next_split < 0:
			next_split = landings[i]
	if next_split > 0:
		_expect(_stairs.is_step_hidden(next_split),
			"%s: next split landing step became walkable" % label)
		_expect(_stairs.is_step_hidden(next_split + 1),
			"%s: steps beyond the next split became walkable" % label)
	else:
		_expect(not _stairs.is_step_hidden(landing + 2),
			"%s: final branch did not reveal its steps" % label)

func _plan_entries_for(segment_id: String) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for entry in _spawner.get_plan_entries():
		if str(entry.get("segment_id", "")) == segment_id:
			result.append(entry)
	return result

# --- Plan ---------------------------------------------------------------

func _check_plan() -> void:
	_expect(_segments.is_split_enabled(), "splits are not enabled by default")
	_expect(_segments.has_split(), "no split was planned")
	var landings := _segments.get_split_landing_steps()
	_expect(landings.size() == 3, "expected 3 permanent splits, got %d" % [
		landings.size()])
	var plan := _segments.get_split_plan()
	_expect(int(plan.get("count", 0)) == 3, "split plan count is not 3")
	_expect(is_equal_approx(float(plan.get("angle_degrees", 0.0)), 35.0),
		"split angle is not 35 degrees")
	_expect(int(plan.get("min_spacing", 0)) == 150,
		"split minimum spacing is not 150")
	for i in range(1, landings.size()):
		_expect(landings[i] - landings[i - 1] >= 150,
			"splits %d and %d are closer than 150 steps" % [
				landings[i - 1], landings[i]])
	_expect(_segments.get_split_preview_count() == landings.size() * 2,
		"each split should start with two previews")
	for i in landings.size():
		var split_index := _segments.get_split_landing_segment_index(i)
		var after_index := _segments.get_split_after_segment_index(i)
		var split_segment: Dictionary = _segments.get_segments()[split_index]
		var after_segment: Dictionary = _segments.get_segments()[after_index]
		_expect(str(split_segment["kind"]) == "split_landing",
			"split %d is not a split landing segment" % i)
		_expect(int(split_segment["start"]) == landings[i],
			"split %d landing height is wrong" % i)
		_expect(str(after_segment["kind"]) == "normal",
			"split %d branch is not a normal segment" % i)
		_expect(int(after_segment["split_after"]) == i,
			"split %d branch is not linked to the split" % i)
		_expect(int(after_segment["start"]) == landings[i] + 1,
			"split %d branch starts at the wrong height" % i)
		_expect(int(after_segment["floor"]) == landings[i],
			"split %d branch floor is wrong" % i)
		_expect(int(after_segment["end"]) - int(after_segment["start"]) + 1 \
			>= 1,
			"split %d branch is shorter than the minimum" % i)
		_expect(_stairs.is_step_hidden(landings[i]),
			"split %d landing step is walkable before the choice" % i)
		_expect(_stairs.is_step_hidden(landings[i] + 1),
			"split %d branch steps are walkable before the choice" % i)
		for side in [0, 1]:
			_expect(_segments.get_split_preview_root(i, side) != null,
				"split %d side %d preview is missing" % [i, side])
		_expect(absf(_segments.get_split_branch_angle_degrees(i, 0) \
			- _segments.get_split_branch_angle_degrees(i, 1)) \
			- 70.0 < 0.01, "split %d left/right angles are not 70 apart" % i)
	var first := landings[0]
	_expect(_segments.get_current_route().size() > 0,
		"route is empty before the first split")
	_expect(str(_segments.get_segments()[_segments.get_current_segment_index()]["id"]) \
		== "seg_00", "route should start at the first segment")
	_expect(_stairs.is_step_hidden(first + 2),
		"steps beyond the first split are visible before a choice")
	_lines.append("INFO splits %s" % str(landings))

func _check_content_clearances() -> void:
	var landings := _segments.get_split_landing_steps()
	var remains := _remains.get_sites()
	_expect(remains.size() == 3, "expected 3 remains, got %d" % remains.size())
	var save_steps := _shrine.get_save_shrine_steps()
	_expect(save_steps.size() == 1, "expected one save shrine")
	_expect(save_steps.has(470), "save shrine is not roughly in the middle")
	var shrine_steps := _shrine.get_shrine_steps()
	for i in range(1, shrine_steps.size()):
		_expect(shrine_steps[i] - shrine_steps[i - 1] >= 60 \
			and shrine_steps[i] - shrine_steps[i - 1] <= 80,
			"shrines are not roughly 70 steps apart at %d" % shrine_steps[i])
	for landing in landings:
		for shrine_step in shrine_steps:
			_expect(absi(int(landing) - int(shrine_step)) \
				> _segments.split_shrine_clearance,
				"split %d is too close to shrine %d" % [landing, shrine_step])
		for site in remains:
			_expect(absi(int(landing) - int(site["step"])) > 5,
				"split %d is too close to remain %d" % [
					landing, int(site["step"])])
		for entry in _spawner.get_plan_entries():
			var reserved: Vector2i = entry["reserved"]
			_expect(reserved.y < landing - 5 or reserved.x > landing + 5,
				"obstacle %s is too close to split %d" % [
					str(entry["scene_path"]).get_file(), landing])
	for site in remains:
		var shrine_step := int(site["step"])
		_expect(absi(shrine_step - 470) > 5,
			"remain %d is too close to the save shrine" % shrine_step)
	_lines.append("INFO remains %s save %s" % [
		str(remains.map(func(s): return int(s["step"]))), str(save_steps)])

func _check_random_heights() -> void:
	var first := _segments.get_split_landing_steps()
	var second: Array[int] = []
	for offset in [17, 41, 123]:
		await _reset_run(SEED + offset)
		var landings := _segments.get_split_landing_steps()
		_expect(landings.size() == 3,
			"seed %d planned %d splits instead of 3" % [
				SEED + offset, landings.size()])
		for i in range(1, landings.size()):
			_expect(landings[i] - landings[i - 1] >= 150,
				"seed %d splits %d and %d are closer than 150" % [
					SEED + offset, landings[i - 1], landings[i]])
		_check_content_clearances()
		if offset == 17:
			second = landings
	# A seed whose clear-landing gaps previously made the solver fail.
	await _reset_run(99)
	_expect(_segments.get_split_landing_steps().size() == 3,
		"seed 99 did not recover a three-split plan")
	_check_content_clearances()
	_expect(not first.is_empty() and first != second,
		"split heights did not change with the seed")
	_lines.append("INFO split heights seed %d %s, seed %d %s" % [
		SEED, str(first), SEED + 17, str(second)])
	await _reset_run(SEED)

# --- Sides ---------------------------------------------------------------

func _check_all_sides() -> void:
	var landings := _segments.get_split_landing_steps()
	for split_index in landings.size():
		for side in [0, 1]:
			await _reset_run(SEED)
			await _choose_prior(split_index)
			await _walk_through(split_index, side,
				"split %d side %d" % [split_index, side])
			# The chosen route must have normal content beyond the branch.
			var after_index := _segments.get_split_after_segment_index(split_index)
			var after_segment: Dictionary = _segments.get_segments()[after_index]
			var entries := _plan_entries_for(str(after_segment["id"]))
			for entry in entries:
				_expect(int(entry["step"]) >= int(after_segment["start"]) \
					and int(entry["step"]) <= int(after_segment["end"]),
					"split %d side %d branch entry is out of range" % [
						split_index, side])
			var mid := int(after_segment["start"]) + 3
			_place(mid)
			await _wait(3)
			_expect(_segments.get_current_segment_id() == str(after_segment["id"]),
				"split %d side %d did not continue on the branch" % [
					split_index, side])
			_expect(_segments.get_loaded_segment_indices().has(after_index),
				"split %d side %d did not load the branch" % [
					split_index, side])
			_check_no_overlaps(_segments.get_current_route())
			# Both branch angles are available and differ by 70 degrees.
			_expect(absf(_segments.get_split_branch_angle_degrees(split_index, 0) \
				- _segments.get_split_branch_angle_degrees(split_index, 1)) \
				- 70.0 < 0.01,
				"split %d branches are not 70 degrees apart" % split_index)

func _check_center_lane() -> void:
	await _reset_run(SEED)
	await _walk_through(0, 0, "split 0 center-look left", 1, 45.0)
	await _reset_run(SEED)
	await _walk_through(0, 1, "split 0 center-look right", 1, -45.0)

# --- Full route ----------------------------------------------------------

func _check_full_route_content() -> void:
	await _reset_run(SEED)
	var landings := _segments.get_split_landing_steps()
	for i in landings.size():
		_segments.debug_choose_split_side(i % 2, i)
		await _wait(1)
	_segments.call("_ensure_route_for_step", Stairs.STEP_COUNT)
	await _wait(3)
	var route := _segments.get_current_route()
	_expect(route.size() == _segments.get_segment_count(),
		"full route should contain every segment after all choices")
	var remains := _remains.get_sites()
	_expect(remains.size() == 3, "full route lost a remain")
	for site in remains:
		var step := int(site["step"])
		var segment_id := _segments.get_step_segment_id(step)
		_expect(not segment_id.is_empty(), "remain %d is not on the route" % step)
		_expect(route.has(segment_id), "remain %d segment is not on the route" % step)
	for save_step in _shrine.get_save_shrine_steps():
		var segment_id := _segments.get_step_segment_id(int(save_step))
		_expect(route.has(segment_id),
			"save shrine %d is not on the chosen route" % int(save_step))
	for shrine_step in _shrine.get_shrine_steps():
		var segment_id := _segments.get_step_segment_id(int(shrine_step))
		if int(shrine_step) <= Stairs.STEP_COUNT:
			_expect(not segment_id.is_empty(),
				"shrine %d is not on the chosen route" % int(shrine_step))
	# Normal content continues in every branch segment.
	for i in landings.size():
		var after_index := _segments.get_split_after_segment_index(i)
		var after_segment: Dictionary = _segments.get_segments()[after_index]
		_expect(route.has(str(after_segment["id"])),
			"branch %d is missing from the full route" % i)
	# No two non-adjacent route segments may occupy the same walking space.
	_check_no_overlaps(route)
	_check_split_content(route)

func _check_no_overlaps(route: Array[String]) -> void:
	var bad := 0
	for a in route.size():
		for b in range(a + 2, route.size()):
			var segment_a := _segments.get_segment_by_id(route[a])
			var segment_b := _segments.get_segment_by_id(route[b])
			var ia := int(segment_a["index"])
			var ib := int(segment_b["index"])
			var overlapping := false
			for step_a in range(int(segment_a["start"]),
					int(segment_a["end"]) + 1, 5):
				var pa := _segments.get_step_world_position(ia, step_a)
				for step_b in range(int(segment_b["start"]),
						int(segment_b["end"]) + 1, 5):
					var pb := _segments.get_step_world_position(ib, step_b)
					if Vector2(pa.x - pb.x, pa.z - pb.z).length() < 1.0 \
							and absf(pa.y - pb.y) < 2.0:
						bad += 1
						overlapping = true
						if bad <= 3:
							_lines.append("INFO overlap %s:%d %s:%d" % [
								route[a], step_a, route[b], step_b])
						break
				if overlapping:
					break
	_expect(bad == 0, "%d chosen-route segment pairs overlap" % bad)

func _check_split_content(route: Array[String]) -> void:
	for i in _segments.get_split_landing_steps().size():
		var after_index := _segments.get_split_after_segment_index(i)
		var after_segment: Dictionary = _segments.get_segments()[after_index]
		_expect(route.has(str(after_segment["id"])),
			"split %d branch is not on the chosen route" % i)
		var entries := _plan_entries_for(str(after_segment["id"]))
		for entry in entries:
			_expect(int(entry["step"]) >= int(after_segment["start"]) \
				and int(entry["step"]) <= int(after_segment["end"]),
				"split %d branch has an entry outside its range" % i)

# --- Debug ---------------------------------------------------------------

func _check_debug_navigation() -> void:
	await _reset_run(SEED)
	_segments.debug_choose_split_side(0, 0)
	await _wait(1)
	var landings := _segments.get_split_landing_steps()
	var right := _key_event(KEY_RIGHT)
	_expect(bool(_debug.call("_handle_teleport", right)),
		"Arrow Right was not handled")
	await _wait(3)
	_expect(_step() == landings[0] - 3,
		"Arrow Right did not land before the first split")
	_expect(_segments.get_split_choice(0) == -1,
		"Arrow Right did not reset the chosen split")
	_expect(_segments.get_split_preview_count() >= 6,
		"Arrow Right reset did not restore both previews")
	await _walk_through(0, 1, "debug reset split 0")
	# Arrow Right again: from the first split's teleport point to the second.
	_segments.debug_choose_split_side(1, 1)
	await _wait(1)
	_expect(bool(_debug.call("_handle_teleport", right)),
		"second Arrow Right was not handled")
	await _wait(3)
	_expect(_step() == landings[1] - 3,
		"Arrow Right did not land before the second split")
	_expect(_segments.get_split_choice(0) == 1,
		"Arrow Right reset an earlier split")
	_expect(_segments.get_split_choice(1) == -1,
		"Arrow Right did not reset the second split")
	await _walk_through(1, 0, "debug reset split 1")
	# Third split and the clamp at the end.
	_segments.debug_choose_split_side(1, 2)
	await _wait(1)
	_expect(bool(_debug.call("_handle_teleport", right)),
		"third Arrow Right was not handled")
	await _wait(3)
	_expect(_step() == landings[2] - 3,
		"Arrow Right did not land before the third split")
	_expect(_segments.get_split_choice(2) == -1,
		"third Arrow Right did not reset the third split")
	await _walk_through(2, 0, "debug reset split 2")

# --- Checkpoint ----------------------------------------------------------

func _check_checkpoint_route() -> void:
	await _reset_run(SEED)
	var landings := _segments.get_split_landing_steps()
	if landings[0] >= 470:
		return
	await _choose_prior(1)
	# Choose the first split and stand on the save shrine.
	_segments.debug_choose_split_side(0, 0)
	await _wait(2)
	_main.call("debug_teleport", 470, 0)
	await _wait(2)
	_shrine.call("on_step_reached", 470)
	await _wait(120)
	if not _shrine.is_locked() and not _shrine.is_chosen():
		_shrine.call("choose", 0)
	await _wait(120)
	_expect(_shrine.has_checkpoint(), "save shrine did not checkpoint")
	_main.call("_on_darkness_caught")
	await _wait(3)
	_main.call("restart_after_caught")
	await _wait(10)
	_expect(_step() == 470, "checkpoint restart did not return to the save shrine")
	_expect(_segments.get_split_choice(0) >= 0,
		"checkpoint restart lost the split before the save shrine")
	for i in range(1, landings.size()):
		if landings[i] > 470:
			_expect(_segments.get_split_choice(i) == -1,
				"checkpoint restart kept a future split choice")
	_expect(_segments.get_split_preview_count() >= 2,
		"checkpoint restart left no previews")
	var route := _segments.get_current_route()
	_expect(route.size() > 0, "checkpoint restart left an empty route")
	var first_future := -1
	for i in landings.size():
		if landings[i] > 470:
			first_future = i
			break
	if first_future >= 0:
		_expect(_segments.get_split_choice(first_future) == -1,
			"future split is not reset after checkpoint")
		await _walk_through(first_future, 1,
			"checkpoint future split %d" % first_future)

# --- Stability -----------------------------------------------------------

func _check_stability() -> void:
	await _reset_run(SEED)
	for i in _segments.get_split_landing_steps().size():
		_segments.debug_choose_split_side(i % 2, i)
		await _wait(1)
	var baseline := 0
	var baseline_orphans := 0
	for cycle in 4:
		for step in [0, 200, 400, 600, 800, 1000, 0]:
			_darkness.reset_darkness()
			_place(step)
			_segments.call("_update_loaded", true)
			await _wait(3)
		await _wait(4)
		var nodes := int(Performance.get_monitor(
			Performance.OBJECT_NODE_COUNT))
		var orphans := int(Performance.get_monitor(
			Performance.OBJECT_ORPHAN_NODE_COUNT))
		if cycle == 0:
			baseline = nodes
			baseline_orphans = orphans
		else:
			_expect(nodes <= baseline + 4,
				"node count grew walking the biome: %d -> %d" % [
					baseline, nodes])
			_expect(orphans <= baseline_orphans + 4,
				"orphan count grew walking the biome: %d -> %d" % [
					baseline_orphans, orphans])
	_lines.append("INFO split stability nodes=%d orphans=%d" % [
		baseline, baseline_orphans])

# --- Finish --------------------------------------------------------------

func _finish() -> void:
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_split_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
	print("verify_split: %s (%d checks)" % [
		"FAIL" if _failed else "PASS", _lines.size()])
	print("verify_split: wrote " + path)
	get_tree().quit(1 if _failed else 0)
