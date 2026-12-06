class_name StairGap
extends "res://obstacles/obstacle.gd"
## Missing stair. The stair mesh is removed for the life of this obstacle, so
## the gap is visible at every distance. A normal landing falls; a big stride
## clears it because the intermediate step is never landed on.

@export_group("Gap")
@export var gap_knockback := 5
@export var gap_stamina_loss := 30.0

var _step_released := false

func _build() -> void:
	if path_side >= 0:
		# Inside a fork only this path's tread disappears; the other path and the
		# central wall are untouched. The dark underlay built by ForkManager
		# shows through as the missing stair.
		set_path_surface_visible(false)
		return
	if _stairs:
		_stairs.remove_gap_step(step_number)

func _on_step_reached(step_count: int) -> void:
	if step_count == step_number and player_on_path():
		# A fall is not a hit: Iron Shell must not leave the player standing on
		# the missing tread.
		apply_hit_ignore_iron(gap_knockback, gap_stamina_loss)

## Called before queue-free so a reseed reroll spawns against restored stairs.
func release_gap_step() -> void:
	if _step_released:
		return
	_step_released = true
	if path_side >= 0:
		set_path_surface_visible(true)
		return
	if _stairs and is_instance_valid(_stairs):
		_stairs.restore_gap_step(step_number)

func _exit_tree() -> void:
	release_gap_step()
