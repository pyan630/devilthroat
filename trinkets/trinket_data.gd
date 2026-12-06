class_name TrinketData
extends Resource
## One biome trinket and its five-state effect table.
##
## Trinkets are separate from shrine items. Each state (INTACT through BROKEN)
## has one value. For gap-fall trinkets, `state_modes` names the behaviour for
## that state; `state_values` carries numeric extras (steps pushed back).

@export var id: StringName
@export var display_name: String
@export_multiline var description: String
## "warning_lead", "gap_fall" or "darkness_rise".
@export var effect_type: String = "warning_lead"
## Five values, in crack-state order.
@export var state_values: Array = [0.0, 0.0, 0.0, 0.0, 0.0]
## Optional five behaviour names for gap-fall trinkets.
@export var state_modes: Array = ["", "", "", "", ""]

func get_value(state: int) -> float:
	if state < 0 or state >= state_values.size():
		return 0.0
	return float(state_values[state])

func get_mode(state: int) -> String:
	if state < 0 or state >= state_modes.size():
		return ""
	return str(state_modes[state])
