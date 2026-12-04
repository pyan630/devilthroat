extends Node3D
## Builds a straight staircase of grey boxes at runtime.
##
## Keeping the 100 steps in code keeps main.tscn small and makes the stair
## dimensions easy to change. The player controller reads the same constants.

const STEP_COUNT := 500
const STEP_HEIGHT := 0.3   # rise per stair (steep)
const STEP_DEPTH := 0.4    # tread depth
## Fits three exported 0.8 m lanes plus a small edge margin.
const STEP_WIDTH := 2.6    # stair width
const STEP_COLOR := Color(0.5, 0.5, 0.5) # grey

var _step_material: StandardMaterial3D
var _gap_refs: Dictionary = {}
var _gap_original_meshes: Dictionary = {}

func _ready() -> void:
	_build_stairs()

## A gap removes its stair mesh. Reference counting keeps the step missing while
## any gap instance owns it (including during reroll queue-free ordering).
func remove_gap_step(step: int) -> void:
	var node := get_child(step - 1) as MeshInstance3D
	if node == null:
		return
	var refs := int(_gap_refs.get(step, 0))
	if refs == 0:
		_gap_original_meshes[step] = node.mesh
		node.mesh = null
		node.visible = false
	_gap_refs[step] = refs + 1

func restore_gap_step(step: int) -> void:
	var refs := int(_gap_refs.get(step, 0))
	if refs <= 0:
		return
	refs -= 1
	if refs <= 0:
		_gap_refs.erase(step)
		var node := get_child(step - 1) as MeshInstance3D
		if node and _gap_original_meshes.has(step):
			node.mesh = _gap_original_meshes[step]
			node.visible = true
		_gap_original_meshes.erase(step)
	else:
		_gap_refs[step] = refs

func _build_stairs() -> void:
	# One shared material for every step.
	_step_material = StandardMaterial3D.new()
	_step_material.albedo_color = STEP_COLOR
	_step_material.roughness = 0.9

	for index in STEP_COUNT:
		_create_step(index)

func _create_step(index: int) -> void:
	# Each step is a solid box reaching down to the floor, so the staircase
	# looks solid from the side while showing one 0.3 m riser at a time.
	var visible_height := (index + 1) * STEP_HEIGHT
	var box := BoxMesh.new()
	box.size = Vector3(STEP_WIDTH, visible_height, STEP_DEPTH)
	box.material = _step_material

	var step := MeshInstance3D.new()
	step.name = "Step%03d" % (index + 1)
	step.mesh = box
	# Stairs run toward -Z and rise along +Y.
	step.position = Vector3(
		0.0,
		visible_height * 0.5,
		-index * STEP_DEPTH - STEP_DEPTH * 0.5
	)
	add_child(step)
