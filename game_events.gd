class_name GameEvents
extends Node
## Shared game-event bus.
##
## Systems subscribe here instead of calling each other directly. Main wires the
## connections in one place so listener order stays explicit and deterministic.

signal step_taken(step_count: int)
signal player_hit(steps_back: int, stamina_loss: float)
signal caught
signal restarted(from_checkpoint: bool, checkpoint_step: int)
signal shrine_entered(shrine_step: int, cube_x: float)
signal shrine_finished
signal big_step_unaffordable
signal debug_refresh_requested
signal wind_state_changed(state: String)
