class_name WindGust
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
@export_range(0.0, 1.0, 0.005) var zone_max_opacity := 1.0
@export_range(0.1, 6.0, 0.05) var zone_fade_in_time := 2.5
@export var zone_color := Color(0.55, 0.58, 0.62)
@export var zone_edge_color := Color(0.7, 0.8, 0.9)
@export var zone_label_color := Color(0.82, 0.88, 0.95, 0.9)
@export var streak_color := Color(0.8, 0.85, 0.9, 0.55)
@export var streak_speed := 1.8
@export var timer_background_color := Color(0.05, 0.06, 0.07, 0.85)
@export var timer_fill_color := Color(0.55, 0.8, 1.0, 0.95)

@export_group("Wind text")
@export var incoming_text := "WIND INCOMING – BRACE"
@export var active_text := "HOLD!"
@export var passed_text := "GO!"
@export var incoming_color := Color(1.0, 0.85, 0.2)
@export var active_color := Color(1.0, 0.15, 0.1)
@export var braced_color := Color(0.45, 1.0, 0.55)
@export var passed_color := Color(0.35, 1.0, 0.45)
@export var go_fade_time := 0.35

var _state := WindState.IDLE
var _time := 0.0
var _next_gust := 0.0
var _active_left := 0.0
var _pass_left := 0.0
var _notice_fade_left := 0.0
var _box_fade_left := 0.0
var _braced_during := false
var _show_passed_notice := false
var _safety_announced := false

var _zone_box: MeshInstance3D
var _zone_material: StandardMaterial3D
var _zone_wire_material: StandardMaterial3D
var _streak_box: MeshInstance3D
var _streak_material: ShaderMaterial
var _zone_label: Label3D
var _notice: Label
var _timer_bar: ProgressBar
var _zone_wire_alpha := 0.65

const STREAK_SHADER := """
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never;
uniform vec4 streak_color : source_color = vec4(0.8, 0.85, 0.9, 0.55);
uniform float speed = 1.8;
void fragment() {
	float band = fract(UV.x * 3.0 + UV.y * 2.0 - TIME * speed);
	float streak = smoothstep(0.78, 0.94, band)
		* (1.0 - smoothstep(0.94, 0.995, band));
	ALBEDO = streak_color.rgb;
	ALPHA = streak_color.a * streak;
}
"""

func _build_beep() -> void:
	# Wind has no audio: phase cues and the base warning beep are disabled.
	pass

func _build() -> void:
	_next_gust = gust_period
	_notice = _context.wind_notice
	_timer_bar = _context.wind_timer
	if _timer_bar:
		_timer_bar.visible = false
		var timer_bg := StyleBoxFlat.new()
		timer_bg.bg_color = timer_background_color
		timer_bg.corner_radius_top_left = 4
		timer_bg.corner_radius_top_right = 4
		timer_bg.corner_radius_bottom_right = 4
		timer_bg.corner_radius_bottom_left = 4
		_timer_bar.add_theme_stylebox_override("background", timer_bg)
		var timer_fill := StyleBoxFlat.new()
		timer_fill.bg_color = timer_fill_color
		timer_fill.corner_radius_top_left = 4
		timer_fill.corner_radius_top_right = 4
		timer_fill.corner_radius_bottom_right = 4
		timer_fill.corner_radius_bottom_left = 4
		_timer_bar.add_theme_stylebox_override("fill", timer_fill)
	var low_step := clampi(step_number - gust_zone_radius_steps, 1, Stairs.STEP_COUNT)
	var high_step := clampi(step_number + gust_zone_radius_steps, 1, Stairs.STEP_COUNT)
	# Keep a path's wind zone inside the fork instead of spilling over the wall
	# or onto the full-width approach.
	if path_side >= 0 and _fork:
		var index := _fork.get_fork_index_at(step_number)
		if index >= 0:
			var fork: Dictionary = _fork.get_fork(index)
			low_step = maxi(low_step, int(fork["start"]))
			high_step = mini(high_step, int(fork["end"]))
	if high_step < low_step:
		return
	var low_node := _step_node(low_step)
	var high_node := _step_node(high_step)
	if low_node == null or high_node == null:
		return

	var low_top := _step_top(low_node)
	var high_top := _step_top(high_node)
	var size := Vector3(
		path_extent(Stairs.STEP_WIDTH + 0.12),
		(high_top - low_top) + 1.8,
		(high_step - low_step + 1) * Stairs.STEP_DEPTH + 0.1)
	var center := Vector3(
		path_center(),
		(low_top + high_top) * 0.5,
		(low_node.position.z + high_node.position.z) * 0.5)

	var zone_mesh := BoxMesh.new()
	zone_mesh.size = size
	_zone_material = StandardMaterial3D.new()
	_zone_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_zone_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_zone_material.albedo_color = Color(zone_color.r, zone_color.g, zone_color.b,
		zone_min_opacity)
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
	_zone_label.modulate = zone_label_color
	_zone_label.outline_size = 12
	_zone_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_zone_label.no_depth_test = true
	_zone_box.add_child(_zone_label)

	# Moving streaks only while the gust is active.
	var streak_shader := Shader.new()
	streak_shader.code = STREAK_SHADER
	_streak_material = ShaderMaterial.new()
	_streak_material.shader = streak_shader
	_streak_material.set_shader_parameter("streak_color", streak_color)
	_streak_material.set_shader_parameter("speed", streak_speed)
	_streak_box = MeshInstance3D.new()
	_streak_box.name = "WindStreaks"
	_streak_box.mesh = zone_mesh
	_streak_box.material_override = _streak_material
	_streak_box.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_streak_box.scale = Vector3.ONE * 1.003
	_streak_box.visible = false
	_zone_box.add_child(_streak_box)

	# Outline the zone so it reads as an effect boundary instead of a solid
	# wall hiding the stairs.
	_zone_wire_material = StandardMaterial3D.new()
	_zone_wire_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_zone_wire_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_zone_wire_material.albedo_color = Color(zone_edge_color.r, zone_edge_color.g,
		zone_edge_color.b, _zone_wire_alpha)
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
	var silhouette := add_silhouette(silhouette_mesh, zone_color)
	silhouette.position = center

## The wind box spans several steps around the marker. Reserve that whole
## footprint so a boulder/rock cannot spawn inside the visible gust.
func get_reserved_range() -> Vector2i:
	var radius := maxi(0, gust_zone_radius_steps)
	return Vector2i(step_number - radius, step_number + radius)

func _process_obstacle(delta: float) -> void:
	_time += delta
	var caught := _is_caught()
	var distance := absi(_main_step() - step_number)
	var in_zone := distance <= gust_zone_radius_steps and not caught \
		and player_on_path()
	var bracing := _main.is_bracing()
	var until_gust := _next_gust - _time
	var warning_window := maxf(minimum_warning_time, warning_lead)

	if (_state == WindState.IDLE or _state == WindState.PASSED) \
			and until_gust <= warning_window and until_gust > 0.0:
		_enter_warning(in_zone)
	if _time >= _next_gust and (_state == WindState.WARNING or _state == WindState.IDLE):
		_enter_active(in_zone, bracing)
	if in_zone and (_state == WindState.WARNING or _state == WindState.ACTIVE):
		_announce_safety()

	if _state == WindState.WARNING:
		if in_zone and bracing:
			_braced_during = true
	elif _state == WindState.ACTIVE:
		if in_zone and bracing:
			_braced_during = true
		_active_left = maxf(0.0, _active_left - delta)
		if _active_left <= 0.0:
			_end_active(in_zone)
	elif _state == WindState.PASSED:
		if _pass_left > 0.0:
			_pass_left = maxf(0.0, _pass_left - delta)
			if _pass_left <= 0.0:
				_notice_fade_left = go_fade_time
		elif _notice_fade_left > 0.0:
			_notice_fade_left = maxf(0.0, _notice_fade_left - delta)
		_box_fade_left = maxf(0.0, _box_fade_left - delta)
		if _pass_left <= 0.0 and _notice_fade_left <= 0.0 \
				and _box_fade_left <= 0.0:
			_state = WindState.IDLE
			_show_passed_notice = false
			_set_debug_state("idle")
			if _notice:
				_notice.visible = false
			if _timer_bar:
				_timer_bar.visible = false

	_update_notice(in_zone, bracing)
	_update_zone(in_zone)

func _enter_warning(in_zone: bool = true) -> void:
	_state = WindState.WARNING
	_braced_during = false
	_active_left = 0.0
	_pass_left = 0.0
	_notice_fade_left = 0.0
	_box_fade_left = 0.0
	_show_passed_notice = false
	_safety_announced = false
	if _timer_bar:
		_timer_bar.visible = false
	_set_debug_state("warning")
	if in_zone:
		_announce_safety()

func _enter_active(in_zone: bool, bracing: bool) -> void:
	_state = WindState.ACTIVE
	_active_left = gust_duration
	_braced_during = _braced_during or (in_zone and bracing)
	_next_gust += gust_period
	if _timer_bar:
		_timer_bar.visible = true
		_timer_bar.value = 100.0
	_set_debug_state("active")
	if in_zone:
		_announce_safety()

func _announce_safety() -> void:
	if _safety_announced:
		return
	_safety_announced = true
	if _context and _context.safety_warning.is_valid():
		_context.safety_warning.call()

func _clear_safety() -> void:
	if not _safety_announced:
		return
	_safety_announced = false
	if _context and _context.safety_clear.is_valid():
		_context.safety_clear.call()

func _end_active(in_zone: bool) -> void:
	var braced := _braced_during or _main.is_bracing()
	if in_zone and not braced and not _is_caught():
		_gust()
	_state = WindState.PASSED
	_show_passed_notice = in_zone
	_pass_left = passed_notice_time
	_notice_fade_left = 0.0
	_box_fade_left = pass_fade_time
	if _timer_bar:
		_timer_bar.visible = false
	_set_debug_state("idle")
	_clear_safety()
	if _notice:
		_notice.visible = _show_passed_notice
		_notice.text = passed_text
		_notice.modulate = passed_color

func _gust() -> void:
	var distance := absi(_main_step() - step_number)
	if distance > gust_zone_radius_steps or not player_on_path():
		return
	if _main.is_bracing():
		return
	var push := gust_knockback
	if _upgrades:
		push = _upgrades.get_wind_knockback(gust_knockback)
	apply_hit(push, gust_stamina_loss)

func _update_notice(in_zone: bool, bracing: bool) -> void:
	if _context.notices_blocked.is_valid() \
			and bool(_context.notices_blocked.call()):
		if _notice:
			_notice.visible = false
		if _timer_bar:
			_timer_bar.visible = false
		return
	if _notice == null:
		return
	if _state == WindState.WARNING:
		var show := in_zone and not _is_caught()
		_notice.visible = show
		if show:
			var countdown := clampi(
				ceili(maxf(0.0, _next_gust - _time)), 1, 3)
			_notice.text = "%s\n%d" % [incoming_text, countdown]
			_notice.modulate = incoming_color
		if _timer_bar:
			_timer_bar.visible = false
	elif _state == WindState.ACTIVE:
		var show := in_zone and not _is_caught()
		_notice.visible = show
		if show:
			_notice.text = active_text
			_notice.modulate = braced_color if bracing else active_color
		if _timer_bar:
			_timer_bar.visible = show
			_timer_bar.value = 100.0 * clampf(
				_active_left / maxf(0.01, gust_duration), 0.0, 1.0)
	elif _state == WindState.PASSED:
		var alpha := 0.0
		if _pass_left > 0.0:
			alpha = 1.0
		elif _notice_fade_left > 0.0:
			alpha = clampf(_notice_fade_left / maxf(0.01, go_fade_time), 0.0, 1.0)
		_notice.visible = _show_passed_notice and alpha > 0.0
		_notice.text = passed_text
		var color := passed_color
		color.a = alpha
		_notice.modulate = color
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
		# No pulse: the zone stays fully up; streaks carry the motion.
		opacity = zone_max_opacity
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
	if _streak_box:
		_streak_box.visible = detail and _state == WindState.ACTIVE

func _set_debug_state(state: String) -> void:
	if _main:
		_main.set_wind_debug_state(state)

func _reset_obstacle() -> void:
	_time = 0.0
	_next_gust = gust_period
	_state = WindState.IDLE
	_active_left = 0.0
	_pass_left = 0.0
	_notice_fade_left = 0.0
	_box_fade_left = 0.0
	_braced_during = false
	_show_passed_notice = false
	if _notice:
		_notice.visible = false
	if _timer_bar:
		_timer_bar.visible = false
	if _zone_box:
		_zone_box.visible = false
	if _streak_box:
		_streak_box.visible = false
	_set_debug_state("idle")
	_clear_safety()

## Keep the gust schedule aligned with the run clock while the zone is asleep.
func _on_reactivated(away_seconds: float) -> void:
	if away_seconds <= 0.0:
		return
	var period := maxf(0.1, gust_period)
	_time += away_seconds
	_next_gust += away_seconds
	# A long sleep can leave several gust cycles in the past. Skip them instead
	# of replaying them, so the next gust lands exactly where it always would.
	while _next_gust <= _time:
		_next_gust += period
	_state = WindState.IDLE
	_active_left = 0.0
	_pass_left = 0.0
	_notice_fade_left = 0.0
	_box_fade_left = 0.0
	_braced_during = false
	_show_passed_notice = false
	if _notice:
		_notice.visible = false
	if _timer_bar:
		_timer_bar.visible = false
	if _zone_box:
		_zone_box.visible = false
	if _streak_box:
		_streak_box.visible = false

func hit_name() -> String:
	return "WIND"

## The gust blows down the stairs into the player's face.
func hit_source() -> Vector3:
	return player_head() + Vector3(0.0, 0.3, -3.0)
