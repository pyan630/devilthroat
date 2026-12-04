extends "res://obstacles/obstacle.gd"
## Wind gust. A visible zone warns, then blows for a short active window. A
## brace latched at any point during the warning/active window cancels the push
## entirely. After the wind, the notice and zone fade out.

enum WindState { IDLE, WARNING, ACTIVE, PASSED }

@export_group("Wind gust")
@export var gust_period := 4.0
@export var warning_lead := 2.5
@export var gust_duration := 1.2
@export var passed_notice_time := 0.8
## Box and "Wind passed" notice share this dissolve time.
@export var pass_fade_time := 0.6
@export var gust_knockback := 3
@export var gust_stamina_loss := 10.0
## The wind zone is this many steps wide around the gust marker, so it follows
## whichever step the player is currently standing on inside the zone.
@export var gust_zone_radius_steps := 4

@export_group("Wind visuals")
@export_range(0.0, 1.0, 0.005) var zone_min_opacity := 0.015
@export_range(0.0, 1.0, 0.005) var zone_max_opacity := 0.22
@export_range(0.1, 6.0, 0.05) var zone_fade_in_time := 2.5
@export_range(0.0, 0.2, 0.005) var zone_active_pulse_strength := 0.02
@export_range(0.1, 6.0, 0.05) var zone_active_pulse_speed := 1.2

var _state := WindState.IDLE
var _time := 0.0
var _next_gust := 0.0
var _active_left := 0.0
var _pass_left := 0.0
var _notice_fade_left := 0.0
var _box_fade_left := 0.0
var _braced_during := false
var _warning_beeped := false
var _show_passed_notice := false

var _zone_box: MeshInstance3D
var _zone_material: StandardMaterial3D
var _zone_wire_material: StandardMaterial3D
var _zone_label: Label3D
var _notice: Label
var _timer_bar: ProgressBar
var _zone_wire_alpha := 0.65

func _build() -> void:
	_next_gust = gust_period
	_notice = _main.get_node_or_null("UI/WindNotice") as Label
	_timer_bar = _main.get_node_or_null("UI/WindTimer") as ProgressBar
	if _timer_bar:
		_timer_bar.visible = false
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
	_zone_material = StandardMaterial3D.new()
	_zone_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_zone_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_zone_material.albedo_color = Color(0.55, 0.58, 0.62, zone_min_opacity)
	_zone_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	_zone_material.no_depth_test = false

	_zone_box = MeshInstance3D.new()
	_zone_box.name = "WindZone"
	_zone_box.mesh = zone_mesh
	_zone_box.material_override = _zone_material
	_zone_box.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_zone_box.visible = false
	add_child(_zone_box)
	_zone_box.position = center

	_zone_label = Label3D.new()
	_zone_label.name = "WindLabel"
	_zone_label.text = "WIND"
	_zone_label.font_size = 64
	_zone_label.pixel_size = 0.004
	_zone_label.modulate = Color(0.82, 0.88, 0.95, 0.9)
	_zone_label.outline_size = 12
	_zone_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_zone_label.no_depth_test = true
	_zone_box.add_child(_zone_label)

	# Outline the zone so it reads as an effect boundary instead of a solid
	# wall hiding the stairs.
	_zone_wire_material = StandardMaterial3D.new()
	_zone_wire_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_zone_wire_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_zone_wire_material.albedo_color = Color(0.7, 0.8, 0.9, _zone_wire_alpha)
	_zone_wire_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	_zone_wire_material.no_depth_test = false

	var edge_mesh := ImmediateMesh.new()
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
	edge_mesh.surface_begin(Mesh.PRIMITIVE_LINES, _zone_wire_material)
	for edge in edges:
		edge_mesh.surface_add_vertex(corners[edge[0]])
		edge_mesh.surface_add_vertex(corners[edge[1]])
	edge_mesh.surface_end()
	var wire := MeshInstance3D.new()
	wire.name = "WindZoneEdges"
	wire.mesh = edge_mesh
	wire.material_override = _zone_wire_material
	wire.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_zone_box.add_child(wire)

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
	var until_gust := _next_gust - _time

	if (_state == WindState.IDLE or _state == WindState.PASSED) \
			and until_gust <= warning_lead and until_gust > 0.0:
		_enter_warning()
	if _time >= _next_gust and (_state == WindState.WARNING or _state == WindState.IDLE):
		_enter_active(in_zone, bracing)

	if _state == WindState.WARNING:
		if in_zone and bracing:
			_braced_during = true
		if in_zone and not bracing and not _warning_beeped:
			_warning_beeped = true
			beep()
	elif _state == WindState.ACTIVE:
		if in_zone and bracing:
			_braced_during = true
		_active_left = maxf(0.0, _active_left - delta)
		if _active_left <= 0.0:
			_end_active(in_zone)
	elif _state == WindState.PASSED:
		if _pass_left > 0.0:
			_pass_left = maxf(0.0, _pass_left - delta)
		_box_fade_left = maxf(0.0, _box_fade_left - delta)
		if _pass_left <= 0.0 and _box_fade_left <= 0.0:
			_state = WindState.IDLE
			_show_passed_notice = false
			_set_debug_state("idle")
			if _notice:
				_notice.visible = false
			if _timer_bar:
				_timer_bar.visible = false

	_update_notice(in_zone, bracing)
	_update_zone(in_zone)

func _enter_warning() -> void:
	_state = WindState.WARNING
	_braced_during = false
	_warning_beeped = false
	_active_left = 0.0
	_pass_left = 0.0
	_notice_fade_left = 0.0
	_box_fade_left = 0.0
	_show_passed_notice = false
	if _timer_bar:
		_timer_bar.visible = false
	_set_debug_state("warning")

func _enter_active(in_zone: bool, bracing: bool) -> void:
	_state = WindState.ACTIVE
	_active_left = gust_duration
	_warning_beeped = false
	_braced_during = _braced_during or (in_zone and bracing)
	_next_gust += gust_period
	if _timer_bar:
		_timer_bar.visible = true
		_timer_bar.value = 100.0
	_set_debug_state("active")

func _end_active(in_zone: bool) -> void:
	var braced := _braced_during or bool(_main.call("is_bracing"))
	if in_zone and not braced and not _is_caught():
		_gust()
	_state = WindState.PASSED
	_show_passed_notice = in_zone
	_pass_left = pass_fade_time
	_notice_fade_left = 0.0
	_box_fade_left = pass_fade_time
	if _timer_bar:
		_timer_bar.visible = false
	_set_debug_state("idle")
	if _notice:
		_notice.visible = _show_passed_notice
		_notice.text = "Wind passed"
		_notice.modulate = Color(0.6, 1.0, 0.6, 1.0)

func _gust() -> void:
	var distance := absi(_main_step() - step_number)
	if distance > gust_zone_radius_steps:
		return
	if bool(_main.call("is_bracing")):
		return
	var push := gust_knockback
	if _upgrades:
		push = int(_upgrades.call("get_wind_knockback", gust_knockback))
	apply_hit(push, gust_stamina_loss)

func _update_notice(in_zone: bool, bracing: bool) -> void:
	if _notice == null:
		return
	if _state == WindState.WARNING or _state == WindState.ACTIVE:
		var show := in_zone and not _is_caught()
		_notice.visible = show
		if show:
			_notice.text = "BRACE! Hold both buttons"
			_notice.modulate = Color(0.5, 1.0, 0.5, 1.0) if bracing \
				else Color(1.0, 0.55, 0.3, 1.0)
		if _timer_bar:
			_timer_bar.visible = show and _state == WindState.ACTIVE
			if _state == WindState.ACTIVE:
				_timer_bar.value = 100.0 * clampf(
					_active_left / maxf(0.01, gust_duration), 0.0, 1.0)
	elif _state == WindState.PASSED:
		var alpha := clampf(_pass_left / maxf(0.01, pass_fade_time), 0.0, 1.0)
		_notice.visible = _show_passed_notice and alpha > 0.0
		_notice.text = "Wind passed"
		_notice.modulate = Color(0.6, 1.0, 0.6, alpha)
		if _timer_bar:
			_timer_bar.visible = false

func _update_zone(in_zone: bool) -> void:
	if _zone_box == null:
		return
	var detail := in_zone or _is_in_spotlight(_zone_box.global_position)
	_detail_visible = detail
	var opacity := zone_min_opacity
	var wire_scale := 0.0
	var label_alpha := 0.9
	if _state == WindState.PASSED:
		var fade := clampf(_box_fade_left / maxf(0.01, pass_fade_time), 0.0, 1.0)
		opacity = zone_max_opacity * fade
		wire_scale = fade
		label_alpha = 0.9 * fade
	elif _state == WindState.ACTIVE:
		var pulse := sin(_time * TAU * zone_active_pulse_speed) \
			* zone_active_pulse_strength
		opacity = clampf(zone_max_opacity + pulse, 0.0, 1.0)
		wire_scale = 1.0
	else:
		# IDLE/WARNING: almost invisible at warning start, full at the gust.
		var progress := 0.0
		if _state == WindState.WARNING:
			var until_gust := maxf(0.0, _next_gust - _time)
			progress = 1.0 - clampf(until_gust / maxf(0.01, zone_fade_in_time),
				0.0, 1.0)
		opacity = lerpf(zone_min_opacity, zone_max_opacity, progress)
		wire_scale = progress
	_zone_material.albedo_color.a = opacity
	_zone_wire_material.albedo_color.a = _zone_wire_alpha * wire_scale
	_zone_label.modulate.a = label_alpha
	_zone_box.visible = detail and opacity > 0.001

func _set_debug_state(state: String) -> void:
	if _main:
		_main.call("set_wind_debug_state", state)

func _reset_obstacle() -> void:
	_time = 0.0
	_next_gust = gust_period
	_state = WindState.IDLE
	_active_left = 0.0
	_pass_left = 0.0
	_notice_fade_left = 0.0
	_box_fade_left = 0.0
	_braced_during = false
	_warning_beeped = false
	_show_passed_notice = false
	if _notice:
		_notice.visible = false
	if _timer_bar:
		_timer_bar.visible = false
	if _zone_box:
		_zone_box.visible = false
	_set_debug_state("idle")
