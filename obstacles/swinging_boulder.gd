class_name SwingingBoulder
extends "res://obstacles/obstacle.gd"
## Swinging boulder. It swings across the boulder step itself, and it hits
## only on real contact: the boulder ball must touch the player's body (an
## upright capsule at the player's actual position, so lane and timing both
## count) while the player stands on the boulder step or a big stride crosses
## it. A boulder passing in another lane or a moment early/late misses.

@export_group("Swinging boulder")
@export var boulder_swing_period := 3.6
@export var boulder_swing_angle_deg := 60.0
@export var boulder_rope_length := 4.0
## Boulder ball radius (the model and the hit test use the same value).
@export var boulder_radius := 0.42
## Height of the boulder's centre above the boulder step at the bottom of its
## swing (chest height).
@export var boulder_low_height := 1.2
## The player's body for the contact test: an upright capsule from just above
## the tread to the head, this thick.
@export var body_radius := 0.22
@export var body_bottom := 0.15
@export var body_top := 1.7
## The swing plane sits this far ahead of the centre of the boulder step: it
## still crosses the body of a player standing on the boulder step, but clears
## the player waiting one step below (boulder + body = 1.28 m, wider than two
## 0.4 m steps, so one neighbour must overlap; the one above is behind you).
@export var plane_ahead := 0.25
@export var boulder_warning_lead := 1.5
@export var boulder_knockback := 5
@export var boulder_stamina_loss := 25.0

var _boulder_pivot: Node3D
var _boulder_silhouette: MeshInstance3D
var _boulder_time := 0.0
var _boulder_last_warned_center := -999
var _boulder_cooldown := 0.0
var _boulder_last_position := Vector3.ZERO
var _boulder_has_last_position := false
var _boulder_last_world := Vector3.ZERO
var _hit_from := Vector3.INF
var _to_center := INF

func _build() -> void:
	var step := _step_node(step_number)
	if step == null:
		return

	_boulder_pivot = Node3D.new()
	_boulder_pivot.name = "BoulderPivot"
	add_child(_boulder_pivot)
	# The swing passes over the boulder step (where the player stands), so
	# what you see is exactly what can hit you.
	_boulder_pivot.position = Vector3(
		path_center(),
		_step_top(step) + boulder_rope_length + boulder_low_height,
		step.position.z - plane_ahead)

	var rope_mesh := BoxMesh.new()
	rope_mesh.size = Vector3(0.05, boulder_rope_length, 0.05)
	var rope := MeshInstance3D.new()
	rope.mesh = rope_mesh
	rope.position = Vector3(0.0, -boulder_rope_length * 0.5, 0.0)
	rope.material_override = _stone_material(Color(0.16, 0.14, 0.12))
	_boulder_pivot.add_child(rope)

	var boulder_mesh := SphereMesh.new()
	boulder_mesh.radius = boulder_radius
	boulder_mesh.height = boulder_radius * 2.0
	var boulder := MeshInstance3D.new()
	boulder.mesh = boulder_mesh
	boulder.position = Vector3(0.0, -boulder_rope_length, 0.0)
	boulder.material_override = _stone_material(Color(0.14, 0.12, 0.10))
	_boulder_pivot.add_child(boulder)
	if tutorial_mode:
		attach_tutorial_light(boulder)

	var silhouette_mesh := SphereMesh.new()
	silhouette_mesh.radius = boulder_radius + 0.02
	silhouette_mesh.height = (boulder_radius + 0.02) * 2.0
	_boulder_silhouette = add_silhouette(silhouette_mesh, Color(0.24, 0.20, 0.16))

	if path_side >= 0:
		# Inside a path the boulder swings along the stair direction so it never
		# crosses the fork wall into the other path.
		_boulder_pivot.rotation.x = deg_to_rad(boulder_swing_angle_deg)
	else:
		_boulder_pivot.rotation.z = deg_to_rad(boulder_swing_angle_deg)

func _process_obstacle(delta: float) -> void:
	if _boulder_pivot == null:
		return

	_boulder_cooldown = maxf(0.0, _boulder_cooldown - delta)
	_boulder_time += delta

	var period := maxf(0.2, boulder_swing_period)
	var half := period * 0.5
	var phase := fmod(_boulder_time, period) / period * TAU
	var angle := deg_to_rad(boulder_swing_angle_deg) * cos(phase)
	if path_side >= 0:
		_boulder_pivot.rotation.x = angle
		_boulder_pivot.rotation.z = 0.0
	else:
		_boulder_pivot.rotation.z = angle

	var step_count := _main_step()
	var caught := _is_caught()
	var on_path := player_on_path()
	var on_step := step_count == step_number and not caught and on_path
	var striding := is_striding_over(step_number) and not caught and on_path

	var boulder_position := _boulder_pivot.position + \
		_boulder_pivot.transform.basis * Vector3(0.0, -boulder_rope_length, 0.0)
	var boulder_world := _boulder_pivot.to_global(
		Vector3(0.0, -boulder_rope_length, 0.0))
	var world_motion := boulder_world - _boulder_last_world \
		if _boulder_has_last_position else Vector3.ZERO
	_boulder_last_world = boulder_world
	var velocity := Vector3.ZERO
	if _boulder_has_last_position:
		velocity = boulder_position - _boulder_last_position
	var swing_offset := boulder_position - _boulder_pivot.position
	_boulder_last_position = boulder_position
	_boulder_has_last_position = true

	# Early warning still belongs to the player standing on the boulder step.
	var center_index := int(floor((_boulder_time - period * 0.25) / half)) + 1
	var next_center := period * 0.25 + center_index * half
	var to_center := next_center - _boulder_time
	_to_center = to_center if on_step else INF
	var lead := final_warning_time(boulder_warning_lead)
	if on_step and to_center <= lead:
		var urgency := clampf(1.0 - maxf(0.0, to_center) / maxf(0.01, lead),
			0.0, 1.0)
		_show_motion_warning(boulder_position, swing_offset, velocity, urgency)
		if _boulder_last_warned_center != center_index:
			_boulder_last_warned_center = center_index
			beep()
	else:
		_clear_motion_warnings()
		if not on_step:
			_boulder_last_warned_center = -999

	_detail_visible = _is_in_spotlight(boulder_world)
	_boulder_pivot.visible = _detail_visible
	if _boulder_silhouette:
		_boulder_silhouette.position = boulder_position

	if caught or not (on_step or striding):
		return
	if not touches_player(boulder_world):
		return
	if _boulder_cooldown > 0.0:
		return

	_boulder_cooldown = 1.0
	_clear_motion_warnings()
	# It came from the side it is moving away from.
	_hit_from = boulder_world
	if world_motion.length() > 0.0001:
		_hit_from = boulder_world - world_motion.normalized() * 1.5
	if on_step:
		apply_hit(boulder_knockback, boulder_stamina_loss)
	elif striding:
		apply_hit_at_step(step_number, boulder_knockback, boulder_stamina_loss)

func time_to_impact() -> float:
	return _to_center

func danger_point() -> Vector3:
	if _boulder_pivot == null:
		return Vector3.INF
	return _boulder_pivot.to_global(Vector3(0.0, -boulder_rope_length, 0.0))

## Start the swing at time t (seconds into the swing; 0 and period/2 are the
## two ends, period/4 the first pass over the step). Used by the tutorial so
## the boulder swings in from the dark.
func set_swing_time(t: float) -> void:
	_boulder_time = t
	_boulder_has_last_position = false

## True when the boulder ball touches the player's body capsule.
func touches_player(boulder_world: Vector3) -> bool:
	var player: Node3D = _main.get_node_or_null("Player") as Node3D \
		if _main else null
	if player == null:
		return false
	var feet := player.global_position
	var bottom := feet.y + body_bottom
	var top := feet.y + body_top
	var closest := Vector3(feet.x, clampf(boulder_world.y, bottom, top), feet.z)
	return closest.distance_to(boulder_world) < boulder_radius + body_radius

func _reset_obstacle() -> void:
	_boulder_time = 0.0
	_boulder_cooldown = 0.0
	_boulder_last_warned_center = -999
	_boulder_has_last_position = false
	_clear_motion_warnings()
	if _boulder_pivot:
		_boulder_pivot.rotation.x = 0.0
		_boulder_pivot.rotation.z = 0.0

## The swing is driven by an accumulating clock; catch it up while the boulder
## was out of range so the phase a player meets is the phase they always meet.
func _on_reactivated(away_seconds: float) -> void:
	_boulder_time += away_seconds
	_boulder_cooldown = maxf(0.0, _boulder_cooldown - away_seconds)
	_boulder_has_last_position = false

## Choose the warning from the boulder's actual motion relative to the player:
## a mostly lateral swing uses the side curve it comes from; a mostly
## front-to-back swing uses the top curve. Spawn location is irrelevant.
func _show_motion_warning(boulder_position: Vector3, swing_offset: Vector3,
		velocity: Vector3, urgency: float) -> void:
	var motion := swing_offset
	if motion.length() < 0.05:
		motion = velocity
	var lateral := absf(motion.x) >= absf(motion.z)
	if not lateral:
		show_left_warning(false)
		show_right_warning(false)
		show_top_warning(true, urgency)
		return

	show_top_warning(false)
	var player: Node3D = _main.get_node_or_null("Player") as Node3D \
		if _main else null
	var player_x := player.global_position.x if player else 0.0
	# The side warning names where the boulder comes from: movement to the right
	# means it came from the left, and vice versa. At an extreme (zero velocity)
	# fall back to which side of the player it currently occupies.
	var from_left := false
	if absf(velocity.x) > 0.001:
		from_left = velocity.x > 0.0
	else:
		from_left = boulder_position.x < player_x
	if from_left:
		show_left_warning(true, urgency)
		show_right_warning(false)
	else:
		show_right_warning(true, urgency)
		show_left_warning(false)

func _clear_motion_warnings() -> void:
	show_top_warning(false)
	show_left_warning(false)
	show_right_warning(false)

func _stone_material(color: Color) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.95
	return material

func hit_name() -> String:
	return "BOULDER"

func hit_source() -> Vector3:
	return _hit_from
