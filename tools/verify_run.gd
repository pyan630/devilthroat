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
	# Run after main.gd's own _process so the harness sees the same frame clock
	# the game's deferred spawn does.
	process_priority = 100
	# Directory listing order is not guaranteed; canonicalise the item pool so
	# shrine draws are reproducible. This only affects the harness.
	_upgrades.item_pool.sort_custom(func(a: ItemData, b: ItemData) -> bool:
		return str(a.id) < str(b.id))
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)

func _process(_delta: float) -> void:
	_frame += 1
	if _finished:
		_finish()
		return

	if _phase == 0:
		if _frame >= 4:
			_reseed()
			_dump_plan()
			_phase = 1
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

func _reseed() -> void:
	# The spawner randomises its seed in _ready and plans on the next idle frame;
	# replace both so the plan depends only on SEED.
	_spawner.debug_prepare_run(SEED, _spawner.first_step)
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
	_lines.append("SHRINES %s" % str(_shrine.get_shrine_steps()))
	_lines.append("CHECKPOINT_STEP %d" % _shrine.checkpoint_step())
	var pool_ids: Array[String] = []
	for item in _upgrades.item_pool:
		pool_ids.append(str(item.id))
	_lines.append("POOL %s" % ",".join(pool_ids))
	_dump_stairs()
	_lines.append("METRIC visible_at_start=%d" % _count_visible_steps())
	_lines.append("METRIC processing_at_start=%d beep=%s"
		% [_count_processing(), _beep_report()])

## The walkable/visible upper surface of every step must not move.
func _dump_stairs() -> void:
	var stairs := _main.get_node("Stairs") as Stairs
	_lines.append("STEP_COUNT %d" % stairs.get_child_count())
	for index in stairs.get_child_count():
		var node := stairs.get_child(index) as MeshInstance3D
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
	for index in stairs.get_child_count():
		var node := stairs.get_child(index) as MeshInstance3D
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
	get_tree().quit()
