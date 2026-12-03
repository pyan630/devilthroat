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

@export_group("Special effects")
## Steps removed from a wind gust's knockback (Anchor Boots).
@export var wind_push_reduction := 0
## Anchor Boots: skip the normal brace wind-up.
@export var instant_brace := false
## Extra seconds required to charge a big step (Anchor Boots).
@export var big_step_charge_bonus := 0.0
## Added to the big-step stamina multiplier; negative is cheaper (Long Stride).
@export var big_step_cost_delta := 0.0
## Added to the normal-step stamina multiplier (Long Stride).
@export var normal_step_cost_percent := 0.0
## Normal steps never slip on wet steps (Grip Wraps).
@export var wet_normal_slip_immunity := false
## Overrides the big-step wet slip chance; -1 leaves it unchanged (Grip Wraps).
@export var wet_big_slip_chance_override := -1.0
## Free steps granted when Adrenaline triggers.
@export var adrenaline_free_steps := 0
