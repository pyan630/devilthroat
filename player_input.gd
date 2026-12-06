class_name PlayerInput
extends Node
## Raw step-button, hold, brace and mouse-capture input.
##
## This node owns the button state machine. Stepping owns what a press means;
## Lanes owns look state. Main routes events here after debug and shrine modal
## input have had their turn.

enum Foot { LEFT, RIGHT }

@export_group("Brace")
## Normal brace wind-up before the brace counts as active. Anchor Boots skip it.
@export_range(0.0, 0.5, 0.01) var brace_windup := 0.12

@export_group("References")
@export_node_path("Node") var refs_path: NodePath
@export_node_path("Node") var main_path: NodePath
@export_node_path("Node") var lanes_path: NodePath

var _refs: GameRefs
var _main: GameHost
var _lanes: Lanes

var _left_held := false
var _right_held := false
var _hold_active := false
var _hold_foot := -1
var _hold_time := 0.0
var _brace_active := false
var _brace_windup_left := 0.0
var _skip_mouse_motion := false # ignore the warp event when capturing

func _ready() -> void:
	_refs = get_node_or_null(refs_path) as GameRefs
	_main = get_node_or_null(main_path) as GameHost
	_lanes = get_node_or_null(lanes_path) as Lanes

# --- Frame update ---------------------------------------------------------

func update(delta: float) -> void:
	if _brace_windup_left > 0.0:
		_brace_windup_left = maxf(0.0, _brace_windup_left - delta)
		if _brace_windup_left <= 0.0:
			_brace_active = true
			_refs.events.debug_refresh_requested.emit()
	if _hold_active:
		_hold_time += delta
		_main.update_hold_charge(_hold_foot, _hold_time)

# --- Public state ---------------------------------------------------------

func is_holding() -> bool:
	return _hold_active

func is_bracing() -> bool:
	return _brace_active

func is_left_held() -> bool:
	return _left_held

func is_right_held() -> bool:
	return _right_held

func get_hold_foot() -> int:
	return _hold_foot

# --- Event routing --------------------------------------------------------

## Returns true when the event was consumed.
func handle_event(event: InputEvent) -> bool:
	# Mouse look only while the cursor is captured.
	if event is InputEventMouseMotion and Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED:
		# Capturing warps the cursor to the window centre and can emit one
		# large motion event. Skip it so the view does not snap.
		if _skip_mouse_motion:
			_skip_mouse_motion = false
		else:
			_lanes.look(event.relative)
		return true

	# Esc releases the mouse so the window can be used normally.
	if event.is_action_pressed("ui_cancel"):
		release_mouse()
		return true

	# While caught, any step button restarts even if the mouse is currently free.
	if _main.is_caught() and (event.is_action_pressed("step_left")
			or event.is_action_pressed("step_right")):
		_main.restart_after_caught()
		return true

	# Clicking a released window captures the mouse again without taking a step.
	if event is InputEventMouseButton and event.pressed \
			and Input.get_mouse_mode() != Input.MOUSE_MODE_CAPTURED:
		capture_mouse()
		return true

	# Left mouse / L1 = left foot, right mouse / R1 = right foot.
	# Press starts a charge; release performs the step. Holding both is reserved
	# for bracing and must never become a big step.
	if event.is_action_pressed("step_left"):
		if _main.is_caught():
			_main.restart_after_caught()
		else:
			press_foot(Foot.LEFT)
		return true
	if event.is_action_pressed("step_right"):
		if _main.is_caught():
			_main.restart_after_caught()
		else:
			press_foot(Foot.RIGHT)
		return true
	if event.is_action_released("step_left"):
		release_foot(Foot.LEFT)
		return true
	if event.is_action_released("step_right"):
		release_foot(Foot.RIGHT)
		return true
	return false

# --- Mouse capture --------------------------------------------------------

func capture_mouse() -> void:
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	_skip_mouse_motion = true

func release_mouse() -> void:
	# Releasing the cursor always abandons a held stride/foot charge.
	cancel_hold()
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)

# --- Press / release ------------------------------------------------------

func press_foot(foot: int) -> void:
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
		begin_brace()
		return

	if _main.is_caught() or _main.is_shrine_active():
		return
	if _main.get_state() != 0 or _main.get_step_count() >= Stairs.STEP_COUNT:
		return
	if not _main.can_step():
		return
	if _hold_active:
		return

	_hold_active = true
	_hold_foot = foot
	_hold_time = 0.0
	_main.begin_hold_cue(foot)
	_refs.events.debug_refresh_requested.emit()

func release_foot(foot: int) -> void:
	if foot == Foot.LEFT:
		_left_held = false
	else:
		_right_held = false

	# After a brace, releasing one or both buttons must not turn into a step.
	if _brace_active or _brace_windup_left > 0.0:
		if not _left_held and not _right_held:
			_brace_active = false
			_brace_windup_left = 0.0
		_refs.events.debug_refresh_requested.emit()
		return

	if not _hold_active or _hold_foot != foot:
		return

	var held_for := _hold_time
	var hold_needed := _main.get_hold_needed()
	_hold_active = false
	_hold_foot = -1
	_hold_time = 0.0
	_main.end_hold_cue(false)
	_refs.events.debug_refresh_requested.emit()

	if _main.is_caught() or _main.is_shrine_active():
		_refs.feet.cancel_charge()
		return
	if _main.get_state() != 0 or _main.get_step_count() >= Stairs.STEP_COUNT:
		_refs.feet.cancel_charge()
		return
	_main.request_step(foot, held_for >= hold_needed)

func begin_brace() -> void:
	_hold_active = false
	_hold_foot = -1
	_hold_time = 0.0
	_main.end_hold_cue()
	_brace_windup_left = 0.0
	if _refs.upgrades.has_instant_brace():
		_brace_active = true
	else:
		_brace_active = false
		_brace_windup_left = brace_windup
	_refs.events.debug_refresh_requested.emit()

func cancel_hold() -> void:
	_lanes.cancel_recenter()
	_hold_active = false
	_hold_foot = -1
	_hold_time = 0.0
	_left_held = false
	_right_held = false
	_brace_active = false
	_brace_windup_left = 0.0
	_main.end_hold_cue()
