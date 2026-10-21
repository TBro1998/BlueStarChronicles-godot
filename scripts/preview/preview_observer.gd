class_name PreviewObserver
extends CharacterBody3D
## Free-flying / walking camera over the voxel world.
##
## `floor_hit()` used to raycast a Terrain3D heightfield and compare the hit against the OSM
## elevation. Neither exists on this path any more: the ground is 1 m blocks, so the surface
## question is answered by `VoxelSurface` and the collision question by a physics ray against
## the voxel terrain's own collider. Those are two different answers on purpose — the surface
## says where the block top is, the collider says what the character can actually stand on,
## and a preview that treated them as one would miss exactly the desync worth finding.

var samples: WorldSamples
var camera: Camera3D
## Voxel terrain. Kept separate from `surface` because walking needs the physics collider and
## flying needs the streaming node moved.
const Pointer = preload("res://scripts/player/pointer_authority.gd")
var solid: VoxelWorldNode
var surface: VoxelSurface
## Optional heightfield, for the paths that still run one: the local field laboratory
## (`field_terrain_site.gd`) and its tests build a Terrain3D server collider with no voxel
## world attached. When both are present the voxel surface wins, because that is the world a
## player stands on in the session; this is a fallback for local experiments, not a second
## surface in the game.
var ground: GeographicTerrain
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

func _input(event: InputEvent) -> void:
	var pointer := Pointer.resolve(get_tree())
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_LEFT or event.button_index == MOUSE_BUTTON_RIGHT:
			# A preview that captured on any click used to steal the pointer from whatever
			# scene was actually in front, so panels and other windows now win.
			if get_viewport().gui_get_hovered_control() != null: return
			pointer.acquire(self)
	elif event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		pointer.release(self)
	elif event is InputEventMouseMotion and pointer.held_by(self) \
			and Rect2(Vector2.ZERO, get_viewport().get_visible_rect().size).has_point(event.position):
		rotate_y(-event.relative.x * 0.0025)
		camera.rotation.x = clampf(camera.rotation.x - event.relative.y * 0.0025, -1.5, 1.5)

## Physics ray down the column, in world space. Two sources, in the order the game trusts them:
## the voxel surface when one is bound, the heightfield otherwise.
##
## The voxel ray starts above the tallest thing the block can hold rather than above the OSM
## surface, because a crown or a placed wall can sit several metres over the ground the
## heightfield used to report.
func floor_hit(point: Vector3) -> Dictionary:
	if samples == null or not inside(point):
		return {}
	if surface != null and solid != null:
		var top := maxf(samples.ground_at(point.x, point.z), surface.stand_height(point.x, point.z))
		var voxel_query := PhysicsRayQueryParameters3D.create(
			Vector3(point.x, top + 12.0, point.z), Vector3(point.x, top - 40.0, point.z), 1)
		return get_world_3d().direct_space_state.intersect_ray(voxel_query)
	if ground == null or not ground.contains(point):
		return {}
	var level := samples.ground_at(point.x, point.z)
	var query := PhysicsRayQueryParameters3D.create(Vector3(point.x, level + 16.0, point.z), Vector3(point.x, level - 16.0, point.z), 1)
	return get_world_3d().direct_space_state.intersect_ray(query)

## Inside the block's horizontal extent. `GeographicTerrain.contains()` used to answer this;
## it is a property of the data, not of the renderer, so it is asked of `samples` now.
func inside(point: Vector3) -> bool:
	return samples != null and point.x >= 0.0 and point.z >= 0.0 \
		and point.x < samples.extent_m.x and point.z < samples.extent_m.y

func set_flying() -> void:
	walking = false
	velocity = Vector3.ZERO
	landed = false

## Ground level this body may stand at: the voxel surface when the world is voxels, the road
## elevation of the OSM data otherwise. A dug column is legitimately lower than the map, so the
## voxel answer has to win wherever it exists.
func walk_level() -> float:
	if surface != null:
		return surface.stand_height(position.x, position.z)
	return samples.ground_at(position.x, position.z) if samples != null else 0.0

func try_walk() -> bool:
	if samples == null:
		return false
	var column := samples.water_column_at(position.x, position.z)
	if column.x < 1.0:
		return false
	if surface != null and not is_finite(surface.height_at(position.x, position.z)):
		return false
	var hit := floor_hit(position)
	if hit.is_empty() or absf(hit.position.y - walk_level()) > 2.0:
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
	var input := Vector2(float(Input.is_physical_key_pressed(KEY_D)) - float(Input.is_physical_key_pressed(KEY_A)), float(Input.is_physical_key_pressed(KEY_S)) - float(Input.is_physical_key_pressed(KEY_W)))
	if pointer_engaged():
		input = Vector2.ZERO
	var direction := (camera.global_basis * Vector3(input.x, 0.0, input.y)).normalized()
	if walking:
		direction.y = 0.0
		direction = direction.normalized()
		var next := position + direction * 6.0 * delta
		# Stop before the streamed edge rather than walking into it: past the radius there is
		# no collider, so the character would fall through ground that exists on the map.
		var hit := floor_hit(next)
		collision_wait = hit.is_empty() or (surface != null and not surface.covers(next.x, next.z))
		if collision_wait:
			velocity = Vector3.ZERO
			return
		velocity.x = direction.x * 6.0
		velocity.z = direction.z * 6.0
		velocity.y -= 20.0 * delta
		if is_on_floor():
			last_safe = position
			landed = true
			if pointer_engaged() and Input.is_physical_key_pressed(KEY_SPACE):
				velocity.y = 7.0
		move_and_slide()
	else:
		if pointer_engaged():
			direction.y += float(Input.is_physical_key_pressed(KEY_E)) - float(Input.is_physical_key_pressed(KEY_Q))
		position += direction * (240.0 if Input.is_physical_key_pressed(KEY_SHIFT) else 65.0) * delta
	position.x = clampf(position.x, 2.0, samples.extent_m.x - 8.0)
	position.z = clampf(position.z, 2.0, samples.extent_m.y - 8.0)
	if not walking:
		position.y = clampf(position.y, -80.0, 2400.0)

## The pointer this observer owns. Movement, jump and vertical fly are keyed to the captured
## state rather than to raw physical key reads, so a preview that lost its claim to another
## window cannot be flown with keys the player is pressing there.
func pointer_engaged() -> bool:
	return Pointer.resolve(get_tree()).held_by(self)

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_EXIT_TREE:
		Pointer.resolve(get_tree()).release(self)
