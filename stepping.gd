class_name Stepping
extends Node
## Step rules: one/two-stair strides, stumbles, wet slips, hits and restarts.
##
## Stepping owns the run's step count and movement tween. It emits narrow
## signals for events the rest of the game reacts to; Main wires those signals
## to SectionOne, ObstacleSpawner, Shrine and Upgrades.

signal cancel_hold_requested
signal step_started(step_count: int)
signal bottom_restart_requested
signal checkpoint_restart_requested(checkpoint_step: int)

const STEP_TIME := 0.25           # seconds for one step animation
const STUMBLE_LOCKOUT := 0.6      # seconds of ignored input after a stumble

enum Foot { LEFT, RIGHT }
enum Lane { LEFT, CENTER, RIGHT }
enum State { IDLE, STEPPING, STUMBLING }

@export_group("Stumble penalty")
@export_range(0.0, 100.0, 1.0) var stumble_stamina_cost := 15.0
@export_range(0.0, 1.0, 0.01) var stumble_darkness_gain := 0.15
## Every unblocked obstacle hit adds this much darkness, with the same vignette
## pulse as a stumble. Iron Shell blocks this when it blocks the hit.
@export_range(0.0, 1.0, 0.01) var hit_darkness_gain := 0.15

@export_group("Hit knockback")
## Slide back down the stairs after a hit instead of jumping there. Off: the
## old instant knockback.
@export var hit_slide := true
## Slide time per step knocked back, and its limits (seconds).
@export_range(0.0, 0.5, 0.01) var hit_slide_time_per_step := 0.1
@export_range(0.05, 2.0, 0.01) var hit_slide_min_time := 0.35
@export_range(0.05, 3.0, 0.01) var hit_slide_max_time := 0.8
## Small hop over each stair edge while sliding (m).
@export_range(0.0, 0.3, 0.01) var hit_slide_bump := 0.06

@export_group("Big step")
@export_range(0.1, 1.5, 0.01) var big_step_hold_time := 0.35
@export_range(1.0, 5.0, 0.05) var big_step_stamina_multiplier := 2.5
@export_range(0.0, 1.0, 0.01) var wet_slip_chance := 0.5
@export_range(0.0, 2.0, 0.01) var wet_normal_slip_interval := 0.5
@export_range(0.1, 2.0, 0.01) var big_step_time_multiplier := 1.5

@export_group("Input assist")
## After this long without a step, either foot may step without a stumble.
@export_range(0.0, 5.0, 0.05) var rest_free_foot_time := 1.5

@export_group("Lane rules")
## When false, each foot may only step to its own side or stay put.
@export var allow_cross_lane_steps := false

@export_group("Big step feel")
@export_range(0.0, 0.8, 0.01) var big_step_foot_arc_height := 0.30
@export_range(0.0, 1.5, 0.01) var big_step_foot_reach := 0.44
@export_range(0.0, 0.6, 0.01) var big_step_charge_hover_height := 0.04
@export_range(0.1, 8.0, 0.05) var big_step_charge_ease := 2.6

@export_group("References")
@export_node_path("Node") var refs_path: NodePath
@export_node_path("Node") var main_path: NodePath
@export_node_path("Node") var lanes_path: NodePath
@export_node_path("Node") var camera_fx_path: NodePath
@export_node_path("Node") var target_preview_path: NodePath
@export_node_path("Node") var hud_path: NodePath
@export_node_path("Node") var shrine_path: NodePath
@export_node_path("Node") var fork_path: NodePath
@export_node_path("Node") var segments_path: NodePath

## Set by the tutorial: while true, step requests are ignored (the player
## stands still for the tutorial hit).
var step_lock := false
## Set by the tutorial: while true, hits add no darkness and crack no trinket
## (the stamina loss is whatever the obstacle passes; the tutorial passes 0).
var gentle_hits := false
## Set after reading a note: the next step can't stumble (same foot, mash) or
## slip on a wet step. Cleared when a step is taken.
var _forgive_next := false

var _refs: GameRefs
var _main: GameHost
var _lanes: Lanes
var _camera_fx: CameraFx
var _target_preview: TargetPreview
var _held_foot := -1
var _hud: HudFeedback
var _shrine: Shrine
var _fork: ForkManager
var _segments: SegmentManager

var _step_count := 0
var _last_foot := -1               # -1 = no step taken yet
var _time_since_step := 999.0
var _base_rest_free_foot_time := 1.5
var _last_input_assist := true
var _state := State.IDLE
var _caught := false
var _knock_tween: Tween
var _step_tween: Tween
var _is_big_step := false
var _stride_start := -1
var _stride_end := -1
var _big_charge_active := false
var _stumble_count := 0
var _hit_count := 0

func _process(delta: float) -> void:
	_sync_input_assist()
	_time_since_step += delta

func _ready() -> void:
	_base_rest_free_foot_time = rest_free_foot_time
	_sync_input_assist()
	_refs = get_node_or_null(refs_path) as GameRefs
	_main = get_node_or_null(main_path) as GameHost
	_lanes = get_node_or_null(lanes_path) as Lanes
	_camera_fx = get_node_or_null(camera_fx_path) as CameraFx
	_target_preview = get_node_or_null(target_preview_path) as TargetPreview
	_hud = get_node_or_null(hud_path) as HudFeedback
	_shrine = get_node_or_null(shrine_path) as Shrine
	_fork = get_node_or_null(fork_path) as ForkManager
	_segments = get_node_or_null(segments_path) as SegmentManager

# --- Run state ------------------------------------------------------------

func get_step_count() -> int:
	return _step_count

func is_caught() -> bool:
	return _caught

func get_state() -> int:
	return _state

func get_last_foot() -> int:
	return _last_foot

func is_big_step() -> bool:
	return _is_big_step

## Input assist: finish the current normal step immediately, snapping the
## player, feet and camera to the landed position. The caller starts the new
## step right after this returns true.
func interrupt_step_now() -> bool:
	if _state != State.STEPPING or _is_big_step:
		return false
	if _step_tween and _step_tween.is_valid():
		_step_tween.kill()
	_step_tween = null
	_state = State.IDLE
	_is_big_step = false
	_stride_start = -1
	_stride_end = -1
	_camera_fx.prepare_for_restart()
	_target_preview.hide()
	_sync_fork()
	_refresh_target_preview(false, false)
	if _step_count >= Stairs.STEP_COUNT:
		_refs.darkness.set_paused(true)
	_refs.events.step_taken.emit(_step_count)
	_refs.events.debug_refresh_requested.emit()
	return true

## Input assist: after a too-fast warning, either foot may start the next step.
func allow_any_foot_once() -> void:
	_last_foot = -1

## Input assist: a repeated too-fast click is a full stumble with normal cost.
func force_stumble(foot: int) -> void:
	if _forgive_next:
		return
	_stumble(foot)

## The next step can't stumble or slip (after reading a note).
func forgive_next_step() -> void:
	_forgive_next = true

func is_next_step_forgiven() -> bool:
	return _forgive_next

func is_holding_charge() -> bool:
	return _big_charge_active

func get_stumble_count() -> int:
	return _stumble_count

func get_hit_count() -> int:
	return _hit_count

func reset_run_stats() -> void:
	_stumble_count = 0
	_hit_count = 0

func set_caught(value: bool) -> void:
	_caught = value
	if value:
		_state = State.IDLE

func get_hold_needed() -> float:
	return big_step_hold_time + _refs.upgrades.get_big_step_charge_bonus()

func get_effective_rest_free_foot_time() -> float:
	return rest_free_foot_time if Features.input_assist else 0.0

func _sync_input_assist() -> void:
	if Features.input_assist == _last_input_assist:
		return
	_last_input_assist = Features.input_assist
	rest_free_foot_time = _base_rest_free_foot_time \
		if _last_input_assist else 0.0

func can_step() -> bool:
	return _refs.stamina.can_step()

## True while a big stride is currently crossing an intermediate step.
func is_striding_over(step_number: int) -> bool:
	return _state == State.STEPPING and _is_big_step \
		and _stride_start >= 0 \
		and step_number > _stride_start and step_number < _stride_end

# --- Hold / charge --------------------------------------------------------

## Called by PlayerInput once per frame while a foot button is held.
func update_hold_charge(foot: int, hold_time: float) -> void:
	var lane := _lane_for_foot(foot, _lanes.target_lane_for_look())
	_lanes.set_aim_lane(lane)
	_refs.feet.set_charge_target_x(
		_lanes.step_lane_offset(_step_count + 1, lane) \
		- _refs.player.position.x)
	var hold_needed := get_hold_needed()
	var max_progress := 1.0 if _can_start_big_charge(foot) else 0.22
	var progress := minf(hold_time / maxf(0.01, hold_needed), max_progress)
	var delay_fraction := _refs.feet.charge_visual_delay \
		/ maxf(0.01, hold_needed)
	_refs.feet.update_charge(progress, big_step_charge_ease, delay_fraction)
	if not _big_charge_active and hold_time >= hold_needed \
			and _can_start_big_charge(foot):
		_begin_big_charge(foot)
	_refs.darkness.set_overhold(_big_charge_active)

func begin_hold_cue(foot: int) -> void:
	_held_foot = foot
	var lane := _lane_for_foot(foot, _lanes.target_lane_for_look())
	_lanes.set_aim_lane(lane)
	_camera_fx.cancel_charge_pose()
	_big_charge_active = false
	# Holding a step is standing still: do not touch the darkness grace timer
	# or stamina's time since the last step here.
	_refs.darkness.set_overhold(false)
	_refresh_target_preview(true, false)
	_refs.feet.begin_charge(foot, big_step_charge_hover_height)
	_refs.feet.set_charge_target_x(
		_lanes.step_lane_offset(_step_count + 1, _lanes.get_aim_lane()) \
		- _refs.player.position.x)

func _begin_big_charge(foot: int) -> void:
	if _big_charge_active or foot < 0:
		return
	_big_charge_active = true
	_camera_fx.begin_charge_lean()
	_refresh_target_preview(true, true)

func _can_start_big_charge(foot: int) -> bool:
	if foot < 0 or foot == _last_foot:
		return false
	if not _can_use_big_step():
		return false
	# A big step may not skip a shrine (only while shrines are switched on).
	if Features.shrines:
		var next_shrine := int(_shrine.next_shrine_step(_step_count))
		if next_shrine > _step_count and _step_count + 2 > next_shrine:
			return false
	return true

func end_hold_cue(reset_foot: bool = true) -> void:
	_camera_fx.end_hold_cue_pose()
	_big_charge_active = false
	_refs.darkness.set_overhold(false)
	if reset_foot:
		_refs.feet.cancel_charge()
	_held_foot = -1
	_refresh_target_preview(false, false)

# --- Step requests --------------------------------------------------------

func _lane_for_foot(foot: int, aim_lane: int) -> int:
	if allow_cross_lane_steps:
		return aim_lane
	var current := _lanes.get_current_lane()
	var current_x := _lanes.lane_offset(current)
	var aim_x := _lanes.lane_offset(aim_lane)
	if foot == Foot.LEFT:
		return aim_lane if aim_x < current_x - 0.001 else current
	return aim_lane if aim_x > current_x + 0.001 else current

func get_held_lane() -> int:
	if _held_foot < 0:
		return -1
	return _lane_for_foot(_held_foot, _lanes.target_lane_for_look())

func request_step(foot: int, wants_big_step: bool = false) -> void:
	# Ignore everything while stepping, stumbling, caught, exhausted, at the
	# shrine, at the top, or held still by the tutorial.
	if _caught or _shrine.is_active() or step_lock:
		_refs.feet.cancel_charge()
		return
	if _state != State.IDLE or _step_count >= Stairs.STEP_COUNT:
		_refs.feet.cancel_charge()
		return
	if not _refs.stamina.can_step():
		_refs.feet.cancel_charge()
		return

	# Same foot twice in a row: stumble instead of climbing, unless the player
	# has rested long enough for either foot to start again.
	if foot == _last_foot and _forgive_next:
		_last_foot = -1
	if foot == _last_foot:
		var rest_free := get_effective_rest_free_foot_time()
		if rest_free > 0.0 \
				and _time_since_step >= rest_free:
			_last_foot = -1
		else:
			if not Features.stumbles:
				_refs.feet.cancel_charge()
				return
			# Sure Footing consumes a free stumble instead of locking input.
			if _refs.upgrades.consume_sure_footing():
				_refs.feet.cancel_charge()
				_refs.events.debug_refresh_requested.emit()
				return
			_stumble(foot)
			return

	var use_big_step := false
	if wants_big_step:
		use_big_step = _can_use_big_step()
		if not use_big_step:
			_refs.events.big_step_unaffordable.emit()
	# A shrine is a landing, never something a stride can skip.
	if use_big_step and Features.shrines:
		var next_shrine := int(_shrine.next_shrine_step(_step_count))
		if next_shrine > _step_count and _step_count + 2 > next_shrine:
			use_big_step = false
	var target_lane := _lane_for_foot(foot, _lanes.get_aim_lane())
	var wet := _is_current_step_wet() and not _forgive_next
	if use_big_step and wet:
		# A wet big step slips. Grip Wraps lowers the chance; Sure Footing can
		# absorb the slip entirely.
		var slip_chance := _refs.upgrades.get_wet_big_slip_chance(wet_slip_chance)
		if randf() < slip_chance:
			if not _refs.upgrades.consume_sure_footing():
				_slip(foot)
			_refs.events.debug_refresh_requested.emit()
			return
	if not use_big_step and wet \
			and _refs.stamina.get_time_since_step() < wet_normal_slip_interval \
			and not _refs.upgrades.has_wet_normal_slip_immunity():
		# Wet normal steps also slip when rushed faster than the cadence.
		if not _refs.upgrades.consume_sure_footing():
			_slip(foot)
		_refs.events.debug_refresh_requested.emit()
		return

	_perform_step(foot, 2 if use_big_step else 1, use_big_step, target_lane)

func _can_use_big_step() -> bool:
	if _step_count + 2 > Stairs.STEP_COUNT:
		return false
	var cost := _refs.upgrades.get_big_step_stamina_multiplier(
		big_step_stamina_multiplier)
	return _refs.stamina.can_afford_step(cost) \
		or _refs.upgrades.has_adrenaline_free_step()

func _is_current_step_wet() -> bool:
	return _main.is_step_wet(_step_count)

func _perform_step(foot: int, step_size: int = 1, is_big_step: bool = false,
		target_lane: int = int(Lane.CENTER)) -> void:
	# Fork entry/continuation is resolved before the body moves: the chosen path
	# locks the lane until the two paths rejoin.
	if _fork:
		var resolution := _fork.resolve_step(_step_count, _step_count + step_size,
			_lanes.get_current_lane(), target_lane, _lanes.get_yaw_degrees())
		if not resolution.is_empty():
			target_lane = int(resolution["lane"])
	if _segments:
		var split := _segments.resolve_split_step(_step_count,
			_step_count + step_size, _lanes.get_current_lane(),
			_lanes.get_yaw_degrees())
		if not split.is_empty():
			target_lane = int(split["lane"])
	var old_lane := _lanes.get_current_lane()
	_lanes.set_current_lane(target_lane)
	if _lanes.get_current_lane() != old_lane:
		_lanes.start_recenter()
	_refs.darkness.set_overhold(false)
	_target_preview.hide()
	_state = State.STEPPING
	_step_count += step_size
	_stride_start = _step_count - step_size
	_stride_end = _step_count
	_last_foot = foot
	_is_big_step = is_big_step
	_forgive_next = false
	_refs.events.debug_refresh_requested.emit()
	step_started.emit(_step_count)

	# Spend stamina and push the darkness back. A big step covers two stairs and
	# therefore recovers darkness twice, but costs 2.5x stamina by default.
	# Adrenaline makes the next few steps free.
	var stamina_multiplier := 1.0
	if is_big_step:
		stamina_multiplier = _refs.upgrades.get_big_step_stamina_multiplier(
			big_step_stamina_multiplier)
	else:
		stamina_multiplier = _refs.upgrades.get_normal_step_cost_multiplier()
	var free_step := _refs.upgrades.consume_adrenaline_steps(step_size)
	if not free_step:
		_refs.stamina.consume_step(stamina_multiplier)
	_time_since_step = 0.0
	for i in step_size:
		_refs.darkness.on_step_taken()
	var step_time: float = STEP_TIME * _refs.stamina.get_step_time_scale()
	if is_big_step:
		step_time *= big_step_time_multiplier
	var heaviness: float = _refs.stamina.get_heaviness()

	# Move exactly one or two stairs up and forward, sliding into the target lane.
	var target := _lanes.get_start_position() + Vector3(
		_lanes.lane_offset(_lanes.get_current_lane()),
		_step_count * Stairs.STEP_HEIGHT,
		-_step_count * Stairs.STEP_DEPTH
	)
	_step_tween = create_tween()
	_step_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_step_tween.tween_property(_refs.player, "position", target, step_time)
	_step_tween.finished.connect(_on_step_finished)

	_camera_fx.play_step_bob(foot, step_time, heaviness, is_big_step)
	if is_big_step:
		_refs.feet.play_big_step(foot, step_time,
			big_step_foot_arc_height, big_step_foot_reach, step_size, target)
	else:
		_refs.feet.play_step(foot, step_time, target)

func _on_step_finished() -> void:
	if _state == State.STEPPING:
		_state = State.IDLE
	_is_big_step = false
	_stride_start = -1
	_stride_end = -1
	_camera_fx.reset_fov()
	# The summit is safe: there are no more steps to push the darkness back.
	if _step_count >= Stairs.STEP_COUNT:
		_refs.darkness.set_paused(true)
	_refs.events.step_taken.emit(_step_count)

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
	_state = State.IDLE
	_last_foot = -1
	_is_big_step = false
	_stride_start = -1
	_stride_end = -1
	_camera_fx.reset_fov()
	_refresh_target_preview(false, false)
	_refs.feet.reset_feet()
	_sync_fork()
	_refs.events.debug_refresh_requested.emit()

## Called by boulder/rock scenes when a stride crosses their step during a hit.
func apply_hit_at_step(step_number: int, steps_back: int, stamina_loss: float,
		ignore_iron_shell: bool = false, hit_kind: String = "",
		hit_from: Vector3 = Vector3.INF) -> void:
	interrupt_stride_at(step_number)
	apply_hit(steps_back, stamina_loss, ignore_iron_shell, "hit", hit_kind,
		hit_from)

# --- Stumble / slip -------------------------------------------------------

func _stumble(foot: int) -> void:
	_stumble_count += 1
	cancel_hold_requested.emit()
	_target_preview.hide()
	# A real stumble costs stamina and instantly feeds the darkness. Sure
	# Footing is consumed in request_step before this function is reached.
	_refs.stamina.drain(stumble_stamina_cost)
	_refs.darkness.add_stumble_penalty(stumble_darkness_gain)

	# The added darkness can itself reach the catch threshold.
	if _caught:
		return

	_state = State.STUMBLING
	_refs.events.debug_refresh_requested.emit()
	_camera_fx.play_stumble_wobble(foot)
	_refs.feet.play_stumble(foot)
	_refs.events.stumbled.emit()

	# Ignore all step input for the lockout period.
	await get_tree().create_timer(STUMBLE_LOCKOUT).timeout
	_state = State.IDLE
	_refs.events.debug_refresh_requested.emit()

func _slip(foot: int) -> void:
	_stumble_count += 1
	if _refs.trinkets:
		_refs.trinkets.try_crack("slip")
	cancel_hold_requested.emit()
	_target_preview.hide()
	_refs.stamina.drain(stumble_stamina_cost)
	_refs.darkness.add_stumble_penalty(stumble_darkness_gain)
	if _caught:
		return

	_state = State.STUMBLING
	_refs.events.debug_refresh_requested.emit()
	_hud.show_slip()
	_refs.events.slipped.emit()
	_refs.events.stumbled.emit()
	_camera_fx.play_slip_camera(foot)
	_refs.feet.play_slip(foot)

	await get_tree().create_timer(STUMBLE_LOCKOUT).timeout
	_state = State.IDLE
	_refs.events.debug_refresh_requested.emit()

# --- Damage ---------------------------------------------------------------

## Called by SectionOne hazards. Iron Shell can cancel the knockback but not
## the stamina cost; the camera jolt still happens. The gap fall passes
## ignore_iron_shell=true because standing on a missing stair is invalid.
## hit_kind / hit_from: what hit the player and where it came from, for the
## hit feedback (name tag, edge arc, caught-screen cause). See HitFeedback.
func apply_hit(steps_back: int, stamina_loss: float,
		ignore_iron_shell: bool = false, source: String = "hit",
		hit_kind: String = "", hit_from: Vector3 = Vector3.INF) -> void:
	if _caught or _shrine.is_active():
		return

	_hit_count += 1
	cancel_hold_requested.emit()
	_target_preview.hide()
	var blocked := false if ignore_iron_shell \
		else _refs.upgrades.consume_iron_shell()
	# Report before the knockback moves the player, so the direction is
	# measured from where the player was hit.
	_refs.events.hit_reported.emit(hit_kind, hit_from, steps_back, blocked)
	_camera_fx.reset_fov()
	if steps_back > 0 and not blocked:
		if _step_tween and _step_tween.is_valid():
			_step_tween.kill()
		var floor_step := 0
		if _segments:
			floor_step = _segments.get_knockback_floor(_step_count)
		var steps_from := _step_count
		_step_count = maxi(floor_step, _step_count - steps_back)
		var target := _lanes.get_start_position() + Vector3(
			_lanes.lane_offset(_lanes.get_current_lane()),
			_step_count * Stairs.STEP_HEIGHT,
			-_step_count * Stairs.STEP_DEPTH
		)
		_last_foot = -1
		_is_big_step = false
		_stride_start = -1
		_stride_end = -1
		_state = State.IDLE
		var moved := steps_from - _step_count
		if hit_slide and moved > 0:
			_slide_back(target, moved)
		else:
			_refs.player.position = target
			_refs.feet.reset_feet()
		_sync_fork()

	# A slide plays its own camera fall; the jolt is for hits without one.
	if not is_sliding_back():
		_camera_fx.play_camera_jolt()
	_refs.stamina.drain(stamina_loss)
	# Iron Shell cancels the darkness gain together with the knockback. A gap
	# fall passes ignore_iron_shell and therefore always adds darkness.
	if not blocked and not gentle_hits:
		_refs.darkness.add_hit_penalty(hit_darkness_gain)
	_refs.events.debug_refresh_requested.emit()
	if _refs.trinkets and not source.is_empty() and not gentle_hits:
		_refs.trinkets.try_crack(source)
	_refs.events.player_hit.emit(steps_back, stamina_loss)

## Knockback: the body slides back down the stairs to `target` (the step
## count is already set), the legs buckle and the camera falls back. Step input
## is locked (State.STUMBLING) until the slide ends.
func _slide_back(target: Vector3, steps: int) -> void:
	if _knock_tween and _knock_tween.is_valid():
		_knock_tween.kill()
	var from := _refs.player.position
	var duration := clampf(hit_slide_time_per_step * steps,
		hit_slide_min_time, hit_slide_max_time)
	_state = State.STUMBLING
	_refs.feet.play_buckle(duration)
	_camera_fx.play_knockback_fall(duration)
	_knock_tween = create_tween()
	_knock_tween.tween_method(func(u: float) -> void:
		# Ease out: fast at the impact, slowing as the body settles.
		var e := 1.0 - pow(1.0 - u, 1.6)
		var pos := from.lerp(target, e)
		# A small hop over each stair edge on the way down.
		pos.y += absf(sin(PI * e * float(steps))) * hit_slide_bump
		_refs.player.position = pos, 0.0, 1.0, duration)
	_knock_tween.tween_callback(func() -> void:
		_refs.player.position = target
		if _state == State.STUMBLING and not _caught:
			_state = State.IDLE
		_refs.events.debug_refresh_requested.emit())

## True while the body is sliding back after a hit.
func is_sliding_back() -> bool:
	return _knock_tween != null and _knock_tween.is_valid() \
		and _knock_tween.is_running()

## Missing-stair fall. A gap trinket can ignore it or push the player farther
## back before the normal unavoidable-hit path runs.
func apply_gap_fall(steps_back: int, stamina_loss: float,
		hit_kind: String = "GAP") -> void:
	if _caught or _shrine.is_active():
		return
	var result := {"ignore": false, "steps_back": steps_back}
	if _refs.trinkets:
		result = _refs.trinkets.handle_gap_fall(_step_count, steps_back)
	if bool(result["ignore"]):
		return
	apply_hit(int(result["steps_back"]), stamina_loss, true, "gap", hit_kind)

# --- Shrine camera handoff ------------------------------------------------

## Shrine calls this before turning the camera left.
func prepare_for_shrine() -> void:
	cancel_hold_requested.emit()
	_target_preview.hide()
	_camera_fx.prepare_for_shrine()

# --- Restart --------------------------------------------------------------

## Fresh run from step 0, used by the biome-complete Play Again button.
func restart_run() -> void:
	prepare_restart_position(0)
	bottom_restart_requested.emit()

func restart_after_caught() -> void:
	if _shrine.has_checkpoint():
		var checkpoint := _shrine.checkpoint_step()
		prepare_restart_position(checkpoint)
		checkpoint_restart_requested.emit(checkpoint)
	else:
		prepare_restart_position(0)
		bottom_restart_requested.emit()

func prepare_restart_position(step: int) -> void:
	_forgive_next = false
	cancel_hold_requested.emit()
	_target_preview.hide()
	_camera_fx.prepare_for_restart()
	_hud.hide_all()
	if _step_tween and _step_tween.is_valid():
		_step_tween.kill()
	if _knock_tween and _knock_tween.is_valid():
		_knock_tween.kill()

	_lanes.reset_for_restart()
	_refs.player.position = _lanes.get_start_position() + Vector3(
		_lanes.lane_offset(_lanes.get_current_lane()), step * Stairs.STEP_HEIGHT,
		-step * Stairs.STEP_DEPTH)

	_step_count = step
	_last_foot = -1
	_state = State.IDLE
	_is_big_step = false
	_stride_start = -1
	_stride_end = -1
	_caught = false
	_sync_fork()

# --- Helpers --------------------------------------------------------------

## Keep the locked fork side consistent after a teleport, hit knockback or
## restart. Normal landings are handled through the step_taken signal.
func _sync_fork() -> void:
	if _fork:
		_fork.sync_to_step(_step_count)
	if _segments:
		_segments.sync_to_step(_step_count)

func _refresh_target_preview(hold_active: bool, big_charge: bool) -> void:
	_target_preview.tick(_state, _step_count, _caught, hold_active,
		big_charge, _shrine.is_active(), get_held_lane() if hold_active else -1)
