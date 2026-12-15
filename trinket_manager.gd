class_name TrinketManager
extends Node
## One biome trinket slot, its crack states and its per-state effects.
##
## Trinkets are separate from shrine items. The manager owns the data-driven
## trinket pool, the pickup (automatic into an empty slot, a keep/take choice
## when one is already carried), the crack roll, and the cleansing option used
## by shrines. The carried trinket stays with the player: through catches,
## restarts and (via Progress) between sessions. A broken trinket blocks new
## ones until a shrine cleanses it.

signal slots_changed
signal state_changed(slot: int, old_state: int, new_state: int)
signal cleansed(slot: int)

enum State { INTACT, SLIGHTLY_CRACKED, CRACKED, VERY_CRACKED, BROKEN }

const STATE_NAMES := [
	"INTACT", "SLIGHTLY CRACKED", "CRACKED", "VERY CRACKED", "BROKEN",
]

@export_group("Trinket data")
@export var trinket_dir := "res://trinkets"
@export var trinket_pool: Array[TrinketData] = []
## More slots can be added later; this biome only fills slot 0.
@export var slot_count := 1
## Chance that a hit or a slip cracks the trinket one state (stumbles never
## crack it).
@export_range(0.0, 1.0, 0.01) var crack_chance := 0.1
## "Per section" trinket effects use this many steps per section.
@export var section_length := 70

@export_group("References")
@export_node_path("Node") var hud_path: NodePath
@export_node_path("Node") var darkness_path: NodePath
## Progress store: the carried trinket is saved there and restored on start.
@export_node_path("Node") var progress_path: NodePath

const TINT_VERY_CRACKED := Color(0.82, 0.46, 1.0)
const TINT_BROKEN := Color(1.0, 0.34, 0.28)

var run_seed := 0
var pool_empty := false

## Trinket selection, crack rolls and cleansing picks each have their own
## stream. None of them touch the global RNG used by shrine item offers.
var _select_rng := RandomNumberGenerator.new()
var _crack_rng := RandomNumberGenerator.new()
var _system_rng := RandomNumberGenerator.new()
## Untyped to avoid a GameRefs <-> HudFeedback class-reference cycle.
var _hud = null
var _darkness: Darkness
var _progress: Node
var _slot_trinkets: Array[TrinketData] = []
var _slot_states: Array[int] = []
var _gap_ignored_sections: Dictionary = {}
var _cleansing_used := false
var _cleansing_offered := false
var _cleansing_target_step := -1

func _ready() -> void:
	_hud = get_node_or_null(hud_path)
	_darkness = get_node_or_null(darkness_path) as Darkness
	if trinket_pool.is_empty():
		_load_pool()
	trinket_pool.sort_custom(func(a: TrinketData, b: TrinketData) -> bool:
		return str(a.id) < str(b.id))
	_init_slots()
	var boot_rng := RandomNumberGenerator.new()
	boot_rng.randomize()
	seed_run(boot_rng.seed)
	_progress = get_node_or_null(progress_path)
	_restore_from_progress()
	slots_changed.connect(_store_to_progress)
	_apply_darkness_effect()
	slots_changed.emit()

## The trinket carried at the end of the last session comes back.
func _restore_from_progress() -> void:
	if _progress == null or not _progress.has_method("get_trinket_id"):
		return
	var id := str(_progress.call("get_trinket_id"))
	if id.is_empty():
		return
	for trinket in trinket_pool:
		if str(trinket.id) == id:
			_slot_trinkets[0] = trinket
			_slot_states[0] = clampi(int(_progress.call("get_trinket_state")),
				State.INTACT, State.BROKEN)
			return

func _store_to_progress() -> void:
	if _progress == null or not _progress.has_method("set_trinket"):
		return
	var slot := _first_occupied_slot()
	if slot < 0:
		_progress.call("set_trinket", "", 0)
	else:
		_progress.call("set_trinket", str(_slot_trinkets[slot].id),
			_slot_states[slot])

func _load_pool() -> void:
	var dir := DirAccess.open(trinket_dir)
	if dir == null:
		pool_empty = true
		push_warning("Trinkets: could not open %s; no trinket pool"
			% trinket_dir)
		return
	var seen: Dictionary = {}
	for file in dir.get_files():
		var source_name := file
		# Export-safe: exported resources are listed as .remap files.
		if source_name.ends_with(".remap"):
			source_name = source_name.trim_suffix(".remap")
		if not (source_name.ends_with(".tres") or source_name.ends_with(".res")):
			continue
		var resource_path := trinket_dir.path_join(source_name)
		if seen.has(resource_path):
			continue
		seen[resource_path] = true
		var resource := load(resource_path)
		if resource is TrinketData:
			trinket_pool.append(resource)
	pool_empty = trinket_pool.is_empty()
	if pool_empty:
		push_warning("Trinkets: no valid trinket resources found in %s" \
			% trinket_dir)

func _init_slots() -> void:
	slot_count = maxi(1, slot_count)
	_slot_trinkets.resize(slot_count)
	_slot_states.resize(slot_count)
	for i in slot_count:
		_slot_trinkets[i] = null
		_slot_states[i] = State.INTACT

# --- Lifecycle ------------------------------------------------------------

## Seed all three trinket streams from the run seed. This does not clear the
## held trinket; reset_run() owns that.
func seed_run(seed_value: int) -> void:
	run_seed = seed_value
	_select_rng.seed = seed_value ^ 0x5EED11
	_crack_rng.seed = seed_value ^ 0xC0FFEE
	_system_rng.seed = seed_value ^ 0x51A7E

func reseed_run() -> void:
	var boot_rng := RandomNumberGenerator.new()
	boot_rng.randomize()
	seed_run(boot_rng.seed)
	reset_run()

## A new climb (bottom restart / Play Again): the carried trinket stays, with
## its crack state; only the per-run rules start over.
func new_climb() -> void:
	_gap_ignored_sections.clear()
	_cleansing_used = false
	_cleansing_offered = false
	_cleansing_target_step = -1
	_apply_darkness_effect()
	slots_changed.emit()

## Full reset (tests, debug): the trinket is dropped too.
func reset_run() -> void:
	for i in slot_count:
		_slot_trinkets[i] = null
		_slot_states[i] = State.INTACT
	_gap_ignored_sections.clear()
	_cleansing_used = false
	_cleansing_offered = false
	_cleansing_target_step = -1
	_apply_darkness_effect()
	slots_changed.emit()

## Deterministic probe hook. Clears the held trinket and resets RNG state.
func debug_prepare_run(seed_value: int) -> void:
	seed_run(seed_value)
	reset_run()

## Probe hook: equip a specific data resource without consuming the run RNG.
func debug_equip(trinket_id: String) -> bool:
	for trinket in trinket_pool:
		if str(trinket.id) == trinket_id:
			_slot_trinkets[0] = trinket
			_slot_states[0] = State.INTACT
			_gap_ignored_sections.clear()
			_apply_darkness_effect()
			slots_changed.emit()
			return true
	return false

func debug_set_state(slot: int, state: int) -> void:
	if slot < 0 or slot >= slot_count or _slot_trinkets[slot] == null:
		return
	_slot_states[slot] = clampi(state, State.INTACT, State.BROKEN)
	_apply_darkness_effect()
	slots_changed.emit()

# --- Pickup / crack -------------------------------------------------------

func equip_random(slot: int = -1, show_notice := true) -> bool:
	if not Features.remains_and_trinkets:
		return false
	if trinket_pool.is_empty():
		return false
	var target_slot := slot
	if target_slot < 0:
		target_slot = _first_empty_slot()
	if target_slot < 0 or target_slot >= slot_count:
		return false
	if _slot_trinkets[target_slot] != null:
		return false
	var trinket := trinket_pool[
		_select_rng.randi_range(0, trinket_pool.size() - 1)]
	_slot_trinkets[target_slot] = trinket
	_slot_states[target_slot] = State.INTACT
	_gap_ignored_sections.clear()
	_apply_darkness_effect()
	if _hud and show_notice:
		_hud.show_trinket_found(trinket.display_name, trinket.description,
			trinket.get_effect_text(State.INTACT))
	slots_changed.emit()
	return true

## Every hit or slip calls this once; the export controls the roll.
## Stumbles never crack the trinket.
func try_crack(reason: String = "") -> bool:
	if not Features.remains_and_trinkets:
		return false
	if reason == "stumble":
		return false
	var slot := _first_occupied_slot()
	if slot < 0 or _slot_states[slot] >= State.BROKEN:
		return false
	if _crack_rng.randf() >= crack_chance:
		return false
	return _crack_slot(slot)

## Save-shrine catch: the trinket is kept exactly as it is.
func on_checkpoint_restart() -> void:
	pass

# --- Keep or take (a new trinket while one is carried) ---------------------

## True when the carried trinket is broken: it blocks new ones until cleansed.
func is_carried_broken() -> bool:
	var slot := _first_occupied_slot()
	return slot >= 0 and _slot_states[slot] >= State.BROKEN

## A random trinket other than the carried one (null if there is none).
func pick_offer() -> TrinketData:
	var held := get_active_trinket()
	var options: Array[TrinketData] = []
	for trinket in trinket_pool:
		if held == null or trinket.id != held.id:
			options.append(trinket)
	if options.is_empty():
		return null
	return options[_select_rng.randi_range(0, options.size() - 1)]

## Replace the carried trinket with `trinket`, intact.
func take_trinket(trinket: TrinketData) -> bool:
	if trinket == null or not Features.remains_and_trinkets:
		return false
	var slot := _first_occupied_slot()
	if slot < 0:
		slot = 0
	_slot_trinkets[slot] = trinket
	_slot_states[slot] = State.INTACT
	_gap_ignored_sections.clear()
	_apply_darkness_effect()
	slots_changed.emit()
	return true

func _crack_slot(slot: int) -> bool:
	var old_state: int = _slot_states[slot]
	if old_state >= State.BROKEN:
		return false
	var new_state := old_state + 1
	_slot_states[slot] = new_state
	_apply_darkness_effect()
	var trinket := _slot_trinkets[slot]
	if _hud and trinket:
		_hud.show_trinket_state(
			"Your %s %s:" % [trinket.display_name, _state_phrase(new_state)],
			trinket.get_effect_text(new_state), _state_tint(new_state))
	state_changed.emit(slot, old_state, new_state)
	slots_changed.emit()
	return true

func cleanse() -> bool:
	var slot := _first_cracked_slot()
	if slot < 0:
		return false
	var old_state: int = _slot_states[slot]
	_slot_states[slot] = State.INTACT
	_gap_ignored_sections.clear()
	_apply_darkness_effect()
	if _hud and _slot_trinkets[slot]:
		var trinket := _slot_trinkets[slot]
		_hud.show_trinket_state(
			"Your %s is restored:" % trinket.display_name,
			trinket.get_effect_text(State.INTACT))
	cleansed.emit(slot)
	state_changed.emit(slot, old_state, State.INTACT)
	slots_changed.emit()
	return true

# --- Shrine cleansing offer ----------------------------------------------

## At most once per run, at a randomly chosen remaining shrine. The caller
## passes the shrine steps; if the chosen target is missed because the trinket
## is no longer cracked, the next eligible shrine chooses a fresh target.
func should_offer_cleansing(current_step: int,
		shrine_steps: Array[int]) -> bool:
	if _cleansing_used or _cleansing_offered or not can_cleanse():
		return false
	var remaining: Array[int] = []
	for step in shrine_steps:
		if step >= current_step:
			remaining.append(step)
	if remaining.is_empty():
		return false
	if _cleansing_target_step < 0 \
			or not remaining.has(_cleansing_target_step):
		_cleansing_target_step = remaining[
			_system_rng.randi_range(0, remaining.size() - 1)]
	if current_step != _cleansing_target_step:
		return false
	# The option appeared, even if the player picks the other item.
	_cleansing_offered = true
	return true

func mark_cleansing_used() -> void:
	_cleansing_used = true
	_cleansing_offered = true
	_cleansing_target_step = -1

func get_random_cleansing_side() -> int:
	return _system_rng.randi_range(0, 1)

func is_cleansing_used() -> bool:
	return _cleansing_used

func is_cleansing_offered() -> bool:
	return _cleansing_offered

func can_cleanse() -> bool:
	return _first_cracked_slot() >= 0

func debug_force_cleansing_target(step: int) -> void:
	_cleansing_target_step = step

# --- State / effect queries ----------------------------------------------

func get_slot_count() -> int:
	return slot_count

func get_trinket(slot: int) -> TrinketData:
	if slot < 0 or slot >= slot_count:
		return null
	return _slot_trinkets[slot]

func get_state(slot: int) -> int:
	if slot < 0 or slot >= slot_count:
		return State.INTACT
	return _slot_states[slot]

func get_state_name(state: int) -> String:
	if state < 0 or state >= STATE_NAMES.size():
		return "INTACT"
	return STATE_NAMES[state]

func get_effect_text(state: int) -> String:
	var trinket := get_active_trinket()
	return trinket.get_effect_text(state) if trinket else "No effect text"

func get_active_effect_text() -> String:
	return get_effect_text(get_active_state())

func _state_phrase(state: int) -> String:
	match state:
		State.SLIGHTLY_CRACKED:
			return "is slightly cracked"
		State.CRACKED:
			return "cracked"
		State.VERY_CRACKED:
			return "is very cracked"
		State.BROKEN:
			return "broke"
		_:
			return "is intact"

func _state_tint(state: int) -> Color:
	if state == State.VERY_CRACKED:
		return TINT_VERY_CRACKED
	if state == State.BROKEN:
		return TINT_BROKEN
	return Color.WHITE

func is_pool_empty() -> bool:
	return pool_empty

func has_trinket() -> bool:
	for trinket in _slot_trinkets:
		if trinket != null:
			return true
	return false

func get_active_trinket() -> TrinketData:
	var slot := _first_occupied_slot()
	return _slot_trinkets[slot] if slot >= 0 else null

func get_active_state() -> int:
	var slot := _first_occupied_slot()
	return _slot_states[slot] if slot >= 0 else State.INTACT

func get_active_state_name() -> String:
	return get_state_name(get_active_state())

func get_warning_bonus() -> float:
	if not Features.remains_and_trinkets:
		return 0.0
	var slot := _first_occupied_slot()
	if slot < 0:
		return 0.0
	var trinket := _slot_trinkets[slot]
	if trinket == null or trinket.effect_type != "warning_lead":
		return 0.0
	return trinket.get_value(_slot_states[slot])

func get_darkness_rise_multiplier() -> float:
	if not Features.remains_and_trinkets:
		return 1.0
	var slot := _first_occupied_slot()
	if slot < 0:
		return 1.0
	var trinket := _slot_trinkets[slot]
	if trinket == null or trinket.effect_type != "darkness_rise":
		return 1.0
	return maxf(0.01, trinket.get_value(_slot_states[slot]))

## Result for a gap fall. `ignore` means the fall has no effect at all.
func handle_gap_fall(step: int, steps_back: int) -> Dictionary:
	var result := {"ignore": false, "steps_back": steps_back}
	if not Features.remains_and_trinkets:
		return result
	var slot := _first_occupied_slot()
	if slot < 0:
		return result
	var trinket := _slot_trinkets[slot]
	if trinket == null or trinket.effect_type != "gap_fall":
		return result
	var mode := trinket.get_mode(_slot_states[slot])
	var section := _section_for_step(step)
	match mode:
		"first_per_section":
			if not _gap_ignored_sections.has(section):
				_gap_ignored_sections[section] = true
				result["ignore"] = true
		"every_second_section":
			# Sections are 0-based: sections 1, 3, 5... are every second one.
			if section % 2 == 1:
				result["ignore"] = true
		"extra_2":
			result["steps_back"] = steps_back + 2
		"extra_4":
			result["steps_back"] = steps_back + 4
		_:
			var extra := int(trinket.get_value(_slot_states[slot]))
			if extra > 0:
				result["steps_back"] = steps_back + extra
	return result

func _section_for_step(step: int) -> int:
	return maxi(0, floori(float(maxi(0, step - 1)) / float(
		maxi(1, section_length))))

func _apply_darkness_effect() -> void:
	if _darkness:
		if not Features.remains_and_trinkets:
			_darkness.set_trinket_rise_speed_multiplier(1.0)
			return
		_darkness.set_trinket_rise_speed_multiplier(
			get_darkness_rise_multiplier())

func _first_empty_slot() -> int:
	for i in slot_count:
		if _slot_trinkets[i] == null:
			return i
	return -1

func _first_occupied_slot() -> int:
	for i in slot_count:
		if _slot_trinkets[i] != null:
			return i
	return -1

func _first_cracked_slot() -> int:
	for i in slot_count:
		if _slot_trinkets[i] != null and _slot_states[i] > State.INTACT:
			return i
	return -1
