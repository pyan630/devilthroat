class_name WhisperManager
extends Node
## Misleading purple whispers from the darkness.
##
## Triggers are routed through GameEvents, all timing/chance values are exported,
## and the data file is the editable source for lines and future voice paths.

const DATA_PATH := "res://data/whispers.json"
const GROUPS := ["fork", "obstacle", "low_stamina", "darkness", "stumble"]

const FALLBACK_GROUPS := {
	"fork": [
		{"id": "fallback_fork_truth", "text": "The {side} path is safe.",
			"truthful": true, "audio": ""},
		{"id": "fallback_fork_lie", "text": "Take the {side} path. Trust me.",
			"truthful": false, "audio": ""},
	],
	"obstacle": [
		{"id": "fallback_obstacle_truth", "text": "It's dangerous. Move.",
			"truthful": true, "audio": ""},
		{"id": "fallback_obstacle_lie", "text": "It's safe. Stay.",
			"truthful": false, "audio": ""},
	],
	"low_stamina": [
		{"id": "fallback_low", "text": "Rest. Just for a moment.",
			"truthful": false, "audio": ""},
	],
	"darkness": [
		{"id": "fallback_dark", "text": "You're too slow.",
			"truthful": false, "audio": ""},
	],
	"stumble": [
		{"id": "fallback_stumble", "text": "You're tired.",
			"truthful": false, "audio": ""},
	],
}

@export_group("Trigger chances")
@export_range(0.0, 1.0, 0.01) var fork_chance := 0.50
@export_range(0.0, 1.0, 0.01) var obstacle_chance := 0.40
@export_range(0.0, 1.0, 0.01) var low_stamina_chance := 0.32
@export_range(0.0, 1.0, 0.01) var darkness_chance := 0.32
@export_range(0.0, 1.0, 0.01) var stumble_chance := 0.45
## Fork/obstacle whispers tell the truth this often; the rest are lies.
@export_range(0.0, 1.0, 0.01) var fork_truth_chance := 0.25
@export_range(0.0, 1.0, 0.01) var obstacle_truth_chance := 0.25
## Old fork whispers are parked until the Phase 3 segment splits exist.
@export var fork_whispers_enabled := false

@export_group("Trigger cooldowns")
@export var fork_cooldown := 18.0
@export var obstacle_cooldown := 14.0
@export var low_stamina_cooldown := 20.0
@export var darkness_cooldown := 18.0
@export var stumble_cooldown := 10.0
@export var global_min_interval := 12.0

@export_group("Trigger ranges")
@export var fork_ahead_steps := 4
@export var fork_trigger_window := 2
@export var obstacle_ahead_steps := 4
@export var low_stamina_threshold := 0.25
@export var darkness_threshold := 0.6
@export var state_check_interval := 0.5
## A whisper that is blocked by a real notice waits this long before giving up.
@export var notice_wait_timeout := 2.0

@export_group("Text style")
@export var whisper_color := Color(0.72, 0.38, 1.0)
@export_range(0.0, 1.0, 0.01) var whisper_opacity := 0.78
@export var display_hold := 2.5
@export var display_fade_in := 0.25
@export var display_fade_out := 0.5
@export var wobble_amount := 2.0
@export var shimmer_speed := 4.0
@export var font_size := 22

@export_group("References")
@export_node_path("Node") var refs_path: NodePath
@export_node_path("Node") var spawner_path: NodePath
@export_node_path("Node") var section_path: NodePath
@export_node_path("Node") var fork_path: NodePath
@export_node_path("Node") var shrine_path: NodePath
@export_node_path("Node") var stamina_path: NodePath
@export_node_path("Node") var darkness_path: NodePath
@export_node_path("Node") var main_path: NodePath
@export_node_path("Node") var start_screen_path: NodePath
@export_node_path("Node") var biome_complete_path: NodePath
@export_node_path("Node") var hud_path: NodePath
@export_node_path("Node") var text_path: NodePath

var _refs: GameRefs
var _spawner: ObstacleSpawner
var _section: SectionOne
var _fork: ForkManager
var _shrine: Shrine
var _stamina: Stamina
var _darkness: Darkness
var _main: GameHost
var _start_screen: StartScreen
var _biome_complete: BiomeComplete
var _hud: HudFeedback
var _label: Label
var _audio: AudioStreamPlayer

var _rng := RandomNumberGenerator.new()
var _groups: Dictionary = {}
var _data_fallback := false
var _elapsed := 0.0
var _state_accum := 0.0
var _last_whisper_time := -1000.0
var _trigger_last: Dictionary = {}
var _seen_forks: Dictionary = {}
var _seen_obstacles: Dictionary = {}
var _pending: Dictionary = {}
var _active := false
var _active_line: Dictionary = {}
var _whisper_tween: Tween
var _base_left := 0.0
var _base_right := 0.0
var _base_top := 0.0
var _base_bottom := 0.0
var _audio_cache: Dictionary = {}
var _audio_warned: Dictionary = {}

var _shown_count := 0
var _shown_truthful := 0
var _shown_lies := 0

func _ready() -> void:
	_refs = get_node_or_null(refs_path) as GameRefs
	_spawner = get_node_or_null(spawner_path) as ObstacleSpawner
	_section = get_node_or_null(section_path) as SectionOne
	_fork = get_node_or_null(fork_path) as ForkManager
	_shrine = get_node_or_null(shrine_path) as Shrine
	_stamina = get_node_or_null(stamina_path) as Stamina
	_darkness = get_node_or_null(darkness_path) as Darkness
	_main = get_node_or_null(main_path) as GameHost
	_start_screen = get_node_or_null(start_screen_path) as StartScreen
	_biome_complete = get_node_or_null(biome_complete_path) as BiomeComplete
	_hud = get_node_or_null(hud_path) as HudFeedback
	_label = get_node_or_null(text_path) as Label
	_audio = AudioStreamPlayer.new()
	_audio.name = "WhisperVoice"
	add_child(_audio)
	_load_whispers()
	if _label:
		_label.visible = false
		_label.add_theme_font_size_override("font_size", font_size)
		_base_left = _label.offset_left
		_base_right = _label.offset_right
		_base_top = _label.offset_top
		_base_bottom = _label.offset_bottom
	if _refs and _refs.events:
		_refs.events.step_taken.connect(_on_step_taken)
		_refs.events.player_hit.connect(_on_player_hit)
		_refs.events.stumbled.connect(_on_stumbled)
		_refs.events.obstacles_planned.connect(_on_obstacles_planned)
		_refs.events.restarted.connect(_on_restarted)
		_refs.events.shrine_entered.connect(_on_shrine_entered)

# --- Data -----------------------------------------------------------------

func _load_whispers() -> void:
	_groups.clear()
	_data_fallback = false
	var resource: Resource = null
	if ResourceLoader.exists(DATA_PATH):
		resource = load(DATA_PATH)
	if resource == null:
		_use_fallback("whispers.json could not be loaded")
		return
	if not resource is JSON:
		_use_fallback("whispers.json is not a JSON resource")
		return
	var data = (resource as JSON).data
	if not data is Dictionary:
		_use_fallback("whispers.json is not a JSON object")
		return
	for group in GROUPS:
		var entries = data.get(group, [])
		if not entries is Array:
			continue
		var cleaned: Array[Dictionary] = []
		for entry in entries:
			if not entry is Dictionary:
				continue
			var id := str(entry.get("id", ""))
			var text := str(entry.get("text", ""))
			if id.is_empty() or text.is_empty():
				continue
			cleaned.append({
				"id": id,
				"text": text,
				"truthful": bool(entry.get("truthful", false)),
				"obstacle_type": str(entry.get("obstacle_type", "")),
				"audio": str(entry.get("audio", entry.get("audio_path", ""))),
			})
		if not cleaned.is_empty():
			_groups[group] = cleaned
	if _groups.is_empty():
		_use_fallback("whispers.json has no valid lines")
		return
	for group in GROUPS:
		if not _groups.has(group):
			push_warning("[Whispers] missing '%s' group; using fallback lines."
				% group)
			_groups[group] = FALLBACK_GROUPS[group].duplicate(true)

func _use_fallback(reason: String) -> void:
	_data_fallback = true
	push_warning("[Whispers] %s; using fallback whispers." % reason)
	_groups = FALLBACK_GROUPS.duplicate(true)

func has_data() -> bool:
	return not _groups.is_empty()

func is_data_fallback() -> bool:
	return _data_fallback

# --- Run lifecycle --------------------------------------------------------

func _on_obstacles_planned(seed_value: int, from_step: int) -> void:
	var first := int(_spawner.first_step) if _spawner else 110
	if from_step <= first:
		_begin_run(seed_value)
	else:
		_hide_active()
		_pending.clear()
		_seen_obstacles.clear()

func _begin_run(seed_value: int) -> void:
	_rng = RandomNumberGenerator.new()
	_rng.seed = seed_value
	_elapsed = 0.0
	_state_accum = 0.0
	_last_whisper_time = -1000.0
	_trigger_last.clear()
	_seen_forks.clear()
	_seen_obstacles.clear()
	_pending.clear()
	_hide_active()
	_shown_count = 0
	_shown_truthful = 0
	_shown_lies = 0

func debug_prepare_run(seed_value: int) -> void:
	_begin_run(seed_value)

func _on_restarted(_from_checkpoint: bool, _checkpoint_step: int) -> void:
	_hide_active()
	_pending.clear()

func _on_shrine_entered(_step: int, _cube_x: float) -> void:
	_hide_active()
	_pending.clear()

# --- Frame update ---------------------------------------------------------

func _process(delta: float) -> void:
	if not Features.whispers:
		if _label:
			_label.visible = false
		_active = false
		_pending.clear()
		return
	_elapsed += delta
	if _active:
		if not _environment_ok() or _notice_blocked():
			_hide_active()
		else:
			_update_visuals()
	if not _pending.is_empty():
		_pending["age"] = float(_pending.get("age", 0.0)) + delta
		if float(_pending["age"]) > notice_wait_timeout:
			_pending.clear()
		elif _environment_ok() and not _notice_blocked():
			var line: Dictionary = _pending["line"]
			_pending.clear()
			_show_line(line)
	if not _active and _pending.is_empty():
		_state_accum += delta
		if _state_accum >= state_check_interval:
			_state_accum = 0.0
			_check_low_stamina()
			_check_darkness()

# --- Triggers -------------------------------------------------------------

func _on_step_taken(step_count: int) -> void:
	_check_fork(step_count)
	_check_obstacles(step_count)

func _on_player_hit(_steps_back: int, _stamina_loss: float) -> void:
	_try_simple("stumble", stumble_chance, stumble_cooldown)

func _on_stumbled() -> void:
	_try_simple("stumble", stumble_chance, stumble_cooldown)

func _check_fork(step: int) -> void:
	if not fork_whispers_enabled or _fork == null or not _fork.is_enabled():
		return
	var forks := _fork.get_forks()
	for i in forks.size():
		if _seen_forks.has(i):
			continue
		var fork: Dictionary = forks[i]
		var start := int(fork["start"])
		var target := start - fork_ahead_steps
		if step < target - fork_trigger_window:
			continue
		if step > target + fork_trigger_window:
			if step > start:
				_seen_forks[i] = true
			continue
		_seen_forks[i] = true
		if not _trigger_ready("fork", fork_cooldown):
			return
		if _rng.randf() > fork_chance:
			continue
		var line := _choose_fork_line(
			int(fork["safe_side"]), int(fork["risky_side"]))
		if line.is_empty():
			continue
		_commit_trigger("fork", line)
		return

func _check_obstacles(step: int) -> void:
	var best: Obstacle = null
	var best_distance := 1 << 30
	var active_side := _fork.get_active_side() if _fork else -1
	for obstacle in _all_obstacles():
		if not is_instance_valid(obstacle):
			continue
		if _seen_obstacles.has(obstacle.get_instance_id()):
			continue
		if obstacle.path_side >= 0 and obstacle.path_side != active_side:
			continue
		var ahead := obstacle.step_number - step
		if ahead < 0 or ahead > obstacle_ahead_steps:
			continue
		if ahead < best_distance:
			best_distance = ahead
			best = obstacle
	if best == null:
		return
	_seen_obstacles[best.get_instance_id()] = true
	if not _trigger_ready("obstacle", obstacle_cooldown):
		return
	if _rng.randf() > obstacle_chance:
		return
	var truthful := _rng.randf() < obstacle_truth_chance
	var type_name := str(best.scene_file_path).get_file().get_basename()
	var line := _pick_line("obstacle", truthful, type_name)
	if line.is_empty():
		return
	_commit_trigger("obstacle", line)

func _check_low_stamina() -> void:
	if _stamina == null:
		return
	var maximum := _stamina.get_effective_max_stamina()
	if maximum <= 0.0:
		return
	if _stamina.get_stamina_value() / maximum >= low_stamina_threshold:
		return
	_try_simple("low_stamina", low_stamina_chance, low_stamina_cooldown)

func _check_darkness() -> void:
	if _darkness == null or _darkness.get_darkness_level() <= darkness_threshold:
		return
	_try_simple("darkness", darkness_chance, darkness_cooldown)

func _try_simple(group: String, chance: float, cooldown: float) -> void:
	if not _trigger_ready(group, cooldown):
		return
	if _rng.randf() > chance:
		return
	var line := _pick_line(group, false)
	if line.is_empty():
		return
	_commit_trigger(group, line)

func _trigger_ready(group: String, cooldown: float) -> bool:
	if not _environment_ok() or _active or not _pending.is_empty():
		return false
	if _elapsed - _last_whisper_time < global_min_interval:
		return false
	if _elapsed - float(_trigger_last.get(group, -1000.0)) < cooldown:
		return false
	return true

func _commit_trigger(group: String, line: Dictionary) -> void:
	_trigger_last[group] = _elapsed
	if _notice_blocked() or not _environment_ok():
		_pending = {"line": line, "age": 0.0}
		return
	_show_line(line)

# --- Line selection -------------------------------------------------------

func _choose_fork_line(safe_side: int, risky_side: int) -> Dictionary:
	var truthful := _rng.randf() < fork_truth_chance
	var side := safe_side if truthful else risky_side
	var line := _pick_line("fork", truthful)
	if line.is_empty():
		return {}
	var side_word := "left" if side == 0 else "right"
	var text := str(line["text"])
	text = text.replace("{side}", side_word)
	text = text.replace("{Side}", side_word.capitalize())
	line["text"] = text
	line["truthful"] = truthful
	line["side"] = side
	return line

func _pick_line(group: String, truthful: bool,
		obstacle_type: String = "") -> Dictionary:
	var entries: Array = _groups.get(group, [])
	if entries.is_empty():
		entries = FALLBACK_GROUPS.get(group, [])
	if entries.is_empty():
		return {}
	var exact: Array[Dictionary] = []
	var same_truth: Array[Dictionary] = []
	for entry in entries:
		if not entry is Dictionary:
			continue
		var entry_truth := bool(entry.get("truthful", false))
		if group == "obstacle" and not obstacle_type.is_empty() \
				and str(entry.get("obstacle_type", "")) == obstacle_type \
				and entry_truth == truthful:
			exact.append(entry)
		if entry_truth == truthful:
			same_truth.append(entry)
	var pool: Array = exact if not exact.is_empty() else same_truth
	if pool.is_empty():
		pool = entries
	var chosen: Dictionary = pool[_rng.randi_range(0, pool.size() - 1)]
	return chosen.duplicate(true)

# --- Presentation ---------------------------------------------------------

func _environment_ok() -> bool:
	if _main and _main.is_caught():
		return false
	if _shrine and _shrine.is_active():
		return false
	if _start_screen and _start_screen.visible:
		return false
	if _biome_complete and _biome_complete.visible:
		return false
	# The guided tutorial has its own prompts: no whispers on top of them.
	var tutorial := _main.get_node_or_null("Tutorial") if _main else null
	if tutorial and tutorial.has_method("is_prompting") \
			and bool(tutorial.call("is_prompting")):
		return false
	return true

func _notice_blocked() -> bool:
	return _hud != null and _hud.has_blocking_notice()

func _show_line(line: Dictionary) -> void:
	if _label == null:
		return
	if _hud and _hud.has_method("dismiss_trinket_reveal"):
		_hud.call("dismiss_trinket_reveal")
	_active = true
	_active_line = line
	_last_whisper_time = _elapsed
	_shown_count += 1
	if bool(line.get("truthful", false)):
		_shown_truthful += 1
	else:
		_shown_lies += 1
	_label.text = str(line.get("text", ""))
	_label.visible = true
	_label.modulate = Color(1, 1, 1, 0)
	_label.offset_left = _base_left
	_label.offset_right = _base_right
	_label.offset_top = _base_top
	_label.offset_bottom = _base_bottom
	_play_audio(str(line.get("audio", "")))
	if _whisper_tween and _whisper_tween.is_valid():
		_whisper_tween.kill()
	_whisper_tween = create_tween()
	_whisper_tween.tween_property(_label, "modulate:a", 1.0,
		display_fade_in)
	_whisper_tween.tween_interval(display_hold)
	_whisper_tween.tween_property(_label, "modulate:a", 0.0,
		display_fade_out)
	_whisper_tween.tween_callback(_finish_line)

func _update_visuals() -> void:
	if _label == null:
		return
	var wobble := sin(_elapsed * 3.0) * wobble_amount
	_label.offset_left = _base_left + wobble
	_label.offset_right = _base_right + wobble
	_label.offset_top = _base_top + sin(_elapsed * 3.7) * wobble_amount * 0.5
	_label.offset_bottom = _base_bottom + sin(_elapsed * 3.7) \
		* wobble_amount * 0.5
	var shimmer := 0.88 + 0.12 * sin(_elapsed * shimmer_speed)
	_label.add_theme_color_override("font_color", Color(
		whisper_color.r, whisper_color.g, whisper_color.b,
		whisper_opacity * shimmer))

func _finish_line() -> void:
	_active = false
	_active_line = {}
	if _label:
		_label.visible = false
		_label.offset_left = _base_left
		_label.offset_right = _base_right
		_label.offset_top = _base_top
		_label.offset_bottom = _base_bottom
	if _audio:
		_audio.stop()

func _hide_active() -> void:
	if _whisper_tween and _whisper_tween.is_valid():
		_whisper_tween.kill()
	_finish_line()
	_pending.clear()

func _play_audio(path: String) -> void:
	if _audio == null:
		return
	_audio.stop()
	_audio.stream = null
	if path.is_empty():
		return
	if not _audio_cache.has(path):
		var stream := load(path)
		if stream is AudioStream:
			_audio_cache[path] = stream
		else:
			if not _audio_warned.has(path):
				_audio_warned[path] = true
				push_warning("[Whispers] could not load audio: %s" % path)
			return
	_audio.stream = _audio_cache[path]
	_audio.play()

# --- Helpers / probe API --------------------------------------------------

func _all_obstacles() -> Array[Obstacle]:
	var result: Array[Obstacle] = []
	if _spawner:
		result.append_array(_spawner.get_spawned())
	if _section:
		result.append_array(_section.get_fixed_obstacles())
	return result

func get_active_text() -> String:
	return str(_active_line.get("text", ""))

func is_active() -> bool:
	return _active

func get_shown_count() -> int:
	return _shown_count

func get_truthful_count() -> int:
	return _shown_truthful

func get_lie_count() -> int:
	return _shown_lies

func debug_choose_fork(safe_side: int, risky_side: int) -> Dictionary:
	return _choose_fork_line(safe_side, risky_side)

func debug_try_fork(safe_side: int, risky_side: int) -> bool:
	if not _trigger_ready("fork", fork_cooldown):
		return false
	var line := _choose_fork_line(safe_side, risky_side)
	if line.is_empty():
		return false
	_commit_trigger("fork", line)
	return true

func debug_try_simple(group: String) -> bool:
	if not _trigger_ready(group, 0.0):
		return false
	var line := _pick_line(group, false)
	if line.is_empty():
		return false
	_commit_trigger(group, line)
	return true

func debug_advance_time(seconds: float) -> void:
	_elapsed += seconds

func debug_hide_active() -> void:
	_hide_active()

func debug_clear_pending() -> void:
	_pending.clear()

func debug_set_chance(group: String, value: float) -> void:
	match group:
		"fork":
			fork_chance = value
		"obstacle":
			obstacle_chance = value
		"low_stamina":
			low_stamina_chance = value
		"darkness":
			darkness_chance = value
		"stumble":
			stumble_chance = value
