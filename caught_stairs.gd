extends Control
## Caught screen, left side: a little switchback staircase of the whole climb
## with a pair of little legs walking up to where this run ended.
## Shrines are small diamonds (the save shrine is a ring); the ones you passed
## light up as the legs walk by. No numbers: the text on the right has those.
## Display only: never changes any game state.

@export var refs_path: NodePath
@export var stepping_path: NodePath
@export var shrine_path: NodePath

@export_group("Layout")
## Size the drawing is designed for; it scales to fit the control.
@export var design_size := Vector2(450, 720)
@export_range(2, 8, 1) var flights := 4
@export_range(4, 30, 1) var treads_per_flight := 12
@export var legs_scale := 1.8

@export_group("Animation")
@export_range(0.0, 2.0, 0.01) var fade_in_time := 0.35
## Pause after the screen appears before the legs start walking.
@export_range(0.0, 2.0, 0.01) var start_delay := 0.35
@export_range(0.2, 6.0, 0.05) var climb_time := 1.8
## Leg steps per tread while walking.
@export_range(0.5, 4.0, 0.1) var steps_per_tread := 1.0

@export_group("Colours")
@export var climbed_color := Color(0.93, 0.72, 0.50)
@export var unclimbed_color := Color(0.22, 0.20, 0.22)
@export var glow_color := Color(1.0, 0.82, 0.45)
@export var skin_color := Color(0.92, 0.72, 0.55)
@export var boot_color := Color(0.20, 0.14, 0.10)

var _refs: GameRefs
var _stepping: Node
var _shrine: Node

## Run data captured when the climber is caught.
var _reached := 0
var _start_step := 0
var _shrines: Array[int] = []
var _save_shrines: Array[int] = []
## Step the next climb starts from (set by the restart event).
var _next_start := 0
var _time := 0.0
var _active := false

func _ready() -> void:
	_refs = get_node_or_null(refs_path) as GameRefs
	_stepping = get_node_or_null(stepping_path)
	_shrine = get_node_or_null(shrine_path)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	process_mode = Node.PROCESS_MODE_ALWAYS
	visible = false
	if _refs and _refs.events:
		_refs.events.caught.connect(_on_caught)
		_refs.events.restarted.connect(_on_restarted)

func _process(delta: float) -> void:
	if not _active:
		return
	_time += delta
	queue_redraw()

# --- Public (tests) -------------------------------------------------------

func is_showing() -> bool:
	return _active and visible

func get_reached_step() -> int:
	return _reached

func get_start_step() -> int:
	return _start_step

func get_shrine_count() -> int:
	return _shrines.size()

## Step the legs are standing on right now (start -> reached while walking).
func get_legs_step() -> float:
	return lerpf(float(_start_step), float(_reached), _climb_progress())

## Shrines the legs have walked past so far (lit icons).
func get_lit_shrine_count() -> int:
	var at := get_legs_step()
	var lit := 0
	for s in _shrines:
		if s <= _reached and float(s) <= at + 0.001:
			lit += 1
	return lit

func is_walk_done() -> bool:
	return _climb_progress() >= 1.0

# --- Events ---------------------------------------------------------------

func _on_caught() -> void:
	_reached = 0
	if _stepping and _stepping.has_method("get_step_count"):
		_reached = int(_stepping.call("get_step_count"))
	_start_step = clampi(_next_start, 0, _reached)
	_shrines.clear()
	_save_shrines.clear()
	if _shrine:
		if _shrine.has_method("get_shrine_steps"):
			_shrines.assign(_shrine.call("get_shrine_steps"))
		if _shrine.has_method("get_save_shrine_steps"):
			_save_shrines.assign(_shrine.call("get_save_shrine_steps"))
	_time = 0.0
	_active = true
	visible = true
	queue_redraw()

func _on_restarted(from_checkpoint: bool, checkpoint_step: int) -> void:
	_next_start = checkpoint_step if from_checkpoint else 0
	_active = false
	visible = false

# --- Animation ------------------------------------------------------------

func _climb_progress() -> float:
	var t := clampf((_time - start_delay) / maxf(0.01, climb_time), 0.0, 1.0)
	return 1.0 - pow(1.0 - t, 2.2)

func _top_step() -> int:
	return maxi(1, Stairs.STEP_COUNT)

func _total_treads() -> int:
	return flights * treads_per_flight

## Tread index (float) for a step number.
func _tread_of(step: float) -> float:
	return clampf(step / float(_top_step()), 0.0, 1.0) * float(_total_treads())

# --- Drawing --------------------------------------------------------------

func _draw() -> void:
	if not _active:
		return
	var k := minf(size.x / design_size.x, size.y / design_size.y)
	var origin := Vector2(0.0, (size.y - design_size.y * k) * 0.5)
	draw_set_transform(origin, 0.0, Vector2(k, k))
	var alpha := clampf(_time / maxf(0.01, fade_in_time), 0.0, 1.0)
	_draw_panel(alpha)
	var walk := _climb_progress()
	var legs_tread := lerpf(_tread_of(_start_step), _tread_of(_reached), walk)
	var reached_tread := _tread_of(_reached)
	_draw_treads(alpha, legs_tread, reached_tread)
	_draw_shrines(alpha, legs_tread)
	_draw_legs(alpha, legs_tread, walk)
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)

func _draw_panel(alpha: float) -> void:
	# Soft dark backing that fades out to the right.
	var w := design_size.x
	var cols := PackedColorArray([
		Color(0.03, 0.02, 0.04, 0.85 * alpha), Color(0.03, 0.02, 0.04, 0.0),
		Color(0.03, 0.02, 0.04, 0.0), Color(0.03, 0.02, 0.04, 0.85 * alpha)])
	var pts := PackedVector2Array([Vector2(0, 0), Vector2(w, 0),
		Vector2(w, design_size.y), Vector2(0, design_size.y)])
	draw_polygon(pts, cols)

func _geometry() -> Dictionary:
	var x0 := 60.0
	var x1 := 380.0
	var y0 := 650.0
	var fh := 540.0 / float(flights)
	return {
		"x0": x0, "x1": x1, "y0": y0, "fh": fh,
		"sw": (x1 - x0) / float(treads_per_flight),
		"sh": fh / float(treads_per_flight),
	}

## Top-centre of tread `i` (integer index).
func _tread_pos(i: int) -> Vector2:
	var g := _geometry()
	var total := _total_treads()
	i = clampi(i, 0, total - 1)
	var f := i / treads_per_flight
	var j := i - f * treads_per_flight
	var dirn := 1.0 if f % 2 == 0 else -1.0
	var xs: float = g["x0"] if dirn > 0.0 else g["x1"]
	return Vector2(xs + dirn * (float(j) + 0.5) * float(g["sw"]),
		float(g["y0"]) - float(f) * float(g["fh"]) - float(j + 1) * float(g["sh"]))

## Position along the stairs for a fractional tread (stand on the tread).
func _pos_at(tread: float) -> Vector2:
	var total := _total_treads()
	tread = clampf(tread, 0.0, float(total) - 0.001)
	var i := int(floor(tread))
	var a := _tread_pos(i)
	if i + 1 >= total:
		return a
	var b := _tread_pos(i + 1)
	var f := tread - float(i)
	var e := f * f * (3.0 - 2.0 * f)
	return a.lerp(b, e)

func _draw_treads(alpha: float, legs_tread: float, _reached_tread: float) -> void:
	var g := _geometry()
	var sw: float = g["sw"]
	var sh: float = g["sh"]
	for i in _total_treads():
		var p := _tread_pos(i)
		var lit := float(i) <= legs_tread + 0.001 \
			or float(i) <= _tread_of(_start_step)
		var c := climbed_color if lit else unclimbed_color
		c.a *= alpha
		draw_rect(Rect2(p.x - sw * 0.5, p.y, sw + 0.5, sh * 0.6), c)

func _draw_shrines(alpha: float, legs_tread: float) -> void:
	for s in _shrines:
		var t := _tread_of(float(s))
		var p := _pos_at(minf(t, float(_total_treads()) - 1.0))
		var passed := s <= _reached and t <= legs_tread + 0.001
		# A short pop when the legs walk past it.
		var pop := 1.0
		if passed and not is_walk_done():
			var since := (legs_tread - t) * 0.6
			pop = 1.0 + 0.5 * clampf(1.0 - since, 0.0, 1.0)
		_draw_shrine_icon(p + Vector2(0, -26), passed, _save_shrines.has(s), pop, alpha)

func _draw_shrine_icon(at: Vector2, lit: bool, save: bool, s: float, alpha: float) -> void:
	var col := glow_color if lit else unclimbed_color
	col.a *= alpha
	if lit:
		# Soft glow: many faint discs, so it fades out with no hard edge.
		for i in 10:
			var gc := glow_color
			gc.a = 0.045 * alpha
			draw_circle(at, (15.0 - float(i) * 1.1) * s, gc, true, -1.0, true)
	if save:
		draw_arc(at, 6.0 * s, 0.0, TAU, 24, col, 2.0 * s, true)
		draw_circle(at, 2.2 * s, col)
		return
	var pts := PackedVector2Array([at + Vector2(0, -7) * s, at + Vector2(5, 0) * s,
		at + Vector2(0, 7) * s, at + Vector2(-5, 0) * s, at + Vector2(0, -7) * s])
	if lit:
		draw_colored_polygon(pts.slice(0, 4), col)
	else:
		draw_polyline(pts, col, 1.5, true)

func _draw_legs(alpha: float, legs_tread: float, walk: float) -> void:
	var foot := _pos_at(legs_tread)
	var s := legs_scale
	var walking := walk > 0.0 and walk < 1.0
	var phase := 0.0
	if walking:
		phase = legs_tread * steps_per_tread
	else:
		# Idle: a slow, small weight shift from foot to foot.
		phase = _time * 0.35
	var lift_amount := 5.0 if walking else 1.2
	var skin := skin_color
	skin.a *= alpha
	var boot := boot_color
	boot.a *= alpha
	for i in 2:
		var off := -4.5 if i == 0 else 4.5
		var lift := maxf(0.0, sin((phase + float(i) * 0.5) * TAU)) * lift_amount * s
		var f := Vector2(foot.x + off * s, foot.y - lift)
		_round_line(f + Vector2(-1, -20) * s, f + Vector2(0, -5) * s, 4.2 * s, skin)
		_round_line(f + Vector2(-1, -3) * s, f + Vector2(4, -3) * s, 5.2 * s, boot)

func _round_line(a: Vector2, b: Vector2, width: float, c: Color) -> void:
	draw_line(a, b, c, width, true)
	draw_circle(a, width * 0.5, c)
	draw_circle(b, width * 0.5, c)
