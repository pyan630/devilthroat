class_name GameEvents
extends Node
## Shared game-event bus.
##
## Systems subscribe here instead of calling each other directly. Main wires the
## connections in one place so listener order stays explicit and deterministic.

signal step_taken(step_count: int)
signal player_hit(steps_back: int, stamina_loss: float)
## Emitted at the start of every hit, before the knockback moves the player.
## kind is a short display name ("BOULDER", "ROCK", "WIND"; "" if unknown);
## source_world is where the hit came from (Vector3.INF when it came from
## below or has no direction, e.g. a breaking step). blocked = Iron Shell.
signal hit_reported(kind: String, source_world: Vector3, steps_back: int,
	blocked: bool)
signal caught
signal restarted(from_checkpoint: bool, checkpoint_step: int)
signal shrine_entered(shrine_step: int, cube_x: float)
signal shrine_finished
## A hazard warning (wind) has started/will be shown to the player. Safety
## notices take priority over reading/trinket reveals.
signal safety_warning
## A stumble or wet slip landed. Whispers use this as a trigger.
signal stumbled
## A wet big step slipped (also emits stumbled, for the whispers).
signal slipped
signal big_step_unaffordable
signal debug_refresh_requested
signal wind_state_changed(state: String)
## Emitted after the spawner rebuilds a plan. Remains are placed afterwards so
## the same seed keeps the exact same obstacle layout.
signal obstacles_planned(seed_value: int, from_step: int)
## Fork flow. `side` is "LEFT" or "RIGHT"; the fork exits when both paths
## rejoin the full-width staircase.
signal fork_entered(side: String)
signal fork_exited
## Risky-path treasure pickup. The item has already been added to Upgrades.
signal treasure_collected(step: int, item_id: String)
## Risky-path resting spot reached. Stamina and darkness have been restored.
signal rest_spot_reached(step: int)
