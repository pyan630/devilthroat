extends "res://obstacles/obstacle.gd"
## Wind gust. A zone around the marker pushes a player unless they are bracing
## (both step buttons held). The zone is a visible grey volume with a WIND label
## and a centered brace notice that turns green when bracing.

@export_group("Wind gust")
@export var gust_period := 4.0
@export var warning_lead := 2.5
@export var gust_knockback := 3
@export var gust_stamina_loss := 10.0
## The wind zone is this many steps wide around the gust marker, so it follows
## whichever step the player is currently standing on inside the zone.
@export var gust_zone_radius_steps := 4
@export_range(0.1, 3.0, 0.05) var gust_notice_time := 0.9

var _time := 0.0
var _next_gust := 0.0
var _warned := false
var _gust_notice_left := 0.0
var _zone_box: MeshInstance3D
var _notice: Label

func _build() -> void:
	_next_gust = gust_period
	_notice = _main.get_node_or_null("UI/WindNotice") as Label
	var low_step := clampi(step_number - gust_zone_radius_steps, 1, Stairs.STEP_COUNT)
	var high_step := clampi(step_number + gust_zone_radius_steps, 1, Stairs.STEP_COUNT)
	var low_node := _step_node(low_step)
	var high_node := _step_node(high_step)
	if low_node == null or high_node == null:
		return

	var low_top := _step_top(low_node)
	var high_top := _step_top(high_node)
	var size := Vector3(
		Stairs.STEP_WIDTH + 0.12,
		(high_top - low_top) + 1.8,
		(high_step - low_step + 1) * Stairs.STEP_DEPTH + 0.1)
	var center := Vector3(
		0.0,
		(low_top + high_top) * 0.5,
		(low_node.global_position.z + high_node.global_position.z) * 0.5)

	var zone_mesh := BoxMesh.new()
	zone_mesh.size = size
	var zone_material := StandardMaterial3D.new()
	zone_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	zone_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	zone_material.albedo_color = Color(0.55, 0.58, 0.62, 0.16)
	zone_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	zone_material.no_depth_test = false

	_zone_box = MeshInstance3D.new()
	_zone_box.name = "WindZone"
	_zone_box.mesh = zone_mesh
	_zone_box.material_override = zone_material
	_zone_box.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_zone_box.visible = false
	add_child(_zone_box)
	_zone_box.position = center

	var label := Label3D.new()
	label.name = "WindLabel"
	label.text = "WIND"
	label.font_size = 64
	label.pixel_size = 0.004
	label.modulate = Color(0.82, 0.88, 0.95, 0.9)
	label.outline_size = 12
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.no_depth_test = true
	_zone_box.add_child(label)

	var silhouette_mesh := BoxMesh.new()
	silhouette_mesh.size = size
	var silhouette := add_silhouette(silhouette_mesh, Color(0.55, 0.58, 0.62))
	silhouette.position = center

func _process_obstacle(delta: float) -> void:
	_time += delta
	var caught := _is_caught()
	var distance := absi(_main_step() - step_number)
	var in_zone := distance <= gust_zone_radius_steps and not caught
	var bracing := bool(_main.call("is_bracing"))
	var exposed := in_zone and not bracing
	var until_gust := _next_gust - _time
	var warning := in_zone and until_gust <= warning_lead and until_gust >= 0.0
	var gusting := _gust_notice_left > 0.0
	_gust_notice_left = maxf(0.0, _gust_notice_left - delta)

	# Existing beep behavior: only while exposed, never while braced.
	if not exposed:
		_warned = false
	elif not _warned and until_gust <= warning_lead:
		_warned = true
		beep()

	if _time >= _next_gust:
		_next_gust += gust_period
		_warned = false
		if in_zone:
			_gust()
			_gust_notice_left = gust_notice_time

	_set_brace_notice(in_zone and not caught and (warning or gusting), bracing)

	if _zone_box:
		var detail := in_zone or _is_in_spotlight(_zone_box.global_position)
		_detail_visible = detail
		_zone_box.visible = detail

func _set_brace_notice(show_notice: bool, bracing: bool) -> void:
	if _notice == null:
		return
	_notice.visible = show_notice
	if show_notice:
		_notice.modulate = Color(0.5, 1.0, 0.5, 1.0) if bracing \
			else Color(1.0, 0.55, 0.3, 1.0)

func _gust() -> void:
	var distance := absi(_main_step() - step_number)
	if distance > gust_zone_radius_steps:
		return
	if bool(_main.call("is_bracing")):
		return
	apply_hit(gust_knockback, gust_stamina_loss)

func _reset_obstacle() -> void:
	_time = 0.0
	_next_gust = gust_period
	_warned = false
	_gust_notice_left = 0.0
	if _notice:
		_notice.visible = false
	if _zone_box:
		_zone_box.visible = false
