extends Node
## Progress kept between climbs and between sessions: the best step reached
## and the trinket you carry (with its crack state).
##
## Stored in user://progress.cfg (in the browser's storage on the web build).
## Headless runs (tests, bots) never touch the player's file: saving is off
## there unless a test turns it on and points `save_path` at its own file.

signal best_changed(best_step: int)

## Where the progress is stored.
@export var save_path := "user://progress.cfg"
## Off: nothing is loaded or saved (everything starts fresh each session).
@export var persist := true
## Save even in headless runs (tests set this, together with their own path).
@export var persist_when_headless := false
## A new best is written to disk at most this often (seconds), so it is kept
## even when the game is closed without a normal quit (the editor's Stop
## button, a crash, a closed browser tab).
@export_range(0.5, 60.0, 0.5) var best_save_interval := 2.0

var _enabled := false
var _best_step := 0
var _trinket_id := ""
var _trinket_state := 0
var _debug_climb := false
var _dirty := false
var _save_cooldown := 0.0

func _enter_tree() -> void:
	# Loaded before any _ready, so the trinket manager and the step number can
	# read it in their own _ready.
	_enabled = persist and (persist_when_headless
		or DisplayServer.get_name() != "headless")
	load_progress()

func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST or what == NOTIFICATION_EXIT_TREE:
		save_progress()

# --- Best step -------------------------------------------------------------

func get_best_step() -> int:
	return _best_step

## A real step reached this height. Debug climbs (after a teleport) never
## count. Returns true when it is a new best.
func report_step(step: int) -> bool:
	if _debug_climb or step <= _best_step:
		return false
	_best_step = step
	_dirty = true
	best_changed.emit(_best_step)
	return true

func _process(delta: float) -> void:
	_save_cooldown = maxf(0.0, _save_cooldown - delta)
	if _dirty and _save_cooldown <= 0.0:
		save_progress()

## Mark the current climb as a debug climb (a teleport happened). Cleared on
## the next fresh climb.
func mark_debug_climb() -> void:
	_debug_climb = true

func clear_debug_climb() -> void:
	_debug_climb = false

func is_debug_climb() -> bool:
	return _debug_climb

# --- Trinket ---------------------------------------------------------------

func get_trinket_id() -> String:
	return _trinket_id

func get_trinket_state() -> int:
	return _trinket_state

## Remember the carried trinket ("" = none) and save straight away.
func set_trinket(id: String, state: int) -> void:
	if id == _trinket_id and state == _trinket_state:
		return
	_trinket_id = id
	_trinket_state = state
	save_progress()

# --- File --------------------------------------------------------------------

func is_enabled() -> bool:
	return _enabled

func load_progress() -> void:
	_best_step = 0
	_trinket_id = ""
	_trinket_state = 0
	if not _enabled:
		return
	var config := ConfigFile.new()
	if config.load(save_path) != OK:
		return
	_best_step = maxi(0, int(config.get_value("climb", "best_step", 0)))
	_trinket_id = str(config.get_value("trinket", "id", ""))
	_trinket_state = int(config.get_value("trinket", "state", 0))

func save_progress() -> void:
	_dirty = false
	_save_cooldown = best_save_interval
	if not _enabled:
		return
	var config := ConfigFile.new()
	config.load(save_path)
	config.set_value("climb", "best_step", _best_step)
	config.set_value("trinket", "id", _trinket_id)
	config.set_value("trinket", "state", _trinket_state)
	config.save(save_path)

## Forget everything (tests, debug).
func reset_progress() -> void:
	_best_step = 0
	_trinket_id = ""
	_trinket_state = 0
	_debug_climb = false
	save_progress()
