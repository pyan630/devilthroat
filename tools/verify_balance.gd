extends Node
## Balance probe: ten shifted shrines, deterministic shrine offers, three item
## slots with replacement behavior, and the obstacle-density report.

const SEED := 20251206

var _main: MainGame
var _shrine: Shrine
var _spawner: ObstacleSpawner
var _upgrades: Upgrades
var _trinkets: TrinketManager
var _stamina: Stamina
var _ui: TrinketUI

var _lines: PackedStringArray = []
var _failed := false

func _ready() -> void:
	_main = load("res://main.tscn").instantiate()
	add_child(_main)
	_main.call("start_for_probes")
	await _wait(6)
	_shrine = _main.get_node("Shrine") as Shrine
	_spawner = _main.get_node("ObstacleSpawner") as ObstacleSpawner
	_upgrades = _main.get_node("Upgrades") as Upgrades
	_trinkets = _main.get_node("TrinketManager") as TrinketManager
	_stamina = _main.get_node("Stamina") as Stamina
	_ui = _main.get_node("UI/TrinketUI") as TrinketUI
	_spawner.debug_prepare_run(SEED, _spawner.first_step)
	await _wait(6)
	_check_shrines()
	await _check_shrine_determinism()
	_check_slot_limit_and_replacement()
	await _check_shrine_offer_ui()
	await _check_cleansing_slot()
	await _check_obstacle_density()
	_finish()

# --- Shrines --------------------------------------------------------------

func _check_shrines() -> void:
	var all_steps := _shrine.get_shrine_steps()
	# The tutorial shrine comes first at its fixed step; the ten seed-shifted
	# shrines follow.
	var tutorial_step := int(_shrine.get("tutorial_shrine_step"))
	_expect(all_steps.size() > 0 and int(all_steps[0]) == tutorial_step,
		"first shrine %s is not the tutorial shrine at %d" % [
			str(all_steps[0]) if all_steps.size() > 0 else "-", tutorial_step])
	if all_steps.size() > 1:
		_expect(int(all_steps[1]) - tutorial_step \
			>= int(_shrine.get("shrine_min_gap")),
			"first random shrine is too close to the tutorial shrine")
	var steps := all_steps.slice(1)
	var base := _shrine.get("shrine_base_steps") as Array
	var min_step := maxi(int(_shrine.get("shrine_min_step")),
		int(_shrine.get("section_one_last_step")) \
		+ int(_shrine.get("section_one_clearance")))
	_expect(steps.size() == 10, "expected 10 shrines, got %d" % steps.size())
	_expect(steps[0] >= min_step,
		"first shrine %d is inside section 1 (minimum %d)" % [
			steps[0], min_step])
	for i in mini(steps.size(), base.size()):
		var shift := absi(int(steps[i]) - int(base[i]))
		_expect(shift >= int(_shrine.get("shrine_shift_min")) \
			and shift <= int(_shrine.get("shrine_shift_max")),
			"shrine %d shift %d is outside 15-20" % [i, shift])
	for i in range(1, steps.size()):
		_expect(steps[i] - steps[i - 1] >= int(_shrine.get("shrine_min_gap")),
			"shrine gap at %d is too small" % steps[i])
	# Section 1's fixed obstacles keep their normal clearance.
	var section := _main.get_node("SectionOne") as SectionOne
	var fixed_steps: Array[int] = []
	for key in ["break_step", "boulder_step", "rock_step"]:
		fixed_steps.append(int(section.get(key)))
	for fixed_step in fixed_steps:
		for step in steps:
			_expect(absi(int(step) - fixed_step) >= 5,
				"shrine %d is too close to section-1 fixed step %d" % [
					step, fixed_step])
	for obstacle in section.get_fixed_obstacles():
		for step in steps:
			_expect(absi(int(step) - obstacle.step_number) >= 5,
				"shrine %d is too close to section-1 %s at %d" % [
					step, str(obstacle.scene_file_path).get_file(),
					obstacle.step_number])
	var save := _shrine.get_save_shrine_steps()
	var save_index := int(_shrine.get("save_shrine_index"))
	_expect(save.size() == 1 and int(save[0]) == int(steps[save_index]),
		"save shrine is not shrine index %d" % save_index)
	_lines.append("INFO shrines %s save %s" % [str(all_steps), str(save)])

func _check_shrine_determinism() -> void:
	var first := _shrine.get_shrine_steps()
	_spawner.debug_prepare_run(SEED, _spawner.first_step)
	await _wait(5)
	_expect(str(first) == str(_shrine.get_shrine_steps()),
		"same seed changed the shrine positions")
	_spawner.debug_prepare_run(SEED + 41, _spawner.first_step)
	await _wait(5)
	_spawner.debug_prepare_run(SEED, _spawner.first_step)
	await _wait(5)
	_expect(str(first) == str(_shrine.get_shrine_steps()),
		"shrine positions leaked from another seed")

# --- Item slots -----------------------------------------------------------

func _check_slot_limit_and_replacement() -> void:
	_upgrades.reset_upgrades()
	var pool := _upgrades.item_pool
	_expect(pool.size() >= 4, "item pool is too small")
	for i in 3:
		_expect(_upgrades.add_item(pool[i]), "could not fill slot %d" % i)
	_expect(_upgrades.get_item_slots().size() == 3,
		"slot list is not three entries")
	_expect(_ui.visible and _ui.get_item_slot_count() == 3,
		"item slot HUD is not visible with three slots")
	_expect(not _upgrades.has_free_slot(), "three slots report a free slot")
	var fourth := _fourth_distinct_item()
	_expect(fourth != null, "no fourth distinct item for the limit test")
	if fourth:
		_expect(not _upgrades.add_item(fourth),
			"a fourth item fit into three slots")
	_upgrades.prepare_offers(SEED, 1000, 2)
	var choices := _upgrades.get_offer_choices()
	var replacements := _upgrades.get_offer_replacements()
	_expect(choices.size() == 2, "full slots did not produce two offers")
	_expect(replacements.size() == choices.size(),
		"offer replacement list is the wrong size")
	var new_choices := 0
	for i in choices.size():
		if _upgrades.get_item_by_id(str(choices[i].id)) == null:
			new_choices += 1
			_expect(not replacements[i].is_empty(),
				"a new item offer showed no replacement")
			_expect(_upgrades.get_item_by_id(replacements[i]) != null,
				"offer replacement is not a held item")
	if new_choices >= 2:
		_expect(replacements[0] != replacements[1],
			"two choices replace the same item")
	# Apply a replacement whose lost item has a visible effect.
	var old := ""
	var slot := -1
	for i in choices.size():
		if replacements[i].is_empty():
			continue
		var candidate := _upgrades.get_item_by_id(replacements[i])
		if candidate and candidate.max_stamina_percent > 0.0:
			old = replacements[i]
			slot = i
			break
	if old.is_empty():
		for i in choices.size():
			if not replacements[i].is_empty():
				old = replacements[i]
				slot = i
				break
	_expect(not old.is_empty(), "no replacement offer to apply")
	if not old.is_empty():
		var lost := _upgrades.get_item_by_id(old)
		var new_item := choices[slot]
		var old_slot := _upgrades.get_slot_index(old)
		var old_max := _stamina.get_effective_max_stamina()
		_expect(_upgrades.replace_item(new_item, old),
			"replacement was rejected")
		_expect(_upgrades.get_item_by_id(old) == null,
			"replaced item is still held")
		_expect(_upgrades.get_item_by_id(str(new_item.id)) != null,
			"new item was not gained")
		_expect(_upgrades.get_item_slots().size() == 3,
			"replacement changed the slot count")
		_expect(_upgrades.get_item_slots()[old_slot]["id"] == str(new_item.id),
			"replacement did not stay in the affected slot")
		if lost and lost.max_stamina_percent > 0.0:
			_expect(_stamina.get_effective_max_stamina() < old_max,
				"replaced max-stamina effect stayed active")
		_expect(not _ui.get("_item_flash").is_empty() \
			and float(_ui.get("_item_flash")[old_slot]) > 0.0,
			"replaced item slot did not flash")
	# Long Stride stacks inside its existing slot.
	_upgrades.reset_upgrades()
	var long_stride := _find_item("long_stride")
	_expect(long_stride != null, "missing long_stride")
	if long_stride:
		_expect(_upgrades.add_item(pool[0]), "stack setup slot 0 failed")
		_expect(_upgrades.add_item(pool[1]), "stack setup slot 1 failed")
		_expect(_upgrades.add_item(long_stride), "long stride did not fit")
		_expect(_upgrades.add_item(long_stride), "long stride did not stack")
		var slots := _upgrades.get_item_slots()
		_expect(slots.size() == 3 and slots[2]["id"] == "long_stride" \
			and int(slots[2]["count"]) == 2,
			"long stride did not stack within one slot")
		_expect(not _upgrades.has_free_slot(),
			"stacking a held item consumed a new slot")
		var state := _upgrades.make_save_state()
		_upgrades.reset_upgrades()
		_upgrades.restore_save_state(state)
		var restored := _upgrades.get_item_slots()
		_expect(restored.size() == 3 and restored[2]["id"] == "long_stride" \
			and int(restored[2]["count"]) == 2,
			"checkpoint restore lost the item slots or stack")
	_lines.append("INFO slots=%s" % str(_upgrades.get_item_slots()))

func _fourth_distinct_item() -> ItemData:
	for item in _upgrades.item_pool:
		if _upgrades.get_item_by_id(str(item.id)) == null:
			return item
	return null

func _find_item(id: String) -> ItemData:
	for item in _upgrades.item_pool:
		if str(item.id) == id:
			return item
	return null

# --- Shrine offer UI / notice --------------------------------------------

func _check_shrine_offer_ui() -> void:
	_upgrades.reset_upgrades()
	var pool := _upgrades.item_pool
	for i in 3:
		_upgrades.add_item(pool[i])
	_shrine.reset_shrine()
	_shrine.call("_begin", 0)
	await _wait(110)
	_expect(_shrine.is_active(), "shrine did not open for the offer test")
	var replacements := _shrine.get_choice_replacements()
	_expect(replacements.size() == 2,
		"shrine did not prepare two replacement offers")
	var side := -1
	for i in replacements.size():
		if not replacements[i].is_empty():
			side = i
			break
	_expect(side >= 0, "no shrine offer had a replacement")
	if side >= 0:
		var lost_id := replacements[side]
		var lost := _upgrades.get_item_by_id(lost_id)
		var gained := _shrine.get_choices()[side]
		var label := _main.get_node(
			"UI/ShrineUI/Panel/Choices/LeftName" if side == 0
			else "UI/ShrineUI/Panel/Choices/RightName") as Label
		_expect(label != null and label.text.contains("(replaces "),
			"choice label does not show the replaced item")
		_shrine.choose(side)
		await _wait(2)
		var notice := _shrine.get_confirmation_text()
		_expect(notice.contains("lost") and notice.contains("gained"),
			"replacement notice is missing: %s" % notice)
		_expect(_upgrades.get_item_by_id(lost_id) == null,
			"notice replacement did not remove the old item")
		_expect(_upgrades.get_item_by_id(str(gained.id)) != null,
			"notice replacement did not add the new item")
		await _wait(140)
		_shrine.reset_shrine()

func _check_cleansing_slot() -> void:
	_upgrades.reset_upgrades()
	var pool := _upgrades.item_pool
	for i in 3:
		_upgrades.add_item(pool[i])
	var before := _upgrades.get_item_slots()
	_trinkets.reset_run()
	_trinkets.debug_equip("old_compass")
	_trinkets.debug_set_state(0, TrinketManager.State.BROKEN)
	var step := int(_shrine.get_shrine_steps()[1])
	_trinkets.debug_force_cleansing_target(step)
	_shrine.reset_shrine()
	_shrine.call("_begin", 1)
	await _wait(110)
	var side := int(_shrine.get_cleansing_side())
	_expect(side >= 0, "cleansing was not offered with full slots")
	if side >= 0:
		_shrine.choose(side)
		await _wait(260)
		_expect(str(before) == str(_upgrades.get_item_slots()),
			"cleansing used or replaced an item slot")

# --- Obstacle density -----------------------------------------------------

func _check_obstacle_density() -> void:
	var seeds := [20251206, -8754458537966122500, 1, 2, 3, 4, 5, 7,
		9, 11, 13, 15, 16, 17, 18, 19, 21, 22, 24, 42, 99, 123, 777,
		2026, 55555, 123456, 777777, 999999]
	var before_total := 0
	var after_total := 0
	for seed_value in seeds:
		_spawner.obstacle_density_multiplier = 1.0
		_spawner.debug_prepare_run(seed_value, _spawner.first_step)
		await _wait(4)
		var before := _spawner.get_plan_entries().size()
		_spawner.obstacle_density_multiplier = 1.25
		_spawner.debug_prepare_run(seed_value, _spawner.first_step)
		await _wait(4)
		var after := _spawner.get_plan_entries().size()
		before_total += before
		after_total += after
		_lines.append("INFO obstacle seed %d before=%d after=%d" % [
			seed_value, before, after])
	_expect(after_total > before_total,
		"obstacle density did not increase")
	_lines.append("INFO obstacle total before=%d after=%d ratio=%.3f" % [
		before_total, after_total, float(after_total) / maxf(1.0, before_total)])

# --- Finish ---------------------------------------------------------------

func _wait(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame

func _expect(ok: bool, message: String) -> void:
	if ok:
		_lines.append("PASS %s" % message)
	else:
		_failed = true
		_lines.append("FAIL %s" % message)
		print("verify_balance: FAIL - %s" % message)

func _finish() -> void:
	var path := OS.get_environment("VERIFY_OUT")
	if path.is_empty():
		path = "user://verify_balance_out.txt"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file:
		file.store_string("\n".join(_lines) + "\n")
		file.close()
	print("verify_balance: %s (%d checks)" % [
		"FAIL" if _failed else "PASS", _lines.size()])
	print("verify_balance: wrote " + path)
	get_tree().quit(1 if _failed else 0)
