class_name RunClock
extends Node
## Monotonic run clock.
##
## Obstacles sleep when far away and use this clock to catch their own timers up
## on wake. It ticks before every gameplay/system node so a frame always sees
## the same elapsed time it did when Main owned this counter.

var _elapsed := 0.0

func _ready() -> void:
	process_priority = -100

func _process(delta: float) -> void:
	_elapsed += delta

func get_elapsed_time() -> float:
	return _elapsed

func reset() -> void:
	_elapsed = 0.0
