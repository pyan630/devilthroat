class_name MainGame
extends GameHost
## Stepping prototype controller.
##
## The player never walks freely: tapping a foot button climbs one stair with
## that foot. Holding a button for at least big_step_hold_time, then releasing,
## strides two stairs. Feet must alternate; using the same foot twice stumbles.
## Holding both buttons braces instead of stepping.
##
## Stamina and darkness are separate systems (stamina.gd, darkness.gd); this
## script only wires their step hooks and the caught/restart flow.

# Shared stair dimensions (defined in stairs.gd so both scripts stay in sync).
const Stairs := preload("res://stairs.gd")

# --- Tuning ---------------------------------------------------------------
const STEP_TIME := 0.25           # seconds for one step animation
const STUMBLE_LOCKOUT := 0.6      # seconds of ignored input after a stumble
const STEP_LIFT := 0.06           # camera bob lift during a step (metres)
const STEP_TILT_DEG := 3.0        # camera roll toward the stepping foot
const STUMBLE_WOBBLE_DEG := 8.0   # camera roll during a stumble
const MOUSE_SENSITIVITY := 0.0025 # radians per pixel of mouse movement
const YAW_LIMIT := deg_to_rad(80.0)   # cannot spin fully around
const PITCH_LIMIT := deg_to_rad(70.0) # cannot flip over

enum Foot { LEFT, RIGHT }
enum Lane { LEFT, CENTER, RIGHT }
enum State { IDLE, STEPPING, STUMBLING }

@export_group("Stumble penalty")
@export_range(0.0, 100.0, 1.0) var stumble_stamina_cost := 15.0
@export_range(0.0, 1.0, 0.01) var stumble_darkness_gain := 0.15

@export_group("Big step")
@export_range(0.1, 1.5, 0.01) var big_step_hold_time := 0.35
@export_range(1.0, 5.0, 0.05) var big_step_stamina_multiplier := 2.5
@export_range(0.0, 1.0, 0.01) var wet_slip_chance := 0.5
@export_range(0.0, 2.0, 0.01) var wet_normal_slip_interval := 0.5
@export_range(0.1, 2.0, 0.01) var big_step_time_multiplier := 1.5
@export_range(0.0, 15.0, 0.1) var big_step_camera_lean_deg := 3.0

@export_group("Big step feel")
@export_range(0.0, 0.8, 0.01) var big_step_foot_arc_height := 0.30
@export_range(0.0, 1.5, 0.01) var big_step_foot_reach := 0.44
@export_range(0.0, 0.6, 0.01) var big_step_charge_hover_height := 0.18
@export_range(0.1, 8.0, 0.05) var big_step_charge_ease := 2.6
@export_range(0.0, 0.3, 0.01) var big_step_charge_dip := 0.045
@export_range(0.0, 0.3, 0.01) var big_step_charge_back := 0.05
@export_range(0.0, 0.5, 0.01) var big_step_camera_lunge_strength := 0.14
@export_range(0.0, 0.3, 0.01) var big_step_camera_dip := 0.11
@export_range(0.0, 10.0, 0.1) var big_step_camera_tilt_deg := 3.6
@export_range(0.0, 10.0, 0.1) var big_step_landing_lean_deg := 1.8
@export_range(0.0, 10.0, 0.1) var big_step_fov_kick := 3.0
@export_range(0.0, 0.5, 0.01) var big_step_camera_settle_time := 0.16

@export_group("Brace")
## Normal brace wind-up before the brace counts as active. Anchor Boots skip it.
@export_range(0.0, 0.5, 0.01) var brace_windup := 0.12

@export_group("Lanes")
## Horizontal spacing between lane centres. The stairs are 2.6 m wide.
@export_range(0.2, 1.2, 0.01) var lane_width := 0.8
## Yaw inside this half-angle stays in the current lane.
@export_range(0.0, 45.0, 0.5) var lane_look_deadzone_deg := 15.0
## Gentle yaw recentre after a lane-changing step.
@export_range(0.05, 2.0, 0.01) var lane_recenter_time := 0.55
@export_range(0.0, 10.0, 0.01) var gamepad_look_speed := 2.2
@export_range(0.0, 1.0, 0.01) var gamepad_look_deadzone := 0.2

@export_group("Camera")
@export_range(60.0, 110.0, 1.0) var camera_fov := 90.0
## Negative looks down; positive looks up.
@export_range(-30.0, 30.0, 0.5) var camera_default_pitch_deg := -11.0
## Moves the feet forward (camera-facing -Z) when FOV/pitch still leaves them low.
@export_range(0.0, 0.6, 0.01) var feet_forward_offset := 0.18

@export_group("Target preview")
## If enabled, a faint next-lane preview also appears when looking past the deadzone.
@export var show_lane_preview_on_turn := false
@export_range(0.0, 0.6, 0.01) var target_fade_in_time := 0.12
@export_range(0.0, 0.3, 0.01) var target_fade_out_time := 0.08
@export_range(0.0, 1.0, 0.01) var target_max_opacity := 0.32

# Node references (filled in by @onready from the shared holder).
@onready var refs: GameRefs = $GameRefs
@onready var player: Node3D = refs.player
@onready var head: Node3D = refs.head
@onready var camera_bob: Node3D = refs.camera_bob
@onready var camera: Camera3D = refs.camera
@onready var feet: Feet = refs.feet
@onready var stairs: Stairs = refs.stairs
@onready var stamina: Stamina = refs.stamina
@onready var darkness: Darkness = refs.darkness
@onready var section: SectionOne = $SectionOne
@onready var shrine: Shrine = $Shrine
@onready var obstacle_spawner: ObstacleSpawner = $ObstacleSpawner
@onready var upgrades: Upgrades = refs.upgrades
@onready var debug_label: Label = refs.debug_label
@onready var _debug_panel: PanelContainer = refs.debug_panel
@onready var slip_text: Label = refs.slip_text
@onready var teleport_text: Label = refs.teleport_text

# Runtime state.
var _step_count := 0
var _last_foot := -1               # -1 = no step taken yet
var _state := State.IDLE
var _yaw := 0.0
var _pitch := 0.0
var _start_position := Vector3.ZERO
var _skip_mouse_motion := false    # ignore the warp event when capturing
var _caught := false
var _head_base_position := Vector3.ZERO
var _step_tween: Tween
var _bob_tween: Tween
var _sag_tween: Tween

# Hold-to-stride state.
var _left_held := false
var _right_held := false
var _hold_active := false
var _hold_foot := -1
var _hold_time := 0.0
var _brace_active := false
var _brace_windup_left := 0.0
var _charge_tween: Tween
var _is_big_step := false
var _stride_start := -1
var _stride_end := -1
var _big_charge_active := false

var _base_fov := 75.0
var _fov_tween: Tween
var _target_outline: MeshInstance3D
var _target_fade_tween: Tween
var _target_outline_alpha := 0.0
var _target_preview_active := false
var _target_fading_out := false
var _wind_debug_state := "idle"
var _lane := int(Lane.CENTER)
var _aim_lane := int(Lane.CENTER)
var _lane_recenter_tween: Tween
var _slip_tween: Tween
var _teleport_tween: Tween
var _camera_base_position := Vector3.ZERO
var _camera_base_rotation := Vector3.ZERO
var _feet_base_position := Vector3.ZERO
var _hazard_shake := 0.0
var _debug_refresh_left := 0.0
## Run clock. Obstacles sleep when far away; they read this to catch their own
## timers up on wake so their behaviour stays identical at any distance.
var _elapsed_time := 0.0

# --- Lifecycle ------------------------------------------------------------

func _ready() -> void:
	_start_position = player.position
	_head_base_position = head.position
	camera.fov = camera_fov
	_base_fov = camera_fov
	_camera_base_position = camera.position
	_camera_base_rotation = camera.rotation
	_feet_base_position = feet.position
	feet.position = _feet_base_position + Vector3(0.0, 0.0,
		-feet_forward_offset)
	_apply_look()
	stamina.exhausted.connect(_on_stamina_exhausted)
	darkness.caught.connect(_on_darkness_caught)
	_capture_mouse()
	_debug_panel.visible = OS.is_debug_build()
	_debug_panel.visibility_changed.connect(_update_debug_label)
	_update_debug_label()

func _process(delta: float) -> void:
	_elapsed_time += delta
	_debug_refresh_left -= delta
	if _debug_refresh_left <= 0.0:
		_debug_refresh_left = 0.1
		_update_debug_label()
	_update_gamepad_look(delta)
	if _brace_windup_left > 0.0:
		_brace_windup_left = maxf(0.0, _brace_windup_left - delta)
		if _brace_windup_left <= 0.0:
			_brace_active = true
			_update_debug_label()
	if _hold_active:
		_hold_time += delta
		_aim_lane = _target_lane_for_look()
		feet.set_charge_target_x(
			_lane_offset(_aim_lane) - player.position.x)
		var hold_needed := big_step_hold_time \
			+ float(upgrades.get_big_step_charge_bonus())
		var max_progress := 1.0 if _can_start_big_charge() else 0.22
		var progress := minf(_hold_time / maxf(0.01, hold_needed), max_progress)
		feet.update_charge(progress, big_step_charge_ease)
		if not _big_charge_active and _hold_time >= hold_needed \
				and _can_start_big_charge():
			_begin_big_charge()
	_refresh_target_preview()
	_update_hazard_shake()

func _update_hazard_shake() -> void:
	if _hazard_shake > 0.0:
		var strength := _hazard_shake
		camera.position = _camera_base_position + Vector3(
			randf_range(-0.032, 0.032),
			randf_range(-0.028, 0.028),
			0.0) * strength
		camera.rotation = _camera_base_rotation + Vector3(
			randf_range(-0.012, 0.012),
			randf_range(-0.012, 0.012),
			randf_range(-0.02, 0.02)) * strength
	else:
		camera.position = _camera_base_position
		camera.rotation = _camera_base_rotation

## Used by breaking stairs while the player stands on the step.
func set_hazard_shake(strength: float) -> void:
	_hazard_shake = clampf(strength, 0.0, 1.0)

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
			_release_mouse()
		elif event.is_action_pressed("step_left"):
			_capture_mouse()
			shrine.choose(0)
		elif event.is_action_pressed("step_right"):
			_capture_mouse()
			shrine.choose(1)
		return

	# Mouse look only while the cursor is captured.
	if event is InputEventMouseMotion and Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED:
		# Capturing warps the cursor to the window centre and can emit one
		# large motion event. Skip it so the view does not snap.
		if _skip_mouse_motion:
			_skip_mouse_motion = false
		else:
			_look(event.relative)
		return

	# Esc releases the mouse so the window can be used normally.
	if event.is_action_pressed("ui_cancel"):
		_release_mouse()
		return

	# While caught, any step button restarts even if the mouse is currently free.
	if _caught and (event.is_action_pressed("step_left") or event.is_action_pressed("step_right")):
		_restart_after_caught()
		return

	# Clicking a released window captures the mouse again without taking a step.
	if event is InputEventMouseButton and event.pressed and Input.get_mouse_mode() != Input.MOUSE_MODE_CAPTURED:
		_capture_mouse()
		return

	# Left mouse / L1 = left foot, right mouse / L2 = right foot.
	# Press starts a charge; release performs the step. Holding both is reserved
	# for bracing and must never become a big step.
	if event.is_action_pressed("step_left"):
		if _caught:
			_restart_after_caught()
		else:
			_on_foot_pressed(Foot.LEFT)
	elif event.is_action_pressed("step_right"):
		if _caught:
			_restart_after_caught()
		else:
			_on_foot_pressed(Foot.RIGHT)
	elif event.is_action_released("step_left"):
		_on_foot_released(Foot.LEFT)
	elif event.is_action_released("step_right"):
		_on_foot_released(Foot.RIGHT)

# --- Mouse look -----------------------------------------------------------

func _capture_mouse() -> void:
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	_skip_mouse_motion = true

func _release_mouse() -> void:
	# Releasing the cursor always abandons a held stride/foot charge.
	_cancel_hold()
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)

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
	_prepare_restart_position(target_step)
	stamina.reset_stamina()
	darkness.reset_darkness()
	section.reset_section()
	obstacle_spawner.reset_obstacles()
	feet.reset_feet()
	section.on_step_reached(target_step)
	obstacle_spawner.on_step_reached(target_step)
	_update_debug_label()
	if shrine_slot > 0:
		_show_teleport_message("Teleported to shrine %d (step %d)" \
			% [shrine_slot, target_step])
	else:
		_show_teleport_message("Teleported to start (step 0)")

func _show_teleport_message(text: String) -> void:
	if teleport_text == null:
		return
	if _teleport_tween and _teleport_tween.is_valid():
		_teleport_tween.kill()
	teleport_text.text = text
	teleport_text.visible = true
	teleport_text.modulate = Color(1, 1, 1, 1)
	_teleport_tween = create_tween()
	_teleport_tween.tween_interval(1.5)
	_teleport_tween.tween_property(teleport_text, "modulate:a", 0.0, 0.4)
	_teleport_tween.tween_callback(_hide_teleport_text)

func _hide_teleport_text() -> void:
	if teleport_text:
		teleport_text.visible = false

func _look(relative: Vector2) -> void:
	_cancel_lane_recenter()
	_yaw -= relative.x * MOUSE_SENSITIVITY
	_pitch -= relative.y * MOUSE_SENSITIVITY
	_apply_look()

func _apply_look() -> void:
	# Clamp so the player can look around but never spin or flip fully.
	_yaw = clampf(_yaw, -YAW_LIMIT, YAW_LIMIT)
	_pitch = clampf(_pitch, -PITCH_LIMIT, PITCH_LIMIT)
	player.rotation.y = _yaw
	head.rotation.x = _pitch + deg_to_rad(camera_default_pitch_deg)

# --- Lanes ----------------------------------------------------------------

func _lane_offset(lane: int) -> float:
	return (float(clampi(lane, Lane.LEFT, Lane.RIGHT)) - 1.0) * lane_width

func _lane_name(lane: int) -> String:
	match clampi(lane, Lane.LEFT, Lane.RIGHT):
		Lane.LEFT:
			return "LEFT"
		Lane.RIGHT:
			return "RIGHT"
		_:
			return "CENTER"

## The lane previewed for the next step; at most one lane from the current one.
func _target_lane_for_look() -> int:
	var yaw_deg := rad_to_deg(_yaw)
	var target := _lane
	if yaw_deg > lane_look_deadzone_deg:
		target -= 1
	elif yaw_deg < -lane_look_deadzone_deg:
		target += 1
	return clampi(target, Lane.LEFT, Lane.RIGHT)

## Public so obstacles can react to the player's lane later.
func get_current_lane() -> int:
	return _lane

# --- Public run-state API -------------------------------------------------

func get_step_count() -> int:
	return _step_count

func is_caught() -> bool:
	return _caught

func get_elapsed_time() -> float:
	return _elapsed_time

func get_state() -> int:
	return _state

func get_last_foot() -> int:
	return _last_foot

func get_lane() -> int:
	return _lane

func is_holding() -> bool:
	return _hold_active

func is_left_held() -> bool:
	return _left_held

func is_right_held() -> bool:
	return _right_held

func is_step_wet(step_number: int) -> bool:
	return section.is_step_wet(step_number)

func lane_offset(lane: int) -> float:
	return _lane_offset(lane)

func request_debug_refresh() -> void:
	_update_debug_label()

## Public input hooks shared by the test harness and future input node.
func press_foot(foot: int) -> void:
	_on_foot_pressed(foot)

func release_foot(foot: int) -> void:
	_on_foot_released(foot)

func restart_after_caught() -> void:
	_restart_after_caught()

func debug_teleport(target_step: int, shrine_slot: int) -> void:
	_teleport_debug(target_step, shrine_slot)

## Shrines use this to snap the player to the lane nearest their cube.
func move_to_lane_nearest(world_x: float) -> void:
	var best := int(Lane.CENTER)
	var best_distance := INF
	for lane in 3:
		var distance := absf(_start_position.x + _lane_offset(lane) - world_x)
		if distance < best_distance:
			best_distance = distance
			best = lane
	_lane = best
	_aim_lane = best
	player.position.x = _start_position.x + _lane_offset(best)
	_cancel_lane_recenter()
	_update_debug_label()

func _cancel_lane_recenter() -> void:
	if _lane_recenter_tween and _lane_recenter_tween.is_valid():
		_lane_recenter_tween.kill()
	_lane_recenter_tween = null

func _start_lane_recenter() -> void:
	_cancel_lane_recenter()
	_lane_recenter_tween = create_tween()
	_lane_recenter_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_lane_recenter_tween.tween_method(_set_recenter_yaw, _yaw, 0.0,
		lane_recenter_time)

func _set_recenter_yaw(value: float) -> void:
	_yaw = value
	_apply_look()

func _update_gamepad_look(delta: float) -> void:
	var stick := Vector2(
		Input.get_joy_axis(0, JOY_AXIS_RIGHT_X),
		Input.get_joy_axis(0, JOY_AXIS_RIGHT_Y))
	if stick.length() <= gamepad_look_deadzone:
		return
	_cancel_lane_recenter()
	_yaw -= stick.x * gamepad_look_speed * delta
	_pitch -= stick.y * gamepad_look_speed * delta
	_apply_look()

# --- Hold / big-step input ------------------------------------------------

func _on_foot_pressed(foot: int) -> void:
	if foot == Foot.LEFT:
		if _left_held:
			return
		_left_held = true
	else:
		if _right_held:
			return
		_right_held = true

	# Both buttons: bracing is reserved for wind, never a stride.
	if _left_held and _right_held:
		_begin_brace()
		return

	if _caught or shrine.is_active():
		return
	if _state != State.IDLE or _step_count >= Stairs.STEP_COUNT:
		return
	if not bool(stamina.can_step()):
		return
	if _hold_active:
		return

	_hold_active = true
	_hold_foot = foot
	_hold_time = 0.0
	_begin_hold_cue(foot)
	_update_debug_label()

func _on_foot_released(foot: int) -> void:
	if foot == Foot.LEFT:
		_left_held = false
	else:
		_right_held = false

	# After a brace, releasing one or both buttons must not turn into a step.
	if _brace_active or _brace_windup_left > 0.0:
		if not _left_held and not _right_held:
			_brace_active = false
			_brace_windup_left = 0.0
		_update_debug_label()
		return

	if not _hold_active or _hold_foot != foot:
		return

	var held_for := _hold_time
	var hold_needed := big_step_hold_time \
		+ float(upgrades.get_big_step_charge_bonus())
	_hold_active = false
	_hold_foot = -1
	_hold_time = 0.0
	_end_hold_cue(false)
	_update_debug_label()

	if _caught or shrine.is_active():
		feet.cancel_charge()
		return
	if _state != State.IDLE or _step_count >= Stairs.STEP_COUNT:
		feet.cancel_charge()
		return
	_request_step(foot, held_for >= hold_needed)

func _begin_brace() -> void:
	_hold_active = false
	_hold_foot = -1
	_hold_time = 0.0
	_end_hold_cue()
	_brace_windup_left = 0.0
	if bool(upgrades.has_instant_brace()):
		_brace_active = true
	else:
		_brace_active = false
		_brace_windup_left = brace_windup
	_update_debug_label()

## Used by wind gusts (and any future content) to test the reserved brace.
func is_bracing() -> bool:
	return _brace_active

## Debug hook used by the wind gust state machine.
func set_wind_debug_state(state: String) -> void:
	if _wind_debug_state == state:
		return
	_wind_debug_state = state
	_update_debug_label()

func _begin_hold_cue(foot: int) -> void:
	if _charge_tween and _charge_tween.is_valid():
		_charge_tween.kill()
	_charge_tween = null
	_big_charge_active = false
	# The target starts at one stair, then extends to the two-stair hover point.
	_refresh_target_preview()
	feet.begin_charge(foot, big_step_charge_hover_height)
	feet.set_charge_target_x(
		_lane_offset(_aim_lane) - player.position.x)

func _begin_big_charge() -> void:
	if _big_charge_active or _hold_foot < 0:
		return
	_big_charge_active = true
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()
	_reset_fov()
	camera_bob.position = Vector3.ZERO
	camera_bob.rotation = Vector3.ZERO
	_charge_tween = create_tween()
	_charge_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_charge_tween.tween_property(camera_bob, "rotation:x",
		deg_to_rad(big_step_camera_lean_deg), 0.15)
	_charge_tween.parallel().tween_property(camera_bob, "position:y",
		-big_step_charge_dip, 0.15)
	_charge_tween.parallel().tween_property(camera_bob, "position:z",
		big_step_charge_back, 0.15)
	_refresh_target_preview()

func _can_start_big_charge() -> bool:
	if _hold_foot < 0 or _hold_foot == _last_foot:
		return false
	if not _can_use_big_step():
		return false
	var next_shrine := int(shrine.next_shrine_step(_step_count))
	if next_shrine > _step_count and _step_count + 2 > next_shrine:
		return false
	return true

func _end_hold_cue(reset_foot: bool = true) -> void:
	if _charge_tween and _charge_tween.is_valid():
		_charge_tween.kill()
	_charge_tween = null
	_big_charge_active = false
	camera_bob.position = Vector3.ZERO
	camera_bob.rotation = Vector3.ZERO
	if reset_foot:
		feet.cancel_charge()
	_refresh_target_preview()

func _cancel_hold() -> void:
	_cancel_lane_recenter()
	_hold_active = false
	_hold_foot = -1
	_hold_time = 0.0
	_left_held = false
	_right_held = false
	_brace_active = false
	_brace_windup_left = 0.0
	_end_hold_cue()

# --- Stepping -------------------------------------------------------------

func _request_step(foot: int, wants_big_step: bool = false) -> void:
	# Ignore everything while stepping, stumbling, caught, exhausted, at the
	# shrine, or at the top.
	if _caught or shrine.is_active():
		feet.cancel_charge()
		return
	if _state != State.IDLE or _step_count >= Stairs.STEP_COUNT:
		feet.cancel_charge()
		return
	if not bool(stamina.can_step()):
		feet.cancel_charge()
		return

	# Same foot twice in a row: stumble instead of climbing.
	if foot == _last_foot:
		# Sure Footing consumes a free stumble instead of locking input.
		if bool(upgrades.consume_sure_footing()):
			feet.cancel_charge()
			_update_debug_label()
			return
		_stumble(foot)
		return

	var use_big_step := false
	if wants_big_step:
		use_big_step = _can_use_big_step()
		if not use_big_step:
			big_step_unaffordable.emit()
	# A shrine is a landing, never something a stride can skip.
	if use_big_step:
		var next_shrine := int(shrine.next_shrine_step(_step_count))
		if next_shrine > _step_count and _step_count + 2 > next_shrine:
			use_big_step = false
	var target_lane := clampi(_aim_lane, Lane.LEFT, Lane.RIGHT)
	var wet := _is_current_step_wet()
	if use_big_step and wet:
		# A wet big step slips. Grip Wraps lowers the chance; Sure Footing can
		# absorb the slip entirely.
		var slip_chance := float(upgrades.get_wet_big_slip_chance(wet_slip_chance))
		if randf() < slip_chance:
			if not bool(upgrades.consume_sure_footing()):
				_slip(foot)
			_update_debug_label()
			return
	if not use_big_step and wet \
			and stamina.get_time_since_step() < wet_normal_slip_interval \
			and not bool(upgrades.has_wet_normal_slip_immunity()):
		# Wet normal steps also slip when rushed faster than the cadence.
		if not bool(upgrades.consume_sure_footing()):
			_slip(foot)
		_update_debug_label()
		return

	_perform_step(foot, 2 if use_big_step else 1, use_big_step, target_lane)

func _can_use_big_step() -> bool:
	if _step_count + 2 > Stairs.STEP_COUNT:
		return false
	var cost := float(upgrades.get_big_step_stamina_multiplier(
		big_step_stamina_multiplier))
	return bool(stamina.can_afford_step(cost)) \
		or bool(upgrades.has_adrenaline_free_step())

## True while a big stride is currently crossing an intermediate step.
func is_striding_over(step_number: int) -> bool:
	return _state == State.STEPPING and _is_big_step \
		and _stride_start >= 0 \
		and step_number > _stride_start and step_number < _stride_end

## Stop a stride at the intermediate step it just collided with. The caller then
## applies the obstacle's hit from that step.
func interrupt_stride_at(step_number: int) -> void:
	if _state != State.STEPPING or not _is_big_step:
		return
	if step_number <= _stride_start or step_number >= _stride_end:
		return
	if _step_tween and _step_tween.is_valid():
		_step_tween.kill()
	_step_count = step_number
	player.position = _start_position + Vector3(
		_lane_offset(_lane),
		_step_count * Stairs.STEP_HEIGHT,
		-_step_count * Stairs.STEP_DEPTH
	)
	_state = State.IDLE
	_last_foot = -1
	_is_big_step = false
	_stride_start = -1
	_stride_end = -1
	_reset_fov()
	_refresh_target_preview()
	feet.reset_feet()
	_update_debug_label()

## Called by boulder/rock scenes when a stride crosses their step during a hit.
func apply_hit_at_step(step_number: int, steps_back: int, stamina_loss: float,
		ignore_iron_shell: bool = false) -> void:
	interrupt_stride_at(step_number)
	apply_hit(steps_back, stamina_loss, ignore_iron_shell)

func _is_current_step_wet() -> bool:
	return bool(section.is_step_wet(_step_count))

func _perform_step(foot: int, step_size: int = 1, is_big_step: bool = false,
		target_lane: int = int(Lane.CENTER)) -> void:
	var old_lane := _lane
	_lane = clampi(target_lane, Lane.LEFT, Lane.RIGHT)
	if _lane != old_lane:
		_start_lane_recenter()
	_hide_step_target()
	_state = State.STEPPING
	_step_count += step_size
	_stride_start = _step_count - step_size
	_stride_end = _step_count
	_last_foot = foot
	_is_big_step = is_big_step
	_update_debug_label()

	# Spend stamina and push the darkness back. A big step covers two stairs and
	# therefore recovers darkness twice, but costs 2.5x stamina by default.
	# Adrenaline makes the next few steps free.
	var stamina_multiplier := 1.0
	if is_big_step:
		stamina_multiplier = float(upgrades.get_big_step_stamina_multiplier(
			big_step_stamina_multiplier))
	else:
		stamina_multiplier = float(upgrades.get_normal_step_cost_multiplier())
	var free_step := bool(upgrades.consume_adrenaline_steps(step_size))
	if not free_step:
		stamina.consume_step(stamina_multiplier)
	for i in step_size:
		darkness.on_step_taken()
	var step_time: float = STEP_TIME * float(stamina.get_step_time_scale())
	if is_big_step:
		step_time *= big_step_time_multiplier
	var heaviness: float = float(stamina.get_heaviness())

	# Move exactly one or two stairs up and forward, sliding into the target lane.
	var target := _start_position + Vector3(
		_lane_offset(_lane),
		_step_count * Stairs.STEP_HEIGHT,
		-_step_count * Stairs.STEP_DEPTH
	)
	_step_tween = create_tween()
	_step_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_step_tween.tween_property(player, "position", target, step_time)
	_step_tween.finished.connect(_on_step_finished)

	_play_step_bob(foot, step_time, heaviness)
	if is_big_step:
		feet.play_big_step(foot, step_time,
			big_step_foot_arc_height, big_step_foot_reach, step_size)
	else:
		feet.play_step(foot, step_time)

func _on_step_finished() -> void:
	if _state == State.STEPPING:
		_state = State.IDLE
	_is_big_step = false
	_stride_start = -1
	_stride_end = -1
	_reset_fov()
	# The summit is safe: there are no more steps to push the darkness back.
	if _step_count >= Stairs.STEP_COUNT:
		darkness.set_paused(true)

	# Section 1 fixed hazards, random spawner hazards, and the shrine.
	section.on_step_reached(_step_count)
	obstacle_spawner.on_step_reached(_step_count)
	shrine.on_step_reached(_step_count)
	upgrades.on_step_reached(_step_count)
	_update_debug_label()

func _play_step_bob(foot: int, duration: float, heaviness: float) -> void:
	# Big strides get a lunge: push forward/up, then dip and settle heavily.
	if _is_big_step:
		_play_big_step_bob(foot, duration)
		return

	# Normal steps keep the original lift/roll. Low-stamina steps take longer
	# and add a deeper downward dip on top of the step, making them feel heavy.
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()

	var tilt := deg_to_rad(STEP_TILT_DEG) * (1.0 if foot == Foot.LEFT else -1.0)
	_bob_tween = create_tween()
	_bob_tween.set_trans(Tween.TRANS_SINE)

	if heaviness <= 0.01:
		var half := duration * 0.5
		_bob_tween.tween_property(camera_bob, "position:y", STEP_LIFT, half)
		_bob_tween.parallel().tween_property(camera_bob, "rotation:z", tilt, half)
		_bob_tween.tween_property(camera_bob, "position:y", 0.0, half)
		_bob_tween.parallel().tween_property(camera_bob, "rotation:z", 0.0, half)
	else:
		var lift_time := duration * 0.35
		var dip_time := duration * 0.35
		var settle_time := duration - lift_time - dip_time
		var dip := -stamina.low_camera_dip * heaviness
		_bob_tween.tween_property(camera_bob, "position:y", STEP_LIFT, lift_time)
		_bob_tween.parallel().tween_property(camera_bob, "rotation:z", tilt, lift_time)
		_bob_tween.tween_property(camera_bob, "position:y", dip, dip_time)
		_bob_tween.parallel().tween_property(camera_bob, "rotation:z", 0.0, dip_time)
		_bob_tween.tween_property(camera_bob, "position:y", 0.0, settle_time)

func _play_big_step_bob(foot: int, duration: float) -> void:
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()
	_reset_fov()

	var side := 1.0 if foot == Foot.LEFT else -1.0
	var tilt := deg_to_rad(big_step_camera_tilt_deg) * side
	var forward := -big_step_camera_lunge_strength
	var push_time := duration * 0.55
	var dip_time := duration - push_time
	var settle := big_step_camera_settle_time
	var push_pitch := deg_to_rad(-big_step_camera_lean_deg * 0.8)
	var land_pitch := deg_to_rad(big_step_landing_lean_deg)

	_bob_tween = create_tween()
	_bob_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_bob_tween.tween_property(camera_bob, "position",
		Vector3(0.0, big_step_camera_lunge_strength * 0.7, forward), push_time)
	_bob_tween.parallel().tween_property(camera_bob, "rotation:x", push_pitch, push_time)
	_bob_tween.parallel().tween_property(camera_bob, "rotation:z", tilt, push_time)
	_bob_tween.tween_property(camera_bob, "position",
		Vector3(0.0, -big_step_camera_dip, 0.0), dip_time)
	_bob_tween.parallel().tween_property(camera_bob, "rotation:x", land_pitch, dip_time)
	_bob_tween.parallel().tween_property(camera_bob, "rotation:z", tilt * 0.45, dip_time)
	_bob_tween.tween_property(camera_bob, "position", Vector3.ZERO, settle) \
		.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_bob_tween.parallel().tween_property(camera_bob, "rotation:x", 0.0, settle)
	_bob_tween.parallel().tween_property(camera_bob, "rotation:z", 0.0, settle)

	if absf(big_step_fov_kick) > 0.01:
		_fov_tween = create_tween()
		_fov_tween.tween_property(camera, "fov", _base_fov + big_step_fov_kick,
			duration * 0.55).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
		_fov_tween.tween_property(camera, "fov", _base_fov,
			duration * 0.45).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)

func _reset_fov() -> void:
	if _fov_tween and _fov_tween.is_valid():
		_fov_tween.kill()
	_fov_tween = null
	if camera:
		camera.fov = _base_fov

# --- Big-step target highlight -------------------------------------------

## Hold-driven preview. Hidden by default; the optional turn preview is separate.
func _refresh_target_preview() -> void:
	if _state != State.IDLE or _caught or shrine.is_active() \
			or _step_count >= Stairs.STEP_COUNT:
		_hide_step_target()
		return
	var target_step := _step_count + 1
	var should_show := false
	if _hold_active:
		should_show = true
		if _big_charge_active:
			target_step += 1
	elif show_lane_preview_on_turn \
			and absf(rad_to_deg(_yaw)) > lane_look_deadzone_deg:
		should_show = true
	if not should_show or target_step > Stairs.STEP_COUNT:
		_hide_step_target()
		return
	_aim_lane = _target_lane_for_look()
	if _hold_active:
		feet.set_charge_target_x(
			_lane_offset(_aim_lane) - player.position.x)
	var was_active := _target_preview_active
	_show_step_target(target_step, _aim_lane)
	if _target_outline == null:
		return
	if not was_active:
		_target_preview_active = true
		_fade_target_in()

func _show_step_target(target_step: int, target_lane: int) -> void:
	if target_step <= _step_count or target_step > Stairs.STEP_COUNT or stairs == null:
		_fade_target_out()
		return
	var step_node := stairs.get_child(target_step - 1) as MeshInstance3D
	if step_node == null or not (step_node.mesh is BoxMesh):
		_fade_target_out()
		return
	if _target_outline == null:
		_target_outline = MeshInstance3D.new()
		_target_outline.name = "StepTarget"
		var material := StandardMaterial3D.new()
		material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		material.albedo_color = Color(0.55, 0.8, 1.0, 0.0)
		material.cull_mode = BaseMaterial3D.CULL_DISABLED
		_target_outline.material_override = material
		_target_outline.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_target_outline.visible = false
		_target_outline_alpha = 0.0
		add_child(_target_outline)

	var size := Vector3(lane_width + 0.04, 0.04, Stairs.STEP_DEPTH + 0.05)
	var hx := size.x * 0.5
	var hy := size.y * 0.5
	var hz := size.z * 0.5
	var corners := [
		Vector3(-hx, -hy, -hz), Vector3(hx, -hy, -hz),
		Vector3(hx, -hy, hz), Vector3(-hx, -hy, hz),
		Vector3(-hx, hy, -hz), Vector3(hx, hy, -hz),
		Vector3(hx, hy, hz), Vector3(-hx, hy, hz),
	]
	var edges := [
		[0, 1], [1, 2], [2, 3], [3, 0],
		[4, 5], [5, 6], [6, 7], [7, 4],
		[0, 4], [1, 5], [2, 6], [3, 7],
	]
	var mesh := ImmediateMesh.new()
	mesh.surface_begin(Mesh.PRIMITIVE_LINES, _target_outline.material_override)
	for edge in edges:
		mesh.surface_add_vertex(corners[edge[0]])
		mesh.surface_add_vertex(corners[edge[1]])
	mesh.surface_end()
	_target_outline.mesh = mesh
	_target_outline.position = Vector3(
		_lane_offset(target_lane),
		step_node.global_position.y + (step_node.mesh as BoxMesh).size.y * 0.5 + 0.03,
		step_node.global_position.z)

func _set_target_alpha(value: float) -> void:
	_target_outline_alpha = clampf(value, 0.0, target_max_opacity)
	if _target_outline and _target_outline.material_override is StandardMaterial3D:
		(_target_outline.material_override as StandardMaterial3D).albedo_color.a = \
			_target_outline_alpha

func _finish_target_fade_out() -> void:
	_target_fading_out = false
	_target_outline_alpha = 0.0
	if _target_outline:
		_target_outline.visible = false

func _fade_target_out() -> void:
	if _target_outline == null or not _target_outline.visible:
		return
	if _target_fading_out:
		return
	if _target_fade_tween and _target_fade_tween.is_valid():
		_target_fade_tween.kill()
	_target_fading_out = true
	if target_fade_out_time <= 0.0:
		_set_target_alpha(0.0)
		_finish_target_fade_out()
		return
	_target_fade_tween = create_tween()
	_target_fade_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_target_fade_tween.tween_method(_set_target_alpha, _target_outline_alpha,
		0.0, target_fade_out_time)
	_target_fade_tween.tween_callback(_finish_target_fade_out)

func _fade_target_in() -> void:
	if _target_outline == null:
		return
	if _target_outline.visible \
			and _target_outline_alpha >= target_max_opacity - 0.001 \
			and not _target_fading_out:
		return
	if _target_fade_tween and _target_fade_tween.is_valid():
		_target_fade_tween.kill()
	_target_fading_out = false
	_target_outline.visible = true
	if target_fade_in_time <= 0.0:
		_set_target_alpha(target_max_opacity)
		return
	_target_fade_tween = create_tween()
	_target_fade_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_target_fade_tween.tween_method(_set_target_alpha, _target_outline_alpha,
		target_max_opacity, target_fade_in_time)

func _hide_step_target() -> void:
	if not _target_preview_active and (_target_outline == null \
			or not _target_outline.visible):
		return
	_target_preview_active = false
	_fade_target_out()

# --- Stumble --------------------------------------------------------------

func _stumble(foot: int) -> void:
	_cancel_hold()
	_hide_step_target()
	# A real stumble costs stamina and instantly feeds the darkness. Sure
	# Footing is consumed in _request_step before this function is reached.
	stamina.drain(stumble_stamina_cost)
	darkness.add_stumble_penalty(stumble_darkness_gain)

	# The added darkness can itself reach the catch threshold.
	if _caught:
		return

	_state = State.STUMBLING
	_update_debug_label()
	_play_stumble_wobble(foot)
	feet.play_stumble(foot)

	# Ignore all step input for the lockout period.
	await get_tree().create_timer(STUMBLE_LOCKOUT).timeout
	_state = State.IDLE
	_update_debug_label()

func _play_stumble_wobble(foot: int) -> void:
	# A quick side-to-side wobble with a small dip.
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()

	var direction := 1.0 if foot == Foot.LEFT else -1.0
	var angle := deg_to_rad(STUMBLE_WOBBLE_DEG) * direction
	_bob_tween = create_tween()
	_bob_tween.set_trans(Tween.TRANS_SINE)
	_bob_tween.tween_property(camera_bob, "rotation:z", angle, 0.08)
	_bob_tween.parallel().tween_property(camera_bob, "position:y", -STEP_LIFT, 0.08)
	_bob_tween.tween_property(camera_bob, "rotation:z", -angle * 0.8, 0.1)
	_bob_tween.parallel().tween_property(camera_bob, "position:y", 0.0, 0.1)
	_bob_tween.tween_property(camera_bob, "rotation:z", angle * 0.5, 0.1)
	_bob_tween.tween_property(camera_bob, "rotation:z", 0.0, 0.12)

# --- Wet slip -------------------------------------------------------------

func _slip(foot: int) -> void:
	_cancel_hold()
	_hide_step_target()
	stamina.drain(stumble_stamina_cost)
	darkness.add_stumble_penalty(stumble_darkness_gain)
	if _caught:
		return

	_state = State.STUMBLING
	_update_debug_label()
	_show_slip_text()
	_play_slip_camera(foot)
	feet.play_slip(foot)

	await get_tree().create_timer(STUMBLE_LOCKOUT).timeout
	_state = State.IDLE
	_update_debug_label()

func _play_slip_camera(foot: int) -> void:
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()
	var direction := 1.0 if foot == Foot.LEFT else -1.0
	_bob_tween = create_tween()
	_bob_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_bob_tween.tween_property(camera_bob, "position:y", -0.24, 0.08)
	_bob_tween.parallel().tween_property(camera_bob, "rotation:z",
		deg_to_rad(17.0) * direction, 0.08)
	_bob_tween.parallel().tween_property(camera_bob, "rotation:x",
		deg_to_rad(-7.0), 0.08)
	_bob_tween.tween_property(camera_bob, "position:y", -0.05, 0.2)
	_bob_tween.parallel().tween_property(camera_bob, "rotation:z",
		deg_to_rad(-4.0) * direction, 0.2)
	_bob_tween.parallel().tween_property(camera_bob, "rotation:x", 0.0, 0.2)
	_bob_tween.tween_property(camera_bob, "position:y", 0.0, 0.22)
	_bob_tween.parallel().tween_property(camera_bob, "rotation:z", 0.0, 0.22)

func _show_slip_text() -> void:
	if slip_text == null:
		return
	if _slip_tween and _slip_tween.is_valid():
		_slip_tween.kill()
	slip_text.visible = true
	slip_text.modulate = Color(1, 1, 1, 1)
	_slip_tween = create_tween()
	_slip_tween.tween_interval(0.28)
	_slip_tween.tween_property(slip_text, "modulate:a", 0.0, 0.4)
	_slip_tween.tween_callback(_hide_slip_text)

func _hide_slip_text() -> void:
	if slip_text:
		slip_text.visible = false

# --- Stamina / darkness hooks --------------------------------------------

func _on_stamina_exhausted() -> void:
	# Forced catch-breath: sag the camera and hold it while stamina refills.
	if _sag_tween and _sag_tween.is_valid():
		_sag_tween.kill()

	var sag := stamina.exhausted_camera_sag
	var duration := stamina.catch_breath_time
	var sag_time := maxf(0.05, minf(0.25, duration * 0.3))
	_sag_tween = create_tween()
	_sag_tween.tween_property(head, "position:y",
		_head_base_position.y - sag, sag_time).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_sag_tween.tween_interval(maxf(0.1, duration - sag_time * 2.0))
	_sag_tween.tween_property(head, "position:y",
		_head_base_position.y, sag_time).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)

func _on_darkness_caught() -> void:
	_cancel_hold()
	_reset_fov()
	_hide_step_target()
	set_hazard_shake(0.0)
	_caught = true
	_state = State.IDLE
	_update_debug_label()

# --- Damage / shrine hooks ------------------------------------------------

## Called by SectionOne hazards. Iron Shell can cancel the knockback but not
## the stamina cost; the camera jolt still happens. The gap fall passes
## ignore_iron_shell=true because standing on a missing stair is invalid.
func apply_hit(steps_back: int, stamina_loss: float, ignore_iron_shell: bool = false) -> void:
	if _caught or shrine.is_active():
		return

	_cancel_hold()
	_hide_step_target()
	var blocked := false if ignore_iron_shell else bool(upgrades.consume_iron_shell())
	_reset_fov()
	if steps_back > 0 and not blocked:
		if _step_tween and _step_tween.is_valid():
			_step_tween.kill()
		_step_count = maxi(0, _step_count - steps_back)
		player.position = _start_position + Vector3(
			_lane_offset(_lane),
			_step_count * Stairs.STEP_HEIGHT,
			-_step_count * Stairs.STEP_DEPTH
		)
		_last_foot = -1
		_is_big_step = false
		_stride_start = -1
		_stride_end = -1
		_state = State.IDLE
		feet.reset_feet()

	_play_camera_jolt()
	stamina.drain(stamina_loss)
	_update_debug_label()

## Shrine calls this before turning the camera left.
func prepare_for_shrine() -> void:
	# Keep any current roll so the shrine turn can smoothly level the horizon.
	var roll := camera_bob.rotation.z
	_cancel_hold()
	_hide_step_target()
	_reset_fov()
	if _sag_tween and _sag_tween.is_valid():
		_sag_tween.kill()
	head.position = _head_base_position
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()
	# The camera shake lives on the Camera3D child, not on CameraBob.
	clear_camera_shake()
	camera_bob.position = Vector3.ZERO
	camera_bob.rotation = Vector3(0.0, 0.0, roll)

## Cancel the hazard shake and return the Camera3D to its neutral transform.
func clear_camera_shake() -> void:
	_hazard_shake = 0.0
	camera.position = _camera_base_position
	camera.rotation = _camera_base_rotation

## Final forced level pose used before shrine control resumes or after a restart.
func finish_shrine_camera() -> void:
	_cancel_lane_recenter()
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()
	if _charge_tween and _charge_tween.is_valid():
		_charge_tween.kill()
	clear_camera_shake()
	head.position = _head_base_position
	camera_bob.position = Vector3.ZERO
	camera_bob.rotation = Vector3.ZERO

func _play_camera_jolt() -> void:
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()

	_bob_tween = create_tween()
	_bob_tween.set_trans(Tween.TRANS_SINE)
	_bob_tween.tween_property(camera_bob, "position:y", -0.12, 0.08)
	_bob_tween.parallel().tween_property(camera_bob, "rotation:z", deg_to_rad(10.0), 0.08)
	_bob_tween.tween_property(camera_bob, "position:y", 0.0, 0.18)
	_bob_tween.parallel().tween_property(camera_bob, "rotation:z", 0.0, 0.18)

# --- Restart --------------------------------------------------------------

func _restart_after_caught() -> void:
	if bool(shrine.has_checkpoint()):
		_restart_at_checkpoint()
	else:
		_restart_from_bottom()

func _restart_from_bottom() -> void:
	_prepare_restart_position(0)
	upgrades.reset_upgrades()
	section.reset_section()
	obstacle_spawner.reseed_run()
	shrine.reset_shrine()
	feet.reset_feet()
	stamina.reset_stamina()
	darkness.reset_darkness()
	obstacle_spawner.on_step_reached(0)
	_capture_mouse()
	_update_debug_label()

func _restart_at_checkpoint() -> void:
	var checkpoint: int = shrine.checkpoint_step()
	_prepare_restart_position(checkpoint)
	upgrades.restore_save_state(shrine.checkpoint_items())
	section.reset_section()
	obstacle_spawner.reroll_after(checkpoint)
	shrine.prepare_checkpoint_restart(checkpoint)
	feet.reset_feet()
	stamina.reset_stamina()
	darkness.reset_darkness()
	obstacle_spawner.on_step_reached(checkpoint)
	_capture_mouse()
	_update_debug_label()

func _prepare_restart_position(step: int) -> void:
	_cancel_hold()
	_hide_step_target()
	_reset_fov()
	clear_camera_shake()
	if slip_text:
		slip_text.visible = false
	if teleport_text:
		teleport_text.visible = false
	if _step_tween and _step_tween.is_valid():
		_step_tween.kill()
	if _bob_tween and _bob_tween.is_valid():
		_bob_tween.kill()
	if _sag_tween and _sag_tween.is_valid():
		_sag_tween.kill()

	_lane = int(Lane.CENTER)
	_aim_lane = int(Lane.CENTER)
	_cancel_lane_recenter()
	player.position = _start_position + Vector3(
		_lane_offset(_lane), step * Stairs.STEP_HEIGHT,
		-step * Stairs.STEP_DEPTH)
	head.position = _head_base_position
	camera_bob.position = Vector3.ZERO
	camera_bob.rotation = Vector3.ZERO
	clear_camera_shake()

	_step_count = step
	_last_foot = -1
	_state = State.IDLE
	_is_big_step = false
	_stride_start = -1
	_stride_end = -1
	_caught = false
	_yaw = 0.0
	_pitch = 0.0
	_apply_look()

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
	var text := "Step: %d / %d\n" % [_step_count, Stairs.STEP_COUNT]
	text += "Lane: %s\n" % _lane_name(_lane)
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
