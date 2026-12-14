extends Node
## "Knowing what hit you": hit name tag, after-hit edge arc and the cause on
## the caught screen. Each case starts a fresh game. Waits use game time (sum
## of frame deltas), so this works with and without --fixed-fps.
## Exit code 0 = all cases pass.

var _main: Node
var _fails := 0
var _cases := 0

func _ready() -> void:
	await _case_real_boulder_hit()
	await _case_directions()
	await _case_names()
	await _case_no_incoming_warning()
	await _case_cause_after_hit()
	await _case_cause_stood_still()
	await _case_cause_stumble()
	await _case_cause_slip()
	await _case_cause_reading()
	await _case_cause_overhold()
	await _case_cause_low_stamina()
	await _case_cause_too_slow()
	await _case_restart_clears()
	await _case_physical_hit()
	await _case_iron_shell_no_fall()
	await _case_step_counter()
	print("")
	print("VERIFY_HIT_FEEDBACK %s (%d of %d cases failed)"
		% ["PASS" if _fails == 0 else "FAIL", _fails, _cases])
	get_tree().quit(0 if _fails == 0 else 1)

# --- cases ------------------------------------------------------------------

## A real swinging boulder: stand on its step until it hits. The tag must say
## BOULDER and the arc on the side it swung in from must flash.
func _case_real_boulder_hit() -> void:
	await _fresh_game("one_obstacle", "boulders")
	var boulder: SwingingBoulder = null
	for o in _main.find_children("*", "Node3D", true, false):
		if o is SwingingBoulder and o.path_side < 0:
			boulder = o
			break
	if boulder == null:
		_expect("real boulder hit", false, "no boulder found")
		return
	_main.debug_teleport(boulder.step_number, 0)
	var feedback := _feedback()
	var curves: WarningCurves = _main.get_node("UI/WarningCurves")
	var hit := false
	var side_ok := false
	var t := 0.0
	var start_step: int = boulder.step_number
	while t < 6.0:
		t += await _frame()
		if _main.get_step_count() < start_step:
			hit = true
			# The boulder moves sideways: it came from the left or the right.
			side_ok = curves.is_flashing("left") or curves.is_flashing("right")
			break
	await _frame()
	_expect("real boulder hit: tag", hit and feedback.is_tag_visible()
		and feedback.get_tag_text() == "BOULDER",
		"hit %s, tag visible %s, tag '%s'" % [hit, feedback.is_tag_visible(),
			feedback.get_tag_text()])
	_expect("real boulder hit: arc on its side", side_ok,
		"left %s right %s" % [curves.is_flashing("left"),
			curves.is_flashing("right")])

## Source positions around the camera map to the right edge arc.
func _case_directions() -> void:
	await _fresh_game("legs_lab")
	var feedback := _feedback()
	var camera: Camera3D = _main.get_viewport().get_camera_3d()
	var xf := camera.global_transform
	var cases := [
		["left", xf * Vector3(-2.0, 0.0, -0.5)],
		["right", xf * Vector3(2.0, 0.0, -0.5)],
		["top", xf * Vector3(0.0, 2.0, -0.3)],
		["top", xf * Vector3(0.0, -0.5, -3.0)],
		["", xf * Vector3(0.0, -1.6, 0.0)],
		["", Vector3.INF],
	]
	var ok := true
	var detail := ""
	for c in cases:
		var got: String = feedback.side_for_source(c[1])
		if got != c[0]:
			ok = false
		detail += "%s->%s " % [c[0] if c[0] != "" else "none", got if got != "" else "none"]
	_expect("hit directions", ok, detail)

## Every obstacle names itself.
func _case_names() -> void:
	var want := {
		"res://obstacles/swinging_boulder.gd": "BOULDER",
		"res://obstacles/falling_rock.gd": "ROCK",
		"res://obstacles/small_sliding_rock.gd": "SLIDING ROCK",
		"res://obstacles/wind_gust.gd": "WIND",
		"res://obstacles/breaking_step.gd": "BREAKING STEP",
		"res://obstacles/collapsing_stairs.gd": "COLLAPSE",
	}
	var ok := true
	var detail := ""
	for path in want.keys():
		var o: Node = load(path).new()
		var got: String = o.hit_name()
		o.free()
		if got != want[path]:
			ok = false
		detail += "%s " % got
	_expect("obstacle names", ok, detail)

## Arcs no longer light up before a hit; they flash after one.
func _case_no_incoming_warning() -> void:
	await _fresh_game("legs_lab")
	var curves: WarningCurves = _main.get_node("UI/WarningCurves")
	curves.set_side_warning("left", true, 1.0, 1)
	curves.set_top_warning(true, 1.0, 2)
	await _wait(0.3)
	var left_rect := curves.get_child(1) as TextureRect
	var top_rect := curves.get_child(0) as TextureRect
	var quiet := not left_rect.visible and not top_rect.visible
	_main.apply_hit(0, 0.0, false, "ROCK",
		_main.get_viewport().get_camera_3d().global_transform
		* Vector3(0.0, 2.0, -0.3))
	await _wait(0.2)
	_expect("no arc before a hit, arc after", quiet and top_rect.visible
		and curves.is_flashing("top"),
		"no arc before the hit: %s, top arc after: %s"
		% [quiet, top_rect.visible])

func _case_cause_after_hit() -> void:
	await _fresh_game("legs_lab", "", true)
	_main.apply_hit(2, 5.0, false, "BOULDER", Vector3.INF)
	await _wait(0.2)
	await _force_catch()
	_expect_cause("cause after a hit", "Caught by the darkness, a boulder hit you... time your step")

func _case_cause_stood_still() -> void:
	await _fresh_game("legs_lab", "", true)
	await _click(0)
	await _wait_caught(15.0)
	_expect_cause("cause: standing still", "stood still too long")

func _case_cause_stumble() -> void:
	await _fresh_game("legs_lab", "", true)
	_main.get_node("GameEvents").stumbled.emit()
	await _wait(0.2)
	await _force_catch()
	_expect_cause("cause after a stumble", "you stumbled")

func _case_cause_slip() -> void:
	await _fresh_game("legs_lab", "", true)
	var events = _main.get_node("GameEvents")
	events.slipped.emit()
	events.stumbled.emit()
	await _wait(0.2)
	await _force_catch()
	_expect_cause("cause after a slip", "slipped on a wet step")

func _case_cause_reading() -> void:
	await _fresh_game("legs_lab", "", true)
	await _click(0)
	var darkness = _main.get_node("DarknessLayer")
	darkness.set_reading_mode(true, 1.0, 1.0, 1.0)
	await _wait_caught(15.0)
	darkness.set_reading_mode(false, 1.0, 1.0, 1.0)
	_expect_cause("cause: reading", "you stopped to read")

func _case_cause_overhold() -> void:
	await _fresh_game("legs_lab", "", true)
	await _click(0)
	var darkness = _main.get_node("DarknessLayer")
	darkness.set_overhold(true)
	await _force_catch()
	_expect_cause("cause: over-holding a big step", "held the big step too long")

func _case_cause_low_stamina() -> void:
	await _fresh_game("legs_lab", "", true)
	Features.stamina = true
	await _click(0)
	var stamina = _main.get_node("Stamina")
	stamina.drain(stamina.get_stamina_value() * 0.9)
	await _force_catch()
	_expect_cause("cause: low stamina", "ran out of stamina")

func _case_cause_too_slow() -> void:
	await _fresh_game("legs_lab", "", true)
	await _click(0)
	await _force_catch()
	_expect_cause("cause: climbing too slowly", "climbed too slowly")

## A restart clears the tag and the last hit, and hides the cause line.
func _case_restart_clears() -> void:
	await _fresh_game("legs_lab", "", true)
	_main.apply_hit(0, 0.0, false, "WIND", Vector3.INF)
	await _wait(0.1)
	await _force_catch()
	_main.restart_after_caught()
	await _wait(0.3)
	var feedback := _feedback()
	var cause: Label = _main.get_node("CaughtLayer/CaughtUI/CaughtCause")
	_expect("restart clears", feedback.get_last_hit_kind() == ""
		and not feedback.is_tag_visible() and not cause.visible,
		"last hit '%s', tag %s, cause visible %s" % [feedback.get_last_hit_kind(),
			feedback.is_tag_visible(), cause.visible])

## A hit with knockback: hit-stop and blink right away, the body slides back
## smoothly down the stairs (never up, no jumps), step input is locked during
## the slide, and everything is back to normal afterwards.
func _case_physical_hit() -> void:
	await _fresh_game("full", "", true)
	_main.get_node("ObstacleSpawner").set("enabled", false)
	_main.debug_teleport(20, 0)
	await _wait(0.5)
	var player: Node3D = _main.get_node("Player")
	var stepping = _main.get_node("Stepping")
	var feedback := _feedback()
	var start := player.position
	_main.apply_hit(5, 0.0, false, "BOULDER", Vector3.INF)
	var stop_on := Engine.time_scale < 1.0
	var blink_on := feedback.is_blinking()
	_main.press_foot(0)
	await _frame()
	_main.release_foot(0)
	var locked: bool = _main.get_step_count() == 15
	var last := player.position
	var max_move := 0.0
	var went_up := false
	var saw_slide := false
	var t := 0.0
	while t < 1.2:
		await get_tree().physics_frame
		t += 1.0 / 60.0
		saw_slide = saw_slide or stepping.is_sliding_back()
		var p := player.position
		max_move = maxf(max_move, p.distance_to(last))
		if p.z < last.z - 0.001:
			went_up = true
		last = p
	var target_z := start.z + 5.0 * Stairs.STEP_DEPTH
	var landed := absf(player.position.z - target_z) < 0.01
	_expect("physical hit: hit-stop + blink", stop_on and blink_on,
		"hit-stop %s, blink %s" % [stop_on, blink_on])
	_expect("physical hit: slide down the stairs", saw_slide and landed
		and not went_up and max_move < 0.2,
		"slid %s, landed %s, moved up %s, max per frame %.3f"
		% [saw_slide, landed, went_up, max_move])
	_expect("physical hit: locked, then back to normal", locked
		and _main.get_state() == 0 and is_equal_approx(Engine.time_scale, 1.0)
		and not feedback.is_blinking(),
		"input locked %s, state %d, time scale %.2f, blink %s"
		% [locked, _main.get_state(), Engine.time_scale, feedback.is_blinking()])

## Iron Shell blocks the knockback: no slide, no blink, no hit-stop.
func _case_iron_shell_no_fall() -> void:
	await _fresh_game("full", "", true)
	_main.get_node("ObstacleSpawner").set("enabled", false)
	_main.debug_teleport(20, 0)
	await _wait(0.5)
	var feedback := _feedback()
	var events = _main.get_node("GameEvents")
	events.hit_reported.emit("ROCK", Vector3.INF, 5, true)
	await _frame()
	_expect("blocked hit: no fall", not feedback.is_blinking()
		and is_equal_approx(Engine.time_scale, 1.0)
		and feedback.get_tag_text() == "ROCK",
		"blink %s, time scale %.2f, tag '%s'"
		% [feedback.is_blinking(), Engine.time_scale, feedback.get_tag_text()])

## Step counter: counts steps, follows a knockback, and the caught screen
## says how far you got.
func _case_step_counter() -> void:
	await _fresh_game("full", "", true)
	_main.get_node("ObstacleSpawner").set("enabled", false)
	var meters: Label = _main.get_node("UI/StepNumber")
	await _click(0)
	await _click(1)
	await _wait(0.1)
	var after_two := int(meters.text)
	_main.debug_teleport(30, 0)
	await _wait(0.3)
	_main.apply_hit(4, 0.0, false, "ROCK", Vector3.INF)
	await _wait(1.0)
	var after_hit := int(meters.text)
	await _force_catch()
	var cause: Label = _main.get_node("CaughtLayer/CaughtUI/CaughtCause")
	_expect("step counter", after_two == 2 and after_hit == 26
		and cause.text.findn("You reached step 26") >= 0
		and cause.text.findn(str(Stairs.STEP_COUNT)) < 0
		and _hint_below(cause),
		"after two steps %d, after a 4-step knockback from 30: %d, caught screen '%s'"
		% [after_two, after_hit, cause.text.replace("\n", " / ")])

# --- helpers ----------------------------------------------------------------

## The restart hint sits under the cause text, never on top of it.
func _hint_below(cause: Label) -> bool:
	var hint: Control = _main.get_node("CaughtLayer/CaughtUI/CaughtHint")
	return hint.get_global_rect().position.y >= cause.get_global_rect().end.y - 1.0

func _feedback() -> HitFeedback:
	return _main.get_node("HitFeedback") as HitFeedback

## Push darkness to the catch threshold right now (no hit is recorded).
func _force_catch() -> void:
	var darkness = _main.get_node("DarknessLayer")
	darkness.call("_add_instant_penalty", 1.0)
	await _wait(0.2)

func _wait_caught(limit: float) -> void:
	var t := 0.0
	while t < limit and not _main.is_caught():
		t += await _frame()
	await _wait(0.1)

func _expect_cause(label: String, want: String) -> void:
	var cause: Label = _main.get_node_or_null("CaughtLayer/CaughtUI/CaughtCause")
	var text := cause.text if cause else "<no label>"
	_expect(label, _main.is_caught() and cause != null and cause.visible
		and text.findn(want) >= 0,
		"caught %s, shown '%s'" % [_main.is_caught(), text])

func _fresh_game(preset: String, obstacle := "", darkness_on := false) -> void:
	if _main:
		_main.queue_free()
		await _frame()
		await _frame()
	Features.apply_preset(preset, obstacle)
	if darkness_on:
		Features.darkness = true
	seed(424242)
	_main = load("res://main.tscn").instantiate()
	add_child(_main)
	await _frame()
	_main.start_for_probes()
	await _wait(0.3)

func _click(foot: int) -> void:
	_main.press_foot(foot)
	await _wait(0.05)
	_main.release_foot(foot)
	await _wait(0.6)

func _frame() -> float:
	await get_tree().process_frame
	return get_process_delta_time()

func _wait(seconds: float) -> void:
	var t := 0.0
	while t < seconds:
		t += await _frame()

func _expect(label: String, ok: bool, detail: String) -> void:
	_cases += 1
	if not ok:
		_fails += 1
	print("%-36s %s  %s" % [label, "ok  " if ok else "FAIL", detail])
