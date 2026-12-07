class_name HudFeedback
extends Node
## Transient centre-screen messages: wet-slip warning, debug teleport text and
## the fork treasure pickup notice.

@export_group("References")
@export_node_path("Node") var refs_path: NodePath

var _refs: GameRefs
var _slip_tween: Tween
var _teleport_tween: Tween
var _treasure_tween: Tween
var _note_tween: Tween
var _note_hiding := false
var _trinket_reveal_active := false
var _safety_warning_active := false

func _ready() -> void:
	_refs = get_node_or_null(refs_path) as GameRefs

func _reading_panel_open() -> bool:
	return _refs != null and _refs.reading_panel != null \
		and _refs.reading_panel.visible

func _priority_notice_open() -> bool:
	return _reading_panel_open() or (_refs != null \
		and _refs.treasure_notice != null and _refs.treasure_notice.visible
		and not _trinket_reveal_active)

## A visible hazard warning wins immediately over the trinket reveal.
func notify_safety_warning() -> void:
	_safety_warning_active = true
	dismiss_trinket_reveal()

func clear_safety_warning() -> void:
	_safety_warning_active = false

## Safety warnings own the screen. Cut the trinket reveal short so the BRACE
## notice/timer can appear while the player is walking.
func dismiss_trinket_reveal() -> void:
	if not _trinket_reveal_active:
		return
	if _treasure_tween and _treasure_tween.is_valid():
		_treasure_tween.kill()
	_trinket_reveal_active = false
	if _refs and _refs.treasure_notice:
		_refs.treasure_notice.visible = false
	if _refs and _refs.treasure_title:
		_refs.treasure_title.modulate = Color.WHITE
	if _refs and _refs.treasure_desc:
		_refs.treasure_desc.modulate = Color.WHITE

func show_slip() -> void:
	if _refs.slip_text == null:
		return
	if _trinket_reveal_active:
		dismiss_trinket_reveal()
	if _reading_panel_open():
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
	if _refs.teleport_text == null or _priority_notice_open():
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

## Fork treasure pickup: "Found: <item>" with the description underneath.
func show_treasure(item_name: String, description: String) -> void:
	_show_notice("Found: %s" % item_name, description, 2.5)

## Risky-path resting spot: short "You catch your breath" notice.
func show_rest() -> void:
	_show_notice("You catch your breath", "", 1.8)

## Trinket found by searching a body: name plus its current effect text.
func show_trinket_found(trinket_name: String, description: String,
		effect_text: String) -> void:
	if _safety_warning_active or _reading_panel_open():
		return
	_trinket_reveal_active = true
	_show_notice("Found trinket: %s" % trinket_name,
		"%s\n%s" % [effect_text, description], 3.0)

## Crack / leak / break message: state line plus its current effect text.
func show_trinket_state(title_text: String, effect_text: String,
		tint := Color.WHITE) -> void:
	_show_notice(title_text, effect_text, 1.8, tint)

## Bottom-centre climber note. Fades in and stays until RemainsManager hides it.
func show_note(text: String) -> void:
	if _refs == null or _refs.note_text == null or _reading_panel_open() \
			or _trinket_reveal_active:
		return
	if _refs.treasure_notice and _refs.treasure_notice.visible:
		return
	if _refs.note_text.visible and _refs.note_text.text == text \
			and not _note_hiding:
		return
	if _note_tween and _note_tween.is_valid():
		_note_tween.kill()
	_note_hiding = false
	_refs.note_text.text = text
	_refs.note_text.visible = true
	_refs.note_text.modulate = Color(1, 1, 1, 0)
	_note_tween = create_tween()
	_note_tween.tween_property(_refs.note_text, "modulate:a", 1.0, 0.3)

func hide_note() -> void:
	if _refs == null or _refs.note_text == null:
		return
	if not _refs.note_text.visible:
		return
	if _note_tween and _note_tween.is_valid():
		_note_tween.kill()
	_note_hiding = true
	_note_tween = create_tween()
	_note_tween.tween_property(_refs.note_text, "modulate:a", 0.0, 0.35)
	_note_tween.tween_callback(_hide_note_text)

func _hide_note_text() -> void:
	_note_hiding = false
	if _refs and _refs.note_text:
		_refs.note_text.visible = false

## Reading panel needs the teaser gone at once, not after its fade-out.
func hide_note_immediately() -> void:
	if _note_tween and _note_tween.is_valid():
		_note_tween.kill()
	_note_hiding = false
	if _refs and _refs.note_text:
		_refs.note_text.visible = false

func _show_notice(title_text: String, description: String,
		hold_time: float, tint := Color.WHITE) -> void:
	if _refs.treasure_notice == null or _reading_panel_open():
		return
	if _trinket_reveal_active and not title_text.begins_with("Found trinket:"):
		dismiss_trinket_reveal()
	if _treasure_tween and _treasure_tween.is_valid():
		_treasure_tween.kill()
	if _refs.treasure_title:
		_refs.treasure_title.text = title_text
		_refs.treasure_title.modulate = tint
	if _refs.treasure_desc:
		_refs.treasure_desc.text = description
		_refs.treasure_desc.modulate = tint
	_refs.treasure_notice.visible = true
	_refs.treasure_notice.z_index = 2
	_refs.treasure_notice.modulate = Color(1, 1, 1, 1)
	_treasure_tween = create_tween()
	_treasure_tween.tween_interval(hold_time)
	_treasure_tween.tween_property(_refs.treasure_notice, "modulate:a", 0.0, 0.5)
	_treasure_tween.tween_callback(_hide_treasure_notice)

func _hide_treasure_notice() -> void:
	_trinket_reveal_active = false
	if _refs.treasure_notice:
		_refs.treasure_notice.visible = false
	if _refs.treasure_title:
		_refs.treasure_title.modulate = Color.WHITE
	if _refs.treasure_desc:
		_refs.treasure_desc.modulate = Color.WHITE

## True while any real centre/bottom notice is visible. Whispers use this to
## avoid sharing the screen with gameplay text.
func has_blocking_notice() -> bool:
	if _refs == null:
		return false
	if _refs.reading_panel and _refs.reading_panel.visible:
		return true
	if _refs.treasure_notice and _refs.treasure_notice.visible \
			and not _trinket_reveal_active:
		return true
	if _refs.slip_text and _refs.slip_text.visible:
		return true
	if _refs.wind_notice and _refs.wind_notice.visible:
		return true
	if _refs.note_text and _refs.note_text.visible:
		return true
	return false

func hide_all() -> void:
	_trinket_reveal_active = false
	_safety_warning_active = false
	if _refs.slip_text:
		_refs.slip_text.visible = false
	if _refs.teleport_text:
		_refs.teleport_text.visible = false
	if _refs.treasure_notice:
		_refs.treasure_notice.visible = false
	if _note_tween and _note_tween.is_valid():
		_note_tween.kill()
	_note_hiding = false
	if _refs.note_text:
		_refs.note_text.visible = false
