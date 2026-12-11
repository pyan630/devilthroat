class_name Upgrades
extends Node
## Shrine item pool and active-item effects.
##
## All item resources live in res://items/ and are loaded automatically.
## Effects are applied through small public hooks on stamina/darkness/lighting;
## charge-based items (Sure Footing, Iron Shell) are queried by main/section.

@export_group("Item data")
@export var item_dir := "res://items"
@export var item_pool: Array[ItemData] = []
## Maximum number of distinct shrine item slots. Stackable picks share a slot.
@export var max_item_slots := 3

signal items_changed
signal item_replaced(slot_index: int, lost: ItemData, gained: ItemData)

@export_group("References")
@export var stamina_path: NodePath
@export var darkness_path: NodePath
@export var lighting_path: NodePath
@export var debug_label_path: NodePath
@export var trinkets_path: NodePath

var active_items: Array[ItemData] = []
var _slot_order: Array[String] = []
var _offer_rng := RandomNumberGenerator.new()
var _offer_choices: Array[ItemData] = []
var _offer_replacements: Array[String] = []

var _stamina: Stamina
var _darkness: Darkness
var _lighting: Lighting
var _debug_label: Label
var _trinkets: TrinketManager
var _sure_footing_stacks := 0
var _sure_footing_charges := 0
var _iron_shell_stacks := 0
var _iron_shell_charges := 0
var _adrenaline_available := false
var _adrenaline_remaining := 0
var _last_adrenaline_section := -1

func _ready() -> void:
	_stamina = get_node_or_null(stamina_path) as Stamina
	_darkness = get_node_or_null(darkness_path) as Darkness
	_lighting = get_node_or_null(lighting_path) as Lighting
	_debug_label = get_node_or_null(debug_label_path) as Label
	_trinkets = get_node_or_null(trinkets_path) as TrinketManager

	if item_pool.is_empty():
		_load_pool()
	_apply_effects()
	_update_label()

func _process(_delta: float) -> void:
	# Adrenaline reacts to the darkness crossing its threshold.
	if _adrenaline_available and _has_adrenaline() and _darkness:
		var level := _darkness.get_darkness_level()
		if level > 0.6:
			_activate_adrenaline()

func _load_pool() -> void:
	var dir := DirAccess.open(item_dir)
	if dir == null:
		push_warning("Upgrades: could not open item directory " + item_dir)
		return
	var seen: Dictionary = {}
	for file in dir.get_files():
		var source_name := file
		# Exported .tres/.res resources are listed as remapped files.
		if source_name.ends_with(".remap"):
			source_name = source_name.trim_suffix(".remap")
		if not (source_name.ends_with(".tres") or source_name.ends_with(".res")):
			continue
		var resource_path := item_dir.path_join(source_name)
		if seen.has(resource_path):
			continue
		seen[resource_path] = true
		var resource := load(resource_path)
		if resource is ItemData:
			item_pool.append(resource)

# --- Item drawing / picking ----------------------------------------------

## Draw up to `count` different random items from the pool.
func draw_choices(count := 2) -> Array[ItemData]:
	if not Features.items:
		return []
	var pool: Array[ItemData] = []
	for item in item_pool:
		if _item_count(str(item.id)) < _max_stacks(item):
			pool.append(item)
	pool.shuffle()
	var result: Array[ItemData] = []
	for i in mini(count, pool.size()):
		result.append(pool[i])
	return result

## Prepare the deterministic shrine offer for one shrine step. When every slot
## is full each new-item choice carries a held item it would replace; stackable
## items already in a slot stay stackable without a replacement.
func prepare_offers(seed_value: int, shrine_step: int, count := 2) -> void:
	_offer_choices.clear()
	_offer_replacements.clear()
	if not Features.items:
		return
	_offer_rng.seed = seed_value ^ (shrine_step * 0x9E3779B1) ^ 0x5A17C0DE
	var pool: Array[ItemData] = []
	for item in item_pool:
		if _item_count(str(item.id)) < _max_stacks(item):
			pool.append(item)
	for i in range(pool.size() - 1, 0, -1):
		var j := _offer_rng.randi_range(0, i)
		var swap := pool[i]
		pool[i] = pool[j]
		pool[j] = swap
	_offer_choices.clear()
	for i in mini(count, pool.size()):
		_offer_choices.append(pool[i])
	_offer_replacements.clear()
	var used: Array[String] = []
	for item in _offer_choices:
		var replacement := ""
		var item_id := str(item.id)
		if _item_count(item_id) == 0 \
				and _slot_order.size() >= maxi(0, max_item_slots):
			var candidates: Array[String] = []
			for id in _slot_order:
				if not used.has(id):
					candidates.append(id)
			if candidates.is_empty():
				candidates.assign(_slot_order)
			if not candidates.is_empty():
				replacement = candidates[
					_offer_rng.randi_range(0, candidates.size() - 1)]
				used.append(replacement)
		_offer_replacements.append(replacement)

func get_offer_choices() -> Array[ItemData]:
	return _offer_choices.duplicate()

func get_offer_replacement(side: int) -> String:
	if side < 0 or side >= _offer_replacements.size():
		return ""
	return _offer_replacements[side]

func get_offer_replacements() -> Array[String]:
	return _offer_replacements.duplicate()

func get_item_slots() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for i in maxi(0, max_item_slots):
		if i < _slot_order.size():
			var id := _slot_order[i]
			result.append({
				"id": id,
				"item": get_item_by_id(id),
				"count": _item_count(id),
			})
		else:
			result.append({"id": "", "item": null, "count": 0})
	return result

func get_slot_index(id: String) -> int:
	return _slot_order.find(id)

func get_item_by_id(id: String) -> ItemData:
	for item in active_items:
		if str(item.id) == id:
			return item
	return null

func has_free_slot() -> bool:
	return _slot_order.size() < maxi(0, max_item_slots)

func _item_count(id: String) -> int:
	var count := 0
	for item in active_items:
		if str(item.id) == id:
			count += 1
	return count

func _max_stacks(item: ItemData) -> int:
	var id := str(item.id)
	if id == "long_stride":
		return 2
	if id == "anchor_boots" or id == "grip_wraps" or id == "adrenaline":
		return 1
	return 99

func _has_adrenaline() -> bool:
	for item in active_items:
		if item.adrenaline_free_steps > 0:
			return true
	return false

func _activate_adrenaline() -> void:
	if not _adrenaline_available or not _has_adrenaline():
		return
	for item in active_items:
		if item.adrenaline_free_steps > 0:
			_adrenaline_remaining = maxi(_adrenaline_remaining, item.adrenaline_free_steps)
			_adrenaline_available = false
			_update_label()
			return

## Called by main.gd when a step lands, to recharge Adrenaline once per section.
func on_step_reached(step_count: int) -> void:
	var section := int(step_count / 70) + 1
	if section == _last_adrenaline_section:
		return
	_last_adrenaline_section = section
	if _has_adrenaline():
		_adrenaline_available = true
		_update_label()

## Consume free steps for the current step/stride. Returns true if the whole
## step should cost no stamina.
func consume_adrenaline_steps(count: int) -> bool:
	if _adrenaline_remaining <= 0 or count <= 0:
		return false
	_adrenaline_remaining = maxi(0, _adrenaline_remaining - count)
	_update_label()
	return true

func has_adrenaline_free_step() -> bool:
	return _adrenaline_remaining > 0

## Called by collapsing stairs when they begin their chase.
func on_collapsing_stairs_triggered() -> void:
	_activate_adrenaline()

## Add one item. Returns false when the item is maxed or every slot is full.
func add_item(item: ItemData) -> bool:
	if not Features.items or item == null:
		return false
	var id := str(item.id)
	if _item_count(id) >= _max_stacks(item):
		return false
	if _item_count(id) == 0 and not has_free_slot():
		return false
	if _item_count(id) == 0:
		_slot_order.append(id)
	active_items.append(item)
	_add_item_charges(item)
	_apply_effects()
	_update_label()
	items_changed.emit()
	return true

## Replace one held item slot with a new item, preserving the slot position.
func replace_item(item: ItemData, replace_id: String) -> bool:
	if not Features.items:
		return false
	if item == null or replace_id.is_empty():
		return false
	if str(item.id) == replace_id or _item_count(str(item.id)) > 0:
		return false
	var slot_index := get_slot_index(replace_id)
	var lost := get_item_by_id(replace_id)
	if slot_index < 0 or lost == null:
		return false
	for old in active_items.duplicate():
		if str(old.id) == replace_id:
			_remove_item_charges(old)
			active_items.erase(old)
	_slot_order[slot_index] = str(item.id)
	active_items.append(item)
	_add_item_charges(item)
	_apply_effects()
	_update_label()
	item_replaced.emit(slot_index, lost, item)
	items_changed.emit()
	return true

func remove_item(id: String) -> bool:
	var slot_index := get_slot_index(id)
	if slot_index < 0:
		return false
	for item in active_items.duplicate():
		if str(item.id) == id:
			_remove_item_charges(item)
			active_items.erase(item)
	_slot_order.remove_at(slot_index)
	_apply_effects()
	_update_label()
	items_changed.emit()
	return true

func _add_item_charges(item: ItemData) -> void:
	if item.sure_footing_charges > 0:
		_sure_footing_stacks += item.sure_footing_charges
		_sure_footing_charges += item.sure_footing_charges
	if item.iron_shell_charges > 0:
		_iron_shell_stacks += item.iron_shell_charges
		_iron_shell_charges += item.iron_shell_charges
	if item.adrenaline_free_steps > 0:
		_adrenaline_available = true
		_adrenaline_remaining = 0

func _remove_item_charges(item: ItemData) -> void:
	if item.sure_footing_charges > 0:
		_sure_footing_stacks = maxi(0,
			_sure_footing_stacks - item.sure_footing_charges)
		_sure_footing_charges = mini(_sure_footing_charges,
			_sure_footing_stacks)
	if item.iron_shell_charges > 0:
		_iron_shell_stacks = maxi(0,
			_iron_shell_stacks - item.iron_shell_charges)
		_iron_shell_charges = mini(_iron_shell_charges, _iron_shell_stacks)
	if item.adrenaline_free_steps > 0 and not _has_adrenaline():
		_adrenaline_available = false
		_adrenaline_remaining = 0

## Called when a shrine is completed: Sure Footing charges come back.
func recharge_shrine() -> void:
	_sure_footing_charges = _sure_footing_stacks
	_adrenaline_remaining = 0
	_adrenaline_available = _has_adrenaline()
	_update_label()

func consume_sure_footing() -> bool:
	if _sure_footing_charges <= 0:
		return false
	_sure_footing_charges -= 1
	_update_label()
	return true

func consume_iron_shell() -> bool:
	if _iron_shell_charges <= 0:
		return false
	_iron_shell_charges -= 1
	_update_label()
	return true

func get_warning_bonus() -> float:
	var bonus := 0.0
	for item in active_items:
		bonus += item.warning_lead_bonus
	if _trinkets:
		bonus += _trinkets.get_warning_bonus()
	return bonus

## Full-run reset (used when darkness restarts the climb).
func reset_upgrades() -> void:
	active_items.clear()
	_slot_order.clear()
	_offer_choices.clear()
	_offer_replacements.clear()
	_sure_footing_stacks = 0
	_sure_footing_charges = 0
	_iron_shell_stacks = 0
	_iron_shell_charges = 0
	_adrenaline_available = false
	_adrenaline_remaining = 0
	_last_adrenaline_section = -1
	_apply_effects()
	_update_label()
	items_changed.emit()

## In-memory checkpoint snapshot: slot order, stack counts and charges.
func make_save_state() -> Dictionary:
	var ids: Array[String] = []
	for item in active_items:
		ids.append(str(item.id))
	var counts: Dictionary = {}
	for id in _slot_order:
		counts[id] = _item_count(id)
	return {
		"ids": ids,
		"slots": _slot_order.duplicate(),
		"counts": counts,
		"sure_charges": _sure_footing_charges,
		"sure_stacks": _sure_footing_stacks,
		"iron_charges": _iron_shell_charges,
		"iron_stacks": _iron_shell_stacks,
	}

## Restore the active items and charges saved at the save shrine.
func restore_save_state(state: Dictionary) -> void:
	reset_upgrades()
	var slots: Array = state.get("slots", [])
	var counts: Dictionary = state.get("counts", {})
	if not slots.is_empty():
		for id in slots:
			var item := _find_item(str(id))
			if item == null:
				continue
			var count := maxi(1, int(counts.get(str(id), 1)))
			for n in count:
				if not add_item(item):
					break
	else:
		var ids: Array = state.get("ids", [])
		for id in ids:
			var item := _find_item(str(id))
			if item:
				if not add_item(item):
					break
	_sure_footing_stacks = int(state.get("sure_stacks", 0))
	_sure_footing_charges = int(state.get("sure_charges", 0))
	_iron_shell_stacks = int(state.get("iron_stacks", 0))
	_iron_shell_charges = int(state.get("iron_charges", 0))
	_apply_effects()
	_update_label()
	items_changed.emit()

func _find_item(id: String) -> ItemData:
	for item in item_pool:
		if str(item.id) == id:
			return item
	return null

# --- Effects --------------------------------------------------------------

func get_big_step_stamina_multiplier(base: float) -> float:
	var result := base
	for item in active_items:
		result += item.big_step_cost_delta
	return maxf(1.25, result)

func get_normal_step_cost_multiplier() -> float:
	var result := 1.0
	for item in active_items:
		result += item.normal_step_cost_percent
	return result

func get_big_step_charge_bonus() -> float:
	var result := 0.0
	for item in active_items:
		result += item.big_step_charge_bonus
	return result

func get_wind_knockback(base: int) -> int:
	var result := base
	for item in active_items:
		result -= item.wind_push_reduction
	return maxi(0, result)

func has_instant_brace() -> bool:
	for item in active_items:
		if item.instant_brace:
			return true
	return false

func has_wet_normal_slip_immunity() -> bool:
	for item in active_items:
		if item.wet_normal_slip_immunity:
			return true
	return false

func get_wet_big_slip_chance(base: float) -> float:
	var result := base
	for item in active_items:
		if item.wet_big_slip_chance_override >= 0.0:
			result = item.wet_big_slip_chance_override
	return clampf(result, 0.0, 1.0)

func _apply_effects() -> void:
	if not Features.items:
		if _stamina:
			_stamina.set_max_stamina_multiplier(1.0)
			_stamina.set_regen_multiplier(1.0)
		if _darkness:
			_darkness.set_rise_speed_multiplier(1.0)
		return
	var max_multiplier := 1.0
	var darkness_multiplier := 1.0
	var regen_multiplier := 1.0
	var ember_angle := 0.0
	var ember_range := 0.0

	for item in active_items:
		max_multiplier += item.max_stamina_percent
		darkness_multiplier += item.darkness_rise_percent
		regen_multiplier += item.regen_percent
		ember_angle += item.spotlight_angle_bonus
		ember_range += item.spotlight_range_bonus

	if _stamina:
		_stamina.set_max_stamina_multiplier(maxf(0.1, max_multiplier))
		_stamina.set_regen_multiplier(regen_multiplier)
	if _darkness:
		_darkness.set_rise_speed_multiplier(maxf(0.0, darkness_multiplier))
	if _lighting:
		_lighting.set_ember_bonus(ember_angle, ember_range)

# --- Debug label ----------------------------------------------------------

func _update_label() -> void:
	if _debug_label == null:
		return

	var counts := {}
	for item in active_items:
		counts[item.display_name] = int(counts.get(item.display_name, 0)) + 1

	var parts: Array[String] = []
	for item_name in counts:
		var count := int(counts[item_name])
		parts.append(item_name if count == 1 else "%s x%d" % [item_name, count])
	if _sure_footing_stacks > 0:
		parts.append("Sure Footing %d/%d" % [_sure_footing_charges, _sure_footing_stacks])
	if _iron_shell_stacks > 0:
		parts.append("Iron Shell shield %d" % _iron_shell_charges)
	if _has_adrenaline():
		if _adrenaline_remaining > 0:
			parts.append("Adrenaline %d free" % _adrenaline_remaining)
		elif _adrenaline_available:
			parts.append("Adrenaline ready")
		else:
			parts.append("Adrenaline spent")

	_debug_label.text = "Items: " + ("none" if parts.is_empty() else ", ".join(parts))
