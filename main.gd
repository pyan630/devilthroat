class_name MainGame
extends GameHost
## Stepping prototype controller.
##
## The player never walks freely: tapping a foot button climbs one stair with
## that foot. Holding a button for at least big_step_hold_time, then releasing,
## strides two stairs. Feet must alternate; using the same foot twice stumbles.
## Holding both buttons braces instead of stepping.
##
## This script is now wiring only. Stride rules live in Stepping, input state in
## PlayerInput, look/lanes in Lanes, camera feedback in CameraFx, the outline in
## TargetPreview, transient text in HudFeedback and node lookups in GameRefs.

# --- Lifecycle ------------------------------------------------------------

@onready var refs: GameRefs = $GameRefs
@onready var lanes: Lanes = $Lanes
@onready var camera_fx: CameraFx = $CameraFx
@onready var target_preview: TargetPreview = $TargetPreview
@onready var input: PlayerInput = $PlayerInput
@onready var stepping: Stepping = $Stepping
@onready var clock: RunClock = $RunClock
@onready var debug_tools: DebugTools = $DebugTools
@onready var events: GameEvents = refs.events
@onready var feet: Feet = refs.feet
@onready var stamina: Stamina = refs.stamina
@onready var darkness: Darkness = refs.darkness
@onready var section: SectionOne = $SectionOne
@onready var shrine: Shrine = $Shrine
@onready var fork_manager: ForkManager = $ForkManager
@onready var obstacle_spawner: ObstacleSpawner = $ObstacleSpawner
@onready var trinket_manager: TrinketManager = $TrinketManager
@onready var upgrades: Upgrades = refs.upgrades
@onready var biome_complete: BiomeComplete = $BiomeComplete
@onready var start_screen: StartScreen = $StartScreen

enum MenuMode { NONE, START, PAUSE }

var _biome_complete := false
var _menu_mode := MenuMode.START

func _ready() -> void:
	stamina.exhausted.connect(camera_fx.on_stamina_exhausted)
	darkness.caught.connect(_on_darkness_caught)
	lanes.lanes_changed.connect(debug_tools.refresh)
	events.step_taken.connect(section.on_step_reached)
	events.step_taken.connect(obstacle_spawner.on_step_reached)
	events.step_taken.connect(shrine.on_step_reached)
	events.step_taken.connect(upgrades.on_step_reached)
	events.step_taken.connect(fork_manager.on_step_reached)
	events.step_taken.connect(debug_tools.refresh)
	events.step_taken.connect(_on_step_taken)
	events.fork_entered.connect(debug_tools.refresh)
	events.fork_exited.connect(debug_tools.refresh)
	events.treasure_collected.connect(debug_tools.refresh)
	events.rest_spot_reached.connect(debug_tools.refresh)
	events.player_hit.connect(debug_tools.refresh)
	events.caught.connect(debug_tools.refresh)
	events.restarted.connect(debug_tools.refresh)
	events.shrine_entered.connect(_on_shrine_entered)
	events.shrine_finished.connect(_on_shrine_finished)
	events.debug_refresh_requested.connect(debug_tools.refresh)
	events.wind_state_changed.connect(debug_tools.set_wind_state)
	stepping.cancel_hold_requested.connect(input.cancel_hold)
	stepping.bottom_restart_requested.connect(_on_bottom_restart)
	stepping.checkpoint_restart_requested.connect(_on_checkpoint_restart)
	_set_world_running(false)
	start_screen.show_start()
	_menu_mode = MenuMode.START
	input.release_mouse()
	debug_tools.refresh()

func _process(delta: float) -> void:
	# Debug tools stay live on the title, pause and biome-complete screens.
	debug_tools.update(delta)
	if _menu_mode != MenuMode.NONE or _biome_complete:
		return
	lanes.update_gamepad_look(delta)
	input.update(delta)
	target_preview.tick(stepping.get_state(), stepping.get_step_count(),
		stepping.is_caught(), input.is_holding(),
		stepping.is_holding_charge(), shrine.is_active(),
		stepping.get_held_lane() if input.is_holding() else -1)
	camera_fx.update_shake()

func _unhandled_input(event: InputEvent) -> void:
	# Testing shortcuts are compiled in, but only respond in editor/debug runs.
	if debug_tools.handle_event(event):
		return

	if _menu_mode == MenuMode.START:
		if not start_screen.is_ready_for_input():
			return
		if event.is_action_pressed("step_left"):
			_start_game()
		elif event.is_action_pressed("step_right") \
				and not OS.has_feature("web"):
			start_screen.lock_selection("secondary")
			get_tree().quit()
		return

	if _menu_mode == MenuMode.PAUSE:
		if not start_screen.is_ready_for_input():
			return
		if event.is_action_pressed("step_left"):
			_resume_game()
		elif event.is_action_pressed("step_right"):
			_back_to_start()
		return

	if _biome_complete:
		if not biome_complete.is_ready_for_input():
			return
		if event.is_action_pressed("step_left"):
			_play_again()
		elif event.is_action_pressed("step_right") \
				and not OS.has_feature("web"):
			get_tree().quit()
		return

	if event.is_action_pressed("ui_cancel"):
		_show_pause()
		return

	# The shrine is a modal choice: block look and route the step buttons to it.
	if shrine.is_active():
		if event.is_action_pressed("ui_cancel"):
			input.release_mouse()
		elif event.is_action_pressed("step_left"):
			input.capture_mouse()
			shrine.choose(0)
		elif event.is_action_pressed("step_right"):
			input.capture_mouse()
			shrine.choose(1)
		return

	# Keep-or-take trinket choice: modal like the shrine.
	var remains := get_node_or_null("RemainsManager")
	if remains and remains.is_choosing_trinket():
		if event.is_action_pressed("ui_cancel"):
			input.release_mouse()
		elif event.is_action_pressed("step_left"):
			input.capture_mouse()
			remains.choose_swap(0)
		elif event.is_action_pressed("step_right"):
			input.capture_mouse()
			remains.choose_swap(1)
		return
	# A note that offers a second trinket: the step press opens the choice.
	if remains and remains.is_swap_waiting() \
			and (event.is_action_pressed("step_left")
				or event.is_action_pressed("step_right")):
		input.capture_mouse()
		input.cancel_hold()
		remains.begin_swap_choice()
		return

	input.handle_event(event)

# --- Menus / world pause --------------------------------------------------

func _set_world_running(running: bool) -> void:
	darkness.set_paused(not running)
	darkness.set_process(running)
	stamina.set_process(running)
	upgrades.set_process(running)
	shrine.set_process(running)
	clock.set_process(running)
	section.set_frozen(not running)
	obstacle_spawner.set_frozen(not running)

func _start_game() -> void:
	if _menu_mode != MenuMode.START:
		return
	start_screen.lock_selection("primary")
	await start_screen.fade_out(0.8)
	_menu_mode = MenuMode.NONE
	_set_world_running(true)
	input.capture_mouse()

func _show_pause() -> void:
	if _menu_mode != MenuMode.NONE or _biome_complete:
		return
	_menu_mode = MenuMode.PAUSE
	input.release_mouse()
	_set_world_running(false)
	start_screen.show_pause()

func _resume_game() -> void:
	if _menu_mode != MenuMode.PAUSE:
		return
	start_screen.lock_selection("primary")
	start_screen.hide_menu()
	_menu_mode = MenuMode.NONE
	_set_world_running(true)
	input.capture_mouse()

func _back_to_start() -> void:
	if _menu_mode != MenuMode.PAUSE:
		return
	start_screen.lock_selection("secondary")
	start_screen.hide_menu()
	_menu_mode = MenuMode.START
	_set_world_running(false)
	stepping.restart_run()
	_set_world_running(false)
	start_screen.show_start()
	input.release_mouse()

# --- Event handlers -------------------------------------------------------

func _on_shrine_entered(_shrine_step: int, cube_x: float) -> void:
	stepping.prepare_for_shrine()
	lanes.move_to_lane_nearest(cube_x)

func _on_shrine_finished() -> void:
	lanes.cancel_recenter()
	camera_fx.finish_shrine_camera()

func _on_darkness_caught() -> void:
	input.cancel_hold()
	camera_fx.reset_fov()
	target_preview.hide()
	camera_fx.set_hazard_shake(0.0)
	stepping.set_caught(true)
	events.caught.emit()

func _on_step_taken(step_count: int) -> void:
	if step_count >= Stairs.STEP_COUNT and not _biome_complete:
		_begin_biome_complete()

func _begin_biome_complete() -> void:
	_biome_complete = true
	input.release_mouse()
	_set_world_running(false)
	target_preview.hide()
	camera_fx.reset_fov()
	biome_complete.show_summary(
		"Time: %s\nStumbles: %d\nHits taken: %d\nItems collected: %d" % [
			_format_time(clock.get_elapsed_time()),
			stepping.get_stumble_count(),
			stepping.get_hit_count(),
			upgrades.active_items.size(),
		])

func _play_again() -> void:
	biome_complete.hide_summary()
	_biome_complete = false
	_set_world_running(true)
	stepping.restart_run()

func _format_time(seconds: float) -> String:
	var total := maxi(0, int(seconds))
	var hours := total / 3600
	var minutes := (total % 3600) / 60
	var secs := total % 60
	if hours > 0:
		return "%d:%02d:%02d" % [hours, minutes, secs]
	return "%02d:%02d" % [minutes, secs]

func _on_bottom_restart() -> void:
	upgrades.reset_upgrades()
	trinket_manager.new_climb()
	section.reset_section()
	# Lay out the new forks before the spawner builds their path obstacles.
	fork_manager.reseed_run()
	obstacle_spawner.reseed_run()
	shrine.reset_shrine()
	feet.reset_feet()
	stamina.reset_stamina()
	darkness.reset_darkness()
	stepping.reset_run_stats()
	clock.reset()
	obstacle_spawner.on_step_reached(0)
	input.cancel_hold()
	input.capture_mouse()
	events.restarted.emit(false, 0)

func _on_checkpoint_restart(checkpoint: int) -> void:
	upgrades.restore_save_state(shrine.checkpoint_items())
	trinket_manager.on_checkpoint_restart()
	section.reset_section()
	fork_manager.reset_for_restart(checkpoint)
	obstacle_spawner.reroll_after(checkpoint)
	shrine.prepare_checkpoint_restart(checkpoint)
	feet.reset_feet()
	stamina.reset_stamina()
	darkness.reset_darkness()
	obstacle_spawner.on_step_reached(checkpoint)
	input.cancel_hold()
	input.capture_mouse()
	events.restarted.emit(true, checkpoint)

# --- GameHost facade ------------------------------------------------------

func get_fork_manager() -> ForkManager:
	return fork_manager

func get_step_count() -> int:
	return stepping.get_step_count() if stepping else 0

func is_caught() -> bool:
	return stepping.is_caught() if stepping else false

func is_biome_complete() -> bool:
	return _biome_complete

## Headless probe hook: skip the title fade and begin the run immediately.
func start_for_probes() -> void:
	if _menu_mode != MenuMode.START:
		return
	start_screen.hide_menu()
	_menu_mode = MenuMode.NONE
	_set_world_running(true)
	input.capture_mouse()

func get_elapsed_time() -> float:
	return clock.get_elapsed_time() if clock else 0.0

func get_state() -> int:
	return stepping.get_state() if stepping else 0

func get_last_foot() -> int:
	return stepping.get_last_foot() if stepping else -1

func is_big_step() -> bool:
	return stepping.is_big_step() if stepping else false

func interrupt_step_now() -> bool:
	return stepping.interrupt_step_now() if stepping else false

func allow_any_foot_once() -> void:
	if stepping:
		stepping.allow_any_foot_once()

func force_stumble(foot: int) -> void:
	if stepping:
		stepping.force_stumble(foot)

func get_lane() -> int:
	return lanes.get_current_lane()

func get_current_lane() -> int:
	return lanes.get_current_lane()

func move_to_lane_nearest(world_x: float) -> void:
	lanes.move_to_lane_nearest(world_x)

func lane_offset(lane: int) -> float:
	return lanes.lane_offset(lane)

func is_holding() -> bool:
	return input.is_holding()

func is_left_held() -> bool:
	return input.is_left_held()

func is_right_held() -> bool:
	return input.is_right_held()

func is_bracing() -> bool:
	return input.is_bracing()

func is_shrine_active() -> bool:
	return shrine.is_active()

func can_step() -> bool:
	return stepping.can_step() if stepping else false

func get_hold_needed() -> float:
	return stepping.get_hold_needed() if stepping else 0.0

func is_step_wet(step_number: int) -> bool:
	return section.is_step_wet(step_number) if section else false

func is_striding_over(step_number: int) -> bool:
	return stepping.is_striding_over(step_number) if stepping else false

func is_big_charge_active() -> bool:
	return stepping.is_holding_charge() if stepping else false

func set_hazard_shake(strength: float) -> void:
	camera_fx.set_hazard_shake(strength)

func set_wind_debug_state(state: String) -> void:
	events.wind_state_changed.emit(state)

func request_debug_refresh() -> void:
	events.debug_refresh_requested.emit()

func press_foot(foot: int) -> void:
	input.press_foot(foot)

func release_foot(foot: int) -> void:
	input.release_foot(foot)

func restart_after_caught() -> void:
	stepping.restart_after_caught()

func debug_teleport(target_step: int, shrine_slot: int) -> void:
	debug_tools.teleport(target_step, shrine_slot)

func update_hold_charge(foot: int, hold_time: float) -> void:
	stepping.update_hold_charge(foot, hold_time)

func begin_hold_cue(foot: int) -> void:
	stepping.begin_hold_cue(foot)

func end_hold_cue(reset_foot: bool = true) -> void:
	stepping.end_hold_cue(reset_foot)

func request_step(foot: int, wants_big_step: bool = false) -> void:
	stepping.request_step(foot, wants_big_step)

func apply_hit(steps_back: int, stamina_loss: float,
		ignore_iron_shell: bool = false, hit_kind: String = "",
		hit_from: Vector3 = Vector3.INF) -> void:
	stepping.apply_hit(steps_back, stamina_loss, ignore_iron_shell, "hit",
		hit_kind, hit_from)

func apply_hit_at_step(step_number: int, steps_back: int, stamina_loss: float,
		ignore_iron_shell: bool = false, hit_kind: String = "",
		hit_from: Vector3 = Vector3.INF) -> void:
	stepping.apply_hit_at_step(step_number, steps_back, stamina_loss,
		ignore_iron_shell, hit_kind, hit_from)

func apply_gap_fall(steps_back: int, stamina_loss: float) -> void:
	stepping.apply_gap_fall(steps_back, stamina_loss)


