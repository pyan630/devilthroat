class_name Obstacle
extends Node3D
## Shared base for reusable stair obstacles.
##
## An obstacle knows its step number, the main controller, the stairs, the
## upgrades node and the two screen-edge warning labels. It owns its silhouette
## meshes and warning beep; subclasses only build their detail visuals and
## implement step/hit logic. SectionOne and ObstacleSpawner instantiate the same
## scene files and call configure() before adding them to the tree.
##
## Processing is distance-gated: an obstacle only runs _process while the player
## is within PROCESS_RANGE_AHEAD steps above it / PROCESS_RANGE_BEHIND below it.
## The spawner and SectionOne call update_activity() whenever the player's step
## changes (landed step, teleport, restart), so waking up is immediate.

const Stairs := preload("res://stairs.gd")

## Steps around the player inside which an obstacle keeps processing.
const PROCESS_RANGE_AHEAD := 20
const PROCESS_RANGE_BEHIND := 5

## Beep sample data is identical for every obstacle, so it is generated once per
## (frequency, duration) pair. Only the tiny AudioStreamWAV wrapper around it is
## created per obstacle, which keeps the stream owned by its own player.
static var _beep_samples: Dictionary = {}

@export_group("Placement")
@export var step_number := 1
## The random spawner will not place this obstacle before this step.
@export var min_spawn_step := 1

@export_group("Silhouette")
@export_range(0.0, 1.0, 0.01) var silhouette_strength := 0.16
@export_range(0, 12, 1) var silhouette_distance_steps := 6

@export_group("Warning beep")
@export var beep_hz := 880.0
@export var beep_duration := 0.12

@export_group("Tutorial")
## Set by the tutorial: always visible (ignores the spotlight) and lit by its
## own small light.
@export var tutorial_mode := false
@export var tutorial_light_energy := 1.6
@export var tutorial_light_range := 3.0

@export_group("Warning timing")
## No warning may be shortened below this, even with a cursed warning effect.
@export var minimum_warning_time := 0.5

var _context: HazardContext
var _main: GameHost
var _stairs: Stairs
var _upgrades: Upgrades
var _right_arrow: WarningCurves
var _top_arrow: WarningCurves
var _spotlight: SpotLight3D
var _fork: ForkManager

## -1 for a normal full-width obstacle; 0/1 for a fork path (LEFT/RIGHT).
var path_side := -1
var path_center_x := 0.0
var path_width := 0.0
var _path_generation := -1

var _silhouettes: Array[MeshInstance3D] = []
var _silhouette_materials: Array[StandardMaterial3D] = []
var _detail_visible := false
var _beep_player: AudioStreamPlayer
var _active := true
## Clock of the last frame this obstacle actually processed, and of the frame it
## went to sleep. Together they tell a waking obstacle exactly how much run time
## it slept through.
var _last_clock := 0.0
var _sleep_clock := 0.0
var _pending_wake := false

func configure(p_step: int, p_context: HazardContext, p_strength: float,
		p_distance: int) -> void:
	step_number = p_step
	_context = p_context
	_main = p_context.main
	_stairs = p_context.stairs
	_upgrades = p_context.upgrades
	_right_arrow = p_context.warning_curves
	_top_arrow = p_context.warning_curves
	_spotlight = p_context.spotlight
	_fork = p_context.fork
	silhouette_strength = p_strength
	silhouette_distance_steps = p_distance

## Called by ObstacleSpawner for obstacles placed inside a fork path.
func configure_path(p_side: int, p_center_x: float, p_width: float) -> void:
	path_side = p_side
	path_center_x = p_center_x
	path_width = p_width
	_path_generation = _fork.get_generation() if _fork else -1

func _ready() -> void:
	_last_clock = _clock()
	_build_beep()
	_build()

func _process(delta: float) -> void:
	if _main == null:
		return
	if _pending_wake:
		_pending_wake = false
		# `away` excludes the current frame: the normal path below adds it.
		_on_reactivated(maxf(0.0, _clock() - _sleep_clock - delta))
	if not _is_in_active_range(_main_step()) and not _requires_processing():
		deactivate()
		return
	_process_obstacle(delta)
	_update_silhouettes()
	_last_clock = _clock()

# --- Subclass hooks -------------------------------------------------------

func _build() -> void:
	pass

func _process_obstacle(_delta: float) -> void:
	pass

func _on_step_reached(_step_count: int) -> void:
	pass

func _reset_obstacle() -> void:
	pass

## True while this obstacle must keep processing even far from the player.
func _requires_processing() -> bool:
	return false

## Called when processing resumes. `away_seconds` is how long it was asleep, so
## time-based obstacles can keep their phase aligned with the run.
func _on_reactivated(_away_seconds: float) -> void:
	pass

# --- Step events / reset --------------------------------------------------

func on_step_reached(step_count: int) -> void:
	_on_step_reached(step_count)

func reset_obstacle() -> void:
	show_right_warning(false)
	show_left_warning(false)
	show_top_warning(false)
	if _beep_player:
		_beep_player.stop()
	_detail_visible = false
	for silhouette in _silhouettes:
		silhouette.visible = false
	_reset_obstacle()

## Overridden by obstacles that own a stair (gaps, collapsing runs).
func release_gap_step() -> void:
	pass

# --- Distance gating ------------------------------------------------------

## Called by the spawner/section whenever the player's step changes.
func update_activity(player_step: int) -> void:
	if _is_in_active_range(player_step) or _requires_processing():
		activate()
	else:
		deactivate()

func activate() -> void:
	if _active:
		return
	_active = true
	_pending_wake = true
	set_process(true)

func deactivate() -> void:
	if not _active:
		return
	_active = false
	_sleep_clock = _last_clock
	set_process(false)
	# Nothing this far away can be heard any more.
	if _beep_player:
		_beep_player.stop()
	show_right_warning(false)
	show_left_warning(false)
	show_top_warning(false)
	_detail_visible = false
	for silhouette in _silhouettes:
		silhouette.visible = false

func _is_in_active_range(player_step: int) -> bool:
	var ahead := step_number - player_step
	return ahead <= PROCESS_RANGE_AHEAD and ahead >= -PROCESS_RANGE_BEHIND

## Run clock owned by main.gd. It keeps ticking while an obstacle sleeps so
## reactivation can restore its local timers exactly.
func _clock() -> float:
	if _main == null:
		return 0.0
	return _main.get_elapsed_time()

# --- Fork-path confinement ------------------------------------------------

func is_path_obstacle() -> bool:
	return path_side >= 0

## World X for this obstacle's visuals: centred on the path inside a fork.
func path_center() -> float:
	return path_center_x if path_side >= 0 else 0.0

## Width for this obstacle's visuals: the path width inside a fork.
func path_extent(full_width: float) -> float:
	return path_width if path_side >= 0 else full_width

## True when the player is on this obstacle's side of the fork wall. Normal
## full-width obstacles always match.
func player_on_path() -> bool:
	if path_side < 0:
		return true
	return _fork != null and _fork.get_active_side() == path_side

func is_path_generation_current() -> bool:
	return _fork != null and _fork.get_generation() == _path_generation

func path_surface() -> MeshInstance3D:
	if _fork == null or path_side < 0 or not is_path_generation_current():
		return null
	return _fork.get_path_surface(step_number, path_side)

func set_path_surface_visible(value: bool) -> void:
	if _fork == null or path_side < 0 or not is_path_generation_current():
		return
	_fork.set_path_surface_visible(step_number, path_side, value)

# --- Shared stair / spotlight helpers ------------------------------------

func _step_node(step: int) -> MeshInstance3D:
	if _stairs == null or step < 1 or step > _stairs.get_step_count():
		return null
	return _stairs.get_step_node(step)

func _step_top(node: MeshInstance3D) -> float:
	if node == null or node.mesh == null:
		push_warning("[Obstacle] missing stair mesh at step %d" % step_number)
		return node.position.y if node else 0.0
	var box := node.mesh as BoxMesh
	return node.position.y + box.size.y * 0.5

func _step_z(step: int) -> float:
	var node := _step_node(step)
	return node.position.z if node else 0.0

func _main_step() -> int:
	return _main.get_step_count() if _main else 0

func _is_caught() -> bool:
	return _main.is_caught() if _main else false

func _is_in_spotlight(world_position: Vector3) -> bool:
	# The tutorial obstacle is always shown (it carries its own light).
	if tutorial_mode:
		return true
	return Lighting.is_in_spotlight(_spotlight, world_position)

## Tutorial: a small warm light that travels with the moving part, so the
## obstacle can be seen coming even outside the spotlight.
func attach_tutorial_light(target: Node3D) -> void:
	if target == null:
		return
	var light := OmniLight3D.new()
	light.name = "TutorialLight"
	light.light_color = Color(1.0, 0.78, 0.55)
	light.light_energy = tutorial_light_energy
	light.omni_range = tutorial_light_range
	light.shadow_enabled = false
	target.add_child(light)

# --- Big-stride hazard helpers -------------------------------------------

func is_striding_over(step: int) -> bool:
	return _main.is_striding_over(step) if _main else false

## Steps this obstacle occupies/reserves for spawner overlap checks.
func get_reserved_range() -> Vector2i:
	return Vector2i(step_number, step_number)

func apply_hit(steps_back: int, stamina_loss: float) -> void:
	if _main:
		_main.apply_hit(steps_back, stamina_loss, false, hit_name(),
			hit_source())

## Used by a missing stair: the fall must not be cancelled by Iron Shell.
func apply_hit_ignore_iron(steps_back: int, stamina_loss: float) -> void:
	if _main:
		_main.apply_gap_fall(steps_back, stamina_loss)

## Interrupt a big stride at an intermediate step, then apply the hit there.
func apply_hit_at_step(step: int, steps_back: int, stamina_loss: float) -> void:
	if _main:
		_main.apply_hit_at_step(step, steps_back, stamina_loss, false,
			hit_name(), hit_source())

## Short name shown when this obstacle hits the player ("BOULDER"). Each
## obstacle overrides it.
func hit_name() -> String:
	return ""

## World position the hit came from, for the screen-edge arc. Vector3.INF
## means "from below / no direction" (no arc). Obstacles override it.
func hit_source() -> Vector3:
	return Vector3.INF

## Game seconds until this obstacle reaches the player, or INF when it is not
## on its way. Used by the tutorial to start the slow-motion just before the
## impact. Obstacles that can be the tutorial obstacle override it.
func time_to_impact() -> float:
	return INF

## World position of the moving part the player should look at (the tutorial
## turns the camera toward it). Vector3.INF when there is nothing to show.
func danger_point() -> Vector3:
	return Vector3.INF

## The player's head position (for sources described relative to the view).
func player_head() -> Vector3:
	var player: Node3D = _main.get_node_or_null("Player") as Node3D \
		if _main else null
	return player.global_position + Vector3(0.0, 1.6, 0.0) if player \
		else Vector3.ZERO

# --- Silhouettes ----------------------------------------------------------

func add_silhouette(mesh: Mesh, color: Color) -> MeshInstance3D:
	var material := StandardMaterial3D.new()
	# Deliberate exception to normal-lit obstacle materials: a silhouette must
	# be faintly visible before the spotlight reaches it.
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.albedo_color = Color(color.r, color.g, color.b, silhouette_strength)
	material.no_depth_test = false
	_silhouette_materials.append(material)

	var silhouette := MeshInstance3D.new()
	silhouette.mesh = mesh
	silhouette.material_override = material
	silhouette.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	silhouette.visible = false
	add_child(silhouette)
	_silhouettes.append(silhouette)
	return silhouette

func _update_silhouettes() -> void:
	var player_step := _main_step()
	var steps_ahead := step_number - player_step
	var in_silhouette_range := steps_ahead >= 1 and steps_ahead <= silhouette_distance_steps
	# A path obstacle must not leak a silhouette through the fork wall.
	var on_path := path_side < 0 or player_on_path()
	for material in _silhouette_materials:
		material.albedo_color.a = silhouette_strength
	for silhouette in _silhouettes:
		silhouette.visible = on_path and in_silhouette_range and not _detail_visible

# --- Warnings / beep ------------------------------------------------------

func show_right_warning(value: bool, urgency: float = 0.0) -> void:
	if _right_arrow:
		_right_arrow.set_side_warning("right", value, urgency,
			get_instance_id())

func show_left_warning(value: bool, urgency: float = 0.0) -> void:
	if _right_arrow:
		_right_arrow.set_side_warning("left", value, urgency,
			get_instance_id())

func show_top_warning(value: bool, urgency: float = 0.0) -> void:
	if _top_arrow:
		_top_arrow.set_top_warning(value, urgency, get_instance_id())

func warning_bonus() -> float:
	return _upgrades.get_warning_bonus() if _upgrades else 0.0

## Final warning lead after items/cursed trinkets, clamped so it can never vanish.
func final_warning_time(base_seconds: float) -> float:
	return maxf(minimum_warning_time, base_seconds + warning_bonus())

func _build_beep() -> void:
	_beep_player = AudioStreamPlayer.new()
	_beep_player.name = "WarningBeep"
	_beep_player.volume_db = -8.0
	add_child(_beep_player)
	_beep_player.stream = _make_beep_stream()

func _make_beep_stream() -> AudioStreamWAV:
	var key := "%.2f|%.3f" % [beep_hz, beep_duration]
	var samples: Dictionary = _beep_samples.get(key, {})
	if samples.is_empty():
		samples = _generate_beep_samples()
		_beep_samples[key] = samples

	var stream := AudioStreamWAV.new()
	stream.format = samples["format"]
	stream.mix_rate = samples["mix_rate"]
	stream.stereo = false
	# PackedByteArray is copy-on-write, so every stream shares one buffer.
	stream.data = samples["data"]
	return stream

func _generate_beep_samples() -> Dictionary:
	var mix_rate := 22050
	var sample_count := int(mix_rate * beep_duration)
	var data := PackedByteArray()
	for i in sample_count:
		var t := float(i) / float(mix_rate)
		var attack := clampf(float(i) / (mix_rate * 0.01), 0.0, 1.0)
		var release := clampf(float(sample_count - i) / (mix_rate * 0.03), 0.0, 1.0)
		var sample := sin(TAU * beep_hz * t) * 0.35 * minf(attack, release)
		var value := int(clampf(sample, -1.0, 1.0) * 32767.0)
		data.append(value & 0xFF)
		data.append((value >> 8) & 0xFF)
	return {
		"data": data,
		"mix_rate": mix_rate,
		"format": AudioStreamWAV.FORMAT_16_BITS,
	}

func beep() -> void:
	if _beep_player:
		_beep_player.play()
