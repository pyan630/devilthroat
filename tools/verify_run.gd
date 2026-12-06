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

var _main: Node
var _spawner: Node
var _shrine: Node
var _stamina: Node
var _darkness: Node
var _upgrades: Node

var _lines: PackedStringArray = []
var _frame := 0
var _phase := 0
var _release_in := -1
var _press_foot := 0
var _last_sig := ""
var _finished := false
var _wrote := false
var _summit_frame := -1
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
	_main = load("res://main.tscn").instantiate()
	add_child(_main)
	_spawner = _main.get_node("ObstacleSpawner")
	_shrine = _main.get_node("Shrine")
	_stamina = _main.get_node("Stamina")
	_darkness = _main.get_node("DarknessLayer")
	_upgrades = _main.get_node("Upgrades")
	# Run after main.gd's own _process so the harness sees the same frame clock
	# the game's deferred spawn does.
	process_priority = 100
	# Directory listing order is not guaranteed; canonicalise the item pool so
	# shrine draws are reproducible. This only affects the harness.
	_upgrades.get("item_pool").sort_custom(func(a: Object, b: Object) -> bool:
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

	if _summit_frame < 0 and int(_main.get("_step_count")) >= 500:
		_summit_frame = _frame
		_lines.append("f%06d EVENT summit" % _frame)
	if _summit_frame > 0:
		_settle += 1
		if _settle > SETTLE_FRAMES:
			_finished = true
	elif _frame > MAX_FRAMES:
		_lines.append("f%06d EVENT timeout" % _frame)
		_finished = true

# --- Scripted play --------------------------------------------------------

func _drive() -> void:
	# Track the furthest step so a hazard feedback loop cannot stall the run.
	var step := int(_main.get("_step_count"))
	if step > _best_step:
		_best_step = step
		_stall = 0
	else:
		_stall += 1
	if _stall > STALL_FRAMES and not bool(_main.get("_caught")) \
			and not bool(_shrine.call("is_active")):
		_break_stall()
		return

	if _release_in > 0:
		_release_in -= 1
		if _release_in == 0:
			_main.call("_on_foot_released", _press_foot)
		return

	var caught := bool(_main.get("_caught"))
	if caught and not _was_caught:
		_catches += 1
		_lines.append("f%06d EVENT caught step=%d" % [_frame,
			int(_main.get("_step_count"))])
	_was_caught = caught
	if caught:
		# "Press any step button to restart".
		if _frame % 10 == 0:
			_restarts += 1
			_main.call("_restart_after_caught")
		return

	var shrine_active := bool(_shrine.call("is_active"))
	if shrine_active and not _shrine_was_active:
		_shrine_opens += 1
		_lines.append("f%06d EVENT shrine_open step=%d" % [_frame,
			int(_main.get("_step_count"))])
	_shrine_was_active = shrine_active
	if shrine_active:
		# Wait for the countdown to unlock, then always take the left choice.
		if not bool(_shrine.get("_locked")) and not bool(_shrine.get("_chosen")) \
				and _frame % 20 == 0:
			var choices: Array = _shrine.get("_choices")
			var names: Array[String] = []
			for choice in choices:
				names.append(str(choice.display_name))
			_shrine_choices.append("step=%d %s" % [
				int(_main.get("_step_count")), ",".join(names)])
			_lines.append("f%06d EVENT shrine_choose %s" % [_frame,
				",".join(names)])
			_shrine.call("choose", 0)
		return

	if int(_main.get("_state")) != 0:
		return
	if bool(_main.get("_hold_active")) or bool(_main.get("_brace_active")):
		return
	if bool(_main.get("_left_held")) or bool(_main.get("_right_held")):
		return
	if float(_stamina.get("_time_since_step")) < STEP_INTERVAL:
		return

	# Alternate feet so the controller never trips its own stumble rule.
	var last_foot := int(_main.get("_last_foot"))
	_press_foot = 0 if last_foot != 0 else 1
	_main.call("_on_foot_pressed", _press_foot)
	# Four frames (0.066 s) is well under the big-step hold time.
	_release_in = 4

## Debug teleport past a hazard feedback loop that a scripted player cannot solve.
func _break_stall() -> void:
	_release_in = -1
	_teleports += 1
	var target := mini(500, _best_step + STALL_JUMP)
	_lines.append("f%06d EVENT teleport %d -> %d" % [_frame, _best_step, target])
	_main.call("_teleport_debug", target, 0)
	_best_step = maxi(_best_step, target)
	_stall = 0

func _reseed() -> void:
	# The spawner randomises its seed in _ready and plans on the next idle frame;
	# replace both so the plan depends only on SEED.
	var rng := RandomNumberGenerator.new()
	rng.seed = SEED
	_spawner.set("_rng", rng)
	_spawner.set("run_seed", SEED)
	_spawner.call("_clear_all")
	_spawner.set("_last_scene_path", "")
	_spawner.call("_spawn_from", int(_spawner.get("first_step")))
	# Seed the global RNG only once the world is built, so nothing that happened
	# during setup (which is randomised) can shift the stream.
	seed(SEED)

# --- Trace ----------------------------------------------------------------

func _dump_plan() -> void:
	_lines.append("SEED %d" % SEED)
	var spawned: Array = _spawner.get("_spawned")
	_lines.append("SPAWN_COUNT %d" % spawned.size())
	for obstacle in spawned:
		var path := str(obstacle.scene_file_path).get_file()
		_lines.append("SPAWN %s step=%d lane=%s range=%s" % [
			path, int(obstacle.get("step_number")),
			str(obstacle.get("target_lane")),
			str(obstacle.call("get_reserved_range"))])
	_lines.append("SHRINES %s" % str(_shrine.call("get_shrine_steps")))
	_lines.append("CHECKPOINT_STEP %d" % int(_shrine.call("checkpoint_step")))
	var pool_ids: Array[String] = []
	for item in _upgrades.get("item_pool"):
		pool_ids.append(str(item.id))
	_lines.append("POOL %s" % ",".join(pool_ids))
	_dump_stairs()
	_lines.append("METRIC visible_at_start=%d" % _count_visible_steps())
	_lines.append("METRIC processing_at_start=%d beep=%s"
		% [_count_processing(), _beep_report()])

## The walkable/visible upper surface of every step must not move.
func _dump_stairs() -> void:
	var stairs: Node3D = _main.get_node("Stairs")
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
	var stairs: Node3D = _main.get_node("Stairs")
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

func _all_obstacles() -> Array[Node]:
	var result: Array[Node] = []
	var spawner: Array = _spawner.get("_spawned")
	for obstacle in spawner:
		if is_instance_valid(obstacle):
			result.append(obstacle)
	var section: Array = _main.get_node("SectionOne").get("_fixed_obstacles")
	for obstacle in section:
		if is_instance_valid(obstacle):
			result.append(obstacle)
	return result

func _record() -> void:
	var sig := "%d|%d|%d|%d|%d|%d|%d|%d" % [
		int(_main.get("_step_count")),
		int(_main.get("_lane")),
		int(_main.get("_last_foot")),
		roundi(float(_stamina.call("get_stamina_value"))),
		roundi(float(_darkness.call("get_darkness_level")) * 100.0),
		int(bool(_main.get("_caught"))),
		int(_main.get("_state")),
		int(bool(_shrine.call("is_active"))),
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
	var stairs: Node3D = _main.get_node("Stairs")
	_lines.append("METRIC stairs_window=%s hidden=%d" % [
		str([stairs.get("_window_from"), stairs.get("_window_to")]),
		(stairs.get("_hidden") as Dictionary).size()])
	_lines.append("METRIC processing_at_end=%d" % _count_processing())
	_lines.append("SUMMARY frames=%d steps=%d summit_frame=%d catches=%d "
		% [_frame, int(_main.get("_step_count")), _summit_frame, _catches])
	_lines.append("SUMMARY restarts=%d shrine_opens=%d teleports=%d"
		% [_restarts, _shrine_opens, _teleports])
	_lines.append("SUMMARY shrine_choices=%s" % str(_shrine_choices))
	_lines.append("SUMMARY checkpoint=%d has_checkpoint=%s" % [
		int(_shrine.call("checkpoint_step")),
		str(_shrine.call("has_checkpoint"))])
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
