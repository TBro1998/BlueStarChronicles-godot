class_name PreviewObserver
extends CharacterBody3D

var samples: WorldSamples
var camera: Camera3D
var viewer: VoxelViewer
var walking := false
var collision_wait := false
var last_safe := Vector3.ZERO
var landed := false

func _ready() -> void:
	collision_layer = 2
	collision_mask = 1
	var shape := CollisionShape3D.new()
	var capsule := CapsuleShape3D.new()
	capsule.radius = 0.35
	capsule.height = 1.8
	shape.shape = capsule
	shape.position.y = 0.9
	add_child(shape)
	camera = Camera3D.new()
	camera.position.y = 1.65
	camera.far = 10000.0
	camera.near = 0.1
	add_child(camera)
	camera.current = true
	viewer = VoxelViewer.new()
	viewer.view_distance = 768
	viewer.view_distance_vertical_ratio = 0.25
	viewer.requires_collisions = true
	add_child(viewer)

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if event.pressed else Input.MOUSE_MODE_VISIBLE
	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		rotate_y(-event.relative.x * 0.0025)
		camera.rotation.x = clampf(camera.rotation.x - event.relative.y * 0.0025, -1.5, 1.5)

func floor_hit(point: Vector3) -> Dictionary:
	var ground := samples.ground_at(point.x, point.z)
	var query := PhysicsRayQueryParameters3D.create(Vector3(point.x, ground + 16.0, point.z), Vector3(point.x, ground - 16.0, point.z), 1)
	return get_world_3d().direct_space_state.intersect_ray(query)

func set_flying() -> void:
	walking = false
	velocity = Vector3.ZERO
	landed = false

func try_walk() -> bool:
	if samples == null:
		return false
	var column := samples.water_column_at(position.x, position.z)
	if column.x < 1.0:
		return false
	var hit := floor_hit(position)
	if hit.is_empty() or absf(hit.position.y - column.z) > 2.0:
		return false
	position.y = hit.position.y + 0.25
	velocity = Vector3.ZERO
	walking = true
	landed = false
	last_safe = position
	return true

func _physics_process(delta: float) -> void:
	if samples == null:
		return
	viewer.position.y = samples.ground_at(position.x, position.z) - position.y
	var input := Vector2(float(Input.is_physical_key_pressed(KEY_D)) - float(Input.is_physical_key_pressed(KEY_A)), float(Input.is_physical_key_pressed(KEY_S)) - float(Input.is_physical_key_pressed(KEY_W)))
	if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
		input = Vector2.ZERO
	var direction := (camera.global_basis * Vector3(input.x, 0.0, input.y)).normalized()
	if walking:
		direction.y = 0.0
		direction = direction.normalized()
		var next := position + direction * 6.0 * delta
		var hit := floor_hit(next)
		collision_wait = hit.is_empty() or absf(hit.position.y - samples.ground_at(next.x, next.z)) > 2.0
		if collision_wait:
			velocity = Vector3.ZERO
			return
		velocity.x = direction.x * 6.0
		velocity.z = direction.z * 6.0
		velocity.y -= 20.0 * delta
		if is_on_floor():
			last_safe = position
			landed = true
			if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED and Input.is_physical_key_pressed(KEY_SPACE):
				velocity.y = 7.0
		move_and_slide()
	else:
		if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
			direction.y += float(Input.is_physical_key_pressed(KEY_E)) - float(Input.is_physical_key_pressed(KEY_Q))
		position += direction * (240.0 if Input.is_physical_key_pressed(KEY_SHIFT) else 65.0) * delta
	position.x = clampf(position.x, 2.0, samples.extent_m.x - 2.0)
	position.z = clampf(position.z, 2.0, samples.extent_m.y - 2.0)
	if not walking:
		position.y = clampf(position.y, -80.0, 2400.0)
