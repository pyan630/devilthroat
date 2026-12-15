extends Node
## Visual polish: the see-through near legs, the corrupted-vein vignette that
## starts at half darkness, and the little switchback stairs on the caught
## screen (legs walk up to the step reached, passed shrines light up).
## Each case starts a fresh game. Waits use game time (sum of frame deltas),
## so this works with and without --fixed-fps. Nothing is saved to disk.
## Exit code 0 = all cases pass.

var _main: MainGame
var _fails := 0
var _cases := 0

func _ready() -> void:
	await _case_near_legs()
	await _case_corruption()
	await _case_caught_stairs()
	await _case_stairs_restart()
	print("")
	print("VERIFY_VISUALS %s (%d of %d cases failed)"
		% ["PASS" if _fails == 0 else "FAIL", _fails, _cases])
	get_tree().quit(0 if _fails == 0 else 1)

# --- cases ------------------------------------------------------------------

## The leg meshes fade near the camera; the boots stay solid.
func _case_near_legs() -> void:
	await _fresh_game()
	var legs := _main.get_node("Player/Legs") as ModelLegs
	var mats := legs.get_near_fade_materials()
	var all_alpha := not mats.is_empty()
	for mat in mats:
		if mat.distance_fade_mode != BaseMaterial3D.DISTANCE_FADE_PIXEL_ALPHA \
				or mat.distance_fade_min_distance >= mat.distance_fade_max_distance:
			all_alpha = false
	var boots_faded := 0
	var boot_meshes: Array[MeshInstance3D] = []
	_collect(_main.get_node("Player/Feet"), boot_meshes)
	for mesh in boot_meshes:
		if mesh.mesh == null:
			continue
		for s in mesh.mesh.get_surface_count():
			var m := mesh.get_active_material(s) as BaseMaterial3D
			if m and m.distance_fade_mode != BaseMaterial3D.DISTANCE_FADE_DISABLED:
				boots_faded += 1
	_expect("near legs see-through", all_alpha and boots_faded == 0,
		"%d faded leg materials, %d faded boot materials" % [mats.size(), boots_faded])

## Veins: none below half darkness, growing to the max at the catch, and
## gone on the caught screen.
func _case_corruption() -> void:
	await _fresh_game(true)
	var d := _main.get_node("DarknessLayer") as Darkness
	var mat := (_main.get_node("DarknessLayer/Vignette") as ColorRect).material as ShaderMaterial
	d.set_paused(true)
	var levels := {}
	for v in [0.2, 0.44, 0.675, 0.89]:
		d.call("_set_darkness_value", v)
		levels[v] = float(mat.get_shader_parameter("corruption"))
	var rising: bool = levels[0.2] == 0.0 and levels[0.44] == 0.0 \
		and levels[0.675] > 0.35 and levels[0.675] < 0.6 \
		and levels[0.89] > 0.85 and levels[0.89] <= d.corruption_max + 0.0001
	d.set_paused(false)
	d.call("_set_darkness_value", 0.9)
	await _wait(0.3)
	var caught_level := float(mat.get_shader_parameter("corruption"))
	_expect("corrupted veins from half darkness", rising and _main.is_caught()
		and caught_level == 0.0,
		"levels %s, caught %s, on caught %.2f" % [
			str(levels), _main.is_caught(), caught_level])

## Caught: the little stairs show the run, the legs walk up to the step
## reached and every passed shrine lights up; the text sits to the right.
func _case_caught_stairs() -> void:
	await _fresh_game(true)
	var stairs := _stairs()
	var shrine := _main.get_node("Shrine")
	var shrine_steps: Array = shrine.call("get_shrine_steps")
	_main.debug_teleport(300, 0)
	await _wait(0.4)
	var reached := _main.get_step_count()
	var passed := 0
	for s in shrine_steps:
		if int(s) <= reached:
			passed += 1
	var hidden_before: bool = not stairs.visible
	await _catch()
	var showing: bool = stairs.is_showing()
	var start_lit: int = stairs.get_lit_shrine_count()
	await _wait(0.5 + stairs.start_delay + stairs.climb_time * 0.3)
	var mid_step: float = stairs.get_legs_step()
	var mid_lit: int = stairs.get_lit_shrine_count()
	await _wait(stairs.climb_time + 0.5)
	var end_step: float = stairs.get_legs_step()
	var end_lit: int = stairs.get_lit_shrine_count()
	_expect("caught stairs walk up", hidden_before and showing
		and stairs.get_reached_step() == reached
		and stairs.get_shrine_count() == shrine_steps.size()
		and start_lit <= mid_lit and mid_step > 0.0 and mid_step < float(reached)
		and stairs.is_walk_done() and is_equal_approx(end_step, float(reached))
		and end_lit == passed and passed > 0,
		"reached %d, legs %.0f -> %.0f, lit %d -> %d -> %d of %d passed" % [
			reached, mid_step, end_step, start_lit, mid_lit, end_lit, passed])
	var label := _main.get_node("CaughtLayer/CaughtUI/CaughtLabel") as Control
	var hint := _main.get_node("CaughtLayer/CaughtUI/CaughtHint") as Control
	var cause := _main.get_node("CaughtLayer/CaughtUI/CaughtCause") as Control
	var right_edge: float = stairs.anchor_right
	_expect("caught text right of the stairs", label.anchor_left >= right_edge - 0.015
		and hint.anchor_left >= right_edge - 0.015 and cause.anchor_left >= right_edge - 0.015,
		"stairs to %.2f, text from %.2f / %.2f / %.2f" % [right_edge,
			label.anchor_left, hint.anchor_left, cause.anchor_left])

## Restarting hides the stairs; the next catch starts again from the bottom.
func _case_stairs_restart() -> void:
	await _fresh_game(true)
	var stairs := _stairs()
	_main.debug_teleport(120, 0)
	await _wait(0.4)
	await _catch()
	_main.restart_after_caught()
	await _wait(0.8)
	var hidden: bool = not stairs.visible and not stairs.is_showing()
	_main.debug_teleport(60, 0)
	await _wait(0.4)
	await _catch()
	var again: bool = stairs.is_showing() and stairs.get_start_step() == 0 \
		and stairs.get_reached_step() == _main.get_step_count()
	_expect("caught stairs reset on restart", hidden and again,
		"hidden after restart %s, second catch start %d reached %d" % [
			hidden, stairs.get_start_step(), stairs.get_reached_step()])

# --- helpers ------------------------------------------------------------------

func _stairs() -> Control:
	return _main.get_node("CaughtLayer/CaughtUI/CaughtStairs")

func _catch() -> void:
	var d := _main.get_node("DarknessLayer") as Darkness
	d.set_paused(false)
	d.call("_set_darkness_value", 0.9)
	var t := 0.0
	while not _main.is_caught() and t < 2.0:
		t += await _frame()

func _collect(node: Node, out: Array[MeshInstance3D]) -> void:
	if node is MeshInstance3D:
		out.append(node)
	for child in node.get_children():
		_collect(child, out)

func _fresh_game(darkness_on := false) -> void:
	if _main:
		_main.queue_free()
		await _frame()
		await _frame()
	Engine.time_scale = 1.0
	Features.apply_preset("full")
	Features.darkness = darkness_on
	seed(515151)
	_main = load("res://main.tscn").instantiate()
	var progress := _main.get_node("Progress")
	progress.set("persist", false)
	progress.set("persist_when_headless", false)
	_main.get_node("Tutorial").set("prompt_mode", 2)
	add_child(_main)
	await _frame()
	_main.start_for_probes()
	await _wait(0.3)

func _wait(seconds: float) -> void:
	var t := 0.0
	while t < seconds:
		t += await _frame()

func _frame() -> float:
	await get_tree().process_frame
	return get_process_delta_time()

func _expect(label: String, ok: bool, detail: String) -> void:
	_cases += 1
	if not ok:
		_fails += 1
	print("%-44s %s  %s" % [label, "ok  " if ok else "FAIL", detail])
