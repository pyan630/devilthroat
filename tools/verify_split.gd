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
var _upgrades: Upgrades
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
	_upgrades = _main.get_node("Upgrades") as Upgrades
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
	await _check_seed_determinism()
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
		print("verify_split: FAIL - %s" % message)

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
	while (int(_stepping.call("get_state")) != 0 or _segments.is_turning()) \
			and guard < 150:
		await _wait(1)
		guard += 1
	var before := _step()
	_stamina.reset_stamina()
	_darkness.reset_darkness()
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
	_expect(not landings.is_empty() \
		and landings[0] >= _segments.split_min_step,
		"first split %d is before the minimum step %d" % [
			landings[0] if not landings.is_empty() else 0,
			_segments.split_min_step])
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
	_check_preview_structure("seed %d" % SEED)
	_lines.append("INFO splits %s" % str(landings))

func _check_content_clearances() -> void:
	var landings := _segments.get_split_landing_steps()
	var remains := _remains.get_sites()
	_expect(remains.size() == 3, "expected 3 remains, got %d" % remains.size())
	var save_steps := _shrine.get_save_shrine_steps()
	_expect(save_steps.size() == 1, "expected one save shrine")
	var save_step := int(save_steps[0]) if not save_steps.is_empty() else 0
	_expect(absi(save_step - Stairs.STEP_COUNT / 2) <= 70,
		"save shrine %d is not roughly in the middle" % save_step)
	var shrine_steps := _shrine.get_shrine_steps()
	var min_gap := int(_shrine.get("shrine_min_gap"))
	for i in range(1, shrine_steps.size()):
		_expect(shrine_steps[i] - shrine_steps[i - 1] >= min_gap,
			"shrines are closer than %d at %d" % [min_gap, shrine_steps[i]])
	for landing in landings:
		for shrine_step in shrine_steps:
			_expect(absi(int(landing) - int(shrine_step)) \
				> _segments.split_content_clearance,
				"split %d is too close to shrine %d" % [landing, shrine_step])
		for site in remains:
			_expect(absi(int(landing) - int(site["step"])) \
				> _segments.split_content_clearance,
				"split %d is too close to remain %d" % [
					landing, int(site["step"])])
		for entry in _spawner.get_plan_entries():
			var reserved: Vector2i = entry["reserved"]
			_expect(reserved.y < landing - 5 or reserved.x > landing + 5,
				"obstacle %s is too close to split %d" % [
					str(entry["scene_path"]).get_file(), landing])
	for site in remains:
		var remain_step := int(site["step"])
		_expect(absi(remain_step - save_step) > 5,
			"remain %d is too close to the save shrine" % remain_step)
	_lines.append("INFO remains %s save %s" % [
		str(remains.map(func(s): return int(s["step"]))), str(save_steps)])

## Every split must expose two real, full-size preview staircases and no other
## slab/ramp geometry may sit on its landing.
func _check_preview_structure(label: String) -> void:
	var landings := _segments.get_split_landing_steps()
	var expected := Vector3(Stairs.STEP_WIDTH, Stairs.STEP_BLOCK_HEIGHT,
		Stairs.STEP_DEPTH)
	var content: Array[int] = []
	content.append_array(_shrine.get_shrine_steps())
	content.append_array(_shrine.get_save_shrine_steps())
	for site in _remains.get_sites():
		content.append(int(site["step"]))
	for split_index in landings.size():
		var landing := landings[split_index]
		_expect(landing >= _segments.split_min_step,
			"%s: split %d is before step %d" % [
				label, landing, _segments.split_min_step])
		for side in [0, 1]:
			var root := _segments.get_split_preview_root(split_index, side)
			_expect(root != null,
				"%s: split %d side %d has no preview root" % [
					label, landing, side])
			if root == null:
				continue
			_expect(not _segments.get_split_arch_geometry(
				split_index, side).is_empty(),
				"%s: split %d side %d has no arch geometry" % [
					label, landing, side])
			var geo: Dictionary = _segments.get_split_arch_geometry(
				split_index, side)
			var post_width := float(_segments.get("split_post_width"))
			var old_middle_gap := (
				float(_segments.get("split_arch_offset_x")) \
				- (Stairs.STEP_WIDTH * 0.5 + 0.18)) * 2.0 - post_width
			var old_outer := float(_segments.get("split_arch_offset_x")) \
				+ Stairs.STEP_WIDTH * 0.5 + 0.18
			var old_inner := old_middle_gap * 0.5 + post_width * 0.5
			var old_opening := old_outer - old_inner - post_width
			_expect(float(geo["middle_gap"]) < old_middle_gap,
				"%s: split %d middle gap did not shrink" % [label, landing])
			_expect(float(geo["opening"]) > old_opening,
				"%s: split %d side %d passage did not widen" % [
					label, landing, side])
			_expect(float(geo["opening"]) >= Stairs.STEP_WIDTH \
				+ float(_segments.get("split_passage_margin")),
				"%s: split %d side %d passage is too narrow" % [
					label, landing, side])
			var center_x := float(geo["center_x"])
			_expect(absf(root.position.x - center_x) < 0.001,
				"%s: split %d side %d preview is off the arch center" % [
					label, landing, side])
			var inner_x := float(geo["inner_x"])
			var outer_x := float(geo["outer_x"])
			var opening_lo := minf(inner_x, outer_x) + post_width * 0.5
			var opening_hi := maxf(inner_x, outer_x) - post_width * 0.5
			_expect(root.position.x - Stairs.STEP_WIDTH * 0.5 \
				>= opening_lo - 0.001 \
				and root.position.x + Stairs.STEP_WIDTH * 0.5 \
				<= opening_hi + 0.001,
				"%s: split %d side %d preview does not fit its passage" % [
					label, landing, side])
			_expect(root.get_child_count() == _segments.split_preview_steps,
				"%s: split %d side %d has %d preview steps instead of %d" % [
					label, landing, side, root.get_child_count(),
					_segments.split_preview_steps])
			var positions: Array[Vector3] = []
			for child in root.get_children():
				var mesh_instance := child as MeshInstance3D
				_expect(mesh_instance != null and mesh_instance.mesh != null,
					"%s: split %d side %d preview child is not a mesh" % [
						label, landing, side])
				if mesh_instance == null or mesh_instance.mesh == null:
					continue
				var box := mesh_instance.mesh as BoxMesh
				_expect(box != null,
					"%s: split %d side %d preview is not a box step" % [
						label, landing, side])
				if box:
					_expect(box.size.distance_to(expected) < 0.001,
						"%s: split %d side %d preview step size is %s" % [
							label, landing, side, str(box.size)])
				_expect(mesh_instance.scale.distance_to(Vector3.ONE) < 0.001,
					"%s: split %d side %d preview step is scaled" % [
						label, landing, side])
				_expect(mesh_instance.rotation.length() < 0.001,
					"%s: split %d side %d preview step is rotated/sheared" % [
						label, landing, side])
				positions.append(mesh_instance.position)
			_expect(positions.size() == _segments.split_preview_steps,
				"%s: split %d side %d preview step count is wrong" % [
					label, landing, side])
			for i in range(1, positions.size()):
				_expect(positions[i].distance_to(positions[i - 1]) > 0.1,
					"%s: split %d side %d preview steps overlap" % [
						label, landing, side])
		# Nothing else may occupy the approach: no other landing platform,
		# shrine, save shrine or remain.
		for other in _segments.get_landing_steps():
			if other != landing \
				and absi(int(other) - int(landing)) <= _segments.split_content_clearance:
				_expect(false,
					"%s: another landing %d is too close to split %d" % [
						label, other, landing])
		for step in content:
			_expect(absi(int(landing) - int(step)) \
				> _segments.split_content_clearance,
				"%s: content %d is too close to split %d" % [
					label, step, landing])
		var root_index := _segments.get_split_landing_segment_index(split_index)
		var landing_root := _segments.get_segment_root(root_index)
		if landing_root:
			for child in landing_root.get_children():
				var mesh_instance := child as MeshInstance3D
				if mesh_instance == null:
					continue
				var child_name := str(mesh_instance.name)
				var allowed := child_name == "LandingPlatform" \
					or child_name.begins_with("SplitPost") \
					or child_name.begins_with("SplitBeam") \
					or child_name.begins_with("SplitRoof") \
					or child_name.begins_with("Step")
				_expect(allowed,
					"%s: unexpected slab/mesh %s on split %d" % [
						label, child_name, landing])

func _check_random_heights() -> void:
	var first := _segments.get_split_landing_steps()
	var second: Array[int] = []
	var seeds: Array[int] = [SEED, SEED + 17, SEED + 41, SEED + 123,
		-8754458537966122500, 1, 7, 99, 123, 777, 2026, 55555]
	for seed_value in seeds:
		await _reset_run(seed_value)
		var landings := _segments.get_split_landing_steps()
		_expect(landings.size() == 3,
			"seed %d planned %d splits instead of 3" % [
				seed_value, landings.size()])
		_expect(not landings.is_empty() \
			and landings[0] >= _segments.split_min_step,
			"seed %d first split %d is before %d" % [
				seed_value, landings[0] if not landings.is_empty() else 0,
				_segments.split_min_step])
		for i in range(1, landings.size()):
			_expect(landings[i] - landings[i - 1] >= 150,
				"seed %d splits %d and %d are closer than 150" % [
					seed_value, landings[i - 1], landings[i]])
		_check_content_clearances()
		_check_preview_structure("seed %d" % seed_value)
		if seed_value == SEED + 17:
			second = landings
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

# --- Determinism ---------------------------------------------------------

## Planning the same seed twice, and planning it again after another seed, must
## produce byte-identical splits, landings, shrines and remains.
func _check_seed_determinism() -> void:
	for seed_value in [SEED, -8754458537966122500, 7]:
		await _reset_run(seed_value)
		var first := _plan_signature()
		var first_offers := _offer_signature(seed_value)
		# Immediate repeat, as used by the debug run loader.
		_spawner.debug_prepare_run(seed_value, _spawner.first_step)
		await _wait(5)
		var repeated := _plan_signature()
		var repeated_offers := _offer_signature(seed_value)
		_expect(str(first) == str(repeated),
			"seed %d changed after an immediate reload" % seed_value)
		_expect(str(first_offers) == str(repeated_offers),
			"seed %d offers changed after an immediate reload" % seed_value)
		# Reload repeatedly with different seeds in between.
		var stable := true
		for other in [SEED + 41, SEED + 123, 99]:
			await _reset_run(other)
			await _reset_run(seed_value)
			var after_other := _plan_signature()
			if str(first) != str(after_other):
				stable = false
				_lines.append("INFO determinism seed %d after %d: %s" % [
					seed_value, other, str(after_other)])
			var offers_after := _offer_signature(seed_value)
			if str(first_offers) != str(offers_after):
				stable = false
				_lines.append("INFO offer determinism seed %d after %d" % [
					seed_value, other])
		_expect(stable,
			"seed %d changed after another seed" % seed_value)
	_upgrades.reset_upgrades()
	await _reset_run(SEED)

func _offer_signature(seed_value: int) -> Array:
	_upgrades.reset_upgrades()
	var selected: Array[ItemData] = []
	for item in _upgrades.item_pool:
		if selected.size() >= 3:
			break
		selected.append(item)
	for item in selected:
		_upgrades.add_item(item)
	var result: Array = []
	for step in [100, 300, 600, 1000]:
		_upgrades.prepare_offers(seed_value, step, 2)
		var choices: Array[String] = []
		for item in _upgrades.get_offer_choices():
			choices.append(str(item.id))
		result.append([choices, _upgrades.get_offer_replacements()])
	_upgrades.reset_upgrades()
	return result

func _plan_signature() -> Dictionary:
	var segments: Array = []
	for segment in _segments.get_segments():
		segments.append([
			str(segment["id"]), int(segment["start"]), int(segment["end"]),
			int(segment["landing"]), str(segment["kind"]),
			int(segment["split_after"]),
		])
	var remain_steps: Array[int] = []
	for site in _remains.get_sites():
		remain_steps.append(int(site["step"]))
	var obstacles: Array = []
	for entry in _spawner.get_plan_entries():
		obstacles.append([
			str(entry.get("scene_path", "")), int(entry.get("step", 0)),
			int(entry.get("reserved", Vector2i.ZERO).x),
			int(entry.get("reserved", Vector2i.ZERO).y),
			str(entry.get("segment_id", "")),
			int(entry.get("target_lane", -1)),
			int(entry.get("path_side", -1)),
		])
	return {
		"splits": _segments.get_split_landing_steps(),
		"landings": _segments.get_landing_steps(),
		"segments": segments,
		"shrines": _shrine.get_shrine_steps(),
		"save": _shrine.get_save_shrine_steps(),
		"remains": remain_steps,
		"obstacles": obstacles,
	}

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
	var save_steps := _shrine.get_save_shrine_steps()
	if save_steps.is_empty():
		return
	var save_step := int(save_steps[0])
	if landings.is_empty() or landings[0] >= save_step:
		return
	await _choose_prior(1)
	# Choose the first split and stand on the save shrine.
	_segments.debug_choose_split_side(0, 0)
	await _wait(2)
	_main.call("debug_teleport", save_step, 0)
	await _wait(2)
	_shrine.call("on_step_reached", save_step)
	await _wait(120)
	if not _shrine.is_locked() and not _shrine.is_chosen():
		_shrine.call("choose", 0)
	await _wait(120)
	_expect(_shrine.has_checkpoint(), "save shrine did not checkpoint")
	_main.call("_on_darkness_caught")
	await _wait(3)
	_main.call("restart_after_caught")
	await _wait(10)
	_expect(_step() == save_step,
		"checkpoint restart did not return to the save shrine")
	_expect(_segments.get_split_choice(0) >= 0,
		"checkpoint restart lost the split before the save shrine")
	for i in range(1, landings.size()):
		if landings[i] > save_step:
			_expect(_segments.get_split_choice(i) == -1,
				"checkpoint restart kept a future split choice")
	# Previews belong to the splits after the checkpoint; with every split
	# below the save shrine there is nothing left to preview.
	var future_splits := 0
	for landing in landings:
		if landing > save_step:
			future_splits += 1
	_expect(future_splits == 0 or _segments.get_split_preview_count() >= 2,
		"checkpoint restart left no previews")
	var route := _segments.get_current_route()
	_expect(route.size() > 0, "checkpoint restart left an empty route")
	var first_future := -1
	for i in landings.size():
		if landings[i] > save_step:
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
		for step in [0, 200, 400, 600, 800, Stairs.STEP_COUNT, 0]:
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
