class_name GameHost
extends Node3D
## Narrow public surface the content systems use to talk to the game.
##
## Obstacles and spawners must never read controller internals. This base class
## declares only the queries and hooks they need; MainGame implements them. It
## exists so those scripts can hold a typed reference without a cyclic class
## dependency on the full controller.

func get_step_count() -> int:
	return 0

func is_caught() -> bool:
	return false

func get_elapsed_time() -> float:
	return 0.0

func get_state() -> int:
	return 0

func get_last_foot() -> int:
	return -1

func is_big_step() -> bool:
	return false

func interrupt_step_now() -> bool:
	return false

func allow_any_foot_once() -> void:
	pass

func force_stumble(_foot: int) -> void:
	pass

func get_lane() -> int:
	return 1

func get_current_lane() -> int:
	return 1

func lane_offset(_lane: int) -> float:
	return 0.0

func is_holding() -> bool:
	return false

func is_left_held() -> bool:
	return false

func is_right_held() -> bool:
	return false

func is_bracing() -> bool:
	return false

func is_striding_over(_step: int) -> bool:
	return false

func is_step_wet(_step: int) -> bool:
	return false

func is_shrine_active() -> bool:
	return false

func can_step() -> bool:
	return false

func get_hold_needed() -> float:
	return 0.0

func begin_hold_cue(_foot: int) -> void:
	pass

func end_hold_cue(_reset_foot: bool = true) -> void:
	pass

func update_hold_charge(_foot: int, _hold_time: float) -> void:
	pass

func request_step(_foot: int, _wants_big_step: bool = false) -> void:
	pass

## _hit_kind / _hit_from: what hit the player and where it came from (see
## HitFeedback); obstacles pass hit_name() / hit_source().
func apply_hit(_steps_back: int, _stamina_loss: float,
		_ignore_iron_shell: bool = false, _hit_kind: String = "",
		_hit_from: Vector3 = Vector3.INF) -> void:
	pass

func apply_hit_at_step(_step: int, _steps_back: int, _stamina_loss: float,
		_ignore_iron_shell: bool = false, _hit_kind: String = "",
		_hit_from: Vector3 = Vector3.INF) -> void:
	pass

## A missing-stair fall. Goes through the trinket gap effect before the normal
## iron-shell-ignoring hit path.
func apply_gap_fall(_steps_back: int, _stamina_loss: float) -> void:
	pass

func set_hazard_shake(_strength: float) -> void:
	pass

func set_wind_debug_state(_state: String) -> void:
	pass

func move_to_lane_nearest(_world_x: float) -> void:
	pass

func request_debug_refresh() -> void:
	pass

func press_foot(_foot: int) -> void:
	pass

func release_foot(_foot: int) -> void:
	pass

func restart_after_caught() -> void:
	pass

func debug_teleport(_target_step: int, _shrine_slot: int) -> void:
	pass
