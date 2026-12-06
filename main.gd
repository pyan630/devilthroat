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

# Shared stair dimensions (defined in stairs.gd so both scripts stay in sync).
const Stairs := preload("res://stairs.gd")

# --- Lifecycle ------------------------------------------------------------

@onready var refs: GameRefs = $GameRefs
@onready var lanes: Lanes = $Lanes
@onready var camera_fx: CameraFx = $CameraFx
@onready var target_preview: TargetPreview = $TargetPreview
@onready var hud: HudFeedback = $HudFeedback
@onready var input: PlayerInput = $PlayerInput
@onready var stepping: Stepping = $Stepping
@onready var feet: Feet = refs.feet
@onready var stamina: Stamina = refs.stamina
@onready var darkness: Darkness = refs.darkness
@onready var section: SectionOne = $SectionOne
@onready var shrine: Shrine = $Shrine
@onready var obstacle_spawner: ObstacleSpawner = $ObstacleSpawner
@onready var upgrades: Upgrades = refs.upgrades
@onready var debug_label: Label = refs.debug_label
@onready var _debug_panel: PanelContainer = refs.debug_panel

var _wind_debug_state := "idle"
var _debug_refresh_left := 0.0
## Run clock. Obstacles sleep when far away; they read this to catch their own
## timers up on wake so their behaviour stays identical at any distance.
var _elapsed_time := 0.0

func _ready() -> void:
	stamina.exhausted.connect(camera_fx.on_stamina_exhausted)
	darkness.caught.connect(_on_darkness_caught)
	lanes.lanes_changed.connect(_update_debug_label)
	stepping.step_landed.connect(_on_step_landed)
	stepping.cancel_hold_requested.connect(input.cancel_hold)
	stepping.bottom_restart_requested.connect(_on_bottom_restart)
	stepping.checkpoint_restart_requested.connect(_on_checkpoint_restart)
	input.capture_mouse()
	_debug_panel.visible = OS.is_debug_build()
	_debug_panel.visibility_changed.connect(_update_debug_label)
	_update_debug_label()

func _process(delta: float) -> void:
	_elapsed_time += delta
	_debug_refresh_left -= delta
	if _debug_refresh_left <= 0.0:
		_debug_refresh_left = 0.1
		_update_debug_label()
	lanes.update_gamepad_look(delta)
	input.update(delta)
	target_preview.tick(stepping.get_state(), stepping.get_step_count(),
		stepping.is_caught(), input.is_holding(),
		stepping.is_holding_charge(), shrine.is_active())
	camera_fx.update_shake()

func _unhandled_input(event: InputEvent) -> void:
	# Testing shortcuts are compiled in, but only respond in editor/debug runs.
	if OS.is_debug_build() and event is InputEventKey \
			and event.pressed and not event.echo:
		if event.keycode == KEY_F3 or event.physical_keycode == KEY_F3:
			_debug_panel.visible = not _debug_panel.visible
			return
		if _handle_debug_teleport(event):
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

	input.handle_event(event)

# --- Debug teleport -------------------------------------------------------

func _handle_debug_teleport(event: InputEventKey) -> bool:
	if not OS.is_debug_build() or shrine.is_active():
		return false
	var code := event.keycode
	var physical := event.physical_keycode
	var top_keys := [KEY_0, KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7]
	var pad_keys := [KEY_KP_0, KEY_KP_1, KEY_KP_2, KEY_KP_3,
		KEY_KP_4, KEY_KP_5, KEY_KP_6, KEY_KP_7]
	var slot := -1
	for i in 8:
		if code == top_keys[i] or physical == top_keys[i] \
				or code == pad_keys[i] or physical == pad_keys[i]:
			slot = i
			break
	if slot < 0:
		return false
	if slot == 0:
		_teleport_debug(0, 0)
		return true
	var steps: Array = shrine.get_shrine_steps()
	if slot > steps.size():
		return false
	var target := maxi(0, int(steps[slot - 1]) - 3)
	_teleport_debug(target, slot)
	return true

func _teleport_debug(target_step: int, shrine_slot: int) -> void:
	stepping.prepare_restart_position(target_step)
	stamina.reset_stamina()
	darkness.reset_darkness()
	section.reset_section()
	obstacle_spawner.reset_obstacles()
	feet.reset_feet()
	section.on_step_reached(target_step)
	obstacle_spawner.on_step_reached(target_step)
	_update_debug_label()
	if shrine_slot > 0:
		hud.show_teleport("Teleported to shrine %d (step %d)" \
			% [shrine_slot, target_step])
	else:
		hud.show_teleport("Teleported to start (step 0)")

# --- Event handlers -------------------------------------------------------

## Step rules live in Stepping; this is the one place the world hears about a
## landed step, preserving the original subsystem order.
func _on_step_landed(step_count: int) -> void:
	section.on_step_reached(step_count)
	obstacle_spawner.on_step_reached(step_count)
	shrine.on_step_reached(step_count)
	upgrades.on_step_reached(step_count)
	_update_debug_label()

func _on_darkness_caught() -> void:
	input.cancel_hold()
	camera_fx.reset_fov()
	target_preview.hide()
	camera_fx.set_hazard_shake(0.0)
	stepping.set_caught(true)
	_update_debug_label()

func _on_bottom_restart() -> void:
	upgrades.reset_upgrades()
	section.reset_section()
	obstacle_spawner.reseed_run()
	shrine.reset_shrine()
	feet.reset_feet()
	stamina.reset_stamina()
	darkness.reset_darkness()
	obstacle_spawner.on_step_reached(0)
	input.capture_mouse()
	_update_debug_label()

func _on_checkpoint_restart(checkpoint: int) -> void:
	upgrades.restore_save_state(shrine.checkpoint_items())
	section.reset_section()
	obstacle_spawner.reroll_after(checkpoint)
	shrine.prepare_checkpoint_restart(checkpoint)
	feet.reset_feet()
	stamina.reset_stamina()
	darkness.reset_darkness()
	obstacle_spawner.on_step_reached(checkpoint)
	input.capture_mouse()
	_update_debug_label()

# --- GameHost facade ------------------------------------------------------

func get_step_count() -> int:
	return stepping.get_step_count()

func is_caught() -> bool:
	return stepping.is_caught()

func get_elapsed_time() -> float:
	return _elapsed_time

func get_state() -> int:
	return stepping.get_state()

func get_last_foot() -> int:
	return stepping.get_last_foot()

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
	return stepping.can_step()

func get_hold_needed() -> float:
	return stepping.get_hold_needed()

func is_step_wet(step_number: int) -> bool:
	return section.is_step_wet(step_number)

func is_striding_over(step_number: int) -> bool:
	return stepping.is_striding_over(step_number)

func is_big_charge_active() -> bool:
	return stepping.is_holding_charge()

func set_hazard_shake(strength: float) -> void:
	camera_fx.set_hazard_shake(strength)

func set_wind_debug_state(state: String) -> void:
	if _wind_debug_state == state:
		return
	_wind_debug_state = state
	_update_debug_label()

func request_debug_refresh() -> void:
	_update_debug_label()

func press_foot(foot: int) -> void:
	input.press_foot(foot)

func release_foot(foot: int) -> void:
	input.release_foot(foot)

func restart_after_caught() -> void:
	stepping.restart_after_caught()

func debug_teleport(target_step: int, shrine_slot: int) -> void:
	_teleport_debug(target_step, shrine_slot)

func update_hold_charge(foot: int, hold_time: float) -> void:
	stepping.update_hold_charge(foot, hold_time)

func begin_hold_cue(foot: int) -> void:
	stepping.begin_hold_cue(foot)

func end_hold_cue(reset_foot: bool = true) -> void:
	stepping.end_hold_cue(reset_foot)

func request_step(foot: int, wants_big_step: bool = false) -> void:
	stepping.request_step(foot, wants_big_step)

func apply_hit(steps_back: int, stamina_loss: float,
		ignore_iron_shell: bool = false) -> void:
	stepping.apply_hit(steps_back, stamina_loss, ignore_iron_shell)

func apply_hit_at_step(step_number: int, steps_back: int, stamina_loss: float,
		ignore_iron_shell: bool = false) -> void:
	stepping.apply_hit_at_step(step_number, steps_back, stamina_loss,
		ignore_iron_shell)

func prepare_for_shrine() -> void:
	stepping.prepare_for_shrine()

func clear_camera_shake() -> void:
	camera_fx.clear_shake()

func finish_shrine_camera() -> void:
	lanes.cancel_recenter()
	camera_fx.finish_shrine_camera()

# --- Debug UI -------------------------------------------------------------

func _update_debug_label() -> void:
	if _debug_panel == null or not _debug_panel.visible:
		return
	var run_seed := 0
	if obstacle_spawner:
		run_seed = obstacle_spawner.run_seed
	var item_names: Array[String] = []
	for item in upgrades.active_items:
		item_names.append(item.display_name)
	var items := "none" if item_names.is_empty() else ", ".join(item_names)
	var text := "Step: %d / %d\n" % [stepping.get_step_count(),
		Stairs.STEP_COUNT]
	text += "Lane: %s\n" % lanes.lane_name(lanes.get_current_lane())
	text += "Seed: %d\n" % run_seed
	text += "Active items: %s" % items
	if OS.is_debug_build():
		text += "\nTeleport: 0 start | 1-7 shrine -3"
	var font := debug_label.get_theme_font("font")
	var font_size := debug_label.get_theme_font_size("font_size")
	var max_line_width := 0.0
	var lines := text.split("\n")
	for line in lines:
		max_line_width = maxf(max_line_width,
			font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1.0,
				font_size).x)
	var line_height := font.get_height(font_size) + 2.0
	_debug_panel.offset_right = _debug_panel.offset_left + max_line_width + 24.0
	_debug_panel.offset_bottom = _debug_panel.offset_top \
		+ line_height * lines.size() + 18.0
	debug_label.text = text
