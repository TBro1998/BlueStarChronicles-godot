extends ArenaActor
class_name BlockActor
var ground: GeographicTerrain
## Metre-resolution reads of the voxel world, so a body that leaves it can be put back on the
## surface it left. Optional: the arena prototype runs without a voxel world.
var surface: VoxelSurface
## Set once the actor is known to be below the world; the guard then re-seats it instead of
## trying to walk it back up. Cleared by the next successful re-seat.
var recovered := false

func _rollback_tick(delta: float, tick: int, fresh: bool) -> void:
	var before := position
	super._rollback_tick(delta, tick, fresh)
	# Full immutable heightfield is ready before activation. Never step outside it.
	if ground == null:
		return
	var planar := ground.contains(position)
	var below := position.y < GeographicTerrain.BODY_FLOOR or not is_finite(position.y)
	if planar and not below:
		if recovered: recovered = false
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

## Water surface over the feet, read from the voxel world both ends share.
func _water_surface(feet: Vector3) -> float:
	if surface == null:
		return -INF
	return Swimming.surface_over(surface.block_at, feet)

## Feet-level placement for a column that is inside the block horizontally but has no usable
## height: the voxel surface where streaming covers it, the OSM ground otherwise. Reports the
## capsule centre and leaves `y` absent when no column could be found at all.
func _seat_point(at: Vector3) -> Dictionary:
	if not ground.contains(at):
		return {}
	var level := -INF
	if surface != null:
		level = surface.height_at(at.x, at.z)
	if not is_finite(level):
		level = ground.height_at_nearest(at.x, at.z)
	if not is_finite(level):
		return {}
	return {"position": Vector3(at.x, level + ArenaActor.CAPSULE_HALF, at.z)}
