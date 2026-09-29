extends Node
class_name ArenaInput
## Only this node belongs to the client. Body/state remain server-owned.
var direction: Vector2 = Vector2.ZERO
var jump: bool = false
var sprint: bool = false
var command_tick: int = -1
var automated: bool = false
var start_tick: int = 0
# Optional local presentation router. Not synchronized; ignored for remote actors.
var manual_source: Callable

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
	sprint = false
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
	elif manual_source.is_valid():
		var intent: Dictionary = manual_source.call()
		direction = intent.direction
		jump = intent.jump
		sprint = intent.get("sprint", false)
	else:
		var raw := Vector2(float(Input.is_physical_key_pressed(KEY_D)) - float(Input.is_physical_key_pressed(KEY_A)), float(Input.is_physical_key_pressed(KEY_S)) - float(Input.is_physical_key_pressed(KEY_W))).limit_length()
		var view_camera := get_viewport().get_camera_3d()
		if view_camera != null:
			var world_direction := Vector3(raw.x, 0.0, raw.y).rotated(Vector3.UP, view_camera.global_rotation.y)
			direction = Vector2(world_direction.x, world_direction.z)
		else:
			direction = raw
		jump = Input.is_physical_key_pressed(KEY_SPACE)
		sprint = Input.is_physical_key_pressed(KEY_SHIFT)
