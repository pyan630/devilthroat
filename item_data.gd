class_name ItemData
extends Resource
## One shrine item. Create .tres files in res://items/ that use this script.
##
## Effects are additive per pick: picking the same item again stacks its
## percentages/charges (see upgrades.gd).

@export var id: StringName
@export var display_name: String
@export_multiline var description: String

@export_group("Effects")
## 0.30 = +30% max stamina; -0.10 = -10% max stamina.
@export var max_stamina_percent := 0.0
## 0.10 = darkness rises 10% faster.
@export var darkness_rise_percent := 0.0
## 0.40 = stamina regenerates 40% faster.
@export var regen_percent := 0.0
## Seconds added to obstacle warning lead times (Omen Eye).
@export var warning_lead_bonus := 0.0
## Free stumble charges granted by this item.
@export var sure_footing_charges := 0
## Hit-shield charges granted by this item.
@export var iron_shell_charges := 0
## Degrees added to the spotlight cone (Ember).
@export var spotlight_angle_bonus := 0.0
## Metres added to spotlight range (Ember).
@export var spotlight_range_bonus := 0.0
