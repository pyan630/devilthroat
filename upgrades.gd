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

var active_items: Array[ItemData] = []

var _stamina: Node
var _darkness: Node
var _lighting: Node
var _debug_label: Label
var _sure_footing_stacks := 0
var _sure_footing_charges := 0
var _iron_shell_stacks := 0
var _iron_shell_charges := 0

func _ready() -> void:
	_stamina = get_node_or_null(stamina_path)
	_darkness = get_node_or_null(darkness_path)
	_lighting = get_node_or_null(lighting_path)
	_debug_label = get_node_or_null(debug_label_path) as Label

	if item_pool.is_empty():
		_load_pool()
	_apply_effects()
	_update_label()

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
	var pool := item_pool.duplicate()
	pool.shuffle()
	var result: Array[ItemData] = []
	for i in mini(count, pool.size()):
		result.append(pool[i])
	return result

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

	_apply_effects()
	_update_label()

## Called when a shrine is completed: Sure Footing charges come back.
func recharge_shrine() -> void:
	_sure_footing_charges = _sure_footing_stacks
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
	return bonus

## Full-run reset (used when darkness restarts the climb).
func reset_upgrades() -> void:
	active_items.clear()
	_sure_footing_stacks = 0
	_sure_footing_charges = 0
	_iron_shell_stacks = 0
	_iron_shell_charges = 0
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
		_stamina.call("set_max_stamina_multiplier", maxf(0.1, max_multiplier))
		_stamina.call("set_regen_multiplier", regen_multiplier)
	if _darkness:
		_darkness.call("set_rise_speed_multiplier", maxf(0.0, darkness_multiplier))
	if _lighting:
		_lighting.call("set_ember_bonus", ember_angle, ember_range)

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

	_debug_label.text = "Items: " + ("none" if parts.is_empty() else ", ".join(parts))
