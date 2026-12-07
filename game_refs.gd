class_name GameRefs
extends Node
## One shared reference holder for the scene's stable nodes.
##
## Every consumer gets a typed field instead of repeating node paths such as
## "Lighting/Spotlight" or "UI/WindNotice". GameRefs is added first under Main
## so these fields are resolved before any sibling's _ready runs.

@export_node_path("Node3D") var player_path: NodePath
@export_node_path("Node3D") var head_path: NodePath
@export_node_path("Node3D") var camera_bob_path: NodePath
@export_node_path("Camera3D") var camera_path: NodePath
@export_node_path("Node") var feet_path: NodePath
@export_node_path("Node") var stairs_path: NodePath
@export_node_path("Node") var stamina_path: NodePath
@export_node_path("Node") var darkness_path: NodePath
@export_node_path("Node") var upgrades_path: NodePath
@export_node_path("Node") var lighting_path: NodePath
@export_node_path("Node") var spotlight_path: NodePath
@export_node_path("Node") var warning_curves_path: NodePath
@export_node_path("Node") var debug_panel_path: NodePath
@export_node_path("Node") var debug_label_path: NodePath
@export_node_path("Node") var slip_text_path: NodePath
@export_node_path("Node") var teleport_text_path: NodePath
@export_node_path("Node") var treasure_notice_path: NodePath
@export_node_path("Node") var treasure_title_path: NodePath
@export_node_path("Node") var treasure_desc_path: NodePath
@export_node_path("Node") var wind_notice_path: NodePath
@export_node_path("Node") var wind_timer_path: NodePath
@export_node_path("Node") var shrine_ui_path: NodePath
@export_node_path("Node") var events_path: NodePath
@export_node_path("Node") var fork_path: NodePath
@export_node_path("Node") var trinkets_path: NodePath
@export_node_path("Node") var note_text_path: NodePath
@export_node_path("Node") var reading_panel_path: NodePath
@export_node_path("Node") var reading_text_path: NodePath
@export_node_path("Node") var hud_path: NodePath
@export_node_path("Node") var segments_path: NodePath

var player: Node3D
var head: Node3D
var camera_bob: Node3D
var camera: Camera3D
var feet: Feet
var stairs: Stairs
var stamina: Stamina
var darkness: Darkness
var upgrades: Upgrades
var lighting: Lighting
var spotlight: SpotLight3D
var warning_curves: WarningCurves
var debug_panel: PanelContainer
var debug_label: Label
var slip_text: Label
var teleport_text: Label
var treasure_notice: Control
var treasure_title: Label
var treasure_desc: Label
var wind_notice: Label
var wind_timer: ProgressBar
var shrine_ui: Control
var events: GameEvents
## Kept as Node to avoid a GameRefs <-> ForkManager class-reference cycle.
var fork: Node
var trinkets: TrinketManager
var note_text: Label
var reading_panel: Control
var reading_text: Label
var hud: Node
## Kept as Node to avoid GameRefs <-> SegmentManager class-reference cycles.
var segments: Node

func _ready() -> void:
	player = get_node_or_null(player_path) as Node3D
	head = get_node_or_null(head_path) as Node3D
	camera_bob = get_node_or_null(camera_bob_path) as Node3D
	camera = get_node_or_null(camera_path) as Camera3D
	feet = get_node_or_null(feet_path) as Feet
	stairs = get_node_or_null(stairs_path) as Stairs
	stamina = get_node_or_null(stamina_path) as Stamina
	darkness = get_node_or_null(darkness_path) as Darkness
	upgrades = get_node_or_null(upgrades_path) as Upgrades
	lighting = get_node_or_null(lighting_path) as Lighting
	spotlight = get_node_or_null(spotlight_path) as SpotLight3D
	warning_curves = get_node_or_null(warning_curves_path) as WarningCurves
	debug_panel = get_node_or_null(debug_panel_path) as PanelContainer
	debug_label = get_node_or_null(debug_label_path) as Label
	slip_text = get_node_or_null(slip_text_path) as Label
	teleport_text = get_node_or_null(teleport_text_path) as Label
	treasure_notice = get_node_or_null(treasure_notice_path) as Control
	treasure_title = get_node_or_null(treasure_title_path) as Label
	treasure_desc = get_node_or_null(treasure_desc_path) as Label
	wind_notice = get_node_or_null(wind_notice_path) as Label
	wind_timer = get_node_or_null(wind_timer_path) as ProgressBar
	shrine_ui = get_node_or_null(shrine_ui_path) as Control
	events = get_node_or_null(events_path) as GameEvents
	fork = get_node_or_null(fork_path)
	trinkets = get_node_or_null(trinkets_path) as TrinketManager
	note_text = get_node_or_null(note_text_path) as Label
	reading_panel = get_node_or_null(reading_panel_path) as Control
	reading_text = get_node_or_null(reading_text_path) as Label
	hud = get_node_or_null(hud_path)
	segments = get_node_or_null(segments_path)

## Only an open reading note may keep wind safety notices out. A trinket reveal
## yields to a hazard warning.
func is_notice_priority_active() -> bool:
	return reading_panel != null and reading_panel.visible

## Called by a wind gust only when its warning is visible to the player.
func on_safety_warning() -> void:
	if events:
		events.safety_warning.emit()
	if hud and hud.has_method("notify_safety_warning"):
		hud.call("notify_safety_warning")

func on_safety_clear() -> void:
	if hud and hud.has_method("clear_safety_warning"):
		hud.call("clear_safety_warning")
