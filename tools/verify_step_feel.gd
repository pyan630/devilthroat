extends Node
## Measures how the feet LOOK, on the skinned leg skeleton after IK, once per physics frame.
## Sole points: heel = under the ankle (0.05 m behind it), toe = under the toe bone.
## Heights come from the FBX rest pose (bone height above the mesh's lowest point).
## Exit code 0 = all checks pass. Prints the worst measured value for every check.
##
## Sequence: rest, normal steps at click gaps 0.6 / 0.4 / 0.3 / 0.2 s,
## then 3 x (big step with full charge, rest, one normal step).

const STEP_H := 0.3
const STEP_D := 0.4

const HIP_HEIGHT := 1.25           # hips above the stair the player stands on
const REST_TOL := 0.01             # sole to tread at rest / after steps
const MAX_PEN := 0.01              # deepest allowed toe/heel penetration into a stair
const MAX_JUMP := 0.15             # max sole movement per physics frame
const MAX_JUMP_CHARGE := 0.15        # same as a normal swing
const MAX_PLANTED_SLIDE := 0.005   # toe of a planted foot, per frame, horizontal
const GROUND := 0.015              # a sole point this close to a tread counts as touching
const MAX_BOTH_OFF := 0.05         # seconds with both feet off the treads (walking)
const MAX_BOTH_OFF_RUN := 0.12     # clicks 0.3 s apart or faster = jogging/running up
                                   # stairs: the body climbs faster than a planted
                                   # foot can stay in reach, so the back foot pushes
                                   # off before the front lands (short flight)
const MAX_HOVER := 0.06            # charge hover: sole above target tread at full charge
const MAX_IK_ERR := 0.03           # ankle bone to its target (target must be reachable)
const MAX_AFTER_RELEASE := 0.02    # big step: lead never rises / moves back after release

var main: Node
var sk: Skeleton3D
var player: Node3D
var targets := {}
var ankle_h := 0.1
var toe_h := 0.02
var phase := "rest"
var last_frame := -1
var prev := {}
var touching := {"L": true, "R": true}
var both_off := 0
var press_frame := 0
var release_ref := {}
var lead := "L"
var worst := {}
var fails := []
var cache := {}   # post-IK bone positions from the last measured frame
var live := true
var section := "normal"
var running := false

func _ready() -> void:
	var F = get_tree().root.get_node_or_null("Features")
	if F and F.has_method("apply_preset"):
		F.apply_preset("legs_lab")
	main = load("res://main.tscn").instantiate()
	add_child(main)
	for i in 5:
		await get_tree().process_frame
	main.start_for_probes()
	for i in 30:
		await get_tree().physics_frame
	var legs = main.find_child("Legs", true, false)
	sk = legs.get_skeleton()
	player = main.find_child("Player", true, false)
	targets.L = main.find_child("LeftAnkleTarget", true, false)
	targets.R = main.find_child("RightAnkleTarget", true, false)
	_read_rest_heights()
	var hip0 := sk.global_transform * sk.get_bone_global_pose(sk.find_bone("L_hip")).origin
	_w("START hip height error (m)", absf(hip0.y - _surface(player.global_position.z) - HIP_HEIGHT), 0.02)
	var mods := sk.get_children().filter(func(c): return c is SkeletonModifier3D)
	mods.back().modification_processed.connect(_measure)
	await _f(2)
	live = false

	phase = "start"
	await _f(30)
	for gap in [0.6, 0.4, 0.3, 0.2]:
		running = gap < 0.35
		await _rest(40)
		for k in 6:
			await _click(k % 2, int(gap * 60.0))
		phase = "steps %.1f" % gap
		await _f(30)
	running = false
	section = "big"
	for k in 3:
		await _rest(30)
		var f: int = 0 if main.get_last_foot() != 0 else 1
		lead = "L" if f == 0 else "R"
		phase = "big charge"
		press_frame = Engine.get_physics_frames()
		main.press_foot(f)
		await _f(33)
		_check_hover()
		phase = "big release"
		release_ref = {"y": _sole(lead).y, "z": _sole(lead).z}
		main.release_foot(f)
		await _f(45)
		await _rest(20)
		f = 0 if main.get_last_foot() != 0 else 1
		await _click(f, 45)
	await _rest(20)
	_report()

func _click(f: int, frames: int) -> void:
	phase = "steps"
	press_frame = Engine.get_physics_frames()
	main.press_foot(f)
	await _f(3)
	main.release_foot(f)
	await _f(maxi(frames - 3, 1))

func _rest(frames: int) -> void:
	phase = "settle"
	await _f(25)
	phase = "rest"
	await _f(frames)
	_check_hip()

func _f(k: int) -> void:
	for i in k:
		await get_tree().physics_frame

# --- geometry ---------------------------------------------------------------

func _read_rest_heights() -> void:
	var min_y := INF
	for node in sk.find_children("*", "MeshInstance3D", true, false):
		var mesh := node as MeshInstance3D
		var box := mesh.get_aabb()
		for c in 8:
			var p := box.position + Vector3(
				box.size.x if c & 1 else 0.0,
				box.size.y if c & 2 else 0.0,
				box.size.z if c & 4 else 0.0)
			min_y = minf(min_y, (mesh.global_transform * p).y)
	var ankle := sk.global_transform * sk.get_bone_global_rest(sk.find_bone("L_ankle")).origin
	var toe := sk.global_transform * sk.get_bone_global_rest(sk.find_bone("L_toe")).origin
	ankle_h = ankle.y - min_y
	toe_h = toe.y - min_y
	print("rest heights: ankle %.3f  toe %.3f above sole" % [ankle_h, toe_h])

func _bone(side: String, b: String) -> Vector3:
	if not live:
		return cache[side + b]
	return sk.global_transform * sk.get_bone_global_pose(sk.find_bone(side + "_" + b)).origin

func _heel(side: String) -> Vector3:
	var a := _bone(side, "ankle")
	return Vector3(a.x, a.y - ankle_h, a.z + 0.05)

func _toe(side: String) -> Vector3:
	var t := _bone(side, "toe")
	return Vector3(t.x, t.y - toe_h, t.z)

func _sole(side: String) -> Vector3:
	return (_heel(side) + _toe(side)) * 0.5

func _surface(z: float) -> float:
	if z > 0.0:
		return 0.0
	return (int(floor(-z / STEP_D)) + 1) * STEP_H

## Signed gap of a point above the stairs. Negative = inside a stair; its size is
## the smaller of the depth below the top and the distance past the riser.
func _gap(p: Vector3) -> float:
	var top := _surface(p.z)
	if p.y >= top or p.z > 0.0:
		return p.y - top
	var i := int(floor(-p.z / STEP_D))
	var past_riser := (-i * STEP_D) - p.z
	return -minf(top - p.y, past_riser)

# --- checks -----------------------------------------------------------------

func _w(check: String, value: float, limit: float, higher_is_bad := true) -> void:
	var name := check if check.begins_with("START") else ("%-6s %s" % [section, check])
	if not worst.has(name):
		worst[name] = [value, limit, higher_is_bad, ""]
	var bad: bool = value > worst[name][0] if higher_is_bad else value < worst[name][0]
	if bad:
		worst[name][0] = value
		worst[name][3] = "%s, %d ms after press" % [phase, int((Engine.get_physics_frames() - press_frame) * 1000.0 / 60.0)]

func _measure() -> void:
	var frame := Engine.get_physics_frames()
	if frame == last_frame:
		return
	last_frame = frame
	live = true
	for side in ["L", "R"]:
		for b in ["hip", "knee", "ankle", "toe"]:
			cache[side + b] = _bone(side, b)
	var any_touch := false
	for s in ["L", "R"]:
		var heel := _heel(s)
		var toe := _toe(s)
		var hg := _gap(heel)
		var tg := _gap(toe)
		_w("penetration into stairs (m)", -minf(minf(hg, tg), 0.0), MAX_PEN)
		if phase == "rest":
			_w("sole to tread at rest (m)", maxf(absf(hg), absf(tg)), REST_TOL)
		if phase == "start":
			_w("START sole to tread, standing before any step (m)", maxf(absf(hg), absf(tg)), REST_TOL)
			_w("START ankle to IK target, before any step (m)", _bone(s, "ankle").distance_to((targets[s] as Node3D).global_position), MAX_IK_ERR)
		var touch := absf(hg) <= GROUND or absf(tg) <= GROUND
		any_touch = any_touch or touch
		var sole := _sole(s)
		if prev.has(s):
			var mv: float = sole.distance_to(prev[s].sole)
			if phase == "big charge":
				_w("sole movement per frame while charging (m)", mv, MAX_JUMP_CHARGE)
			else:
				_w("sole movement per frame (m)", mv, MAX_JUMP)
			if touch and prev[s].touch and absf(tg) <= GROUND and prev[s].toe_touch:
				var slide := Vector2(toe.x - prev[s].toe.x, toe.z - prev[s].toe.z).length()
				_w("planted toe sliding per frame (m)", slide, MAX_PLANTED_SLIDE)
		prev[s] = {"sole": sole, "toe": toe, "touch": touch, "toe_touch": absf(tg) <= GROUND}
		var t: Node3D = targets[s]
		_w("ankle to IK target (m)", _bone(s, "ankle").distance_to(t.global_position), MAX_IK_ERR)
	live = false
	if any_touch:
		both_off = 0
	else:
		both_off += 1
		if running:
			_w("both feet off the treads, fast pace (s)", both_off / 60.0, MAX_BOTH_OFF_RUN)
		else:
			_w("both feet off the treads (s)", both_off / 60.0, MAX_BOTH_OFF)
	if phase == "big release" and not release_ref.is_empty():
		var s2 := _sole(lead)
		_w("big step: lead rises after release (m)", s2.y - release_ref.y, MAX_AFTER_RELEASE)
		_w("big step: lead moves back after release (m)", s2.z - release_ref.z, MAX_AFTER_RELEASE)
	live = false

func _check_hover() -> void:
	var stair := int(round(player.global_position.y / STEP_H))
	var target_top := (stair + 2) * STEP_H
	var low := minf(_heel(lead).y, _toe(lead).y)
	_w("big step: hover above target tread at full charge (m)", low - target_top, MAX_HOVER)
	_w("big step: hover below target tread at full charge (m)", target_top - low, MAX_PEN)

func _check_hip() -> void:
	var hip := _bone("L", "hip")
	var stair_top := _surface(player.global_position.z)
	_w("hip height error at rest (m)", absf(hip.y - stair_top - HIP_HEIGHT), 0.02)

func _report() -> void:
	for sec in ["normal", "big   "]:
		var key := "%-6s both feet off the treads (s)" % sec.strip_edges()
		if not worst.has(key):
			worst[key] = [0.0, MAX_BOTH_OFF, true, ""]
	print("")
	print("%-64s %8s %8s  %s" % ["check", "worst", "limit", "where"])
	var keys := worst.keys()
	keys.sort()
	for k in keys:
		var v = worst[k]
		var ok: bool = v[0] <= v[1] if v[2] else v[0] >= v[1]
		print("%-64s %8.3f %8.3f  %s %s" % [k, v[0], v[1], "ok  " if ok else "FAIL", v[3]])
		if not ok:
			fails.append(k)
	print("")
	print("VERIFY_STEP_FEEL %s (%d failing)" % ["PASS" if fails.is_empty() else "FAIL", fails.size()])
	get_tree().quit(0 if fails.is_empty() else 1)
