extends Node
## Tutorial: the first `tutorial_end_step` steps of every run.
##
## Every run: one obstacle of a random kind (rock, boulder or sliding rock)
## appears when the player reaches `hit_step`. Its hit is gentle: a short
## knockback, no stamina loss, no darkness gain, no trinket crack. The fixed
## tutorial shrine itself lives in shrine.gd (tutorial_shrine_step).
##
## Guided runs (by default only until the tutorial has been finished once, and
## never in headless runs) add:
## - on-screen prompts for the controls (step, big step, brace, lanes),
## - darkness held back until the first step,
## - the obstacle moment: the player is held still, time slows down just
##   before the impact, and the hit always lands.
## Finishing the tutorial on a guided run is saved in user://tutorial.cfg.

enum PromptMode { FIRST_RUN, ALWAYS, NEVER }

const SAVE_PATH := "user://tutorial.cfg"
const RockScene := preload("res://obstacles/falling_rock.tscn")
const BoulderScene := preload("res://obstacles/swinging_boulder.tscn")
const SlidingRockScene := preload("res://obstacles/small_sliding_rock.tscn")

@export_group("Tutorial")
## FIRST_RUN: guided until the tutorial has been finished once. ALWAYS / NEVER
## force it on or off. Headless runs (tests, bots) are never guided unless
## ALWAYS is set.
@export var prompt_mode := PromptMode.FIRST_RUN
## Last step of the tutorial stretch; section 1 starts after it.
@export var tutorial_end_step := 55

@export_group("Tutorial obstacle")
## The obstacle appears on the first landing at or above this step.
@export var hit_step := 18
## Kinds picked at random each run.
@export var hit_kinds: PackedStringArray = ["ROCK", "BOULDER", "SLIDING ROCK"]
@export var hit_knockback := 3
## The tutorial boulder swings slower than the normal 3.6 s, so it takes
## about a quarter of this to swing in from the dark.
@export var boulder_swing_period := 6.0
## Time scale of the slow-motion before the impact (guided runs).
@export_range(0.05, 1.0, 0.01) var slowmo_scale := 0.3
## Slow-motion starts this many game seconds before the expected impact.
@export_range(0.1, 3.0, 0.05) var slowmo_lead := 0.9
## If no hit lands within this many game seconds, the moment ends anyway.
@export_range(1.0, 15.0, 0.5) var moment_timeout := 6.0
## Guided: how quickly the view turns toward the obstacle (and back after).
@export_range(0.5, 20.0, 0.5) var look_speed := 5.0
## The tutorial rock hangs this far up the stairs and this high, and falls on a
## slant onto the player's step, so it is in view.
@export var rock_fall_from_ahead := 2.0
@export var rock_hang_height := 4.0
## After the knockback slide, the darkness stays held this long.
@export_range(0.0, 5.0, 0.1) var settle_time := 0.8

@export_group("Prompts")
@export var prompt_font_size := 26
@export var prompt_color := Color(0.96, 0.9, 0.78, 1.0)
@export_range(0.0, 2.0, 0.05) var prompt_fade := 0.35
## A one-off prompt (stumble, after the hit, end) stays this long.
@export_range(0.5, 10.0, 0.1) var flash_time := 3.5

@export_group("References")
@export_node_path("Node") var refs_path: NodePath
@export_node_path("Node") var section_path: NodePath
@export_node_path("Node") var stepping_path: NodePath
@export_node_path("Node") var input_path: NodePath
@export_node_path("Node") var lanes_path: NodePath
@export_node_path("Node") var shrine_path: NodePath

enum Moment { NONE, WAITING, SLOWMO, AFTER, DONE }

var _refs: GameRefs
var _main: Node
var _section: Node
var _stepping: Node
var _input: Node
var _lanes: Node
var _shrine: Node
var _label: Label
var _label_tween: Tween
var _rng := RandomNumberGenerator.new()

var _guided := false
var _completed := false
var _kind := ""
var _first_step_taken := false
var _moment := Moment.NONE
var _moment_time := 0.0
var _after_time := 0.0
var _obstacle: Node
var _obstacle_life := 0.0

# Prompt state.
var _stage := ""
var _shown_text := ""
var _flash_text := ""
var _flash_left := 0.0
var _did_big_step := false
var _did_brace := false
var _did_lane := false
var _last_lane := -1
var _shrine_done := false
var _end_shown := false

func _ready() -> void:
	_refs = get_node_or_null(refs_path) as GameRefs
	_main = get_parent()
	_section = get_node_or_null(section_path)
	_stepping = get_node_or_null(stepping_path)
	_input = get_node_or_null(input_path)
	_lanes = get_node_or_null(lanes_path)
	_shrine = get_node_or_null(shrine_path)
	_completed = _load_completed()
	_rng.randomize()
	if _refs and _refs.events:
		_refs.events.step_taken.connect(_on_step_taken)
		_refs.events.hit_reported.connect(_on_hit_reported)
		_refs.events.stumbled.connect(_on_stumbled)
		_refs.events.slipped.connect(_on_stumbled)
		_refs.events.restarted.connect(_on_restarted)
		_refs.events.caught.connect(_on_caught)
		_refs.events.shrine_finished.connect(_on_shrine_finished)
	_build_label.call_deferred()
	_begin_run()

func _exit_tree() -> void:
	if _moment == Moment.SLOWMO:
		Engine.time_scale = 1.0

# --- Public ---------------------------------------------------------------

## True when this run shows prompts and plays the guided obstacle moment.
func is_guided() -> bool:
	return _guided

## True once a guided tutorial has been finished (saved between sessions).
func is_completed() -> bool:
	return _completed

## Kind of this run's tutorial obstacle ("ROCK", "BOULDER", "SLIDING ROCK").
func get_obstacle_kind() -> String:
	return _kind

## Force the next run's obstacle kind (tests). "" picks at random again.
func set_obstacle_kind(kind: String) -> void:
	_kind = kind if not kind.is_empty() else _pick_kind()

## Text of the prompt on screen ("" when none).
func get_prompt_text() -> String:
	return _shown_text

## True while the guided tutorial is still running (its prompts own the
## screen; whispers wait).
func is_prompting() -> bool:
	if not _guided or _main == null:
		return false
	return int(_main.call("get_step_count")) <= tutorial_end_step \
		or not _flash_text.is_empty()

func is_slowmo_active() -> bool:
	return _moment == Moment.SLOWMO

func is_moment_active() -> bool:
	return _moment == Moment.WAITING or _moment == Moment.SLOWMO \
		or _moment == Moment.AFTER

func get_obstacle() -> Node:
	return _obstacle if is_instance_valid(_obstacle) else null

## Forget that the tutorial was finished, so the next run is guided again.
func reset_completed() -> void:
	_completed = false
	_save_completed(false)

## Turn guidance on or off for the current run (tests, debug).
func set_guided(value: bool) -> void:
	_guided = value
	if not _guided:
		_show_prompt("")

# --- Run lifecycle --------------------------------------------------------

func _begin_run() -> void:
	_end_moment(false)
	_free_obstacle()
	match prompt_mode:
		PromptMode.ALWAYS:
			_guided = true
		PromptMode.NEVER:
			_guided = false
		_:
			_guided = not _completed and DisplayServer.get_name() != "headless"
	if _kind.is_empty() or not hit_kinds.has(_kind):
		_kind = _pick_kind()
	_first_step_taken = false
	_moment = Moment.NONE
	_stage = ""
	_flash_text = ""
	_flash_left = 0.0
	_did_big_step = false
	_did_brace = false
	_did_lane = false
	_last_lane = -1
	_shrine_done = false
	_end_shown = false

func _on_restarted(from_checkpoint: bool, checkpoint_step: int) -> void:
	_end_moment(false)
	_free_obstacle()
	if from_checkpoint and checkpoint_step > tutorial_end_step:
		_guided = false
		_show_prompt("")
		return
	# A fresh climb: a new random obstacle, and prompts again if the tutorial
	# was not finished yet.
	_kind = _pick_kind()
	_begin_run()

func _on_caught() -> void:
	_end_moment(false)
	_show_prompt("")

func _pick_kind() -> String:
	if hit_kinds.is_empty():
		return ""
	return hit_kinds[_rng.randi_range(0, hit_kinds.size() - 1)]

# --- Per frame ------------------------------------------------------------

func _process(delta: float) -> void:
	if _refs == null:
		return
	var running := _refs.darkness != null and _refs.darkness.is_processing()
	# Darkness waits for the first step and for the guided hit.
	if running and _guided and Features.darkness:
		if not _first_step_taken or is_moment_active():
			_refs.darkness.set_paused(true)
	_update_moment(delta, running)
	_update_look(delta, running)
	_update_obstacle_life(delta)
	if _flash_left > 0.0 and running:
		_flash_left = maxf(0.0, _flash_left - delta)
		if _flash_left <= 0.0:
			_flash_text = ""
	if _guided:
		if _input and _input.has_method("is_bracing") \
				and bool(_input.call("is_bracing")):
			_did_brace = true
		# A big stride is in progress (polled: the flag clears on landing).
		if _stepping and _stepping.has_method("is_big_step") \
				and bool(_stepping.call("is_big_step")):
			_did_big_step = true
		_update_prompt()

# --- The obstacle moment ---------------------------------------------------

func _on_step_taken(step_count: int) -> void:
	if not _first_step_taken and step_count > 0:
		_first_step_taken = true
		if _guided and _refs and _refs.darkness and not is_moment_active():
			_refs.darkness.set_paused(false)
	# A lane change made by a step (the shrine also moves you; that resets
	# the reference in _on_shrine_finished).
	var lane := _current_lane()
	var shrine_moving := _shrine != null and _shrine.has_method("is_active") \
		and bool(_shrine.call("is_active"))
	if _last_lane >= 0 and lane >= 0 and lane != _last_lane \
			and not shrine_moving:
		_did_lane = true
	_last_lane = lane
	if _moment == Moment.NONE and step_count >= hit_step \
			and step_count <= hit_step + 2:
		_start_moment(step_count)
	if _guided and step_count >= tutorial_end_step and not _end_shown:
		_end_shown = true
		_flash("You're on your own now. Keep climbing.")
		_completed = true
		_save_completed(true)

func _start_moment(step_count: int) -> void:
	if not Features.obstacles or _section == null \
			or not _section.has_method("spawn_extra_obstacle"):
		_moment = Moment.DONE
		return
	var obstacle := _make_obstacle(step_count)
	if obstacle == null:
		_moment = Moment.DONE
		return
	_obstacle = obstacle
	_obstacle_life = 0.0
	_section.call("spawn_extra_obstacle", obstacle, step_count)
	if _kind == "BOULDER" and obstacle.has_method("set_swing_time"):
		# Start at the far end of the swing, out in the dark, so it swings in.
		var period := maxf(0.2, float(obstacle.get("boulder_swing_period")))
		obstacle.call("set_swing_time", period * 0.5)
	_set_gentle(true)
	_moment = Moment.WAITING
	_moment_time = 0.0
	if _guided:
		_set_step_lock(true)
		if _input and _input.has_method("cancel_hold"):
			_input.call("cancel_hold")
		_flash("Watch out!", 999.0)

func _make_obstacle(step_count: int) -> Node:
	var obstacle: Node = null
	match _kind:
		"ROCK":
			obstacle = RockScene.instantiate()
			obstacle.set("rock_trigger_range", 0)
			obstacle.set("rock_fall_delay", 0.7)
			obstacle.set("rock_fall_from_ahead", rock_fall_from_ahead)
			obstacle.set("rock_hang_height", rock_hang_height)
			obstacle.set("rock_knockback", hit_knockback)
			obstacle.set("rock_stamina_loss", 0.0)
		"BOULDER":
			obstacle = BoulderScene.instantiate()
			# A slower swing than usual, so the boulder is seen coming.
			obstacle.set("boulder_swing_period", boulder_swing_period)
			obstacle.set("boulder_knockback", hit_knockback)
			obstacle.set("boulder_stamina_loss", 0.0)
		"SLIDING ROCK":
			obstacle = SlidingRockScene.instantiate()
			obstacle.set("rock_trigger_range", 0)
			obstacle.set("rock_knockback", hit_knockback)
			obstacle.set("rock_stamina_loss", 0.0)
			var lane := 1
			if _lanes and _lanes.has_method("get_current_lane"):
				lane = int(_lanes.call("get_current_lane"))
			obstacle.set("target_lane", lane)
	if obstacle != null:
		obstacle.name = "TutorialObstacle"
		obstacle.set("tutorial_mode", _guided)
		obstacle.set("min_spawn_step", 0)
		obstacle.set("step_number", step_count)
	return obstacle

func _update_moment(delta: float, running: bool) -> void:
	if _moment == Moment.WAITING or _moment == Moment.SLOWMO:
		if not running:
			return
		_moment_time += delta
		if _moment == Moment.WAITING and _guided and _obstacle_valid() \
				and _obstacle.has_method("time_to_impact") \
				and float(_obstacle.call("time_to_impact")) <= slowmo_lead:
			_moment = Moment.SLOWMO
			Engine.time_scale = slowmo_scale
		if _moment_time >= moment_timeout:
			_end_moment(true)
	elif _moment == Moment.AFTER:
		if not running:
			return
		var sliding := _stepping != null and _stepping.has_method("is_sliding_back") \
			and bool(_stepping.call("is_sliding_back"))
		if sliding:
			return
		_after_time += delta
		if _after_time >= settle_time:
			_end_moment(true)

## Guided: turn the view toward the obstacle while it comes, and back to the
## front once it has hit.
func _update_look(delta: float, running: bool) -> void:
	if not _guided or not running or _lanes == null \
			or not _lanes.has_method("set_look_angles"):
		return
	var target := Vector2.INF
	if (_moment == Moment.WAITING or _moment == Moment.SLOWMO) \
			and _obstacle_valid() and _obstacle.has_method("danger_point"):
		var point: Vector3 = _obstacle.call("danger_point")
		if point.is_finite():
			target = _lanes.call("look_angles_to", point)
	elif _moment == Moment.AFTER:
		target = Vector2.ZERO
	if not target.is_finite():
		return
	# Real time, so the turn keeps its speed in slow motion.
	var real_delta := delta / maxf(0.01, Engine.time_scale)
	var current: Vector2 = _lanes.call("get_look_angles")
	var blend := 1.0 - exp(-look_speed * real_delta)
	_lanes.call("set_look_angles", current.lerp(target, blend))

func _on_hit_reported(_kind_name: String, _source: Vector3, _steps_back: int,
		_blocked: bool) -> void:
	if _moment != Moment.WAITING and _moment != Moment.SLOWMO:
		return
	if _moment == Moment.SLOWMO and is_equal_approx(Engine.time_scale,
			slowmo_scale):
		Engine.time_scale = 1.0
	_moment = Moment.AFTER
	_after_time = 0.0
	if _guided:
		_flash("Hazards knock you back down the stairs.\n"
			+ "Listen for the beep and watch for them.", flash_time + 1.0)

## Finish the moment: unlock the step buttons, end the slow-motion and let the
## darkness move again (only while the game is running).
func _end_moment(finished: bool) -> void:
	if _moment == Moment.SLOWMO and is_equal_approx(Engine.time_scale,
			slowmo_scale):
		Engine.time_scale = 1.0
	var was_active := is_moment_active()
	_set_step_lock(false)
	_set_gentle(false)
	if finished or was_active:
		_moment = Moment.DONE
	if was_active and _refs and _refs.darkness \
			and _refs.darkness.is_processing() and _first_step_taken:
		_refs.darkness.set_paused(false)
	if _flash_text == "Watch out!":
		_flash_text = ""
		_flash_left = 0.0

func _update_obstacle_life(delta: float) -> void:
	if not _obstacle_valid():
		return
	if _moment == Moment.DONE:
		_obstacle_life += delta
		if _obstacle_life >= 3.0:
			_free_obstacle()

func _obstacle_valid() -> bool:
	return _obstacle != null and is_instance_valid(_obstacle)

func _free_obstacle() -> void:
	if _obstacle_valid():
		_obstacle.queue_free()
	_obstacle = null

func _set_step_lock(value: bool) -> void:
	if _stepping:
		_stepping.set("step_lock", value)

func _set_gentle(value: bool) -> void:
	if _stepping:
		_stepping.set("gentle_hits", value)

# --- Prompts --------------------------------------------------------------

func _on_stumbled() -> void:
	if _guided and _main and int(_main.call("get_step_count")) \
			<= tutorial_end_step:
		_flash("Too fast! Keep a steady left-right rhythm.")

func _on_shrine_finished() -> void:
	_shrine_done = true
	_last_lane = _current_lane()

func _current_lane() -> int:
	if _lanes and _lanes.has_method("get_current_lane"):
		return int(_lanes.call("get_current_lane"))
	return -1

func _flash(text: String, seconds: float = -1.0) -> void:
	_flash_text = text
	_flash_left = flash_time if seconds < 0.0 else seconds

## Which prompt belongs on screen now.
func _update_prompt() -> void:
	var step := int(_main.call("get_step_count")) if _main else 0
	var caught := bool(_main.call("is_caught")) if _main else false
	var shrine_active := _shrine != null and _shrine.has_method("is_active") \
		and bool(_shrine.call("is_active"))
	var text := ""
	if caught or shrine_active:
		text = ""
	elif not _flash_text.is_empty():
		text = _flash_text
	elif step > tutorial_end_step:
		text = ""
	elif step < 4:
		text = "Left mouse / A / L1: left foot     Right mouse / D / R1: right foot\n" \
			+ "Alternate them to climb"
	elif step < 9:
		text = "Keep moving: the darkness creeps in when you stop"
	elif step < hit_step - 1 and not _did_big_step:
		text = "Hold a foot, then let go, for a big step over two stairs\n" \
			+ "(it costs stamina)"
	elif _shrine_step() > 0 and step >= _shrine_step() - 4 \
			and step <= _shrine_step() and not _shrine_done:
		text = "A shrine ahead: step up to it and pick a gift"
	elif _shrine_done and step < _shrine_step() + 8 and not _did_brace:
		text = "Hold both feet to brace: it keeps you steady in the wind"
	elif _shrine_done and step < tutorial_end_step - 1 and not _did_lane \
			and step >= _shrine_step() + 5:
		text = "Look left or right and step with that foot to change lanes"
	_show_prompt(text)

func _shrine_step() -> int:
	if _shrine == null:
		return -1
	var value = _shrine.get("tutorial_shrine_step")
	return int(value) if value != null else -1

func _show_prompt(text: String) -> void:
	if text == _shown_text:
		return
	_shown_text = text
	if _label == null:
		return
	if _label_tween and _label_tween.is_valid():
		_label_tween.kill()
	_label_tween = create_tween()
	_label_tween.set_ignore_time_scale(true)
	if text.is_empty():
		_label_tween.tween_property(_label, "modulate:a", 0.0, prompt_fade)
		return
	_label_tween.tween_property(_label, "modulate:a", 0.0,
		prompt_fade * 0.5 * _label.modulate.a)
	_label_tween.tween_callback(func() -> void: _label.text = text)
	_label_tween.tween_property(_label, "modulate:a", 1.0, prompt_fade)

func _build_label() -> void:
	var ui: Node = null
	if _refs and _refs.warning_curves:
		ui = _refs.warning_curves.get_parent()
	if ui == null:
		return
	_label = Label.new()
	_label.name = "TutorialPrompt"
	_label.anchor_left = 0.08
	_label.anchor_right = 0.92
	_label.anchor_top = 0.07
	_label.anchor_bottom = 0.07
	_label.grow_vertical = Control.GROW_DIRECTION_END
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.add_theme_color_override("font_color", prompt_color)
	_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 1))
	_label.add_theme_constant_override("outline_size", 6)
	_label.add_theme_font_size_override("font_size", prompt_font_size)
	_label.modulate.a = 0.0
	ui.add_child(_label)
	if not _shown_text.is_empty():
		_label.text = _shown_text
		_label.modulate.a = 1.0

# --- Saving ---------------------------------------------------------------

func _load_completed() -> bool:
	var config := ConfigFile.new()
	if config.load(SAVE_PATH) != OK:
		return false
	return bool(config.get_value("tutorial", "completed", false))

func _save_completed(value: bool) -> void:
	var config := ConfigFile.new()
	config.load(SAVE_PATH)
	config.set_value("tutorial", "completed", value)
	config.save(SAVE_PATH)
