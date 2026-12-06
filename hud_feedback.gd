class_name HudFeedback
extends Node
## Transient centre-screen messages: wet-slip warning and debug teleport text.

@export_group("References")
@export_node_path("Node") var refs_path: NodePath

var _refs: GameRefs
var _slip_tween: Tween
var _teleport_tween: Tween

func _ready() -> void:
	_refs = get_node_or_null(refs_path) as GameRefs

func show_slip() -> void:
	if _refs.slip_text == null:
		return
	if _slip_tween and _slip_tween.is_valid():
		_slip_tween.kill()
	_refs.slip_text.visible = true
	_refs.slip_text.modulate = Color(1, 1, 1, 1)
	_slip_tween = create_tween()
	_slip_tween.tween_interval(0.28)
	_slip_tween.tween_property(_refs.slip_text, "modulate:a", 0.0, 0.4)
	_slip_tween.tween_callback(_hide_slip_text)

func _hide_slip_text() -> void:
	if _refs.slip_text:
		_refs.slip_text.visible = false

func show_teleport(text: String) -> void:
	if _refs.teleport_text == null:
		return
	if _teleport_tween and _teleport_tween.is_valid():
		_teleport_tween.kill()
	_refs.teleport_text.text = text
	_refs.teleport_text.visible = true
	_refs.teleport_text.modulate = Color(1, 1, 1, 1)
	_teleport_tween = create_tween()
	_teleport_tween.tween_interval(1.5)
	_teleport_tween.tween_property(_refs.teleport_text, "modulate:a", 0.0, 0.4)
	_teleport_tween.tween_callback(_hide_teleport_text)

func _hide_teleport_text() -> void:
	if _refs.teleport_text:
		_refs.teleport_text.visible = false

func hide_all() -> void:
	if _refs.slip_text:
		_refs.slip_text.visible = false
	if _refs.teleport_text:
		_refs.teleport_text.visible = false
