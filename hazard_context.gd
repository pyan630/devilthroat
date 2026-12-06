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
## Callable(self, is_step_wet) from SectionOne; kept as data so Obstacle does
## not depend on the SectionOne class (which would be a cyclic reference).
var is_step_wet: Callable
