class_name HazardContext
extends RefCounted
## Everything a runtime-spawned obstacle needs from the game.
##
## Obstacle scenes are instantiated by SectionOne and ObstacleSpawner, so they
## cannot hold scene-node references themselves. Both parents build one context
## from GameRefs and pass it to configure().

var main: GameHost
var stairs: Stairs
var upgrades: Upgrades
var warning_curves: WarningCurves
var spotlight: SpotLight3D
var wind_notice: Label
var wind_timer: ProgressBar
## Callable(GameRefs, is_notice_priority_active) or similar: true while a
## reading note / trinket reveal owns the notice area.
var notices_blocked: Callable
## Called when a wind warning becomes visible to the player, and when it ends.
var safety_warning: Callable
var safety_clear: Callable
## Fork layout and the active path side. Null before the fork manager is ready.
var fork: ForkManager
## Callable(self, is_step_wet) from SectionOne; kept as data so Obstacle does
## not depend on the SectionOne class (which would be a cyclic reference).
var is_step_wet: Callable
## Callable(self, is_step_wet_for_side) from SectionOne for path-local wet steps.
var is_step_wet_for_side: Callable
