class_name Lighting
extends Node3D
## Moody, focused lighting for the stair climb.
##
## A warm spotlight hovers above the player, follows them up the staircase and
## is tilted forward to pool light on the player's own stair and the next ~5
## steps (so the feet are lit), with a
## soft edge into blackness. The exported values below are applied to the child
## SpotLight3D and to the WorldEnvironment fog every frame, so they can also be
## tweaked live in the remote inspector.

@export_group("Target")
@export var target_path: NodePath
@export var spotlight_path: NodePath
@export var world_environment_path: NodePath
@export var follow_offset := Vector3(0.0, 3.2, -0.6)

@export_group("Spotlight")
@export_range(1.0, 30.0, 0.1) var spot_range_m := 12.0
@export_range(1.0, 90.0, 0.5) var spot_angle_deg := 36.0
## Degrees forward from straight down. Larger values push the pool farther up
## the staircase and leave the immediate feet darker.
@export_range(0.0, 85.0, 0.5) var spot_tilt_deg := 24.0
@export_range(0.0, 50.0, 0.1) var spot_energy := 6.0
@export_range(0.05, 4.0, 0.05) var spot_edge_softness := 1.6
@export_range(0.05, 4.0, 0.05) var spot_range_softness := 1.4

@export_group("Fog")
@export_range(0.0, 0.2, 0.0005) var fog_density := 0.02

@export_group("Flicker")
@export_range(0.0, 0.5, 0.005) var flicker_amount := 0.06
@export_range(0.05, 5.0, 0.05) var flicker_speed := 0.8

var _target: Node3D
var _spotlight: SpotLight3D
var _environment: Environment
var _base_energy := 0.0
var _time := 0.0
var _ember_angle_bonus := 0.0
var _ember_range_bonus := 0.0

func _ready() -> void:
	_target = get_node_or_null(target_path) as Node3D
	_spotlight = get_node_or_null(spotlight_path) as SpotLight3D
	var world_environment := get_node_or_null(world_environment_path) as WorldEnvironment
	if world_environment:
		_environment = world_environment.environment
	_apply_settings()
	_update_follow()

func _process(delta: float) -> void:
	_time += delta
	_apply_settings()
	_update_follow()
	_apply_flicker()

## Shared spotlight test used by obstacles, fork rewards and remains. A point is
## lit when it is within the cone range and inside the spotlight half-angle.
static func is_in_spotlight(spotlight: SpotLight3D,
		world_position: Vector3) -> bool:
	if spotlight == null:
		return false
	var local := spotlight.to_local(world_position)
	var distance := local.length()
	if distance > spotlight.spot_range:
		return false
	if distance < 0.01:
		return true
	var angle := rad_to_deg(local.normalized().angle_to(Vector3(0.0, 0.0, -1.0)))
	return angle <= spotlight.spot_angle

func _apply_settings() -> void:
	if _spotlight == null:
		return
	_spotlight.spot_range = spot_range_m + _ember_range_bonus
	_spotlight.spot_angle = clampf(spot_angle_deg + _ember_angle_bonus, 1.0, 90.0)
	_spotlight.rotation_degrees = Vector3(-90.0 + spot_tilt_deg, 0.0, 0.0)
	_spotlight.spot_angle_attenuation = spot_edge_softness
	_spotlight.spot_attenuation = spot_range_softness
	_base_energy = spot_energy

	if _environment:
		_environment.volumetric_fog_density = fog_density

## Item hook: Ember widens/lengthens the spotlight circle.
func set_ember_bonus(angle_bonus: float, range_bonus: float) -> void:
	_ember_angle_bonus = angle_bonus
	_ember_range_bonus = range_bonus
	_apply_settings()

func _update_follow() -> void:
	# The light stays a fixed offset above/ahead of the player as they climb.
	if _target and _spotlight:
		_spotlight.global_position = _target.global_position + follow_offset

func _apply_flicker() -> void:
	if _spotlight == null:
		return
	# Slow breathing plus a much smaller faster wobble for a candle-like feel.
	var breathing := sin(_time * flicker_speed) * flicker_amount
	var flicker := sin(_time * flicker_speed * 3.1 + 1.7) * flicker_amount * 0.3
	_spotlight.light_energy = _base_energy * (1.0 + breathing + flicker)
