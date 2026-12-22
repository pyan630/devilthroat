extends Node
## The top of the climb stays clear: no obstacle (or its danger range) is
## planned in the last steps before the summit, on a new run or after a
## save-shrine reroll, and a layout that used to put a gap on the summit step
## can now be climbed to the top. Each case starts a fresh game. Waits use game
## time (sum of frame deltas). Nothing is saved to disk.
## Exit code 0 = all cases pass.

## This seed used to plan a gap on step 1200, which could never be crossed.
const TRAP_SEED := 70238
const PLAN_SEEDS := 200
const REROLL_SEEDS := 40
const REROLL_FROM := 700

var _main: MainGame
var _fails := 0
var _cases := 0

func _ready() -> void:
	await _case_new_run_plans()
	await _case_reroll_plans()
	await _case_trap_seed_climb()
	print("")
	print("VERIFY_SUMMIT %s (%d of %d cases failed)"
		% ["PASS" if _fails == 0 else "FAIL", _fails, _cases])
	get_tree().quit(0 if _fails == 0 else 1)

# --- cases ------------------------------------------------------------------

## Many new-run layouts: nothing reaches into the clear zone at the top.
func _case_new_run_plans() -> void:
	await _fresh_game()
	var spawner := _spawner()
	var limit := _limit()
	var bad := 0
	var highest := 0
	var checked := 0
	for i in PLAN_SEEDS:
		# The same call a real new climb makes (random seed each time).
		_main.call("_on_bottom_restart")
		var top := _highest_reserved(0)
		highest = maxi(highest, top)
		if top > limit:
			bad += 1
		checked += 1
		await _frame()
	_expect("new runs keep the summit clear", bad == 0 and highest > limit - 40,
		"%d layouts, %d reach past step %d (highest %d)"
		% [checked, bad, limit, highest])

## Save-shrine rerolls rebuild the climb above the checkpoint: same rule.
func _case_reroll_plans() -> void:
	await _fresh_game()
	var spawner := _spawner()
	var limit := _limit()
	var bad := 0
	var rerolled := 0
	for i in REROLL_SEEDS:
		var before := int(spawner.get("run_seed"))
		spawner.call("reroll_after", REROLL_FROM)
		if int(spawner.get("run_seed")) != before \
				and _count_above(REROLL_FROM) > 0:
			rerolled += 1
		if _highest_reserved(REROLL_FROM) > limit:
			bad += 1
		await _frame()
	_expect("rerolls keep the summit clear", bad == 0 and rerolled == REROLL_SEEDS,
		"%d of %d rerolled, %d reach past step %d"
		% [rerolled, REROLL_SEEDS, bad, limit])

## The layout that used to trap the player below the top: climb it to the end.
func _case_trap_seed_climb() -> void:
	await _fresh_game()
	var spawner := _spawner()
	spawner.call("debug_prepare_run", TRAP_SEED, int(spawner.get("first_step")))
	var gap_top := 0
	for entry in spawner.call("get_plan_entries"):
		if str(entry["scene_path"]).ends_with("gap.tscn"):
			gap_top = maxi(gap_top, int(entry["step"]))
	_main.debug_teleport(Stairs.STEP_COUNT - 14, 0)
	await _wait(0.5)
	var foot := 0
	var t := 0.0
	var falls := 0
	var last := _main.get_step_count()
	while not _main.is_biome_complete() and t < 40.0:
		_main.press_foot(foot)
		t += await _wait_frames(4)
		_main.release_foot(foot)
		t += await _wait_frames(26)
		foot = 1 - foot
		var now := _main.get_step_count()
		if now < last:
			falls += 1
		last = now
	_expect("trap layout reaches the summit", _main.is_biome_complete()
		and gap_top <= _limit(),
		"summit %s at step %d after %.0f s, %d falls, highest gap %d"
		% [_main.is_biome_complete(), _main.get_step_count(), t, falls, gap_top])

# --- helpers ------------------------------------------------------------------

func _spawner() -> Node:
	return _main.get_node("ObstacleSpawner")

func _limit() -> int:
	return Stairs.STEP_COUNT - int(_spawner().get("summit_clearance_steps"))

func _highest_reserved(above_step: int) -> int:
	var top := 0
	for entry in _spawner().call("get_plan_entries"):
		if int(entry["step"]) <= above_step:
			continue
		var reserved: Vector2i = entry["reserved"]
		top = maxi(top, reserved.y)
	return top

func _count_above(step: int) -> int:
	var n := 0
	for entry in _spawner().call("get_plan_entries"):
		if int(entry["step"]) > step:
			n += 1
	return n

func _fresh_game() -> void:
	if _main:
		_main.queue_free()
		await _frame()
		await _frame()
	Engine.time_scale = 1.0
	Features.apply_preset("full")
	Features.darkness = false
	seed(626262)
	_main = load("res://main.tscn").instantiate()
	var progress := _main.get_node("Progress")
	progress.set("persist", false)
	progress.set("persist_when_headless", false)
	_main.get_node("Tutorial").set("prompt_mode", 2)
	add_child(_main)
	await _frame()
	_main.start_for_probes()
	await _wait(0.3)

func _wait(seconds: float) -> void:
	var t := 0.0
	while t < seconds:
		t += await _frame()

func _wait_frames(count: int) -> float:
	var t := 0.0
	for i in count:
		t += await _frame()
	return t

func _frame() -> float:
	await get_tree().process_frame
	return get_process_delta_time()

func _expect(label: String, ok: bool, detail: String) -> void:
	_cases += 1
	if not ok:
		_fails += 1
	print("%-40s %s  %s" % [label, "ok  " if ok else "FAIL", detail])
