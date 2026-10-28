extends ArenaActor
class_name BlockActor
var ground: GeographicTerrain
## Metre-resolution reads of the voxel world, so a body that leaves it can be put back on the
## surface it left. Optional: the arena prototype runs without a voxel world.
var surface: VoxelSurface
## Set once the actor is known to be below the world; the guard then re-seats it instead of
## trying to walk it back up. Cleared by the next tick that ends inside the world. Rollback
## state: a replayed tick has to see the flag its first pass saw, or the client re-seats where
## the server held (or the reverse) and every correction lands on a different answer.
var recovered := false

func _rollback_state() -> Array[String]:
	var state := super._rollback_state()
	state.append(":recovered")
	return state

func _rollback_tick(delta: float, tick: int, fresh: bool) -> void:
	var before := position
	super._rollback_tick(delta, tick, fresh)
	# Full immutable heightfield is ready before activation. Never step outside it.
	if ground == null:
		return
	var below := position.y < GeographicTerrain.BODY_FLOOR or not is_finite(position.y)
	if not below:
		if recovered: recovered = false
		# Reaching the edge is not leaving the world: hold the body inside on the axis it crossed
		# and keep it where physics put it. Re-seating here put the server's capsule at the OSM
		# grid height (its voxel `covers()` ends long before the block edge), which can sit inside
		# the voxel ground, and the body could then no longer move at all.
		if not ground.contains(position): _hold_inside()
		return
	velocity.x = 0.0
	velocity.z = 0.0
	# A body that left the world cannot be walked back into it, and the previous tick's
	# position is below the world too once gravity has had a frame to act. Re-seat it on the
	# surface under where it is, which is also the only answer that survives a dug column.
	if not recovered:
		recovered = true
		var seat := _seat_point(Vector3(before.x, 0.0, before.z))
		if not seat.is_empty():
			position = seat.position
			velocity = Vector3.ZERO
			jump_held = false
			return
	position = before
	velocity.y = maxf(velocity.y, 0.0)

## Planar extent `ground.contains()` accepts, as the exclusive upper corner in metres.
func _limit() -> Vector2:
	return Vector2(ground.size - Vector2i.ONE) * GeographicTerrain.SPACING

## Drops only the outward part of the planar step, so a body pushed diagonally into the edge
## keeps sliding along it. Inward motion always passes, which also walks a body that starts
## outside back in.
func _guard_bounds(delta: float) -> void:
	if ground == null:
		return
	var limit := _limit()
	var next_x := position.x + velocity.x * delta
	var next_z := position.z + velocity.z * delta
	if (velocity.x < 0.0 and next_x < 0.0) or (velocity.x > 0.0 and next_x >= limit.x):
		velocity.x = 0.0
	if (velocity.z < 0.0 and next_z < 0.0) or (velocity.z > 0.0 and next_z >= limit.y):
		velocity.z = 0.0

## Backstop for the little a collision slide can still push past the edge after the guard.
func _hold_inside() -> void:
	var limit := _limit()
	var inner := limit - Vector2.ONE * 0.001
	if position.x < 0.0 or position.x >= limit.x:
		position.x = clampf(position.x, 0.0, inner.x)
		velocity.x = 0.0
	if position.z < 0.0 or position.z >= limit.y:
		position.z = clampf(position.z, 0.0, inner.y)
		velocity.z = 0.0

## Water surface over the feet, read from the voxel world both ends share.
func _water_surface(feet: Vector3) -> float:
	if surface == null:
		return -INF
	return Swimming.surface_over(surface.block_at, feet)

## Feet-level placement for a column that is inside the block horizontally but has no usable
## height: the voxel surface wherever it is loaded, the OSM ground otherwise. Reports the
## capsule centre and leaves `y` absent when no column could be found at all.
##
## The OSM fallback differs by world. With voxels, an unloaded column has no collider, so the
## body only needs to land where the generator will put the natural surface (`surface_of` + 1);
## the OSM grid node is the wrong number there and, before the voxel read ignored the field
## radius, it put the server's capsule inside the voxel ground. Without voxels the grid node is
## exactly what `create_server_collision` collides, so it stays.
func _seat_point(at: Vector3) -> Dictionary:
	if not ground.contains(at):
		return {}
	var level := -INF
	if surface != null:
		level = surface.seat_height(at.x, at.z)
		if not is_finite(level) and ground.base != null:
			# The ground is a smooth surface now: the OSM height itself is where a body stands.
			level = VoxelWorldGenerator.column_height(ground.base, floori(at.x), floori(at.z))
	if not is_finite(level):
		level = ground.height_at_nearest(at.x, at.z)
	if not is_finite(level):
		return {}
	return {"position": Vector3(at.x, level + ArenaActor.CAPSULE_HALF, at.z)}
