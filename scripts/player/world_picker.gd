extends RefCounted
## One physical query contract for terrain, blocking geometry and future targets.
## An empty hit stays empty; never silently project onto y=0.
const WORLD_AND_ACTORS := 3

static func ray(space: PhysicsDirectSpaceState3D, from: Vector3, to: Vector3, exclude: Array[RID] = [], mask: int = WORLD_AND_ACTORS) -> Dictionary:
	var query := PhysicsRayQueryParameters3D.create(from, to, mask, exclude)
	query.hit_from_inside = true
	return space.intersect_ray(query)

static func screen(camera: Camera3D, point: Vector2, exclude: Array[RID] = []) -> Dictionary:
	var origin := camera.project_ray_origin(point)
	return ray(camera.get_world_3d().direct_space_state, origin, origin + camera.project_ray_normal(point) * camera.far, exclude)

static func is_ground(hit: Dictionary) -> bool:
	var node: Node = hit.get("collider")
	while node != null:
		if node.name == "AuthoritativeGround" or node.is_in_group("planning_ground"): return true
		node = node.get_parent()
	return false
