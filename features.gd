extends Node
## Global gameplay feature switches.
##
## Every switch defaults on. Systems read the flag when a run starts/restarts;
## changing a flag only takes effect after Apply & restart (or on the next run).
## Splits are intentionally not a switch: the forked routes are part of the cave.

const SWITCHES: Array[String] = [
	"obstacles",
	"boulders",
	"falling_rocks",
	"sliding_rocks",
	"wind",
	"breaking_steps",
	"collapsing_stairs",
	"gaps",
	"wet_steps",
	"darkness",
	"stamina",
	"stumbles",
	"shrines",
	"items",
	"remains_and_trinkets",
	"whispers",
	"turns",
	"camera_effects",
	"hud_meters",
	"input_assist",
]

const OBSTACLE_SWITCHES: Array[String] = [
	"boulders",
	"falling_rocks",
	"sliding_rocks",
	"wind",
	"breaking_steps",
	"collapsing_stairs",
	"gaps",
	"wet_steps",
]

const PRESETS: Array[String] = ["full", "legs_lab", "rhythm", "one_obstacle"]

var obstacles := true
var boulders := true
var falling_rocks := true
var sliding_rocks := true
var wind := true
var breaking_steps := true
var collapsing_stairs := true
var gaps := true
var wet_steps := true
var darkness := true
var stamina := true
var stumbles := true
var shrines := true
var items := true
var remains_and_trinkets := true
var whispers := true
var turns := true
var camera_effects := true
var hud_meters := true
var input_assist := true

## Type used by the one_obstacle preset. Must be one of OBSTACLE_SWITCHES.
var one_obstacle_type := "boulders"
var active_preset := "full"

func _ready() -> void:
	_read_startup_preset()

func is_switch(name: String) -> bool:
	return SWITCHES.has(name)

func is_enabled(name: String) -> bool:
	if not is_switch(name):
		return true
	return bool(get(name))

func set_switch(name: String, value: bool) -> void:
	if not is_switch(name):
		return
	set(name, value)

func set_all(value: bool) -> void:
	for name in SWITCHES:
		set(name, value)

func apply_preset(name: String, obstacle_type := "") -> bool:
	var preset := name.strip_edges().to_lower()
	if not PRESETS.has(preset):
		return false
	if not obstacle_type.is_empty() and OBSTACLE_SWITCHES.has(obstacle_type):
		one_obstacle_type = obstacle_type
	var state := preset_state(preset, one_obstacle_type)
	for switch_name in SWITCHES:
		set(switch_name, bool(state.get(switch_name, true)))
	active_preset = preset
	return true

## The switch values a preset would apply, without changing the live flags.
func preset_state(name: String, obstacle_type := "") -> Dictionary:
	var preset := name.strip_edges().to_lower()
	var state := {}
	for switch_name in SWITCHES:
		state[switch_name] = true
	if preset == "legs_lab":
		for switch_name in SWITCHES:
			state[switch_name] = false
	elif preset == "rhythm":
		for switch_name in SWITCHES:
			state[switch_name] = false
		state["stamina"] = true
		state["darkness"] = true
		state["stumbles"] = true
	elif preset == "one_obstacle":
		for switch_name in SWITCHES:
			state[switch_name] = false
		state["stamina"] = true
		state["darkness"] = true
		state["stumbles"] = true
		state["obstacles"] = true
		var type := obstacle_type if OBSTACLE_SWITCHES.has(obstacle_type) \
			else one_obstacle_type
		if OBSTACLE_SWITCHES.has(type):
			state[type] = true
	# Input assist belongs to stepping, so it stays available in every preset.
	state["input_assist"] = true
	return state

## True when the master obstacle switch and at least one type are on.
func any_obstacles_enabled() -> bool:
	if not obstacles:
		return false
	for name in OBSTACLE_SWITCHES:
		if bool(get(name)):
			return true
	return false

func _read_startup_preset() -> void:
	var preset := ""
	var obstacle_type := ""
	for args in [OS.get_cmdline_user_args(), OS.get_cmdline_args()]:
		for arg in args:
			var text := str(arg)
			if text.begins_with("--preset="):
				preset = text.trim_prefix("--preset=")
			elif text.begins_with("--obstacle="):
				obstacle_type = text.trim_prefix("--obstacle=")
	if OS.has_feature("web"):
		var web_preset = _web_query_value("preset")
		if not str(web_preset).is_empty():
			preset = str(web_preset)
		var web_obstacle = _web_query_value("obstacle")
		if not str(web_obstacle).is_empty():
			obstacle_type = str(web_obstacle)
	if not preset.is_empty():
		apply_preset(preset, obstacle_type)

func _web_query_value(key: String):
	if not OS.has_feature("web"):
		return ""
	var value = JavaScriptBridge.eval(
		"new URLSearchParams(window.location.search).get('%s')" % key)
	return "" if value == null else value
