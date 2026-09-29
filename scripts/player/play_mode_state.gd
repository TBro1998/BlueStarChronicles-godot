extends RefCounted
## Local intent only. Never part of rollback state or a gameplay authority.
signal changed(mode: int)
enum Mode { ACTION, BUILD, MANAGE }
const MOVEMENT_KEYS := [KEY_W, KEY_A, KEY_S, KEY_D, KEY_SPACE, KEY_SHIFT]
var mode: int = Mode.ACTION
var focused := true
var available := false
var held: Dictionary = {}
# Keys cleared while physically held must be released before reuse.
var suppressed: Dictionary = {}

func clear() -> void:
	for key in held: suppressed[key] = true
	held.clear()

func set_mode(value: int) -> void:
	if value not in [Mode.ACTION, Mode.BUILD, Mode.MANAGE] or value == mode: return
	clear()
	mode = value
	changed.emit(mode)

func set_available(value: bool) -> void:
	if available == value: return
	clear()
	available = value

func set_focused(value: bool) -> void:
	clear()
	focused = value

func key_event(key: int, pressed: bool, echo: bool = false) -> void:
	if not pressed:
		held.erase(key)
		suppressed.erase(key)
	elif not echo and not suppressed.has(key) and focused and available:
		held[key] = true

func reconcile_released_keys() -> void:
	# Releases can occur in another OS window and never reach _input.
	for key in suppressed.keys():
		if not Input.is_physical_key_pressed(key): suppressed.erase(key)

func movement(yaw: float) -> Dictionary:
	if mode != Mode.ACTION or not focused or not available:
		return {"direction": Vector2.ZERO, "jump": false, "sprint": false}
	var raw := Vector2(float(held.has(KEY_D)) - float(held.has(KEY_A)), float(held.has(KEY_S)) - float(held.has(KEY_W))).limit_length()
	var world := Vector3(raw.x, 0, raw.y).rotated(Vector3.UP, yaw)
	return {"direction": Vector2(world.x, world.z), "jump": held.has(KEY_SPACE), "sprint": held.has(KEY_SHIFT)}

func pan_direction() -> Vector2:
	if mode == Mode.ACTION or not focused or not available: return Vector2.ZERO
	return Vector2(float(held.has(KEY_RIGHT)) - float(held.has(KEY_LEFT)), float(held.has(KEY_DOWN)) - float(held.has(KEY_UP))).limit_length()
