class_name Stairs
extends Node3D
## Builds a straight staircase of grey boxes at runtime.
##
## Keeping the 500 steps in code keeps main.tscn small and makes the stair
## dimensions easy to change. The player controller reads the same constants.
##
## Only the steps around the player are drawn: steps further than VIEW_AHEAD in
## front or VIEW_BEHIND behind are hidden. Each step is also a limited-depth
## block instead of a column reaching down to the floor, so the staircase costs
## a fraction of the triangles it used to while looking the same from the
## player's side of the ramp (the part removed is always underneath a tread).

const STEP_COUNT := 500
const STEP_HEIGHT := 0.3   # rise per stair (steep)
const STEP_DEPTH := 0.4    # tread depth
## Fits three exported 0.8 m lanes plus a small edge margin.
const STEP_WIDTH := 2.6    # stair width
const STEP_COLOR := Color(0.5, 0.5, 0.5) # grey
## Every block is at least this tall, which is enough to hide the block below it.
const STEP_BLOCK_HEIGHT := 2.5

## Drawn window around the player, in steps.
const VIEW_AHEAD := 25
const VIEW_BEHIND := 10

## Player node the drawn window follows. Falls back to a "Player" sibling.
@export var player_path: NodePath

var _step_material: StandardMaterial3D
var _gap_refs: Dictionary = {}
var _gap_original_meshes: Dictionary = {}
var _player: Node3D
## Steps hidden by gameplay (gaps, collapsing stairs) and how many owners hide
## them, so distance culling and gameplay never fight over `visible`.
var _hidden: Dictionary = {}
var _window_from := 1
var _window_to := 0

func _ready() -> void:
	_player = get_node_or_null(player_path) as Node3D
	if _player == null and get_parent():
		_player = get_parent().get_node_or_null("Player") as Node3D
	_build_stairs()
	_refresh_window()

func _process(_delta: float) -> void:
	_refresh_window()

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
		hide_step(step)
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
		show_step(step)
		_gap_original_meshes.erase(step)
	else:
		_gap_refs[step] = refs

## Gameplay hide, used by gaps and by the collapsing stairs.
func hide_step(step: int) -> void:
	if step < 1 or step > STEP_COUNT:
		return
	_hidden[step] = int(_hidden.get(step, 0)) + 1
	_apply_visibility(step)

func show_step(step: int) -> void:
	if step < 1 or step > STEP_COUNT:
		return
	var count := int(_hidden.get(step, 0)) - 1
	if count <= 0:
		_hidden.erase(step)
	else:
		_hidden[step] = count
	_apply_visibility(step)

func is_step_hidden(step: int) -> bool:
	return _hidden.has(step)

# --- Read-only stats (headless regression harness) ------------------------

func get_window_from() -> int:
	return _window_from

func get_window_to() -> int:
	return _window_to

func get_hidden_count() -> int:
	return _hidden.size()

func _build_stairs() -> void:
	# One shared material for every step.
	_step_material = StandardMaterial3D.new()
	_step_material.albedo_color = STEP_COLOR
	_step_material.roughness = 0.9

	for index in STEP_COUNT:
		_create_step(index)

func _create_step(index: int) -> void:
	# Each step is a solid block, but only deep enough to hide the block below
	# it. The block top - the part the player walks on and sees - is unchanged.
	var top := (index + 1) * STEP_HEIGHT
	var block_height := minf(top, STEP_BLOCK_HEIGHT)
	var box := BoxMesh.new()
	box.size = Vector3(STEP_WIDTH, block_height, STEP_DEPTH)
	box.material = _step_material

	var step := MeshInstance3D.new()
	step.name = "Step%03d" % (index + 1)
	step.mesh = box
	# Stairs run toward -Z and rise along +Y.
	step.position = Vector3(
		0.0,
		top - block_height * 0.5,
		-index * STEP_DEPTH - STEP_DEPTH * 0.5
	)
	add_child(step)

# --- Distance culling -----------------------------------------------------

func _refresh_window() -> void:
	var step := _player_step()
	var from := maxi(1, step - VIEW_BEHIND)
	var to := mini(STEP_COUNT, step + VIEW_AHEAD)
	if from == _window_from and to == _window_to:
		return
	_window_from = from
	_window_to = to
	for index in get_child_count():
		_apply_visibility(index + 1)

func _apply_visibility(step: int) -> void:
	var node := get_child(step - 1) as MeshInstance3D
	if node == null:
		return
	node.visible = not _hidden.has(step) \
		and step >= _window_from and step <= _window_to

func _player_step() -> int:
	if _player == null:
		return 0
	return roundi(_player.global_position.y / STEP_HEIGHT)
