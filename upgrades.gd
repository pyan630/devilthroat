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

@export_group("References")
@export var stamina_path: NodePath
@export var darkness_path: NodePath
@export var lighting_path: NodePath
@export var debug_label_path: NodePath
@export var trinkets_path: NodePath

var active_items: Array[ItemData] = []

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
	var pool: Array[ItemData] = []
	for item in item_pool:
		if _item_count(str(item.id)) < _max_stacks(item):
			pool.append(item)
	pool.shuffle()
	var result: Array[ItemData] = []
	for i in mini(count, pool.size()):
		result.append(pool[i])
	return result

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

## Add one item and immediately apply/stack its effects.
func add_item(item: ItemData) -> void:
	if item == null:
		return
	active_items.append(item)

	if item.sure_footing_charges > 0:
		_sure_footing_stacks += item.sure_footing_charges
		_sure_footing_charges += item.sure_footing_charges
	if item.iron_shell_charges > 0:
		_iron_shell_stacks += item.iron_shell_charges
		_iron_shell_charges += item.iron_shell_charges
	if item.adrenaline_free_steps > 0:
		_adrenaline_available = true
		_adrenaline_remaining = 0

	_apply_effects()
	_update_label()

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
	_sure_footing_stacks = 0
	_sure_footing_charges = 0
	_iron_shell_stacks = 0
	_iron_shell_charges = 0
	_adrenaline_available = false
	_adrenaline_remaining = 0
	_last_adrenaline_section = -1
	_apply_effects()
	_update_label()

## In-memory checkpoint snapshot: active item ids and charge counts.
func make_save_state() -> Dictionary:
	var ids: Array[String] = []
	for item in active_items:
		ids.append(str(item.id))
	return {
		"ids": ids,
		"sure_charges": _sure_footing_charges,
		"sure_stacks": _sure_footing_stacks,
		"iron_charges": _iron_shell_charges,
		"iron_stacks": _iron_shell_stacks,
	}

## Restore the active items and charges saved at the save shrine.
func restore_save_state(state: Dictionary) -> void:
	reset_upgrades()
	var ids: Array = state.get("ids", [])
	for id in ids:
		var item := _find_item(str(id))
		if item:
			add_item(item)
	_sure_footing_stacks = int(state.get("sure_stacks", 0))
	_sure_footing_charges = int(state.get("sure_charges", 0))
	_iron_shell_stacks = int(state.get("iron_stacks", 0))
	_iron_shell_charges = int(state.get("iron_charges", 0))
	_apply_effects()
	_update_label()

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
