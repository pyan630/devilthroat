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

@export_group("References")
@export var main_path: NodePath
@export var stairs_path: NodePath
@export var upgrades_path: NodePath
@export var right_arrow_path: NodePath
@export var top_arrow_path: NodePath

@export_group("Silhouette")
@export_range(0.0, 1.0, 0.01) var silhouette_strength := 0.16
@export_range(0, 12, 1) var silhouette_distance_steps := 6

@export_group("Warning beep")
@export var beep_hz := 880.0
@export var beep_duration := 0.12

var _main: Node
var _stairs: Node3D
var _upgrades: Node
var _right_arrow: Node
var _top_arrow: Node
var _configured := false
var _spotlight: SpotLight3D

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

func configure(p_step: int, p_main: Node, p_stairs: Node3D, p_upgrades: Node,
		p_right: Node, p_top: Node, p_strength: float, p_distance: int) -> void:
	step_number = p_step
	_main = p_main
	_stairs = p_stairs
	_upgrades = p_upgrades
	_right_arrow = p_right
	_top_arrow = p_top
	silhouette_strength = p_strength
	silhouette_distance_steps = p_distance
	_configured = true

func _ready() -> void:
	if not _configured:
		_main = get_node_or_null(main_path)
		_stairs = get_node_or_null(stairs_path) as Node3D
		_upgrades = get_node_or_null(upgrades_path)
		_right_arrow = get_node_or_null(right_arrow_path)
		_top_arrow = get_node_or_null(top_arrow_path)
	if _main:
		_spotlight = _main.get_node_or_null("Lighting/Spotlight") as SpotLight3D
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
	show_top_warning(false)
	if _beep_player:
		_beep_player.stop()
	_detail_visible = false
	for silhouette in _silhouettes:
		silhouette.visible = false
	_reset_obstacle()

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
	var value: Variant = _main.get("_elapsed_time")
	return 0.0 if value == null else float(value)

# --- Shared stair / spotlight helpers ------------------------------------

func _step_node(step: int) -> MeshInstance3D:
	if _stairs == null or step < 1 or step > _stairs.get_child_count():
		return null
	return _stairs.get_child(step - 1) as MeshInstance3D

func _step_top(node: MeshInstance3D) -> float:
	var box := node.mesh as BoxMesh
	return node.global_position.y + box.size.y * 0.5

func _step_z(step: int) -> float:
	var node := _step_node(step)
	return node.global_position.z if node else 0.0

func _main_step() -> int:
	return int(_main.get("_step_count")) if _main else 0

func _is_caught() -> bool:
	return bool(_main.get("_caught")) if _main else false

func _is_in_spotlight(world_position: Vector3) -> bool:
	if _spotlight == null:
		return false
	var local := _spotlight.to_local(world_position)
	var distance := local.length()
	if distance > _spotlight.spot_range:
		return false
	if distance < 0.01:
		return true
	var angle := rad_to_deg(local.normalized().angle_to(Vector3(0.0, 0.0, -1.0)))
	return angle <= _spotlight.spot_angle

# --- Big-stride hazard helpers -------------------------------------------

func is_striding_over(step: int) -> bool:
	return bool(_main.call("is_striding_over", step)) if _main else false

## Steps this obstacle occupies/reserves for spawner overlap checks.
func get_reserved_range() -> Vector2i:
	return Vector2i(step_number, step_number)

func apply_hit(steps_back: int, stamina_loss: float) -> void:
	if _main:
		_main.call("apply_hit", steps_back, stamina_loss)

## Used by a missing stair: the fall must not be cancelled by Iron Shell.
func apply_hit_ignore_iron(steps_back: int, stamina_loss: float) -> void:
	if _main:
		_main.call("apply_hit", steps_back, stamina_loss, true)

## Interrupt a big stride at an intermediate step, then apply the hit there.
func apply_hit_at_step(step: int, steps_back: int, stamina_loss: float) -> void:
	if _main:
		_main.call("apply_hit_at_step", step, steps_back, stamina_loss)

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
	for material in _silhouette_materials:
		material.albedo_color.a = silhouette_strength
	for silhouette in _silhouettes:
		silhouette.visible = in_silhouette_range and not _detail_visible

# --- Warnings / beep ------------------------------------------------------

func show_right_warning(value: bool, urgency: float = 0.0) -> void:
	if _right_arrow and _right_arrow.has_method("set_side_warning"):
		_right_arrow.call("set_side_warning", "right", value, urgency,
			get_instance_id())

func show_left_warning(value: bool, urgency: float = 0.0) -> void:
	if _right_arrow and _right_arrow.has_method("set_side_warning"):
		_right_arrow.call("set_side_warning", "left", value, urgency,
			get_instance_id())

func show_top_warning(value: bool, urgency: float = 0.0) -> void:
	if _top_arrow and _top_arrow.has_method("set_top_warning"):
		_top_arrow.call("set_top_warning", value, urgency, get_instance_id())

func warning_bonus() -> float:
	return float(_upgrades.call("get_warning_bonus")) if _upgrades else 0.0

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
