extends ColorRect
## Full-HUD dim used on the caught screen. The caught labels live above this
## overlay in their own CanvasLayer, so only the centre stays fully visible.

@export_group("References")
@export_node_path("Node") var refs_path: NodePath

@export_group("Dim")
@export_range(0.0, 1.0, 0.01) var caught_alpha := 0.9
@export_range(0.0, 2.0, 0.01) var fade_time := 0.5

var _refs: GameRefs
var _tween: Tween

func _ready() -> void:
	_refs = get_node_or_null(refs_path) as GameRefs
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	color.a = 0.0
	visible = false
	if _refs and _refs.events:
		_refs.events.caught.connect(_on_caught)
		_refs.events.restarted.connect(_on_restarted)

func _on_caught() -> void:
	if _tween and _tween.is_valid():
		_tween.kill()
	visible = true
	color.a = 0.0
	_tween = create_tween()
	_tween.tween_property(self, "color:a", caught_alpha,
		maxf(0.01, fade_time))

func _on_restarted(_from_checkpoint: bool, _step: int) -> void:
	if not visible:
		return
	if _tween and _tween.is_valid():
		_tween.kill()
	_tween = create_tween()
	_tween.tween_property(self, "color:a", 0.0, maxf(0.01, fade_time))
	_tween.tween_callback(_finish_restart)

func _finish_restart() -> void:
	color.a = 0.0
	visible = false

func get_dim_alpha() -> float:
	return color.a

func is_dimmed() -> bool:
	return visible and color.a > 0.01
