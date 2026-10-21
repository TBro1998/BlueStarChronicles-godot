extends CharacterBody3D

const Pointer = preload("res://scripts/player/pointer_authority.gd")
const WALK_SPEED := 4.5
const RUN_SPEED := 7.5
const JUMP_SPEED := 5.5
const MOUSE_SENSITIVITY := 0.003

var camera_pitch := deg_to_rad(-8.0)
var orbit_rotation := Vector3(camera_pitch, deg_to_rad(-65), 0)
var camera: Camera3D
var model: Node3D
var spawn_position := Vector3(5, 0.1, 11)

func _ready() -> void:
	collision_layer = 2
	collision_mask = 1
	var collider := CollisionShape3D.new()
	var capsule := CapsuleShape3D.new()
	capsule.radius = 0.3
	capsule.height = 1.8
	collider.shape = capsule
	collider.position.y = 0.9
	add_child(collider)
	model = Node3D.new()
	add_child(model)
	var body := MeshInstance3D.new()
	var mesh := CapsuleMesh.new()
	mesh.radius = 0.3
	mesh.height = 1.8
	body.mesh = mesh
	body.position.y = 0.9
	var material := StandardMaterial3D.new()
	material.albedo_color = Color("f2cf72")
	body.material_override = material
	model.add_child(body)
	var visor := MeshInstance3D.new()
	var visor_mesh := BoxMesh.new()
	visor_mesh.size = Vector3(0.4, 0.18, 0.12)
	visor.mesh = visor_mesh
	visor.position = Vector3(0, 1.48, -0.28)
	var visor_material := StandardMaterial3D.new()
	visor_material.albedo_color = Color("263b45")
	visor.material_override = visor_material
	model.add_child(visor)
	# The avatar remains available for collisions and third-person fallback, but
	# is hidden from the first-person view to avoid seeing the player capsule.
	model.visible = false
	rotation.y = orbit_rotation.y
	camera = Camera3D.new()
	camera.position = Vector3(0, 1.55, 0)
	camera.rotation.x = camera_pitch
	camera.fov = 70
	camera.near = 0.1
	add_child(camera)
	camera.current = true

func _unhandled_input(event: InputEvent) -> void:
	var pointer := Pointer.resolve(get_tree())
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_RIGHT:
			# Held-to-aim: the press claims, the release drops. The authority refuses the
			# claim while the window is unfocused, which is what keeps a right click in
			# another application from locking this one's pointer.
			if event.pressed: pointer.acquire(self)
			else: pointer.release(self)
	elif event is InputEventMouseMotion and pointer.held_by(self) \
			and Rect2(Vector2.ZERO, get_viewport().get_visible_rect().size).has_point(event.position):
		orbit_rotation.y -= event.relative.x * MOUSE_SENSITIVITY
		orbit_rotation.x = clampf(orbit_rotation.x - event.relative.y * MOUSE_SENSITIVITY, deg_to_rad(-80), deg_to_rad(75))
		rotation.y = orbit_rotation.y
		camera.rotation.x = orbit_rotation.x
	elif event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		pointer.release(self)

func movement_direction(input_vector: Vector2) -> Vector3:
	return Basis(Vector3.UP, orbit_rotation.y) * Vector3(input_vector.x, 0, input_vector.y).limit_length()

func _physics_process(delta: float) -> void:
	var input_vector := Vector2.ZERO
	var focused := get_viewport().gui_get_focus_owner()
	if DisplayServer.window_is_focused() and not (focused is LineEdit or focused is TextEdit):
		input_vector = Vector2(
			float(Input.is_physical_key_pressed(KEY_D)) - float(Input.is_physical_key_pressed(KEY_A)),
			float(Input.is_physical_key_pressed(KEY_S)) - float(Input.is_physical_key_pressed(KEY_W)))
		if is_on_floor() and Input.is_physical_key_pressed(KEY_SPACE):
			velocity.y = JUMP_SPEED
	var direction := movement_direction(input_vector)
	var speed := RUN_SPEED if Input.is_physical_key_pressed(KEY_SHIFT) else WALK_SPEED
	velocity.x = direction.x * speed
	velocity.z = direction.z * speed
	if not is_on_floor():
		velocity += get_gravity() * delta
	if direction.length_squared() > 0.01:
		rotation.y = orbit_rotation.y
	move_and_slide()
	if position.y < -8:
		position = spawn_position
		velocity = Vector3.ZERO

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_EXIT_TREE:
		Pointer.resolve(get_tree()).release(self)
