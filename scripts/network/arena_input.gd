extends Node
class_name ArenaInput
## Only this node belongs to the client. Body/state remain server-owned.
var direction: Vector2 = Vector2.ZERO
var jump: bool = false
var command_tick: int = -1
var automated: bool = false
var start_tick: int = 0

func _ready() -> void:
	NetworkTime.before_tick.connect(_gather)

func _exit_tree() -> void:
	if NetworkTime.before_tick.is_connected(_gather):
		NetworkTime.before_tick.disconnect(_gather)

func _gather(_delta: float, tick: int) -> void:
	if not is_multiplayer_authority():
		return
	command_tick = tick + NetworkRollback.input_delay
	jump = false
	direction = Vector2.ZERO
	if automated:
		var seconds := float(tick - start_tick) / NetworkTime.tickrate
		if seconds >= 1.0 and seconds < 4.0:
			direction = Vector2.RIGHT
			jump = seconds >= 1.5 and seconds < 1.7
		elif seconds >= 4.0 and seconds < 5.0:
			direction = Vector2.LEFT
		elif seconds >= 6.0 and seconds < 6.5:
			direction = Vector2(100.0, 0.0)
		elif seconds >= 6.5 and seconds < 7.0:
			direction = Vector2(NAN, 0.0)
		elif seconds >= 7.0 and seconds < 7.5:
			direction = Vector2.RIGHT
			command_tick += 1000
		elif seconds >= 7.5 and seconds < 8.0:
			direction = Vector2.RIGHT
			command_tick -= 30
	else:
		direction = Vector2(float(Input.is_physical_key_pressed(KEY_D)) - float(Input.is_physical_key_pressed(KEY_A)), float(Input.is_physical_key_pressed(KEY_S)) - float(Input.is_physical_key_pressed(KEY_W))).limit_length()
		jump = Input.is_physical_key_pressed(KEY_SPACE)
