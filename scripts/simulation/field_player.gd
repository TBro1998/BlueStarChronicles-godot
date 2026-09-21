extends CharacterBody3D

const WALK_SPEED := 4.5
const RUN_SPEED := 7.5
const JUMP_SPEED := 5.5
const MOUSE_SENSITIVITY := 0.003

var phantom: PhantomCamera3D
var orbit_rotation := Vector3(deg_to_rad(-18), deg_to_rad(-65), 0)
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
	camera = Camera3D.new()
	camera.top_level = true
	camera.fov = 70
	camera.near = 0.1
	add_child(camera)
	camera.current = true
	camera.add_child(PhantomCameraHost.new())
	phantom = PhantomCamera3D.new()
	phantom.follow_mode = PhantomCamera3D.FollowMode.THIRD_PERSON
	phantom.follow_target = self
	phantom.follow_offset = Vector3(0, 1.5, 0)
	phantom.spring_length = 5.0
	phantom.collision_mask = 1
	var camera_shape := SphereShape3D.new()
	camera_shape.radius = 0.2
	phantom.shape = camera_shape
	phantom.margin = 0.15
	phantom.rotation = orbit_rotation
	add_child(phantom)

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_RIGHT:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if event.pressed else Input.MOUSE_MODE_VISIBLE
		elif event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_UP:
			phantom.spring_length = clampf(phantom.spring_length - 0.5, 2.0, 9.0)
		elif event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			phantom.spring_length = clampf(phantom.spring_length + 0.5, 2.0, 9.0)
	elif event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		orbit_rotation.y -= event.relative.x * MOUSE_SENSITIVITY
		orbit_rotation.x = clampf(orbit_rotation.x - event.relative.y * MOUSE_SENSITIVITY, deg_to_rad(-65), deg_to_rad(15))
		phantom.set_third_person_rotation(orbit_rotation)
	elif event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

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
		model.rotation.y = lerp_angle(model.rotation.y, atan2(-direction.x, -direction.z), 1.0 - exp(-12.0 * delta))
	move_and_slide()
	if position.y < -8:
		position = spawn_position
		velocity = Vector3.ZERO

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_EXIT_TREE:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
