extends Node
## Checks foot-side lane rules on the real Main scene.
## All waits sum process deltas, so the probe works with or without --fixed-fps.

const LANE_LEFT := 0
const LANE_CENTER := 1
const LANE_RIGHT := 2
const FOOT_LEFT := 0
const FOOT_RIGHT := 1

var _main: Node
var _lanes: Lanes
var _stepping: Stepping
var _feet: Feet
var _player: Node3D
var _segments: SegmentManager
var _fails: Array[String] = []

func _ready() -> void:
	_main = load("res://main.tscn").instantiate()
	_main.get_node("ObstacleSpawner").set("enabled", false)
	add_child(_main)
	if _main.has_method("start_for_probes"):
		_main.call("start_for_probes")
	_lanes = _main.get_node("Lanes") as Lanes
	_stepping = _main.get_node("Stepping") as Stepping
	_feet = _main.get_node("Player/Feet") as Feet
	_player = _main.get_node("Player") as Node3D
	_segments = _main.get_node("SegmentManager") as SegmentManager
	var spawner := _main.get_node("ObstacleSpawner") as ObstacleSpawner
	_segments.call("_on_obstacles_planned", 20251206, spawner.first_step)
	await _wait(0.2)
	var plan_wait := 0.0
	while not _segments.has_split_plan() and plan_wait < 6.0:
		await _wait(0.1)
		plan_wait += 0.1

	# 1. CENTER, aim right.
	await _reset(LANE_CENTER)
	await _aim(-30.0)
	await _normal(FOOT_LEFT)
	_check("1a aim right + left foot", _lanes.get_current_lane(), LANE_CENTER)

	await _reset(LANE_CENTER)
	await _aim(-30.0)
	await _normal(FOOT_RIGHT)
	_check("1b aim right + right foot", _lanes.get_current_lane(), LANE_RIGHT)

	# 2. CENTER, aim left.
	await _reset(LANE_CENTER)
	await _aim(30.0)
	await _normal(FOOT_RIGHT)
	_check("2a aim left + right foot", _lanes.get_current_lane(), LANE_CENTER)

	await _reset(LANE_CENTER)
	await _aim(30.0)
	await _normal(FOOT_LEFT)
	_check("2b aim left + left foot", _lanes.get_current_lane(), LANE_LEFT)

	# 3. CENTER, aim straight.
	await _reset(LANE_CENTER)
	await _aim(0.0)
	await _normal(FOOT_LEFT)
	_check("3a straight + left foot", _lanes.get_current_lane(), LANE_CENTER)

	await _reset(LANE_CENTER)
	await _aim(0.0)
	await _normal(FOOT_RIGHT)
	_check("3b straight + right foot", _lanes.get_current_lane(), LANE_CENTER)

	# 4. Big steps: same four cases and no far-side charge target.
	await _reset(LANE_CENTER)
	await _aim(-30.0)
	await _big(FOOT_LEFT, "4a aim right + left big")
	_check("4a landing", _lanes.get_current_lane(), LANE_CENTER)

	await _reset(LANE_CENTER)
	await _aim(-30.0)
	await _big(FOOT_RIGHT, "4b aim right + right big")
	_check("4b landing", _lanes.get_current_lane(), LANE_RIGHT)

	await _reset(LANE_CENTER)
	await _aim(30.0)
	await _big(FOOT_RIGHT, "4c aim left + right big")
	_check("4c landing", _lanes.get_current_lane(), LANE_CENTER)

	await _reset(LANE_CENTER)
	await _aim(30.0)
	await _big(FOOT_LEFT, "4d aim left + left big")
	_check("4d landing", _lanes.get_current_lane(), LANE_LEFT)

	# 5. LEFT lane edges.
	await _reset(LANE_LEFT)
	await _aim(30.0)
	await _normal(FOOT_LEFT)
	_check("5a LEFT aim left + left foot", _lanes.get_current_lane(), LANE_LEFT)

	await _reset(LANE_LEFT)
	await _aim(-30.0)
	await _normal(FOOT_RIGHT)
	_check("5b LEFT aim right + right foot", _lanes.get_current_lane(), LANE_CENTER)

	# 6. Old cross-lane behaviour.
	_stepping.allow_cross_lane_steps = true
	await _reset(LANE_CENTER)
	await _aim(-30.0)
	await _normal(FOOT_LEFT)
	_check("6 cross-lane aim right + left foot", _lanes.get_current_lane(),
		LANE_RIGHT)
	_stepping.allow_cross_lane_steps = false

	# 7. Split entry is resolved by the split, not the foot rule.
	await _check_split_entry()

	print("")
	if _fails.is_empty():
		print("VERIFY_FOOT_LANES PASS")
		get_tree().quit(0)
	else:
		for failure in _fails:
			print("FAIL ", failure)
		print("VERIFY_FOOT_LANES FAIL (%d)" % _fails.size())
		get_tree().quit(1)

func _wait(seconds: float) -> void:
	var elapsed := 0.0
	while elapsed < seconds:
		await get_tree().process_frame
		elapsed += get_process_delta_time()

func _reset(lane: int) -> void:
	_main.call("debug_teleport", 0, 0)
	await _wait(0.1)
	_lanes.set_current_lane(lane)
	_player.position.x = _lanes.lane_offset(lane)
	_lanes.set_look_yaw_degrees(0.0)
	_lanes.set_aim_lane(_lanes.target_lane_for_look())
	await _wait(0.08)

func _aim(yaw_degrees: float) -> void:
	_lanes.set_look_yaw_degrees(yaw_degrees)
	_lanes.set_aim_lane(_lanes.target_lane_for_look())
	await _wait(0.06)

func _normal(foot: int) -> void:
	_main.press_foot(foot)
	await _wait(0.04)
	_main.release_foot(foot)
	await _wait(0.03)
	await _wait_idle()

func _big(foot: int, label: String) -> void:
	var current_x := _lanes.lane_offset(_lanes.get_current_lane())
	_main.press_foot(foot)
	var guard := 0.0
	while not _stepping.is_holding_charge() and guard < 1.2:
		await _wait(0.02)
		guard += 0.02
	if not _stepping.is_holding_charge():
		_fails.append(label + " never reached big charge")
		_main.release_foot(foot)
		await _wait_idle()
		return
	for i in 8:
		var target_x := float(_feet.get("_charge_x"))
		var far_side := target_x > 0.001 if foot == FOOT_LEFT \
			else target_x < -0.001
		if far_side:
			_fails.append("%s charge target crossed to x=%.3f" % [label, target_x])
		await _wait(0.025)
	_main.release_foot(foot)
	await _wait(0.03)
	await _wait_idle()

func _wait_idle() -> void:
	var elapsed := 0.0
	while _stepping.get_state() != 0 and elapsed < 2.0:
		await _wait(0.02)
		elapsed += 0.02
	await _wait(0.06)

func _check(name: String, actual: int, expected: int) -> void:
	if actual == expected:
		print("PASS %s: lane=%d" % [name, actual])
	else:
		_fails.append("%s: got %d expected %d" % [name, actual, expected])

func _check_split_entry() -> void:
	var landings := _segments.get_split_landing_steps()
	if landings.is_empty():
		_fails.append("split entry: no split found")
		return
	var landing := int(landings[0])
	_main.call("debug_teleport", landing, 0)
	await _wait(0.1)
	_lanes.set_current_lane(LANE_CENTER)
	_player.position.x = _lanes.lane_offset(LANE_CENTER)
	_lanes.set_look_yaw_degrees(-30.0)
	_lanes.set_aim_lane(_lanes.target_lane_for_look())
	await _wait(0.06)
	await _normal(FOOT_LEFT)
	if _lanes.get_current_lane() != LANE_CENTER:
		_fails.append("split entry: lane changed to %d"
			% _lanes.get_current_lane())
	elif _segments.get_split_choice(0) < 0:
		_fails.append("split entry: choice was not committed")
	else:
		print("PASS split entry: lane=%d choice=%d" % [LANE_CENTER,
			_segments.get_split_choice(0)])