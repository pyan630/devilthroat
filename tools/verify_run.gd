extends Node
## Headless regression harness (not part of the game).
##
## Loads main.tscn, forces the spawner onto a fixed seed, then plays a scripted
## climb from the bottom to the summit and writes a trace of every state change
## plus the full obstacle plan. Running it before and after a refactor and
## diffing the two traces proves that obstacle placement, obstacle behaviour and
## the shrine flow stayed identical.

const SEED := 20251206
## Safety net: a stuck run stops instead of hanging forever.
const MAX_FRAMES := 160000
## Frames to keep simulating after the summit step is reached.
const SETTLE_FRAMES := 400
## Minimum seconds between steps. Staying just above the controller's quick-step
## interval keeps every step at base stamina cost and keeps the climb sustainable.
const STEP_INTERVAL := 0.45
## Do nothing for too long and the darkness catches the run; break soft-locks
## after this many frames without a new furthest step.
const STALL_FRAMES := 240
const STALL_JUMP := 6

var _main: MainGame
var _spawner: ObstacleSpawner
var _shrine: Shrine
var _stamina: Stamina
var _darkness: Darkness
var _upgrades: Upgrades
var _fork: ForkManager
var _lanes: Lanes
var _events: GameEvents
var _trinkets: TrinketManager
var _remains: RemainsManager
var _segments: SegmentManager

var _lines: PackedStringArray = []
var _frame := 0
var _phase := 0
var _release_in := -1
var _press_foot := 0
var _last_sig := ""
var _finished := false
var _wrote := false
var _summit_frame := -1
var _biome_complete_frame := -1
var _biome_seen := false
var _settle := 0

var _catches := 0
var _restarts := 0
var _was_caught := false
var _shrine_opens := 0
var _shrine_was_active := false
var _shrine_choices: Array[String] = []
var _best_step := 0
var _stall := 0
var _teleports := 0

var _fork_entries: Array[String] = []
var _fork_exits := 0
var _fork_sides: Dictionary = {}
var _treasures: Array[String] = []
var _rest_events: Array[int] = []
var _fork_left_ok := false
var _fork_right_ok := false
var _fork_lane_ok := false
var _fork_reward_hidden_ok := false
var _fork_treasure_ok := false
var _fork_rest_ok := false
var _fork_notice_ok := false
var _fork_failed := false
var _overlap_failed := false
var _wind_failed := false
var _fork_look_active := false
var _fork_look_entry_step := 0

func _ready() -> void:
	seed(SEED)
	_main = load("res://main.tscn").instantiate() as MainGame
	add_child(_main)
	if _main.has_method("start_for_probes"):
		_main.call("start_for_probes")
	_spawner = _main.get_node("ObstacleSpawner") as ObstacleSpawner
	_shrine = _main.get_node("Shrine") as Shrine
	_stamina = _main.get_node("Stamina") as Stamina
	_darkness = _main.get_node("DarknessLayer") as Darkness
	_upgrades = _main.get_node("Upgrades") as Upgrades
	_fork = _main.get_node("ForkManager") as ForkManager
	_segments = _main.get_node("SegmentManager") as SegmentManager
	# Whole-plan validation needs every obstacle node available.
	_segments.stream_all_content_for_debug = true
	# This is the legacy-fork regression; normal runs keep the toggle off.
	_fork.set_old_forks_enabled(true)
	_fork.debug_prepare_run(SEED)
	_trinkets = _main.get_node("TrinketManager") as TrinketManager
	_remains = _main.get_node("RemainsManager") as RemainsManager
	_lanes = _main.get_node("Lanes") as Lanes
	_events = _main.get_node("GameEvents") as GameEvents
	_events.fork_entered.connect(_on_fork_entered)
	_events.fork_exited.connect(_on_fork_exited)
	_events.treasure_collected.connect(_on_treasure_collected)
	_events.rest_spot_reached.connect(_on_rest_spot_reached)
	# Run after main.gd's own _process so the harness sees the same frame clock
	# the game's deferred spawn does.
	process_priority = 100
	# Directory listing order is not guaranteed; canonicalise the item pool so
	# shrine draws are reproducible. This only affects the harness.
	_upgrades.item_pool.sort_custom(func(a: ItemData, b: ItemData) -> bool:
		return str(a.id) < str(b.id))
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	# Let the deferred spawn plan land, then force the deterministic seed and
	# exercise both fork sides plus the risky-path treasure before the main
	# climb. The climb itself starts from a clean restart.
	await _wait_frames(4)
	_reseed()
	_dump_plan()
	await _run_fork_probes()
	_restart_for_main_climb()
	_phase = 1

func _process(_delta: float) -> void:
	_frame += 1
	if _finished:
		_finish()
		return

	if _phase == 0:
		return

	_drive()
	_record()
	_detect_biome_complete()

	if _summit_frame < 0 and _main.get_step_count() >= Stairs.STEP_COUNT:
		_summit_frame = _frame
		_lines.append("f%06d EVENT summit" % _frame)
	if _summit_frame > 0:
		_settle += 1
		if _settle > SETTLE_FRAMES:
			_finished = true
	elif _frame > MAX_FRAMES:
		_lines.append("f%06d EVENT timeout" % _frame)
		_finished = true

func _detect_biome_complete() -> void:
	if _biome_seen or not _main.has_method("is_biome_complete") \
			or not _main.is_biome_complete():
		return
	_biome_seen = true
	_biome_complete_frame = _frame
	_lines.append("f%06d EVENT biome_complete" % _frame)
	var screen := _main.get_node_or_null("BiomeComplete")
	if screen:
		_lines.append("BIOME_SCREEN visible=%s title=%s summary=%s" % [
			str(screen.get("visible")), str(screen.call("get_title_text")),
			str(screen.call("get_summary_text")).replace("\n", " | ")])

# --- Scripted play --------------------------------------------------------

func _drive() -> void:
	# Track the furthest step so a hazard feedback loop cannot stall the run.
	var step := _main.get_step_count()
	if step > _best_step:
		_best_step = step
		_stall = 0
	else:
		_stall += 1
	if _stall > STALL_FRAMES and not _main.is_caught() \
			and not _shrine.is_active():
		_break_stall()
		return

	if _release_in > 0:
		_release_in -= 1
		if _release_in == 0:
			_main.release_foot(_press_foot)
			# Once the entry step has landed, straighten up so the normal climb
			# is identical outside forks. During the approach the look is kept
			# so the lane can actually move to the safe side.
			if _fork_look_active \
					and _main.get_step_count() >= _fork_look_entry_step:
				_lanes.set_look_yaw_degrees(0.0)
				_fork_look_active = false
		return

	var caught := _main.is_caught()
	if caught and not _was_caught:
		_catches += 1
		_lines.append("f%06d EVENT caught step=%d" % [_frame,
			_main.get_step_count()])
	_was_caught = caught
	if caught:
		# "Press any step button to restart".
		if _frame % 10 == 0:
			_restarts += 1
			_main.restart_after_caught()
		return

	var shrine_active := _shrine.is_active()
	if shrine_active and not _shrine_was_active:
		_shrine_opens += 1
		_lines.append("f%06d EVENT shrine_open step=%d" % [_frame,
			_main.get_step_count()])
	_shrine_was_active = shrine_active
	if shrine_active:
		# Wait for the countdown to unlock, then always take the left choice.
		if not _shrine.is_locked() and not _shrine.is_chosen() \
				and _frame % 20 == 0:
			var choices := _shrine.get_choices()
			var names: Array[String] = []
			for choice in choices:
				names.append(str(choice.display_name))
			_shrine_choices.append("step=%d %s" % [
				_main.get_step_count(), ",".join(names)])
			_lines.append("f%06d EVENT shrine_choose %s" % [_frame,
				",".join(names)])
			_shrine.choose(0)
		return

	if _main.get_state() != 0:
		return
	if _main.is_holding() or _main.is_bracing():
		return
	if _main.is_left_held() or _main.is_right_held():
		return
	if _stamina.get_time_since_step() < STEP_INTERVAL:
		return

	# Look to the safe side on the step that enters a fork. The safe side keeps
	# the scripted climb sustainable; the focused probe above exercises the
	# risky side and the treasure.
	_prepare_fork_look(step)
	# Alternate feet so the controller never trips its own stumble rule.
	var last_foot := _main.get_last_foot()
	_press_foot = 0 if last_foot != 0 else 1
	_main.press_foot(_press_foot)
	# Four frames (0.066 s) is well under the big-step hold time.
	_release_in = 4

## Debug teleport past a hazard feedback loop that a scripted player cannot solve.
func _break_stall() -> void:
	_release_in = -1
	_teleports += 1
	var target := mini(Stairs.STEP_COUNT, _best_step + STALL_JUMP)
	_lines.append("f%06d EVENT teleport %d -> %d" % [_frame, _best_step, target])
	_main.debug_teleport(target, 0)
	_best_step = maxi(_best_step, target)
	_stall = 0

# --- Fork coverage --------------------------------------------------------

## Focused pre-climb coverage: enter the left and right sides of the first fork
## and collect its risky-path treasure. The climb itself then starts from a
## clean restart, so this also covers fork flow across runs.
func _run_fork_probes() -> void:
	var forks := _fork.get_forks()
	if forks.is_empty():
		_fork_failed = true
		_lines.append("FORK_PROBE no forks generated")
		return
	var entry_fork: Dictionary = forks[0]
	var start := int(entry_fork["start"])

	_main.debug_teleport(start - 1, 0)
	await _wait_frames(4)
	_lanes.set_look_yaw_degrees(35.0)
	await _probe_step(1)
	_fork_left_ok = _main.get_step_count() == start \
		and _fork.get_active_side() == 0 \
		and _main.get_lane() == _fork.get_entry_lane()
	_lines.append("FORK_PROBE left_ok=%s step=%d side=%d lane=%d" % [
		str(_fork_left_ok), _main.get_step_count(), _fork.get_active_side(),
		_main.get_lane()])
	# From the fork entrance neither reward type may be visible.
	_fork_reward_hidden_ok = not _reward_visible(entry_fork)
	_lines.append("FORK_PROBE reward_hidden_ok=%s type=%s" % [
		str(_fork_reward_hidden_ok), str(entry_fork["reward_type"])])
	# Look outward to the left path's outer lane; only the left foot may go left.
	_lanes.set_look_yaw_degrees(35.0)
	await _probe_step(0)
	var left_outer_ok: bool = _main.get_lane() == 0 \
		and _main.get_node("Player").position.x < -1.0
	_lines.append("FORK_PROBE left_outer_ok=%s lane=%d x=%.2f" % [
		str(left_outer_ok), _main.get_lane(),
		_main.get_node("Player").position.x])

	_main.debug_teleport(start - 1, 0)
	await _wait_frames(4)
	_lanes.set_look_yaw_degrees(-35.0)
	await _probe_step(0)
	_fork_right_ok = _main.get_step_count() == start \
		and _fork.get_active_side() == 1 \
		and _main.get_lane() == _fork.get_entry_lane()
	_lines.append("FORK_PROBE right_ok=%s step=%d side=%d lane=%d" % [
		str(_fork_right_ok), _main.get_step_count(), _fork.get_active_side(),
		_main.get_lane()])
	# Look outward to the right path's outer lane.
	_lanes.set_look_yaw_degrees(-35.0)
	await _probe_step(1)
	var right_outer_ok: bool = _main.get_lane() == 2 \
		and _main.get_node("Player").position.x > 1.0
	_lines.append("FORK_PROBE right_outer_ok=%s lane=%d x=%.2f" % [
		str(right_outer_ok), _main.get_lane(),
		_main.get_node("Player").position.x])
	_fork_lane_ok = left_outer_ok and right_outer_ok

	var treasure_index := -1
	var rest_index := -1
	for i in forks.size():
		var reward_type := str(forks[i]["reward_type"])
		if reward_type == "treasure" and treasure_index < 0:
			treasure_index = i
		elif reward_type == "rest" and rest_index < 0:
			rest_index = i
	if treasure_index < 0:
		_fork_failed = true
		_lines.append("FORK_PROBE no treasure fork")
	if rest_index < 0:
		_fork_failed = true
		_lines.append("FORK_PROBE no rest fork")

	if treasure_index >= 0:
		var treasure_fork: Dictionary = forks[treasure_index]
		var treasure_risky := int(treasure_fork["risky_side"])
		# The treasure must also be hidden from its own fork entrance.
		_main.debug_teleport(int(treasure_fork["start"]), 0)
		await _wait_frames(4)
		var treasure_hidden := not _reward_visible(treasure_fork)
		_fork_reward_hidden_ok = _fork_reward_hidden_ok and treasure_hidden
		_lines.append("FORK_PROBE treasure_hidden_ok=%s" % str(treasure_hidden))
		var items_before := _upgrades.active_items.size()
		_main.debug_teleport(int(treasure_fork["end"]) - 1, 0)
		await _wait_frames(4)
		_fork.debug_force_active_side(treasure_index, treasure_risky)
		_lanes.set_look_yaw_degrees(35.0 if treasure_risky == 0 else -35.0)
		await _probe_step(0)
		await _wait_frames(4)
		_fork_treasure_ok = _upgrades.active_items.size() == items_before + 1 \
			and not _treasures.is_empty()
		var notice := _main.get_node_or_null("UI/TreasureNotice") as Control
		var title := _main.get_node_or_null("UI/TreasureNotice/Title") as Label
		var description := _main.get_node_or_null(
			"UI/TreasureNotice/Description") as Label
		_fork_notice_ok = notice != null and notice.visible and title != null \
			and title.text.begins_with("Found: ") and description != null \
			and not description.text.is_empty()
		_lines.append("FORK_PROBE treasure_ok=%s items=%d->%d events=%s" % [
			str(_fork_treasure_ok), items_before,
			_upgrades.active_items.size(), str(_treasures)])
		_lines.append("FORK_PROBE notice_ok=%s visible=%s title=%s" % [
			str(_fork_notice_ok), str(notice.visible if notice else false),
			title.text if title else "<null>"])

	if rest_index >= 0:
		var rest_fork: Dictionary = forks[rest_index]
		var rest_risky := int(rest_fork["risky_side"])
		# The resting spot must also be hidden from its own fork entrance.
		_main.debug_teleport(int(rest_fork["start"]), 0)
		await _wait_frames(4)
		var rest_hidden := not _reward_visible(rest_fork)
		_fork_reward_hidden_ok = _fork_reward_hidden_ok and rest_hidden
		_lines.append("FORK_PROBE rest_hidden_ok=%s" % str(rest_hidden))
		var items_before := _upgrades.active_items.size()
		_main.debug_teleport(int(rest_fork["end"]) - 1, 0)
		await _wait_frames(4)
		_fork.debug_force_active_side(rest_index, rest_risky)
		_lanes.set_look_yaw_degrees(35.0 if rest_risky == 0 else -35.0)
		_stamina.set("_stamina", 5.0)
		_darkness.set("_darkness", 0.5)
		await _probe_step(0)
		await _wait_frames(4)
		var rest_notice := _main.get_node_or_null(
			"UI/TreasureNotice/Title") as Label
		var stamina_ok := absf(_stamina.get_stamina_value()
			- _stamina.get_effective_max_stamina()) < 0.1
		var darkness_ok := absf(_darkness.get_darkness_level()) < 0.05
		var no_item := _upgrades.active_items.size() == items_before
		var event_ok := not _rest_events.is_empty()
		var notice_ok := rest_notice != null and rest_notice.text \
			== "You catch your breath"
		_fork_rest_ok = stamina_ok and darkness_ok and no_item \
			and event_ok and notice_ok
		_lines.append("FORK_PROBE rest_ok=%s stamina=%s darkness=%s "
			% [str(_fork_rest_ok), str(stamina_ok), str(darkness_ok)]
			+ "no_item=%s event=%s notice=%s" % [str(no_item),
			str(event_ok), rest_notice.text if rest_notice else "<null>"])

	_fork_failed = _fork_failed \
		or not (_fork_left_ok and _fork_right_ok and _fork_lane_ok \
		and _fork_reward_hidden_ok and _fork_treasure_ok \
		and _fork_rest_ok and _fork_notice_ok)

func _reward_visible(fork: Dictionary) -> bool:
	if str(fork.get("reward_type", "treasure")) == "rest":
		var stone = fork.get("stone")
		var light = fork.get("rest_light")
		return (stone is MeshInstance3D and is_instance_valid(stone) \
			and stone.visible) or (light is OmniLight3D \
			and is_instance_valid(light) and light.visible)
	var cube = fork.get("cube")
	var ledge = fork.get("ledge")
	return (cube is MeshInstance3D and is_instance_valid(cube) \
		and cube.visible) or (ledge is MeshInstance3D \
		and is_instance_valid(ledge) and ledge.visible)

func _probe_step(foot: int) -> void:
	_main.press_foot(foot)
	await _wait_frames(4)
	_main.release_foot(foot)
	# Wait for the real step tween to land so step_taken (and fork/treasure
	# handling) has fired.
	for i in 600:
		await get_tree().process_frame
		if _main.get_state() == 0:
			break
	await _wait_frames(3)

func _restart_for_main_climb() -> void:
	_main.restart_after_caught()
	await _wait_frames(6)
	_spawner.debug_prepare_run(SEED, _spawner.first_step)
	seed(SEED)
	_lanes.set_look_yaw_degrees(0.0)
	_fork_look_active = false
	_fork_look_entry_step = 0
	_best_step = 0
	_stall = 0
	_last_sig = ""
	_lines.append("FORK_PROBE_DONE failed=%s" % str(_fork_failed))

## Aim at the safe side a few steps before the fork so the existing lane system
## actually moves into that lane. The entry side is decided from the lane the
## player is standing in (CENTER uses look). Straight outside this window.
func _prepare_fork_look(step: int) -> void:
	if _fork == null:
		return
	if _fork.is_path_locked():
		if _fork_look_active:
			_lanes.set_look_yaw_degrees(0.0)
			_fork_look_active = false
		return
	var next := _fork.get_next_fork(step + 1)
	if not next.is_empty():
		var start := int(next["start"])
		if step >= start - 4 and step <= start - 1:
			var side := int(next["safe_side"])
			_lanes.set_look_yaw_degrees(35.0 if side == 0 else -35.0)
			_fork_look_active = true
			_fork_look_entry_step = start
			return
	if _fork_look_active:
		_lanes.set_look_yaw_degrees(0.0)
		_fork_look_active = false

func _on_fork_entered(side: String) -> void:
	var entry := "step=%d side=%s" % [_main.get_step_count(), side]
	_fork_entries.append(entry)
	_fork_sides[side] = true
	_lines.append("f%06d EVENT fork_entered %s" % [_frame, entry])

func _on_fork_exited() -> void:
	_fork_exits += 1
	_lines.append("f%06d EVENT fork_exited step=%d" % [_frame,
		_main.get_step_count()])

func _on_treasure_collected(step: int, item_id: String) -> void:
	_treasures.append("%d:%s" % [step, item_id])
	_lines.append("f%06d EVENT treasure step=%d item=%s" % [_frame, step,
		item_id])

func _on_rest_spot_reached(step: int) -> void:
	_rest_events.append(step)
	_lines.append("f%06d EVENT rest_spot step=%d" % [_frame, step])

func _wait_frames(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame

func _reseed() -> void:
	# The spawner randomises its seed in _ready and plans on the next idle frame;
	# replace both so the plan depends only on SEED.
	_spawner.debug_prepare_run(SEED, _spawner.first_step)
	_trinkets.debug_prepare_run(SEED)
	# Seed the global RNG only once the world is built, so nothing that happened
	# during setup (which is randomised) can shift the stream.
	seed(SEED)

# --- Trace ----------------------------------------------------------------

func _dump_plan() -> void:
	_lines.append("SEED %d" % SEED)
	var spawned := _spawner.get_spawned()
	_lines.append("SPAWN_COUNT %d" % spawned.size())
	for obstacle in spawned:
		var path := str(obstacle.scene_file_path).get_file()
		var lane_text := "<null>"
		if obstacle is SmallSlidingRock:
			lane_text = str((obstacle as SmallSlidingRock).target_lane)
		_lines.append("SPAWN %s step=%d lane=%s range=%s" % [
			path, obstacle.step_number, lane_text,
			str(obstacle.get_reserved_range())])
	_dump_forks()
	var overlaps := _validate_obstacle_overlaps()
	_lines.append("OVERLAP_VALIDATION ok=%s count=%d" % [
		str(overlaps["ok"]), int(overlaps["count"])])
	for detail in overlaps["details"]:
		_lines.append("OVERLAP %s" % detail)
	_overlap_failed = not bool(overlaps["ok"])
	var winds := _validate_wind_footprints()
	_lines.append("WIND_VALIDATION ok=%s count=%d" % [
		str(winds["ok"]), int(winds["count"])])
	for detail in winds["details"]:
		_lines.append("WIND_OVERLAP %s" % detail)
	_wind_failed = not bool(winds["ok"])
	_lines.append("SHRINES %s" % str(_shrine.get_shrine_steps()))
	_lines.append("CHECKPOINT_STEP %d" % _shrine.checkpoint_step())
	var pool_ids: Array[String] = []
	for item in _upgrades.item_pool:
		pool_ids.append(str(item.id))
	_lines.append("POOL %s" % ",".join(pool_ids))
	_dump_remains()
	_dump_stairs()
	_lines.append("METRIC visible_at_start=%d" % _count_visible_steps())
	_lines.append("METRIC processing_at_start=%d beep=%s"
		% [_count_processing(), _beep_report()])

func _dump_remains() -> void:
	var trinket_ids: Array[String] = []
	for trinket in _trinkets.trinket_pool:
		trinket_ids.append(str(trinket.id))
	_lines.append("TRINKET_POOL %s" % ",".join(trinket_ids))
	for site in _remains.get_sites():
		_lines.append("REMAIN index=%d step=%d side=%d fork=%d trinket=%s note=%s" % [
			int(site["index"]), int(site["step"]), int(site["side"]),
			int(site["fork_index"]),
			str(_remains.has_trinket_site(int(site["index"]))),
			str(site["note"])])
	_lines.append("TRINKET_SITE %d" % _remains.get_trinket_site_index())

## Fork frequency, path length, safe/risky sides and per-path obstacle counts.
func _dump_forks() -> void:
	var metrics := _fork.get_metrics()
	_lines.append("FORK_FREQUENCY %d" % int(metrics["fork_frequency"]))
	_lines.append("FORK_PATH_LENGTH %d" % int(metrics["path_length"]))
	_lines.append("FORK_COUNT %d" % int(metrics["fork_count"]))
	_lines.append("FORK_LANES %d" % _fork.get_path_lane_count())
	_lines.append("FORK_GEOMETRY lane_width=%.2f path_width=%.2f wall=%.2f "
		% [_fork.path_lane_width, _fork.path_width, _fork.wall_width]
		+ "total=%.2f widen_steps=%d inner=%.2f outer=%.2f"
		% [_fork.fork_total_width, _fork.widen_steps, _fork.path_inner_x,
		_fork.path_outer_x])
	for fork in _fork.get_forks():
		_lines.append("FORK %d start=%d end=%d safe=%s risky=%s reward=%s" % [
			int(fork["index"]), int(fork["start"]), int(fork["end"]),
			_fork.get_side_name(int(fork["safe_side"])),
			_fork.get_side_name(int(fork["risky_side"])),
			str(fork["reward_type"])])
	var report := _spawner.get_fork_obstacle_report()
	_lines.append("FORK_OBSTACLES total=%d safe=%d risky=%d per_fork=%s" % [
		int(report["total"]), int(report["safe"]), int(report["risky"]),
		str(report["per_fork"])])
	_lines.append("FORK_REWARDS rest=%d treasure=%d" % [
		int(metrics["rest_rewards"]), int(metrics["treasure_rewards"])])
	_lines.append("FORK_RULES safe_spacing=%s safe_types=%s" % [
		str(report["safe_spacing"]), str(report["safe_types"])])
	_lines.append("FORK_RULES risky_spacing=%s risky_types=%s" % [
		str(report["risky_spacing"]), str(report["risky_types"])])
	_lines.append("FORK_RULES entry_clear=%d exit_clear=%d min_gap=%d" % [
		int(report["entry_clear"]), int(report["exit_clear"]),
		int(report["min_gap"])])
	for obstacle in _spawner.get_spawned():
		if obstacle.path_side < 0:
			continue
		var lane_text := "<null>"
		if obstacle is SmallSlidingRock:
			lane_text = str((obstacle as SmallSlidingRock).target_lane)
		_lines.append("FORK_SPAWN %s step=%d side=%s lane=%s range=%s" % [
			str(obstacle.scene_file_path).get_file(), obstacle.step_number,
			_fork.get_side_name(obstacle.path_side), lane_text,
			str(obstacle.get_reserved_range())])
	var check := _validate_fork_rules()
	_lines.append("FORK_VALIDATION safe_only=%s pool_ok=%s lanes_ok=%s "
		% [str(check["safe_only"]), str(check["pool_ok"]),
		str(check["lanes_ok"])]
		+ "confined=%s surfaces_ok=%s shrines_ok=%s"
		% [str(check["confined"]), str(check["surfaces_ok"]),
		str(check["shrines_ok"])])
	if not (bool(check["safe_only"]) and bool(check["pool_ok"])
			and bool(check["lanes_ok"]) and bool(check["confined"])
			and bool(check["surfaces_ok"]) and bool(check["shrines_ok"])):
		_fork_failed = true

## Verify the exported path rules against what actually spawned.
func _validate_fork_rules() -> Dictionary:
	var safe_only := true
	var pool_ok := true
	var lanes_ok := true
	var confined := true
	var surfaces_ok := true
	var shrines_ok := true
	var shrine_steps := _shrine.get_shrine_steps()
	for fork in _fork.get_forks():
		for shrine_step in shrine_steps:
			if shrine_step >= int(fork["start"]) - _fork.shrine_clearance \
					and shrine_step <= int(fork["end"]) + _fork.shrine_clearance:
				shrines_ok = false
	for obstacle in _spawner.get_spawned():
		var reserved := obstacle.get_reserved_range()
		if obstacle.path_side < 0:
			if _fork.range_overlaps_fork(reserved, 0):
				confined = false
			continue
		var index := _fork.get_fork_index_at(obstacle.step_number)
		if index < 0:
			confined = false
			continue
		var fork: Dictionary = _fork.get_fork(index)
		var type_name := str(obstacle.scene_file_path).get_file().get_basename()
		if obstacle.path_side == int(fork["safe_side"]) \
				and not _fork.safe_obstacle_types.has(type_name):
			safe_only = false
		if not _fork.risky_obstacle_types.has(type_name):
			pool_ok = false
		if obstacle is SmallSlidingRock:
			if not _fork.is_lane_in_path(obstacle.path_side,
					int((obstacle as SmallSlidingRock).target_lane)):
				lanes_ok = false
		if reserved.x < int(fork["start"]) \
				+ int(_spawner.fork_path_entry_clear) \
				or reserved.y > int(fork["end"]) \
				- int(_spawner.fork_path_exit_clear):
			confined = false
	if _fork.get_path_lane_count() != 2:
		lanes_ok = false
	for fork in _fork.get_forks():
		for step in range(int(fork["start"]), int(fork["end"]) + 1):
			for side in 2:
				if _fork.get_path_surface(step, side) == null:
					surfaces_ok = false
	return {
		"safe_only": safe_only,
		"pool_ok": pool_ok,
		"lanes_ok": lanes_ok,
		"confined": confined,
		"surfaces_ok": surfaces_ok,
		"shrines_ok": shrines_ok,
	}

## Full-plan overlap validator. Main-stair sliding-rock clusters are the one
## intentional same-step case (different lanes); everything else must keep at
## least one empty step inside a fork path.
func _validate_obstacle_overlaps() -> Dictionary:
	var details: Array[String] = []
	var spawned := _spawner.get_spawned()
	for i in spawned.size():
		for j in range(i + 1, spawned.size()):
			var reason := _obstacle_pair_overlap(spawned[i], spawned[j])
			if reason.is_empty():
				continue
			details.append("%s step=%d side=%s range=%s <-> %s step=%d "
				% [str(spawned[i].scene_file_path).get_file(),
				spawned[i].step_number, _overlap_side_text(spawned[i]),
				str(spawned[i].get_reserved_range()),
				str(spawned[j].scene_file_path).get_file(),
				spawned[j].step_number]
				+ "side=%s range=%s (%s)" % [
				_overlap_side_text(spawned[j]),
				str(spawned[j].get_reserved_range()), reason])
	return {
		"ok": details.is_empty(),
		"count": details.size(),
		"details": details,
	}

func _overlap_side_text(obstacle: Obstacle) -> String:
	if obstacle.path_side < 0:
		return "main"
	return _fork.get_side_name(obstacle.path_side)

func _obstacle_pair_overlap(a: Obstacle, b: Obstacle) -> String:
	var a_range := a.get_reserved_range()
	var b_range := b.get_reserved_range()
	var a_path := a.path_side >= 0
	var b_path := b.path_side >= 0

	if a_path and b_path:
		var a_index := _fork.get_fork_index_at(a.step_number)
		var b_index := _fork.get_fork_index_at(b.step_number)
		if a_index != b_index:
			return "different fork overlap" if _ranges_overlap(a_range, b_range) \
				else ""
		if a.path_side != b.path_side:
			return ""  # opposite sides of the wall are separate space
		if _ranges_overlap(a_range, b_range):
			return "same path overlap"
		if _ranges_too_close(a_range, b_range,
				int(_spawner.fork_path_min_gap)):
			return "same path has no empty step"
		return ""

	if a_path or b_path:
		return "path/global overlap" if _ranges_overlap(a_range, b_range) else ""

	# Main staircase. Two lane-specific rocks on different lanes at the same
	# step are the intentional sliding-rock cluster.
	if not _ranges_overlap(a_range, b_range):
		return ""
	if a is SmallSlidingRock and b is SmallSlidingRock \
			and a.step_number == b.step_number \
			and (a as SmallSlidingRock).target_lane \
			!= (b as SmallSlidingRock).target_lane:
		return ""
	return "main overlap"

func _ranges_overlap(a: Vector2i, b: Vector2i) -> bool:
	return a.x <= b.y and b.x <= a.y

func _ranges_too_close(a: Vector2i, b: Vector2i, gap: int) -> bool:
	return a.x <= b.y + gap and b.x <= a.y + gap

## The wind box spans several steps; every gust must reserve that full range and
## no other obstacle may sit inside it.
func _validate_wind_footprints() -> Dictionary:
	var details: Array[String] = []
	var spawned := _spawner.get_spawned()
	for obstacle in spawned:
		if not (obstacle is WindGust):
			continue
		var wind := obstacle as WindGust
		var radius := maxi(0, wind.gust_zone_radius_steps)
		var expected := Vector2i(
			wind.step_number - radius, wind.step_number + radius)
		if wind.get_reserved_range() != expected:
			details.append("wind step=%d reserved=%s expected=%s" % [
				wind.step_number, str(wind.get_reserved_range()),
				str(expected)])
		for other in spawned:
			if other == wind:
				continue
			if _ranges_overlap(expected, other.get_reserved_range()):
				details.append("wind step=%d contains %s step=%d" % [
					wind.step_number,
					str(other.scene_file_path).get_file(), other.step_number])
			if other is SwingingBoulder:
				var same_space := (wind.path_side >= 0 \
					and other.path_side == wind.path_side) \
					or (wind.path_side < 0 and other.path_side < 0)
				var clearance := _spawner.fork_wind_boulder_clearance \
					if wind.path_side >= 0 else _spawner.wind_boulder_clearance
				if same_space and absi(wind.step_number - other.step_number) \
						< clearance:
					details.append("wind step=%d too close to boulder step=%d" % [
						wind.step_number, other.step_number])
	return {
		"ok": details.is_empty(),
		"count": details.size(),
		"details": details,
	}

## The walkable/visible upper surface of every step must not move.
func _dump_stairs() -> void:
	var stairs := _main.get_node("Stairs") as Stairs
	_lines.append("STEP_COUNT %d" % stairs.get_step_count())
	for index in stairs.get_step_count():
		var node := stairs.get_step_node(index + 1)
		var box := node.mesh as BoxMesh
		if box == null:
			_lines.append("STEP %d mesh=null" % (index + 1))
			continue
		_lines.append("STEP %d top=%.4f z0=%.4f z1=%.4f width=%.4f" % [
			index + 1,
			node.position.y + box.size.y * 0.5,
			node.position.z - box.size.z * 0.5,
			node.position.z + box.size.z * 0.5,
			box.size.x])

func _count_visible_steps() -> int:
	var stairs := _main.get_node("Stairs") as Stairs
	var count := 0
	for index in stairs.get_step_count():
		var node := stairs.get_step_node(index + 1)
		if node.visible:
			count += 1
	return count

## Obstacles currently running _process (obstacles + the three section hazards).
func _count_processing() -> int:
	var count := 0
	for obstacle in _all_obstacles():
		if obstacle.is_processing():
			count += 1
	return count

## Distinct warning-beep sample sets across every obstacle. Audio is generated
## once per (frequency, duration) pair and reused, so few distinct sets are
## expected even though every obstacle owns its own player and stream.
func _beep_report() -> String:
	var players := 0
	var contents := {}
	for obstacle in _all_obstacles():
		var player := obstacle.get_node_or_null("WarningBeep") as AudioStreamPlayer
		if player and player.stream:
			players += 1
			contents[hash(player.stream.data)] = true
	return "%d players / %d sample sets" % [players, contents.size()]

func _all_obstacles() -> Array[Obstacle]:
	var result: Array[Obstacle] = []
	for obstacle in _spawner.get_spawned():
		if is_instance_valid(obstacle):
			result.append(obstacle)
	var section := _main.get_node("SectionOne") as SectionOne
	for obstacle in section.get_fixed_obstacles():
		if is_instance_valid(obstacle):
			result.append(obstacle)
	return result

func _record() -> void:
	var sig := "%d|%d|%d|%d|%d|%d|%d|%d" % [
		_main.get_step_count(),
		_main.get_lane(),
		_main.get_last_foot(),
		roundi(_stamina.get_stamina_value()),
		roundi(_darkness.get_darkness_level() * 100.0),
		int(_main.is_caught()),
		_main.get_state(),
		int(_shrine.is_active()),
	]
	if sig == _last_sig:
		return
	_last_sig = sig
	_lines.append("f%06d %s" % [_frame, sig])

func _finish() -> void:
	if _wrote:
		return
	_wrote = true
	_lines.append("METRIC visible_at_end=%d" % _count_visible_steps())
	var stairs := _main.get_node("Stairs") as Stairs
	_lines.append("METRIC stairs_window=%s hidden=%d" % [
		str([stairs.get_window_from(), stairs.get_window_to()]),
		stairs.get_hidden_count()])
	_lines.append("METRIC processing_at_end=%d" % _count_processing())
	_lines.append("SUMMARY frames=%d steps=%d summit_frame=%d "
		% [_frame, _main.get_step_count(), _summit_frame]
		+ "biome_complete_frame=%d catches=%d"
		% [_biome_complete_frame, _catches])
	_lines.append("SUMMARY restarts=%d shrine_opens=%d teleports=%d"
		% [_restarts, _shrine_opens, _teleports])
	_lines.append("SUMMARY shrine_choices=%s" % str(_shrine_choices))
	_lines.append("SUMMARY checkpoint=%d has_checkpoint=%s" % [
		_shrine.checkpoint_step(),
		str(_shrine.has_checkpoint())])
	_lines.append("SUMMARY fork_entries=%d fork_exits=%d treasures=%d" % [
		_fork_entries.size(), _fork_exits, _treasures.size()])
	var metrics := _fork.get_metrics()
	_lines.append("FORK_SUMMARY frequency=%d path_length=%d count=%d" % [
		int(metrics["fork_frequency"]), int(metrics["path_length"]),
		int(metrics["fork_count"])])
	_lines.append("FORK_SUMMARY sides_entered=%s left_ok=%s right_ok=%s "
		% [str(_fork_sides.keys()), str(_fork_left_ok), str(_fork_right_ok)]
		+ "lane_ok=%s reward_hidden_ok=%s treasure_ok=%s rest_ok=%s"
		% [str(_fork_lane_ok), str(_fork_reward_hidden_ok),
		str(_fork_treasure_ok), str(_fork_rest_ok)]
		+ " notice_ok=%s failed=%s" % [str(_fork_notice_ok),
		str(_fork_failed)])
	_lines.append("FORK_SUMMARY entries=%s" % str(_fork_entries))
	_lines.append("FORK_SUMMARY treasures=%s" % str(_treasures))
	_lines.append("FORK_SUMMARY rest_events=%s" % str(_rest_events))
	var trinket := _trinkets.get_active_trinket()
	_lines.append("TRINKET_SUMMARY held=%s name=%s state=%s" % [
		str(_trinkets.has_trinket()),
		trinket.display_name if trinket else "",
		_trinkets.get_active_state_name()])
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("verify_run: cannot write " + path)
	else:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
		print("verify_run: wrote %d lines to %s" % [_lines.size(), path])
	var failed := _fork_failed or _overlap_failed or _wind_failed
	if failed:
		print("verify_run: FAIL")
		for line in _lines:
			if line.begins_with("WIND_OVERLAP") \
					or line.begins_with("OVERLAP ") \
					or line.begins_with("FORK_PROBE_DONE") \
					or line.begins_with("FORK_VALIDATION") \
					or line.begins_with("FORK_SUMMARY") \
					or line.begins_with("FORK_PROBE no"):
				print("verify_run: " + line)
	get_tree().quit(1 if failed else 0)
