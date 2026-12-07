extends Node
## Headless checks for the real split: one wide landing with two archways, two
## full-width angled paths with their own obstacle plans, and a shared rejoin.

const SEED := 20251206

var _main: MainGame
var _segments: SegmentManager
var _stairs: Stairs
var _spawner: ObstacleSpawner
var _stepping: Stepping
var _lanes: Lanes
var _shrine: Shrine
var _remains: RemainsManager
var _player: Node3D

var _lines: PackedStringArray = []
var _failed := false
var _rejoin_steps: Dictionary = {}
var _split_landings: Dictionary = {}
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
	_player = _main.get_node("Player") as Node3D
	_shrine.auto_activate_skipped_shrine = false
	await _reset_run()
	_expect(_segments.is_split_enabled(), "split is not enabled by default")
	_expect(_segments.has_split(), "no split was planned")
	if not _segments.has_split():
		_finish()
		return
	_check_plan()
	_check_choice_rules()
	await _check_debug_teleports()
	await _check_debug_walk_through()
	_check_visuals_before_choice()
	await _check_stepping_entry()
	await _check_side(0, 0, 0.0)
	await _check_side(1, 2, 0.0)
	await _check_checkpoint_reset()
	_check_rejoin_same_step()
	_finish()

# --- Helpers --------------------------------------------------------------

func _reset_run() -> void:
	_segments.stream_all_content_for_debug = false
	# Move out of any split range before the rebuild: SegmentManager commits the
	# split when the player is already past its landing.
	_place(0)
	_spawner.debug_prepare_run(SEED, _spawner.first_step)
	await _wait(4)
	_place(0)
	_segments.call("_update_loaded", true)
	await _wait(2)

func _place(step: int) -> void:
	_stepping.call("prepare_restart_position", step)
	_stepping.call("set_caught", false)

func _wait(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame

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

func _path_segments(side: int) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for segment_id in _segments.get_split_path_segment_ids(side):
		var segment := _segments.get_segment_by_id(segment_id)
		if not segment.is_empty():
			result.append(segment)
	return result

# --- Plan ---------------------------------------------------------------

func _check_plan() -> void:
	var plan := _segments.get_split_plan()
	var landing := _segments.get_split_landing_step()
	var rejoin := _segments.get_split_rejoin_step()
	var turn := _segments.get_split_turn_step()
	var middle := float(landing + rejoin) * 0.5
	_expect(landing > 0 and rejoin > landing and turn > landing,
		"split landing/rejoin/turn are missing")
	_expect(absf(middle - float(Stairs.STEP_COUNT) * 0.5) <= 120.0,
		"split is not around the middle: centre %.1f" % middle)
	_expect(rejoin - landing - 1 >= 30 and rejoin - landing - 1 <= 40,
		"split path is not 30-40 steps: %d" % (rejoin - landing - 1))
	_expect(absf(_segments.get_split_angle_degrees() - 35.0) <= 0.5,
		"split angle is not about 35 degrees")
	_expect(absf(float(plan.get("angle_degrees", 0.0)) - 35.0) <= 0.5,
		"exported split angle mismatch")
	# Exactly one split landing and four path segments.
	var split_landings := 0
	var path_count := 0
	for segment in _segments.get_segments():
		if str(segment["kind"]) == "split_landing":
			split_landings += 1
		if str(segment["kind"]) == "split_path":
			path_count += 1
	_expect(split_landings == 1, "expected exactly one split landing, got %d"
		% split_landings)
	_expect(path_count == 4, "expected four split path segments, got %d"
		% path_count)
	# Both paths cover the same step range.
	var left := _path_segments(0)
	var right := _path_segments(1)
	_expect(left.size() == 2 and right.size() == 2,
		"split paths do not each have two stretches")
	if left.size() == 2 and right.size() == 2:
		for i in 2:
			_expect(int(left[i]["start"]) == int(right[i]["start"]) \
				and int(left[i]["end"]) == int(right[i]["end"]),
				"path stretches %d cover different step ranges" % i)
		_expect(int(left[1]["landing"]) == turn \
			and int(right[1]["landing"]) == turn,
			"turn landing is not shared by both paths")
		_expect(absf(absf(_segments.get_turn_delta_degrees(
			int(left[1]["index"]))) - 70.0) <= 0.5,
			"path turn landing is not a 70 degree turn")
		_expect(absf(_segments.get_turn_delta_degrees(
			int(left[0]["index"]))) < 0.001,
			"archway entry is not a snap target")
	# Wide split and rejoin landings.
	var landing_root := _segments.get_segment_root(
		int(_segments.get_segment_by_id("split_00")["index"])) \
		if not _segments.get_segment_by_id("split_00").is_empty() else null
	_expect(landing_root != null, "no split landing root")
	if landing_root:
		var platform := landing_root.get_node_or_null("LandingPlatform") \
			as MeshInstance3D
		_expect(platform != null and platform.mesh is BoxMesh \
			and (platform.mesh as BoxMesh).size.x \
				>= _segments.split_landing_width - 0.001,
			"split landing is not wide enough")
		_expect(landing_root.get_node_or_null("SplitBeamL") != null \
			and landing_root.get_node_or_null("SplitBeamR") != null,
			"split landing does not have two archways")
	var after_segment: Dictionary = {}
	for segment in _segments.get_segments():
		if int(segment["landing"]) == rejoin:
			after_segment = segment
			break
	_expect(not after_segment.is_empty(), "no segment lands on the rejoin step")
	if not after_segment.is_empty():
		_expect(absf(float(after_segment.get("landing_width", 0.0)) \
			- _segments.split_rejoin_landing_width) < 0.001,
			"rejoin landing is not the shared wide landing")
	_expect(_stairs.is_step_hidden(landing),
		"split landing still uses a stair")
	_expect(_stairs.is_step_hidden(turn),
		"turn landing still uses a stair")
	# The save shrine is far away.
	var save_steps := _shrine.get_save_shrine_steps()
	for save_step in save_steps:
		_expect(save_step < landing - _segments.split_save_shrine_clearance \
			or save_step > rejoin + _segments.split_save_shrine_clearance,
			"split is too close to save shrine %d" % save_step)
	_split_landings[0] = landing
	_split_landings[1] = landing
	_rejoin_steps[0] = rejoin
	_rejoin_steps[1] = rejoin
	_lines.append("INFO split landing=%d turn=%d rejoin=%d angle=%.1f" % [
		landing, turn, rejoin, _segments.get_split_angle_degrees()])

func _check_choice_rules() -> void:
	_expect(int(_segments.call("_choice_from_lane_look", 0, 0.0)) == 0,
		"left lane does not choose the left path")
	_expect(int(_segments.call("_choice_from_lane_look", 2, 0.0)) == 1,
		"right lane does not choose the right path")
	_expect(int(_segments.call("_choice_from_lane_look", 1, 30.0)) == 0,
		"looking left from centre does not choose left")
	_expect(int(_segments.call("_choice_from_lane_look", 1, -30.0)) == 1,
		"looking right from centre does not choose right")
	_expect(int(_segments.call("_choice_from_lane_look", 1, 0.0)) == 0,
		"centre + straight does not default to left")

func _key_event(keycode: int) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = keycode
	event.physical_keycode = keycode
	event.pressed = true
	return event

## Walk one real stair with the normal input path. Returns true when the step
## count advanced.
func _walk_one(lane: int) -> bool:
	_lanes.set_aim_lane(lane)
	var guard := 0
	while int(_stepping.call("get_state")) != 0 and guard < 90:
		await _wait(1)
		guard += 1
	var before := int(_main.call("get_step_count"))
	_stepping.call("request_step", _walk_foot, false)
	_walk_foot = 1 - _walk_foot
	await _wait(30)
	if int(_main.call("get_step_count")) == before:
		await _wait(30)
	return int(_main.call("get_step_count")) > before

## Real steps from three before the landing through the archway. The split must
## arm on the landing and commit the lane's side on the next step.
func _walk_through_split(lane: int, side: int, label: String) -> void:
	var landing := _segments.get_split_landing_step()
	_walk_foot = 0
	_lanes.set_current_lane(lane)
	_lanes.set_aim_lane(lane)
	_lanes.set_look_yaw_degrees(0.0)
	var guard := 0
	while int(_main.call("get_step_count")) < landing and guard < 10:
		guard += 1
		if not await _walk_one(lane):
			_expect(false, "%s: could not reach the split landing" % label)
			return
	_expect(int(_main.call("get_step_count")) == landing,
		"%s: walk stopped at %d instead of the landing" % [
			label, int(_main.call("get_step_count"))])
	_expect(_segments.is_split_pending(),
		"%s: split did not arm on the landing" % label)
	if not await _walk_one(lane):
		_expect(false, "%s: could not step through the archway" % label)
		return
	_expect(_segments.get_split_choice() == side \
		and _segments.is_split_committed(),
		"%s: walked through without choosing side %d (choice=%d)" % [
			label, side, _segments.get_split_choice()])

## Use the real Arrow Right shortcut, then real steps, for both sides: once
## from a fresh split and once after choosing a side and resetting it with the
## same shortcut.
func _check_debug_walk_through() -> void:
	var debug := _main.get_node("DebugTools")
	var right := _key_event(KEY_RIGHT)
	for side in [0, 1]:
		var lane := 0 if side == 0 else 2
		# Fresh run: Arrow Right itself must leave a choosable split.
		await _reset_run()
		_expect(int(_main.call("get_step_count")) == 0,
			"debug walk test did not start at the bottom")
		_expect(bool(debug.call("_handle_teleport", right)),
			"Arrow Right was not handled for the fresh walk")
		await _wait(3)
		_expect(int(_main.call("get_step_count")) \
			== _segments.get_split_landing_step() - 3,
			"Arrow Right did not land before the split for the fresh walk")
		_expect(not _segments.is_split_committed(),
			"fresh Arrow Right committed the split")
		await _walk_through_split(lane, side, "fresh Arrow Right side %d" % side)
		# Chosen run: choosing then Arrow Right from the bottom resets the split.
		await _reset_run()
		_segments.debug_choose_split_side(side)
		await _wait(1)
		_expect(_segments.is_split_committed(),
			"setup split was not committed for side %d" % side)
		_place(0)
		await _wait(1)
		_expect(bool(debug.call("_handle_teleport", right)),
			"Arrow Right was not handled for the reset walk")
		await _wait(3)
		_expect(int(_main.call("get_step_count")) \
			== _segments.get_split_landing_step() - 3,
			"Arrow Right did not land before the split for the reset walk")
		_expect(not _segments.is_split_committed(),
			"Arrow Right did not reset the chosen split")
		_expect(_segments.get_split_preview_count() > 0,
			"Arrow Right reset left no split previews")
		await _walk_through_split(lane, side,
			"reset Arrow Right side %d" % side)
	await _reset_run()

## Arrow Left/Right jump to the previous/next split, three steps before its
## landing, and re-open a chosen split so both archways can be picked again.
func _check_debug_teleports() -> void:
	await _reset_run()
	if not _segments.has_split():
		return
	var landing := _segments.get_split_landing_step()
	var target := maxi(0, landing - 3)
	var debug := _main.get_node("DebugTools")
	var label := _main.get_node("UI/TeleportText") as Label
	var right := _key_event(KEY_RIGHT)
	var left := _key_event(KEY_LEFT)
	_expect(bool(debug.call("_handle_teleport", right)),
		"Arrow Right split teleport was not handled")
	await _wait(2)
	_expect(int(_main.call("get_step_count")) == target,
		"Arrow Right landed at %d instead of split target %d"
		% [int(_main.call("get_step_count")), target])
	_expect(label.text == "Teleported to split 1 (step %d)" % target,
		"split teleport message is wrong: %s" % label.text)
	# At the only split's target, Right stays and Left stays on the first split.
	debug.call("_handle_teleport", right)
	await _wait(1)
	_expect(int(_main.call("get_step_count")) == target,
		"Arrow Right moved past the last split")
	debug.call("_handle_teleport", left)
	await _wait(1)
	_expect(int(_main.call("get_step_count")) == target,
		"Arrow Left moved before the first split")
	debug.call("refresh")
	var panel_node := _main.get_node("UI/DebugPanel") as Control
	panel_node.visible = true
	debug.call("refresh")
	var panel := _main.get_node("UI/DebugPanel/DebugLabel") as Label
	_expect(panel.text.contains(
		"Arrow Left/Right: previous/next split (-3)"),
		"debug panel is missing the split teleport row")
	# Choose a side, walk past the split, then go back: the split must reset.
	_place(landing)
	_lanes.set_current_lane(0)
	_lanes.set_aim_lane(0)
	_lanes.set_look_yaw_degrees(0.0)
	_segments.call("_on_step_taken", landing)
	_segments.resolve_split_step(landing, landing + 1, 0, 0.0)
	_expect(_segments.is_split_committed(),
		"split did not commit before the debug reset test")
	_segments.stream_all_content_for_debug = true
	_segments.call("_update_loaded", true)
	await _wait(2)
	_place(_segments.get_split_rejoin_step() + 5)
	await _wait(1)
	var stamina := _main.get_node("Stamina") as Stamina
	var darkness := _main.get_node("DarknessLayer") as Darkness
	var upgrades := _main.get_node("Upgrades") as Upgrades
	var trinkets := _main.get_node("TrinketManager") as TrinketManager
	stamina.set("_stamina", 12.0)
	darkness.set("_darkness", 0.5)
	var items_before := upgrades.active_items.size()
	_expect(trinkets.debug_equip("old_compass"),
		"could not equip a trinket for the teleport test")
	var trinket_before := trinkets.get_trinket(0)
	debug.call("_handle_teleport", left)
	await _wait(3)
	_expect(int(_main.call("get_step_count")) == target,
		"Arrow Left did not return to split target %d" % target)
	_expect(not _segments.is_split_committed(),
		"split stayed committed after the debug teleport")
	_expect(_segments.get_split_choice() == -1,
		"split choice survived the debug teleport")
	_expect(_segments.get_split_preview_count() > 0,
		"split previews were not restored after the debug teleport")
	for side: int in [0, 1]:
		for stretch in 2:
			_expect(_segments.get_split_path_root(side, stretch) != null,
				"split path %d/%d missing after reset" % [side, stretch])
	var loaded := _segments.get_loaded_segment_indices()
	for side: int in [0, 1]:
		var ids := _segments.get_split_path_segment_ids(side)
		for stretch in mini(ids.size(), 2):
			var index := int(_segments.get_segment_by_id(
				ids[stretch])["index"])
			_expect(loaded.has(index),
				"split path %d/%d is not loaded after reset" % [side, stretch])
			_expect(_segments.get_split_path_root(side, stretch)
				.is_inside_tree(),
				"split path %d/%d is not shown after reset" % [side, stretch])
	var first_step := landing + 1
	var step_node := _stairs.get_step_node(first_step)
	_expect(step_node != null and step_node.get_parent() == _stairs \
		and _stairs.is_step_hidden(first_step),
		"chosen split steps stayed installed after reset")
	_expect(_spawner.get_committed_split_entries().is_empty(),
		"old split obstacles survived the debug reset")
	_expect(absf(stamina.get_stamina_value() \
		- stamina.get_effective_max_stamina()) < 0.01,
		"split teleport did not reset stamina")
	_expect(absf(darkness.get_darkness_level()) < 0.001,
		"split teleport did not reset darkness")
	_expect(upgrades.active_items.size() == items_before,
		"split teleport lost items")
	_expect(trinkets.get_trinket(0) == trinket_before,
		"split teleport lost the trinket")
	trinkets.reset_run()
	_segments.stream_all_content_for_debug = false
	await _reset_run()

func _check_visuals_before_choice() -> void:
	var plan := _segments.get_split_plan()
	var landing := _segments.get_split_landing_step()
	var rejoin := _segments.get_split_rejoin_step()
	_expect(_segments.get_split_preview_count() > 0,
		"no visual-only path meshes exist before the choice")
	_expect(not _segments.is_split_committed(), "split committed too early")
	# Both paths' visuals exist but the global steps are not installed.
	for side in [0, 1]:
		var roots := _path_segments(side)
		_expect(roots.size() == 2, "missing visual path %d" % side)
		for step in [landing + 1, landing + 5, rejoin - 2]:
			var node := _stairs.get_step_node(step)
			_expect(node != null, "missing global step %d" % step)
			_expect(node != null and node.get_parent() == _stairs,
				"split step %d is walkable before the choice" % step)
			_expect(_stairs.is_step_hidden(step),
				"split step %d is visible before the choice" % step)
	# The two paths never overlap while both are drawn.
	var min_separation := INF
	var min_step := 0
	for step in range(landing + 1, rejoin):
		var left := _segments.get_split_step_world(0, step)
		var right := _segments.get_split_step_world(1, step)
		var separation := Vector2(left.x - right.x, left.z - right.z).length()
		if separation < min_separation:
			min_separation = separation
			min_step = step
	_expect(min_separation >= Stairs.STEP_WIDTH - 0.001,
		"split paths overlap at step %d (%.3f m apart)" % [
			min_step, min_separation])
	# The wide rejoin landing covers both path ends.
	var after_origin: Vector3 = plan.get("after_origin", Vector3.ZERO)
	var end_left := _segments.get_split_step_world(0, rejoin - 1)
	var end_right := _segments.get_split_step_world(1, rejoin - 1)
	for end in [end_left, end_right]:
		var offset := Vector2(end.x - after_origin.x,
			end.z - after_origin.z).length()
		_expect(offset < _segments.split_rejoin_landing_width * 0.5,
			"path end is %.2f m outside the rejoin landing" % offset)
	# Global obstacles and content never live on split steps.
	for entry in _spawner.get_plan_entries():
		if int(entry.get("split_side", -1)) >= 0:
			continue
		var step := int(entry["step"])
		_expect(step < landing or step > rejoin,
			"global obstacle %d inside the split range" % step)
	for obstacle in _spawner.get_spawned():
		if int(obstacle.get_meta("split_side", -1)) >= 0:
			continue
		_expect(obstacle.step_number < landing \
			or obstacle.step_number > rejoin,
			"global obstacle %d inside the split range" % obstacle.step_number)

# --- Side ----------------------------------------------------------------

## Walk through an archway with the real Stepping path, not just the resolver.
func _check_stepping_entry() -> void:
	await _reset_run()
	if not _segments.has_split():
		return
	var landing := _segments.get_split_landing_step()
	_place(landing)
	_lanes.set_current_lane(0)
	_lanes.set_aim_lane(0)
	_lanes.set_look_yaw_degrees(0.0)
	_stepping.call("request_step", 0, false)
	await _wait(26)
	_expect(int(_main.call("get_step_count")) == landing + 1,
		"real step through the archway landed at %d"
		% int(_main.call("get_step_count")))
	_expect(_segments.get_split_choice() == 0,
		"real step did not commit the left split path")
	_expect(int(_stepping.call("get_state")) == 0,
		"stepping did not settle after the archway step")
	await _reset_run()
	landing = _segments.get_split_landing_step()
	_place(landing)
	_lanes.set_current_lane(2)
	_lanes.set_aim_lane(2)
	_lanes.set_look_yaw_degrees(0.0)
	_stepping.call("request_step", 0, false)
	await _wait(26)
	_expect(_segments.get_split_choice() == 1,
		"real step did not commit the right split path")

func _check_side(side: int, lane: int, yaw: float) -> void:
	print("verify_split: side %d start" % side)
	await _reset_run()
	if not _segments.has_split():
		_expect(false, "split disappeared before side %d" % side)
		return
	var landing := _segments.get_split_landing_step()
	var rejoin := _segments.get_split_rejoin_step()
	var turn := _segments.get_split_turn_step()
	var other := 1 - side
	var safe_side := _segments.get_split_safe_side()
	var risky_reward := str(_segments.get_split_plan().get("risky_reward", ""))
	_place(landing)
	await _wait(1)
	_segments.call("_update_loaded", true)
	_lanes.set_current_lane(lane)
	_lanes.set_look_yaw_degrees(yaw)
	# Landing: the archway for the pending choice brightens.
	_segments.call("_on_step_taken", landing)
	_expect(_segments.is_split_pending(), "split landing did not arm the choice")
	_expect(_segments.get_split_arch_energy(side) > 0.0,
		"chosen archway did not brighten")
	_expect(_segments.get_split_arch_energy(other) <= 0.001,
		"unchosen archway brightened")
	# Choice through the archway.
	var resolution := _segments.resolve_split_step(landing, landing + 1,
		lane, yaw)
	_expect(not resolution.is_empty(), "archway step did not resolve the split")
	if not resolution.is_empty():
		_expect(int(resolution["side"]) == side,
			"lane/look chose side %d instead of %d" % [
				int(resolution["side"]), side])
	_expect(_segments.get_split_choice() == side,
		"split choice was not committed")
	_expect(_segments.is_split_committed(), "split is not committed")
	_expect(_segments.get_split_preview_count() == 0,
		"visual-only path meshes survived the choice")
	for stretch in 2:
		_expect(_segments.get_split_path_root(other, stretch) == null,
			"unchosen path stretch %d still has visuals" % stretch)
	# Load every normal segment plus the chosen path to inspect content.
	_segments.stream_all_content_for_debug = true
	_segments.call("_update_loaded", true)
	await _wait(4)
	# Installed steps sit on the chosen path's geometry.
	var left := _path_segments(side)
	_expect(left.size() == 2, "chosen path does not have two stretches")
	if left.size() == 2:
		for step in range(landing + 1, rejoin):
			var node := _stairs.get_step_node(step)
			var local := _segments.get_split_step_local(side, step)
			var expected_segment := left[0] if step < turn else left[1]
			_expect(node != null, "chosen step %d is missing" % step)
			if node == null:
				continue
			_expect(node.get_parent() == _segments.get_split_path_root(
				side, 0 if step < turn else 1),
				"chosen step %d is not owned by its path root" % step)
			_expect(node.position.distance_to(local) < 0.001,
				"chosen step %d is %.4f m off its planned position" % [
					step, node.position.distance_to(local)])
			_expect(_segments.get_step_segment_id(step) \
				== str(expected_segment["id"]),
				"step %d does not resolve to the chosen path" % step)
			var mapped := _segments.get_world().transform \
				* _segments.get_split_step_world(side, step)
			_expect(mapped.distance_to(node.global_position) < 0.001,
				"chosen step %d is %.4f m off its world geometry" % [
					step, mapped.distance_to(node.global_position)])
	_expect(_stairs.is_step_hidden(turn),
		"turn landing uses a stair instead of a platform")
	# The World target is exact from every lane, on both stretches.
	var world := _segments.get_world()
	for step in range(landing + 1, rejoin):
		var target := _segments.get_split_world_target(side,
			0 if step < turn else 1)
		for test_lane in 3:
			_place(step)
			_lanes.set_current_lane(test_lane)
			_player.position.x = _lanes.get_start_position().x \
				+ _lanes.lane_offset(test_lane)
			_segments.sync_to_step(step)
			var origin_error := world.transform.origin.distance_to(
				target.origin)
			var basis_error := world.transform.basis \
				.get_rotation_quaternion().angle_to(
					target.basis.get_rotation_quaternion())
			_expect(origin_error < 0.001 and absf(basis_error) < 0.001,
				"World missed split target at step %d lane %d (%.5f m)"
				% [step, test_lane, origin_error])
	# Obstacles belong to the chosen path and stay next to their stairs.
	var allowed_types := _segments.split_safe_obstacle_types \
		if side == safe_side else _segments.split_risky_obstacle_types
	var obstacle_count := 0
	for obstacle in _spawner.get_spawned():
		if obstacle.step_number <= landing \
				or obstacle.step_number >= rejoin:
			continue
		obstacle_count += 1
		_expect(int(obstacle.get_meta("split_side", -1)) == side,
			"obstacle %d belongs to the wrong path" % obstacle.step_number)
		var type_name := str(obstacle.scene_file_path).get_file().get_basename()
		_expect(allowed_types.has(type_name),
			"obstacle %s is not allowed on this path" % type_name)
		if type_name == "small_sliding_rock":
			# Idle sliding rocks live at the obstacle origin until they launch;
			# their planned step is checked above.
			continue
		# Wake the obstacle up so its animated detail is at its rest pose before
		# measuring. Far-away obstacles are intentionally not positioned yet.
		_place(maxi(landing + 1, obstacle.step_number - 2))
		await _wait(2)
		var step_node := _stairs.get_step_node(obstacle.step_number)
		if step_node == null:
			continue
		var closest := INF
		var stack: Array[Node] = obstacle.get_children()
		while not stack.is_empty():
			var node: Node = stack.pop_back()
			for child in node.get_children():
				stack.append(child)
			if node is Node3D:
				var offset := Vector2(
					(node as Node3D).global_position.x \
						- step_node.global_position.x,
					(node as Node3D).global_position.z \
						- step_node.global_position.z)
				closest = minf(closest, offset.length())
		if closest < INF:
			var tolerance := 3.0
			if type_name == "swinging_boulder":
				tolerance = 5.5
			elif type_name == "falling_rock":
				tolerance = 4.5
			elif type_name == "wind_gust":
				tolerance = 3.5
			_expect(closest < tolerance,
				"obstacle %d content is %.2f m from its stairs" % [
					obstacle.step_number, closest])
	_expect(obstacle_count > 0, "chosen path has no obstacles")
	# Reward at the end of the path.
	var items_before := (_main.get_node("Upgrades") as Upgrades) \
		.active_items.size()
	_place(rejoin - 1)
	await _wait(3)
	var reward := _segments.get_split_reward()
	_expect(not reward.is_empty(), "chosen path has no end reward")
	var expected_reward := "rest" if side == safe_side else risky_reward
	_expect(str(reward.get("type", "")) == expected_reward,
		"path reward is %s instead of %s" % [
			str(reward.get("type", "")), expected_reward])
	_expect(_segments.is_split_reward_used(),
		"end reward was not collected")
	var items_after := (_main.get_node("Upgrades") as Upgrades) \
		.active_items.size()
	if expected_reward == "treasure":
		_expect(items_after == items_before + 1,
			"treasure did not add exactly one item")
	# Rejoin landing is the same step and the shared segment's landing.
	_place(rejoin)
	_segments.sync_to_step(rejoin)
	await _wait(1)
	var rejoin_id := _segments.get_step_segment_id(rejoin)
	_expect(not rejoin_id.is_empty(), "rejoin step has no segment")
	var rejoin_segment := _segments.get_segment_by_id(rejoin_id)
	if not rejoin_segment.is_empty():
		_expect(int(rejoin_segment["landing"]) == rejoin,
			"rejoin step is not a landing")
		_expect(str(rejoin_segment["kind"]) == "normal",
			"rejoin step is not on the shared route")
	_expect(_rejoin_steps.get(side, -1) == rejoin,
		"rejoin step changed between paths")
	_rejoin_steps[side] = rejoin
	# The turn landing and the rejoin landing animate their world rotation.
	_place(turn - 1)
	_segments.call("_sync_world_for_step", turn - 1, false)
	_segments.call("_on_step_taken", turn)
	_expect(_segments.is_turning(),
		"turn landing rotation was not animated")
	var guard := 0
	while _segments.is_turning() and guard < 180:
		await _wait(1)
		guard += 1
	_expect(not _segments.is_turning(),
		"turn landing rotation did not finish")
	_expect_world_matches(_segments.get_split_world_target(side, 1),
		"turn landing")
	_place(rejoin - 1)
	_segments.call("_sync_world_for_step", rejoin - 1, false)
	_segments.call("_on_step_taken", rejoin)
	_expect(_segments.is_turning(),
		"rejoin rotation was not animated")
	guard = 0
	while _segments.is_turning() and guard < 180:
		await _wait(1)
		guard += 1
	_expect(not _segments.is_turning(), "rejoin rotation did not finish")
	_expect_world_matches(_segments.get_world_target(int(
		rejoin_segment.get("index", -1))), "rejoin landing")
	# Knockbacks stop at the split landing (never cross it).
	_place(landing + 5)
	_main.call("apply_hit", 100, 0.0, true)
	_expect(int(_main.call("get_step_count")) == landing,
		"knockback crossed the split landing (landed %d)"
		% int(_main.call("get_step_count")))
	_place(landing + 1)
	_main.call("apply_hit", 100, 0.0, true)
	_expect(int(_main.call("get_step_count")) == landing,
		"knockback from the first path step crossed the split landing")
	_place(turn + 3)
	_main.call("apply_hit", 100, 0.0, true)
	_expect(int(_main.call("get_step_count")) == turn,
		"knockback crossed the turn landing (landed %d)"
		% int(_main.call("get_step_count")))
	# No shrines or remains inside the paths.
	for shrine_step in _shrine.get_shrine_steps():
		_expect(shrine_step < landing or shrine_step > rejoin,
			"shrine %d is inside the split paths" % shrine_step)
	for site in _remains.get_sites():
		_expect(int(site["step"]) < landing - 5 \
			or int(site["step"]) > rejoin + 5,
			"remain %d is inside the split paths" % int(site["step"]))
	# Obstacle plan sanity for both sides (safe types vs risky density).
	var safe_entries := _spawner.get_split_plan_entries(safe_side)
	var risky_entries := _spawner.get_split_plan_entries(1 - safe_side)
	_expect(risky_entries.size() >= safe_entries.size(),
		"risky path is not at least as dense as the safe path")
	for entry in safe_entries:
		var type_name := str(entry["scene_path"]).get_file().get_basename()
		_expect(_segments.split_safe_obstacle_types.has(type_name),
			"safe path planned a non-step obstacle %s" % type_name)
	_lines.append("INFO side %d lane %d: safe=%d obstacles=%d reward=%s"
		% [side, lane, safe_entries.size(), obstacle_count, expected_reward])
	print("verify_split: side %d done" % side)

func _check_rejoin_same_step() -> void:
	if _rejoin_steps.size() < 2:
		return
	_expect(int(_rejoin_steps[0]) == int(_rejoin_steps[1]),
		"the two paths rejoin on different steps")
	_expect(int(_split_landings[0]) == int(_split_landings[1]),
		"the two paths start on different landings")

## A death after the split restarts from the save shrine before it: the split
## must go back to its visual-only state and be choosable again.
func _check_checkpoint_reset() -> void:
	await _reset_run()
	if not _segments.has_split():
		_expect(false, "split missing for the checkpoint reset test")
		return
	var landing := _segments.get_split_landing_step()
	var save_step := 470
	if save_step >= landing:
		# The configured save shrine is not before the split in this layout.
		return
	_place(landing)
	_lanes.set_current_lane(0)
	_lanes.set_look_yaw_degrees(0.0)
	_segments.call("_on_step_taken", landing)
	_segments.resolve_split_step(landing, landing + 1, 0, 0.0)
	_segments.stream_all_content_for_debug = true
	_segments.call("_update_loaded", true)
	await _wait(2)
	_expect(_segments.get_split_choice() == 0,
		"split did not commit before the checkpoint reset test")
	_place(save_step)
	_main.call("_on_checkpoint_restart", save_step)
	await _wait(6)
	_expect(_segments.get_split_choice() == -1,
		"checkpoint restart kept a stale split choice")
	_expect(not _segments.is_split_committed(),
		"checkpoint restart kept the split committed")
	_expect(_segments.get_split_preview_count() > 0,
		"checkpoint restart did not restore the visual-only paths")
	for side: int in [0, 1]:
		for stretch in 2:
			_expect(_segments.get_split_path_root(side, stretch) != null,
				"checkpoint restart left path %d/%d missing" % [side, stretch])
	var preview_step := landing + 2
	var node := _stairs.get_step_node(preview_step)
	_expect(node != null and node.get_parent() == _stairs \
		and _stairs.is_step_hidden(preview_step),
		"checkpoint restart left split steps installed")
	_expect(_spawner.get_committed_split_entries().is_empty(),
		"checkpoint restart kept old split obstacles in the plan")
	# Re-enter through the other archway.
	_place(landing)
	_lanes.set_current_lane(2)
	_lanes.set_look_yaw_degrees(0.0)
	_segments.call("_on_step_taken", landing)
	var resolution := _segments.resolve_split_step(landing, landing + 1, 2, 0.0)
	_expect(not resolution.is_empty(), "split could not be re-entered after reset")
	if not resolution.is_empty():
		_expect(int(resolution["side"]) == 1,
			"re-entered the wrong split side after reset")
	_expect(_segments.get_split_choice() == 1,
		"split choice not committed after reset")
	for stretch in 2:
		_expect(_segments.get_split_path_root(0, stretch) == null,
			"old path visuals survived the reset")
	_lines.append("INFO checkpoint reset at %d restored the split" % save_step)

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
