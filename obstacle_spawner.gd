extends Node
## Reusable random obstacle spawner for later sections.
##
## Section 1 uses hand-placed hazards. This node is intentionally disabled; if
## you later make obstacle scenes, add them to `obstacle_scenes`, enable it, and
## it will place them at randomly spaced step numbers in the configured range.
## It only positions an instance at the step; the obstacle scene owns its visuals
## and behavior.

const Stairs := preload("res://stairs.gd")

@export var enabled := false
@export var first_step := 55
@export var last_step := 95
@export var min_step_gap := 8
@export var max_step_gap := 14
@export var obstacle_scenes: Array[PackedScene] = []
@export var spawn_parent_path: NodePath

var _rng := RandomNumberGenerator.new()

func _ready() -> void:
	_rng.randomize()
	if enabled:
		spawn_plan()

## Pick step numbers with random gaps, for future explicit spawning.
func generate_step_plan() -> Array[int]:
	var steps: Array[int] = []
	var step := first_step
	while step <= last_step:
		steps.append(step)
		step += _rng.randi_range(min_step_gap, max_step_gap)
	return steps

## Instantiate random obstacle scenes at the generated steps.
func spawn_plan() -> void:
	if not enabled or obstacle_scenes.is_empty():
		return
	var parent := get_node_or_null(spawn_parent_path)
	if parent == null:
		parent = get_parent()
	if parent == null:
		return

	for step in generate_step_plan():
		var scene: PackedScene = obstacle_scenes[_rng.randi_range(0, obstacle_scenes.size() - 1)]
		var instance := scene.instantiate()
		parent.add_child(instance)
		if instance is Node3D:
			instance.global_position = Vector3(
				0.0,
				step * Stairs.STEP_HEIGHT,
				0.2 - step * Stairs.STEP_DEPTH)
