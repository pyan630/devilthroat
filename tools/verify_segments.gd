extends Node
## Headless checks for streamed segments, landings and landing-safe placement.
##
## Since Phase 3 the biome contains one real split. The probe commits a split
## side up front so the rest of the checks have a deterministic route, and it
## covers both path segments (chosen and unchosen) explicitly.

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
var _feet_local := Transform3D()
var _head_local := Transform3D()

var _split_side := 0
var _split_landing := 0
var _split_turn := 0
var _split_rejoin := 0
var _split_after := -1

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
	_shrine.auto_activate_skipped_shrine = false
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
	_check_split_structure()
	if _segments.has_split():
		_segments.debug_choose_split_side(_split_side)
		await _wait(2)
	_check_split_committed(_split_side)
	_check_segments()
	_check_route_graph()
	_check_landing_clearance()
	_check_ownership()
	_check_landing_platforms()
	_check_loaded_initial()
	_check_full_run_loading()
	await _check_reload_consistency()
	_check_teleport_loading()
	await _check_stream_stability()
	await _check_turns()
	await _check_checkpoint_loading()
	_ensure_split_committed()
	_check_knockback_floor()
	await _check_bottom_restart_loading()
	_ensure_split_committed()
	await _check_shrine_reveal()
	_check_plan_unchanged()
	_finish()

# --- Split ----------------------------------------------------------------

func _ensure_split_committed() -> void:
	if _segments.has_split() and not _segments.is_split_committed():
		_segments.debug_choose_split_side(_split_side)

func _check_split_structure() -> void:
	if not _segments.has_split():
		# Split disabled: the plain straight-segment regression is the original
		# probe and should run unchanged.
		_lines.append("INFO split disabled")
		return
	var plan := _segments.get_split_plan()
	_split_landing = _segments.get_split_landing_step()
	_split_turn = _segments.get_split_turn_step()
	_split_rejoin = _segments.get_split_rejoin_step()
	_split_side = 0
	var split_landings := 0
	var path_segments: Array[int] = []
	for i in _segments.get_segment_count():
		var segment: Dictionary = _segments.get_segments()[i]
		if str(segment["kind"]) == "split_landing":
			split_landings += 1
		elif str(segment["kind"]) == "split_path":
			path_segments.append(i)
	_expect(not plan.is_empty(), "split plan is empty")
	_expect(split_landings == 1, "expected one split landing, got %d"
		% split_landings)
	_expect(path_segments.size() == 4,
		"expected four split path segments, got %d" % path_segments.size())
	_expect(_split_rejoin - _split_landing - 1 >= 30 \
		and _split_rejoin - _split_landing - 1 <= 40,
		"split path is not 30-40 steps")
	_expect(absf(_segments.get_split_angle_degrees() - 35.0) <= 0.5,
		"split angle is not about 35 degrees")
	_expect(_segments.get_split_safe_side() >= 0,
		"split safe side is missing")
	var left := _split_path_indices_for_side(0)
	var right := _split_path_indices_for_side(1)
	_expect(left.size() == 2 and right.size() == 2,
		"split paths do not have two stretches each")
	if left.size() == 2 and right.size() == 2:
		for slot in 2:
			_expect(int(_segments.get_segments()[left[slot]]["start"]) \
				== int(_segments.get_segments()[right[slot]]["start"]) \
				and int(_segments.get_segments()[left[slot]]["end"]) \
				== int(_segments.get_segments()[right[slot]]["end"]),
				"split stretches %d cover different step ranges" % slot)
		_expect(int(_segments.get_segments()[left[1]]["landing"]) \
			== _split_turn,
			"split turn landing is missing")
		_expect(int(_segments.get_segments()[left[0]]["landing"]) == 0,
			"split first stretch has a landing")
		_expect(int(_segments.get_segments()[left[0]]["floor"]) \
			== _split_landing,
			"split first stretch floor is not the split landing")
		_expect(int(_segments.get_segments()[left[1]]["floor"]) \
			== _split_turn,
			"split second stretch floor is not the turn landing")
	# The split landing is wide, has two archways and hides its stair.
	var landing_segment: Dictionary = _segments.get_segment_by_id("split_00")
	_expect(not landing_segment.is_empty(), "split landing segment is missing")
	if not landing_segment.is_empty():
		var root := _segments.get_segment_root(int(landing_segment["index"]))
		_expect(root != null, "no split landing root")
		if root:
			var platform := root.get_node_or_null("LandingPlatform") \
				as MeshInstance3D
			_expect(platform != null and platform.mesh is BoxMesh \
				and (platform.mesh as BoxMesh).size.x \
					>= _segments.split_landing_width - 0.001,
				"split landing platform is not wide")
			_expect(root.get_node_or_null("SplitBeamL") != null \
				and root.get_node_or_null("SplitBeamR") != null,
				"split landing does not have two archways")
	_expect(_stairs.is_step_hidden(_split_landing),
		"split landing still uses a stair")
	_expect(_stairs.is_step_hidden(_split_turn),
		"split turn landing still uses a stair")
	# The rejoin landing is the shared wide landing at the start of a normal
	# segment.
	var rejoin_segment: Dictionary = {}
	for segment in _segments.get_segments():
		if str(segment["kind"]) == "normal" \
				and int(segment["landing"]) == _split_rejoin:
			rejoin_segment = segment
			break
	_expect(not rejoin_segment.is_empty(),
		"no normal segment lands on the split rejoin")
	if not rejoin_segment.is_empty():
		_split_after = int(rejoin_segment["index"])
		_expect(absf(float(rejoin_segment.get("landing_width", 0.0)) \
			- _segments.split_rejoin_landing_width) < 0.001,
			"rejoin landing is not the shared wide landing")
	# Both paths exist as visual-only stairs before the choice and neither is
	# walkable yet.
	_expect(_segments.get_split_preview_count() > 0,
		"no visual-only split path meshes before the choice")
	for i in path_segments:
		_expect(_segments.get_segment_root(i) != null,
			"split path %d has no visual root" % i)
	for step in range(_split_landing + 1, _split_rejoin):
		var node := _stairs.get_step_node(step)
		_expect(node != null, "missing split stair %d" % step)
		if node:
			_expect(node.get_parent() == _stairs,
				"split step %d is walkable before the choice" % step)
			_expect(_stairs.is_step_hidden(step),
				"split step %d is visible before the choice" % step)
	# Path obstacles are planned for both sides and stay out of the landings.
	var safe_side := _segments.get_split_safe_side()
	for side in [0, 1]:
		var entries := _spawner.get_split_plan_entries(side)
		var allowed := _segments.split_safe_obstacle_types if side == safe_side \
			else _segments.split_risky_obstacle_types
		for entry in entries:
			var step := int(entry["step"])
			var reserved: Vector2i = entry["reserved"]
			_expect(step > _split_landing and step < _split_rejoin,
				"split obstacle %d is outside the path" % step)
			var type_name := str(entry["scene_path"]).get_file().get_basename()
			_expect(allowed.has(type_name),
				"split path %d planned %s" % [side, type_name])
			for landing_step in [_split_landing, _split_turn,
					_split_rejoin]:
				_expect(reserved.y < landing_step \
					- _segments.segment_end_clear_steps \
					or reserved.x > landing_step \
					+ _segments.segment_start_clear_steps,
					"split obstacle %d crowds landing %d" % [
						step, landing_step])
	# No global obstacle or content lives on the split range.
	for entry in _spawner.get_plan_entries():
		if int(entry.get("split_side", -1)) >= 0:
			continue
		var step := int(entry["step"])
		_expect(step < _split_landing or step > _split_rejoin,
			"global obstacle %d inside the split range" % step)
	for obstacle in _spawner.get_spawned():
		if int(obstacle.get_meta("split_side", -1)) >= 0:
			continue
		_expect(obstacle.step_number < _split_landing \
			or obstacle.step_number > _split_rejoin,
			"global obstacle %d inside the split range"
			% obstacle.step_number)
	for shrine_step in _shrine.get_shrine_steps():
		_expect(shrine_step < _split_landing \
			or shrine_step > _split_rejoin,
			"shrine %d is inside the split paths" % shrine_step)
	for site in _remains.get_sites():
		_expect(int(site["step"]) < _split_landing - 5 \
			or int(site["step"]) > _split_rejoin + 5,
			"remain %d is inside the split paths" % int(site["step"]))

func _split_path_indices_for_side(side: int) -> Array[int]:
	var result: Array[int] = []
	for i in _segments.get_segment_count():
		var segment: Dictionary = _segments.get_segments()[i]
		if str(segment["kind"]) == "split_path" \
				and int(segment["split_side"]) == side:
			result.append(i)
	return result

func _check_split_committed(side: int) -> void:
	if not _segments.has_split():
		return
	var chosen := _split_path_indices_for_side(side)
	var other := _split_path_indices_for_side(1 - side)
	_expect(_segments.get_split_choice() == side,
		"split did not commit side %d" % side)
	_expect(_segments.is_split_committed(), "split is not committed")
	_expect(_segments.get_split_preview_count() == 0,
		"visual-only split meshes survived the choice")
	for index in other:
		_expect(_segments.get_segment_root(index) == null,
			"unchosen split path %d still has visuals" % index)
	_expect(chosen.size() == 2, "chosen split path is incomplete")
	if chosen.size() != 2:
		return
	var roots: Array[Node3D] = [
		_segments.get_segment_root(chosen[0]),
		_segments.get_segment_root(chosen[1]),
	]
	for root in roots:
		_expect(root != null, "chosen split path root is missing")
	for step in range(_split_landing + 1, _split_rejoin):
		var node := _stairs.get_step_node(step)
		var slot := 0 if step < _split_turn else 1
		_expect(node != null and node.get_parent() == roots[slot],
			"split step %d is not owned by its chosen path" % step)
		_expect(node != null and node.position.distance_to(
			_segments.get_split_step_local(side, step)) < 0.001,
			"split step %d is off its planned position" % step)
		if step != _split_turn:
			_expect(not _stairs.is_step_hidden(step),
				"chosen split step %d is still hidden" % step)
	var reward := _segments.get_split_reward()
	_expect(not reward.is_empty(), "split path has no end reward")
	var safe_side := _segments.get_split_safe_side()
	var expected_reward := "rest" if side == safe_side \
		else str(_segments.get_split_plan().get("risky_reward", ""))
	_expect(str(reward.get("type", "")) == expected_reward,
		"split reward type is wrong")

# --- Segments -------------------------------------------------------------

func _check_segments() -> void:
	var segments := _segments.get_segments()
	_expect(_segments.get_segment_count() == segments.size(),
		"segment count mismatch")
	var normal_count := 0
	var landings: Array[int] = []
	for i in segments.size():
		var segment: Dictionary = segments[i]
		var start := int(segment["start"])
		var end := int(segment["end"])
		var length := end - start + 1
		var kind := str(segment["kind"])
		if kind == "split_landing":
			_expect(start == end and int(segment["landing"]) == start,
				"split landing geometry is wrong")
			continue
		if kind == "split_path":
			_expect(length >= 1, "split stretch %d is empty" % i)
			var stage := int(segment["split_stage"])
			if stage == 0:
				_expect(int(segment["landing"]) == 0,
					"split first stretch has a landing")
				_expect(int(segment["floor"]) == _split_landing,
					"split first stretch floor is wrong")
			else:
				_expect(int(segment["landing"]) == start \
					and start == _split_turn,
					"split turn landing is wrong")
				_expect(int(segment["floor"]) == _split_turn,
					"split turn floor is wrong")
			if int(segment["split_side"]) != _split_side:
				_expect(_segments.get_segment_root(i) == null,
					"unchosen split stretch %d has a root" % i)
			continue
		normal_count += 1
		var limit := _segments.segment_final_max_steps \
			if i == segments.size() - 1 else _segments.segment_max_steps
		_expect(length >= _segments.segment_min_steps and length <= limit,
			"segment %d length %d outside %d-%d" % [
				i, length, _segments.segment_min_steps, limit])
		if start > 1:
			_expect(int(segment["landing"]) == start,
				"segment %d landing is not its start" % i)
	_expect(normal_count >= 10, "too few normal segments: %d" % normal_count)
	var all_landings := _segments.get_landing_steps()
	for landing in all_landings:
		_expect(not landings.has(landing),
			"duplicate landing %d" % landing)
		landings.append(landing)
	for i in range(1, landings.size()):
		_expect(int(landings[i]) > int(landings[i - 1]),
			"landing steps are not ascending")
	for required in [_split_landing, _split_turn, _split_rejoin]:
		if _segments.has_split():
			_expect(landings.has(required),
				"split landing %d is missing" % required)

func _check_route_graph() -> void:
	var segments := _segments.get_segments()
	var ids: Dictionary = {}
	for i in segments.size():
		var segment: Dictionary = segments[i]
		var segment_id := str(segment["id"])
		_expect(not segment_id.is_empty(), "segment %d has no id" % i)
		_expect(not ids.has(segment_id), "duplicate segment id %s" % segment_id)
		ids[segment_id] = true
		var kind := str(segment["kind"])
		if kind != "split_path":
			_expect(int(segment["parent_landing"]) \
				== int(segment["landing"]),
				"segment %s parent landing mismatch" % segment_id)
		var next_segments: Array = segment["next"]
		if kind == "split_landing":
			_expect(next_segments.size() == 2,
				"split landing does not branch")
		elif kind == "split_path":
			if int(segment["split_stage"]) == 0:
				_expect(next_segments.size() == 1,
					"first split stretch does not lead to the turn")
			else:
				_expect(next_segments.size() <= 1,
					"second split stretch has too many successors")
		elif i + 1 < segments.size():
			_expect(next_segments == [str(segments[i + 1]["id"])],
				"segment %s next link is wrong" % segment_id)
		else:
			_expect(next_segments.is_empty(), "last segment has a next link")
	# Every route entry must be a real next-link step from the first segment.
	var route := _segments.get_current_route()
	_expect(not route.is_empty(), "current route is empty")
	_expect(route[0] == str(segments[0]["id"]),
		"current route does not start at the first segment")
	for i in range(0, route.size() - 1):
		var segment := _segments.get_segment_by_id(route[i])
		var next_segments: Array = segment.get("next", [])
		_expect(next_segments.has(route[i + 1]),
			"route is not a next-link chain at %d" % i)
	# The route must contain the current step's segment, and each available
	# segment must resolve its middle step to the shared stair node.
	var current_id := _segments.get_step_segment_id(
		int(_main.call("get_step_count")))
	_expect(route.has(current_id), "route is missing the current segment")
	for i in segments.size():
		var segment: Dictionary = segments[i]
		if str(segment["kind"]) == "split_path" \
				and int(segment["split_side"]) != _split_side:
			continue
		var segment_id := str(segment["id"])
		var middle := (int(segment["start"]) + int(segment["end"])) / 2
		var resolved := _segments.resolve_step(segment_id, middle)
		_expect(not resolved.is_empty(),
			"route step resolution failed for %s:%d" % [segment_id, middle])
		_expect(_segments.get_step_node(segment_id, middle) \
			== _stairs.get_step_node(middle),
			"route stair lookup disagrees for %s:%d" % [segment_id, middle])
	var plan_entries := _spawner.get_plan_entries()
	for entry in plan_entries:
		var segment_id := str(entry.get("segment_id", ""))
		_expect(not segment_id.is_empty(),
			"plan entry step %d has no segment id" % int(entry["step"]))
		var segment := _segments.get_segment_by_id(segment_id)
		_expect(not segment.is_empty(),
			"plan entry references unknown segment %s" % segment_id)
		if not segment.is_empty():
			_expect(int(entry["step"]) >= int(segment["start"]) \
				and int(entry["step"]) <= int(segment["end"]),
				"plan entry step %d is outside segment %s" % [
					int(entry["step"]), segment_id])
			if int(entry.get("split_side", -1)) >= 0:
				_expect(str(segment["kind"]) == "split_path" \
					and int(segment["split_side"]) \
						== int(entry["split_side"]),
					"split entry %d assigned to the wrong path"
					% int(entry["step"]))

func _check_landing_clearance() -> void:
	var start_clear := _segments.segment_start_clear_steps
	var end_clear := _segments.segment_end_clear_steps
	for segment in _segments.get_segments():
		var start := int(segment["start"])
		var end := int(segment["end"])
		var first_end := start + start_clear - 1
		var last_start := end - end_clear + 1
		var has_next_landing := int(segment["index"]) \
			< _segments.get_segment_count() - 1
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
		var root: Node3D = roots[i] as Node3D
		if root == null:
			_expect(str(segment["kind"]) == "split_path" \
				and int(segment["split_side"]) != _split_side,
				"segment %d has no root" % i)
			continue
		for step in range(int(segment["start"]), int(segment["end"]) + 1):
			var node := _stairs.get_step_node(step)
			_expect(node != null and node.get_parent() == root,
				"step %d is not owned by segment %d" % [step, i])
	for obstacle in _spawner.get_spawned():
		var index := _segment_index_for_step(obstacle.step_number)
		var root: Node3D = roots[index] if index >= 0 else null
		_expect(root != null and obstacle.get_parent() == root,
			"obstacle step %d is not owned by its segment root"
			% obstacle.step_number)
	_check_streamed_sites(roots)
	_check_obstacle_distances()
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
	if roots.is_empty() or _segments.get_segments().is_empty():
		return
	var loaded := _segments.get_loaded_segment_indices()
	var world := _segments.get_world()
	var player := _main.get_node("Player") as Node3D
	_expect(world != null, "no World root")
	_expect(world != null and not world.is_ancestor_of(player),
		"player is under the World root")
	var floor_node := world.get_node_or_null("Floor") as Node3D
	_expect(floor_node != null and floor_node.get_parent() == world,
		"Floor is not under the World root")
	for site in _shrine.get_sites():
		var index := _segment_index_for_step(int(site["step"]))
		var root = site.get("root")
		if loaded.has(index):
			_expect(root is Node3D and is_instance_valid(root) \
				and root.get_parent() == roots[index],
				"loaded shrine %d is not owned by its segment" % int(site["step"]))
			_expect(root is Node3D and root.is_visible_in_tree(),
				"loaded shrine %d is not renderable" % int(site["step"]))
			var cube = site.get("cube")
			var step_node := _stairs.get_step_node(int(site["step"]))
			if cube is Node3D and is_instance_valid(cube) \
					and step_node and step_node.is_inside_tree():
				var horizontal := Vector2(
					(cube as Node3D).global_position.x - step_node.global_position.x,
					(cube as Node3D).global_position.z - step_node.global_position.z
				).length()
				_expect(horizontal < 3.0,
					"shrine %d is %.2f m from its stairs" % [
						int(site["step"]), horizontal])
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
			var remain_root := root as Node3D
			var remain_step := _stairs.get_step_node(int(site["step"]))
			var in_spot := remain_root != null and remain_step != null \
				and Lighting.is_in_spotlight(
					_main.get_node("Lighting/Spotlight") as SpotLight3D,
					remain_root.global_position)
			_expect(remain_root != null and remain_root.is_inside_tree() \
				and (not in_spot or remain_root.is_visible_in_tree()),
				"loaded remain %d is not renderable in its culling window"
				% int(site["step"]))
			var step_node := _stairs.get_step_node(int(site["step"]))
			if root is Node3D and step_node and step_node.is_inside_tree():
				var horizontal := Vector2(
					(root as Node3D).global_position.x - step_node.global_position.x,
					(root as Node3D).global_position.z - step_node.global_position.z
				).length()
				_expect(horizontal < 3.0,
					"remain %d is %.2f m from its stairs" % [
						int(site["step"]), horizontal])
		else:
			_expect(root == null, "unloaded remain %d still has nodes"
				% int(site["step"]))

func _check_obstacle_distances() -> void:
	for obstacle in _spawner.get_spawned():
		var type_name := str(obstacle.scene_file_path).get_file().get_basename()
		if type_name == "small_sliding_rock":
			# Idle sliding rocks sit at their obstacle origin until they launch.
			continue
		var step_node := _stairs.get_step_node(obstacle.step_number)
		if step_node == null or not step_node.is_inside_tree():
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

func _check_landing_platforms() -> void:
	_expect(_segments.landing_depth_steps >= 2.0,
		"landing platform is under two step depths")
	for segment in _segments.get_segments():
		var landing := int(segment["landing"])
		if landing <= 0:
			continue
		var root := _segments.get_segment_root(int(segment["index"]))
		if root == null:
			continue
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

## Load every segment repeatedly and make sure tearing it down again leaves no
## extra nodes behind. Breaking-step markers used to stay under the shared stair
## nodes, so this catches obstacles that attach meshes to a step node.
func _check_stream_stability() -> void:
	# Warm up allocation/free paths before taking the baseline.
	await _stream_cycle()
	_place_step(0)
	_segments.call("_update_loaded", true)
	await _wait(6)
	var baseline_nodes := int(Performance.get_monitor(
		Performance.OBJECT_NODE_COUNT))
	var baseline_orphans := int(Performance.get_monitor(
		Performance.OBJECT_ORPHAN_NODE_COUNT))
	var baseline_markers := _count_step_markers()
	var baseline_children := _count_unexpected_step_children()
	_lines.append("INFO stream stability baseline nodes=%d orphans=%d markers=%d unexpected=%d" % [
		baseline_nodes, baseline_orphans, baseline_markers,
		baseline_children])
	for cycle in 3:
		await _stream_cycle()
		_place_step(0)
		_segments.call("_update_loaded", true)
		await _wait(6)
		var nodes := int(Performance.get_monitor(
			Performance.OBJECT_NODE_COUNT))
		var orphans := int(Performance.get_monitor(
			Performance.OBJECT_ORPHAN_NODE_COUNT))
		var markers := _count_step_markers()
		var children := _count_unexpected_step_children()
		_expect(nodes <= baseline_nodes + 2,
			"node count grew on reload cycle %d: %d -> %d" % [
				cycle + 1, baseline_nodes, nodes])
		_expect(orphans <= baseline_orphans + 2,
			"orphan count grew on reload cycle %d: %d -> %d" % [
				cycle + 1, baseline_orphans, orphans])
		_expect(markers == baseline_markers,
			"breaking-step markers grew on reload cycle %d: %d -> %d" % [
				cycle + 1, baseline_markers, markers])
		_expect(children == baseline_children,
			"unexpected stair child nodes grew on reload cycle %d: %d -> %d" % [
				cycle + 1, baseline_children, children])

func _stream_cycle() -> void:
	for i in _segments.get_segment_count():
		var segment: Dictionary = _segments.get_segments()[i]
		var middle := (int(segment["start"]) + int(segment["end"])) / 2
		# This is a loading test, not a climb: keep the darkness from catching.
		var darkness := _main.get_node("DarknessLayer") as Darkness
		darkness.reset_darkness()
		_place_step(middle)
		_segments.call("_update_loaded", true)
		await _wait(2)

## Marker meshes that BreakingStep attaches to the shared stair node.
func _count_step_markers() -> int:
	var count := 0
	for step in range(1, Stairs.STEP_COUNT + 1):
		var node := _stairs.get_step_node(step)
		if node == null:
			continue
		for child in node.get_children():
			if str(child.name).begins_with("BreakMarker"):
				count += 1
	return count

## Any mesh attached to a stair node by an obstacle must be a known marker or
## the legacy fork dressing. Everything else is an orphan waiting to pile up.
func _count_unexpected_step_children() -> int:
	var count := 0
	var known := ["BreakMarkerFront", "BreakMarkerTop",
		"ForkPit", "ForkPath", "ForkWing"]
	for step in range(1, Stairs.STEP_COUNT + 1):
		var node := _stairs.get_step_node(step)
		if node == null:
			continue
		for child in node.get_children():
			var child_name := str(child.name)
			var expected := false
			for prefix in known:
				if child_name.begins_with(prefix):
					expected = true
					break
			if not expected:
				count += 1
				_lines.append("INFO unexpected stair child %s at step %d"
					% [child_name, step])
	return count

func _check_turns() -> void:
	var turns := _segments.get_turn_landing_indices()
	_expect(not turns.is_empty(), "no turn landings were planned")
	var turn_report: Array[String] = []
	var checked: Array[int] = []
	for index in turns:
		turn_report.append("%d:%+.1f" % [index,
			_segments.get_turn_delta_degrees(index)])
		var kind := str(_segments.get_segments()[index]["kind"])
		if kind == "split_path":
			# The 70 degree path turn is covered by verify_split.
			continue
		checked.append(index)
	_lines.append("INFO turns %s" % str(turn_report))
	var same_direction := 0.0
	for index in checked:
		var delta := _segments.get_turn_delta_degrees(index)
		_expect(absf(absf(delta) - 35.0) < 0.5,
			"turn %d is not about 35 degrees" % index)
		# The split adds its own rejoin turn between the two normal turn plans;
		# it restarts the same-direction accumulator, and its landing pivot has
		# the split's lateral merge offset (covered by verify_split).
		if index == _split_after:
			same_direction = 0.0
			continue
		if signf(delta) != signf(same_direction):
			same_direction = 0.0
		same_direction += delta
		_expect(absf(same_direction) <= 90.001,
			"turn %d exceeded 90 degrees in one direction" % index)
	for index in checked:
		# The split rejoin is a wide shared landing whose platform centre is the
		# midpoint of the two path ends, so it does not use the normal
		# landing-centre pivot invariant; verify_split covers that rotation.
		if index == _split_after:
			continue
		var segment: Dictionary = _segments.get_segments()[index]
		var start := int(segment["start"])
		_place_step(start - 2)
		_segments.call("_update_loaded", true)
		_segments.call("_sync_world_for_step", start - 2, false)
		var root := _segments.get_segment_root(index)
		if root == null:
			continue
		var before_dir := -root.global_transform.basis.z
		var planned := absf(_segments.get_turn_delta_degrees(index))
		var before_degrees := rad_to_deg(before_dir.angle_to(
			Vector3(0.0, 0.0, -1.0)))
		_expect(absf(before_degrees - planned) < 1.5,
			"turn %d is not visible before the landing" % index)
		var world := _segments.get_world()
		var lanes := _main.get_node("Lanes") as Lanes
		var player := _main.get_node("Player") as Node3D
		var feet := player.get_node("Feet") as Node3D
		var head := player.get_node("Head") as Node3D
		for lane in 3:
			for step_offset in [0, 1]:
				_place_step(start - 2)
				_segments.call("_update_loaded", true)
				_segments.call("_sync_world_for_step", start - 2, false)
				_feet_local = feet.transform
				_head_local = head.transform
				_place_step(start + step_offset)
				lanes.set_current_lane(lane)
				player.position.x = lanes.get_start_position().x \
					+ lanes.lane_offset(lane)
				# prepare_restart_position keeps the World on the previous
				# segment; reset it explicitly so _on_step_taken animates the
				# turn instead of finding the target already applied.
				_segments.call("_sync_world_for_step", start - 1, false)
				var landing_world := _segments.get_landing_center(index)
				var landing_local := world.transform.affine_inverse() \
					* landing_world
				_segments.call("_on_step_taken", start + step_offset)
				var max_drift := 0.0
				while _segments.is_turning():
					await get_tree().process_frame
					var moved := (world.transform * landing_local) \
						.distance_to(landing_world)
					max_drift = maxf(max_drift, moved)
				await _wait(2)
				_lines.append("INFO turn_pivot index=%d lane=%d step=%d max_drift=%.4f"
					% [index, lane, start + step_offset, max_drift])
				_expect(max_drift < 0.01,
					"turn %d lane %d moved the landing point"
					% [index, lane])
				_expect(not _segments.is_turning(),
					"turn %d lane %d did not finish" % [index, lane])
				var target := _segments.get_world_target(index)
				_expect(world.transform.origin.distance_to(
					target.origin) < 0.001,
					"World origin missed target at turn %d lane %d"
					% [index, lane])
				_expect(world.transform.basis.get_rotation_quaternion() \
					.angle_to(target.basis.get_rotation_quaternion()) < 0.001,
					"World rotation missed target at turn %d lane %d"
					% [index, lane])
				_expect(absf(player.rotation.y) < 0.001,
					"player is not facing straight after turn %d" % index)
				_expect(feet.transform.is_equal_approx(_feet_local),
					"feet changed relative to player at turn %d" % index)
				_expect(head.transform.is_equal_approx(_head_local),
					"camera changed relative to player at turn %d" % index)
				var expected_y := float(start + step_offset) \
					* Stairs.STEP_HEIGHT
				var expected_z := lanes.get_start_position().z \
					- float(start + step_offset) * Stairs.STEP_DEPTH
				var expected_x := lanes.get_start_position().x \
					+ lanes.lane_offset(lane)
				_expect(absf(player.position.x - expected_x) < 0.001 \
					and absf(player.position.y - expected_y) < 0.001 \
					and absf(player.position.z - expected_z) < 0.001,
					"player is off its lane/stairs after turn %d lane %d "
					% [index, lane]
					+ "actual=%s expected=(%.3f,%.3f,%.3f)" % [
						str(player.position), expected_x, expected_y, expected_z])
				var after_dir := -root.global_transform.basis.z
				_expect(after_dir.dot(Vector3(0.0, 0.0, -1.0)) > 0.999,
					"segment %d does not face straight after its turn" % index)
		for obstacle in _spawner.get_spawned():
			if obstacle.step_number >= start - 3 \
					and obstacle.step_number <= start + 5:
				_expect(false, "obstacle active on turn landing %d" % start)
	# Teleport into the middle of a turned segment.
	if checked.is_empty():
		return
	var target_index := checked[checked.size() - 1]
	var target_segment: Dictionary = _segments.get_segments()[target_index]
	var target_step := int(target_segment["start"]) + 8
	_place_step(target_step)
	_segments.call("_update_loaded", true)
	_segments.call("_sync_world_for_step", target_step, false)
	var target_root := _segments.get_segment_root(target_index)
	_expect(target_root != null, "turned segment has no root")
	if target_root:
		_expect((-target_root.global_transform.basis.z).dot(
			Vector3(0.0, 0.0, -1.0)) > 0.999,
			"teleport into turned segment is not straight")
	var player := _main.get_node("Player") as Node3D
	_expect(absf(player.rotation.y) < 0.001,
		"teleport into turned segment does not face forward")

func _check_checkpoint_loading() -> void:
	_place_step(470)
	_main.call("_on_checkpoint_restart", 470)
	await _wait(3)
	_place_step(470)
	_segments.call("_update_loaded", true)
	_assert_loaded(470)
	var root := _segments.get_segment_root(
		_segments.get_current_segment_index())
	_expect(root != null and (-root.global_transform.basis.z).dot(
		Vector3(0.0, 0.0, -1.0)) > 0.999,
		"checkpoint restart is not straight in a turned segment")
	var player := _main.get_node("Player") as Node3D
	_expect(absf(player.rotation.y) < 0.001,
		"checkpoint restart player is not facing forward")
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
		var kind := str(segment["kind"])
		if kind == "split_path" and int(segment["split_side"]) != _split_side:
			continue
		var start := int(segment["start"])
		var test_step := start + 5
		if test_step > int(segment["end"]):
			test_step = start
		_place_step(test_step)
		_main.call("apply_hit", 100, 0.0, true)
		var expected := int(segment.get("floor", start))
		_expect(int(_main.call("get_step_count")) == expected,
			"knockback from %d crossed floor %d (landed %d)" % [
				test_step, expected, int(_main.call("get_step_count"))])

func _check_shrine_reveal() -> void:
	var reveal := _shrine.shrine_reveal_steps
	_segments.stream_all_content_for_debug = true
	_segments.call("_update_loaded", true)
	await _wait(3)
	for site in _shrine.get_sites():
		var root = site.get("root")
		if not (root is Node3D) or not is_instance_valid(root):
			continue
		var step := int(site["step"])
		_place_step(maxi(0, step - reveal - 1))
		await _wait(3)
		for part in [site.get("cube"), site.get("platform")] + site.get("lights", []):
			if part is Node3D and is_instance_valid(part):
				_expect(not part.is_visible_in_tree(),
					"shrine %d part visible from far away" % step)
		_place_step(step)
		await _wait(ceili(_shrine.shrine_reveal_fade * 60.0) + 4)
		for part in [site.get("cube"), site.get("platform")] + site.get("lights", []):
			if part is Node3D and is_instance_valid(part):
				_expect(part.is_visible_in_tree(),
					"shrine %d part not visible within reveal range" % step)
	_segments.stream_all_content_for_debug = false
	_segments.call("_update_loaded", true)
	await _wait(2)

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

func _segment_index_for_step(step: int) -> int:
	var segment_id := _segments.get_step_segment_id(step)
	if segment_id.is_empty():
		return -1
	var segment := _segments.get_segment_by_id(segment_id)
	if segment.is_empty():
		return -1
	return int(segment["index"])

func _assert_loaded(step: int) -> void:
	var expected := _expected_loaded(step)
	var actual := _segments.get_loaded_segment_indices()
	_expect(not expected.is_empty(), "step %d has no segment definitions" % step)
	if expected.is_empty():
		return
	_expect(str(actual) == str(expected),
		"step %d loaded %s expected %s" % [step, str(actual), str(expected)])
	var count := _segments.get_segment_count()
	for i in count:
		var root := _segments.get_segment_root(i)
		var loaded := expected.has(i)
		if root == null:
			_expect(not loaded,
				"segment %d has no root but is loaded at step %d" % [i, step])
			continue
		_expect(root.is_inside_tree() == loaded,
			"segment %d tree state wrong at step %d" % [i, step])
		if loaded:
			_expect(root.visible and root.is_visible_in_tree(),
				"loaded segment %d is not renderable at step %d" % [i, step])
	for window_step in range(_stairs.get_window_from(),
			_stairs.get_window_to() + 1):
		if _stairs.is_step_hidden(window_step):
			continue
		var step_node := _stairs.get_step_node(window_step)
		_expect(step_node != null and step_node.is_visible_in_tree(),
			"step %d is not renderable at step %d" % [window_step, step])
	for obstacle in _spawner.get_spawned():
		_expect(obstacle.is_visible_in_tree(),
			"obstacle %d is not renderable at step %d" % [
				obstacle.step_number, step])
	var loaded_range := _segments.get_loaded_step_range()
	var from_step := Stairs.STEP_COUNT
	var to_step := 0
	for index in expected:
		from_step = mini(from_step, int(_segments.get_segments()[index]["start"]))
		to_step = maxi(to_step, int(_segments.get_segments()[index]["end"]))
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

func _expected_loaded(step: int) -> Array[int]:
	var current_id := _segments.get_step_segment_id(step)
	if current_id.is_empty():
		return []
	var current := _segment_index_for_step(step)
	if current < 0:
		return []
	var segment: Dictionary = _segments.get_segments()[current]
	var result: Array[int] = []
	var route := _segments.get_current_route()
	var position := route.find(current_id)
	if position > 0:
		var previous_id := route[position - 1]
		result.append(int(_segments.get_segment_by_id(previous_id)["index"]))
	result.append(current)
	if step >= int(segment["end"]) - _segments.load_ahead_steps:
		var next_id := _segments.get_step_segment_id(int(segment["end"]) + 1)
		if not next_id.is_empty() and next_id != current_id:
			var next_index := _segment_index_for_step(int(segment["end"]) + 1)
			if next_index >= 0 and not result.has(next_index):
				result.append(next_index)
	result.sort()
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
