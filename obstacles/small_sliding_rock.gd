class_name SmallSlidingRock
extends "res://obstacles/falling_rock.gd"
## Lane-specific rock that slides down the stair slope toward the player.
## It reuses the rock mesh/material helpers, but has no falling, pebble or
## shadow visuals.

enum SlideState { IDLE, SLIDING, SPENT }

@export_range(-1, 2, 1) var target_lane := -1
@export var slide_speed_steps_per_sec := 2.0
@export var start_distance_steps := 5
@export var despawn_distance_steps := 8
## Extra clearance above the stair tops so the cube reads as sliding over them.
@export var slide_height_offset := 0.22
@export var scrape_volume_db := -12.0

const SAMPLE_RATE := 22050

var _state := SlideState.IDLE
var _rock: MeshInstance3D
var _scrape: AudioStreamPlayer
var _start_step := 0.0
var _end_step := 0.0
var _start_origin := Vector3.ZERO
var _elapsed := 0.0
var _warning_time := 2.5
var _warning_done := false
var _has_hit := false
var _last_step_coord := 0.0
var _impact_time := INF

func _build() -> void:
	if _step_node(step_number) == null:
		return
	if target_lane < 0:
		if path_side >= 0:
			# Only the lane that exists inside this fork path.
			target_lane = 0 if path_side == 0 else 2
		else:
			var lane_rng := RandomNumberGenerator.new()
			lane_rng.seed = step_number * 104729 + 17
			target_lane = lane_rng.randi_range(0, 2)
	_rock = MeshInstance3D.new()
	_rock.name = "SlidingRock"
	_rock.mesh = _irregular_rock_mesh(rock_size)
	_rock.material_override = _stone_material(Color(0.16, 0.14, 0.12))
	_rock.rotation = Vector3(deg_to_rad(11.0), deg_to_rad(23.0),
		deg_to_rad(-7.0))
	_rock.visible = false
	add_child(_rock)
	if tutorial_mode:
		attach_tutorial_light(_rock)
	_scrape = AudioStreamPlayer.new()
	_scrape.name = "ScrapeSound"
	_scrape.volume_db = scrape_volume_db
	add_child(_scrape)

func _process_obstacle(delta: float) -> void:
	if _rock == null:
		return
	var player_step := _main_step()
	if _state == SlideState.IDLE:
		if not _is_caught() and player_on_path() \
				and player_step >= step_number - rock_trigger_range \
				and player_step <= step_number:
			_start_slide(player_step)
		return
	if _state != SlideState.SLIDING:
		return

	_elapsed += delta
	var current_step := _start_step - slide_speed_steps_per_sec * _elapsed
	var traveled := _start_step - current_step
	_rock.position = _start_origin + Vector3(
		0.0, -Stairs.STEP_HEIGHT * traveled, Stairs.STEP_DEPTH * traveled)

	# Hit only while crossing the player's step in the rock's lane.
	if not _has_hit and _last_step_coord >= float(player_step) \
			and current_step < float(player_step):
		if _main.get_current_lane() == target_lane and player_on_path():
			_has_hit = true
			# Inside a one-lane fork path a brace is the only way past the rock;
			# normal full-width behaviour is unchanged.
			if is_path_obstacle() and _main.is_bracing():
				_last_step_coord = current_step
			else:
				apply_hit(rock_knockback, rock_stamina_loss)
				_despawn_on_hit()
				return
	_last_step_coord = current_step

	if not _warning_done:
		var urgency := clampf(_elapsed / maxf(0.01, _warning_time), 0.0, 1.0)
		show_top_warning(true, urgency)
		if _elapsed >= _warning_time:
			_warning_done = true
			show_top_warning(false)
	if current_step <= _end_step:
		_finish_slide()

func _start_slide(player_step: int) -> void:
	_state = SlideState.SLIDING
	_start_step = minf(float(Stairs.STEP_COUNT), float(player_step) + start_distance_steps)
	var start_node := _step_node(int(round(_start_step)))
	if start_node == null:
		_state = SlideState.IDLE
		return
	var lane_x := _main.lane_offset(target_lane)
	_start_origin = Vector3(lane_x,
		_step_top(start_node) + rock_size * 0.5 + slide_height_offset + 0.02,
		start_node.position.z)
	_end_step = float(player_step) - despawn_distance_steps
	_elapsed = 0.0
	_last_step_coord = _start_step
	_warning_done = false
	_has_hit = false
	_warning_time = maxf(minimum_warning_time,
		(_start_step - float(player_step))
		/ maxf(0.01, slide_speed_steps_per_sec))
	_impact_time = (_start_step - float(player_step)) \
		/ maxf(0.01, slide_speed_steps_per_sec)
	_rock.position = _start_origin
	_rock.visible = true
	show_top_warning(true, 0.0)
	_scrape.stream = _make_scrape_stream(_warning_time)
	_scrape.play()

func danger_point() -> Vector3:
	if _rock == null or _state != SlideState.SLIDING:
		return Vector3.INF
	return _rock.global_position

func time_to_impact() -> float:
	if _state != SlideState.SLIDING or _has_hit:
		return INF
	return maxf(0.0, _impact_time - _elapsed)

func _finish_slide() -> void:
	_state = SlideState.SPENT
	if _rock:
		_rock.visible = false
	show_top_warning(false)
	if _scrape:
		_scrape.stop()

func _despawn_on_hit() -> void:
	_state = SlideState.SPENT
	_spawn_dust_puff()
	if _rock:
		_rock.visible = false
	show_top_warning(false)
	if _scrape:
		_scrape.stop()

func _spawn_dust_puff() -> void:
	if _rock == null:
		return
	var puff := CPUParticles3D.new()
	puff.amount = 12
	puff.lifetime = 0.38
	puff.one_shot = true
	puff.emitting = true
	puff.direction = Vector3(0.0, 1.0, 0.0)
	puff.spread = 72.0
	puff.gravity = Vector3(0.0, -2.4, 0.0)
	puff.initial_velocity_min = 0.35
	puff.initial_velocity_max = 0.9
	puff.scale_amount_min = 0.6
	puff.scale_amount_max = 1.2
	puff.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	puff.emission_sphere_radius = 0.08
	var dust_material := StandardMaterial3D.new()
	dust_material.albedo_color = Color(0.34, 0.29, 0.23, 0.85)
	dust_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	dust_material.roughness = 1.0
	var dust_mesh := BoxMesh.new()
	dust_mesh.size = Vector3.ONE * 0.045
	dust_mesh.material = dust_material
	puff.mesh = dust_mesh
	add_child(puff)
	puff.position = _rock.position
	await get_tree().create_timer(0.55).timeout
	if is_instance_valid(puff):
		puff.queue_free()

func _reset_obstacle() -> void:
	_state = SlideState.IDLE
	if _rock:
		_rock.visible = false
	show_top_warning(false)
	if _scrape:
		_scrape.stop()
	_elapsed = 0.0
	_warning_done = false
	_has_hit = false

## A rock already on its way must finish its slide and vanish behind the player
## instead of freezing in mid-air when they run out of range.
func _requires_processing() -> bool:
	return _state == SlideState.SLIDING

func _make_scrape_stream(duration: float) -> AudioStreamWAV:
	var length := maxf(0.2, duration)
	var frames := int(SAMPLE_RATE * length)
	var data := PackedByteArray()
	data.resize(frames * 2)
	var rng := RandomNumberGenerator.new()
	rng.seed = step_number * 92821 + 7
	var low := 0.0
	for i in frames:
		var t := float(i) / SAMPLE_RATE
		var noise := rng.randf_range(-1.0, 1.0)
		low = low * 0.88 + noise * 0.12
		var envelope := sin(PI * clampf(t / length, 0.0, 1.0))
		var sample := (low * 0.7 + sin(TAU * 55.0 * t) * 0.12
			+ sin(TAU * 130.0 * t) * 0.04) * envelope
		data.encode_s16(i * 2, int(clampf(sample, -1.0, 1.0) * 32767.0))
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = SAMPLE_RATE
	stream.stereo = false
	stream.data = data
	return stream

func hit_name() -> String:
	return "SLIDING ROCK"

## A sliding rock comes down the stairs at the player from ahead (by the time
## it hits it is at the player's feet, so point back up the stairs).
func hit_source() -> Vector3:
	if _rock:
		return _rock.global_position + Vector3(0.0, 0.6, -0.8)
	return player_head() + Vector3(0.0, -1.0, -2.0)
