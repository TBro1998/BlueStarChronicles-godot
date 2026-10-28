class_name VoxelMine
extends RefCounted
## What a pickaxe swing takes out of the world, and the block ledger the reducer settles.
##
## ## Why mining is not a separate command
##
## A pickaxe hit already travels through `melee`: the client sends an aim point, the server
## checks the sector, the reducer applies cooldowns and credits. Mining is the same swing
## with a different target, so this returns melee-shaped hits (`kind: "voxel"`) instead of
## inventing a second request, a second cooldown and a second result channel.
##
## ## Why the block, not the building
##
## A ruin used to be one row in `resources.ruins` worth two digs. The world holds thousands
## of ruin *blocks* under every footprint, so one counter per building could never describe
## what a player actually removed. The block is now the unit of account: the swing names a
## metre, the reducer pays that metre's `VoxelBlockCatalog.YIELD`, and the reserve counter
## stops being consulted at all. `resource_ledger.gd` says the same thing from the other
## side — see its note on `loose_scrap`.
##
## ## Why the primary hit gates the sweep
##
## A sector sweep alone would let a player mine through 3 m of rock, because every block in
## the cone is "in reach". So the swing casts the player's own view ray first: only the block
## the crosshair actually lands on, plus its immediate neighbours, is a candidate. That is
## also what makes the server's answer match what the client saw.

## Neighbourhood of the primary hit a single swing also breaks. One metre keeps a swing
## feeling like a tool rather than a laser: a 3x3 face comes off a wall, not a tunnel.
const SWING_RADIUS := 1

## Explicit preload rather than the global class name: this file is staged into the rules-only
## worker image, which has no editor class cache, so a `VoxelBlockCatalog` identifier there
## resolves to nothing and the whole worker fails to compile.
const VoxelBlockCatalog = preload("res://scripts/world/voxel/voxel_block_catalog.gd")

## The voxel surface this layer reads and edits (a `VoxelSurface` in the game, `null` in the
## rules worker). Typed as `RefCounted` on purpose: the reducer only ever calls `terrain`,
## `block_at()`, `covers()`, `stand_height()` and `refresh()` on it, and naming `VoxelSurface`
## here made the file depend on `voxel_surface.gd`, which pulls in `VoxelWorldNode` and with
## it the `zylann.voxel` extension — neither of which exists in the rules-only worker image.
## The worker stages this file for its `parse()`/`in_bounds()`/block table; a type annotation
## must not be the reason an entire image stops compiling.
var surface: RefCounted

func _init(source: RefCounted) -> void:
	surface = source

## Blocks one swing breaks, nearest first. `{}` when the crosshair lands on nothing
## diggable: air, water, a tree, or a block the terrain refuses to edit.
##
## Only blocks the *server* can see are returned, so a client cannot claim a target that is
## outside streaming, and the answer is derived from the world rather than from the aim point
## the client sent.
func swing(eye: Vector3, aim: Vector3, reach: float) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	if surface == null or surface.terrain == null:
		return found
	var direction := aim - eye
	if direction.length_squared() < 0.0001:
		return found
	var primary: Dictionary = surface.terrain.aim(eye, direction.normalized(), reach)
	if primary.is_empty():
		return found
	var centre: Vector3i = primary.position
	if not VoxelBlockCatalog.is_diggable(int(primary.block)):
		# The crosshair is on a trunk, a crop or scenery. Trees are chopped, not mined, and a
		# pickaxe must not quietly harvest them for a second reward.
		return found
	for dz in range(-SWING_RADIUS, SWING_RADIUS + 1):
		for dy in range(-SWING_RADIUS, SWING_RADIUS + 1):
			for dx in range(-SWING_RADIUS, SWING_RADIUS + 1):
				var at := centre + Vector3i(dx, dy, dz)
				var block: int = surface.block_at(at)
				if not VoxelBlockCatalog.is_diggable(block):
					continue
				if eye.distance_to(Vector3(at) + Vector3.ONE * 0.5) > reach + 0.5:
					continue
				found.append({"kind": "voxel", "id": _id(at), "block": block,
					"position": Vector3(at) + Vector3.ONE * 0.5})
	found.sort_custom(func(a: Dictionary, b: Dictionary):
		return eye.distance_squared_to(a.position) < eye.distance_squared_to(b.position))
	return found

## Ruin body metres within `radius` of a point, nearest first, whose yield fits in `room`
## cargo slots. A vehicle harvester's answer to "what can I bite from here".
##
## Scanned from the ground down because a ruin body starts two metres under the surface: the
## arm has to reach the volume, not the street. One column per horizontal metre inside the
## radius, and the first body block found in each column is that column's candidate, which
## keeps a 4.5 m arm to a few dozen column probes instead of a volume scan.
func nearest_body(center: Vector3, radius: float, room: int) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	if surface == null or surface.samples == null or room <= 0:
		return found
	var reach := ceili(radius)
	var ox := floori(center.x)
	var oz := floori(center.z)
	for dz in range(-reach, reach + 1):
		for dx in range(-reach, reach + 1):
			if Vector2(dx, dz).length() > radius:
				continue
			var x := ox + dx
			var z := oz + dz
			if not surface.covers(float(x) + 0.5, float(z) + 0.5):
				continue
			# The body sits under the soil skin, so start at the surface and walk down until a
			# ruin grade appears. Bounded by the deepest body the generator writes (12 m plus
			# the 2 m skin) rather than by the whole editable column.
			var top := floori(surface.stand_height(float(x) + 0.5, float(z) + 0.5))
			for y in range(top, top - MAX_BODY_SCAN, -1):
				var block: int = surface.block_at(Vector3i(x, y, z))
				if not VoxelBlockCatalog.is_ruin_body(block):
					continue
				var cost := 0
				for material in VoxelBlockCatalog.yield_of(block): cost += int(VoxelBlockCatalog.yield_of(block)[material])
				if cost > room:
					break
				var at := Vector3i(x, y, z)
				found.append({"kind": "voxel", "id": _id(at), "block": block,
					"position": Vector3(at) + Vector3.ONE * 0.5})
				break
	found.sort_custom(func(a: Dictionary, b: Dictionary):
		return center.distance_squared_to(a.position) < center.distance_squared_to(b.position))
	return found

## Deepest metre a ruin body may reach below one surface: `VoxelWorldGenerator` clamps the
## body depth to 12 m and starts it two metres down, so nothing salvageable sits deeper.
const MAX_BODY_SCAN := 15

## Parse a voxel id back into a metre. `{}` when the id is malformed or the block there is
## no longer diggable, which is how a replayed or stale target is refused.
func resolve(id: String) -> Dictionary:
	var at := parse(id)
	if at.x == INVALID and at.y == INVALID and at.z == INVALID:
		return {}
	if not surface.covers(float(at.x) + 0.5, float(at.z) + 0.5):
		return {}
	var block: int = surface.block_at(at)
	if not VoxelBlockCatalog.is_diggable(block):
		return {}
	return {"position": at, "block": block}

## Remove the blocks a settled swing broke, and report the edits so the session can record
## and broadcast them. Only called after the reducer committed: a rejected or retried
## command must not leave a hole in the world.
##
## Returns `[{position, block}]` where `block` is `AIR`, one entry per metre that actually
## changed. An entry that was already air is dropped, so a replay writes nothing.
func take(hits: Array) -> Array[Dictionary]:
	var edits: Array[Dictionary] = []
	var terrain: Variant = surface.terrain if surface != null else null
	if terrain == null:
		return edits
	var done := {}
	var centre := Vector3.ZERO
	var count := 0
	for hit: Dictionary in hits:
		if str(hit.get("kind", "")) != "voxel":
			continue
		var at := parse(str(hit.get("id", "")))
		if at.x == INVALID or done.has(at):
			continue
		done[at] = true
		# `dig` reads the block itself, so a metre somebody already removed reports {} and
		# no phantom edit is broadcast for it.
		var dug: Dictionary = terrain.dig(at)
		if dug.is_empty():
			continue
		# `dig` reports the edits it actually wrote: a packed ground value where it carved smooth
		# ground, a block id where it removed a placed block. Those are what peers must replay.
		for written: Dictionary in dug.get("edits", []):
			edits.append(written)
		centre += Vector3(at)
		count += 1
	# Invalidate only the columns the swing touched, not the whole cache: one swing changes
	# 27 metres at most, and throwing away a 4442-column grid for that costs a full rebuild.
	if count > 0:
		surface.refresh_area(centre / float(count), float(SWING_RADIUS) + 1.0)
	return edits

## Meter coordinates back to the wire id. Colon-separated like every other world id in this
## project, and three parts so it cannot be confused with a harvest target.
static func _id(at: Vector3i) -> String:
	return "%d:%d:%d" % [at.x, at.y, at.z]

## Sentinel for "this id does not name a metre". Chosen so a legitimate coordinate can never
## collide with it: the editable world spans well inside ±2^30.
const INVALID := -2147483648

static func parse(id: String) -> Vector3i:
	var parts := id.split(":")
	if parts.size() != 3:
		return Vector3i(INVALID, INVALID, INVALID)
	for part in parts:
		if not part.is_valid_int():
			return Vector3i(INVALID, INVALID, INVALID)
	return Vector3i(int(parts[0]), int(parts[1]), int(parts[2]))

## Whether a metre is inside the editable column of the world. The reducer has no terrain,
## so it bounds the coordinates itself with the same limits the generator writes within.
static func in_bounds(at: Vector3i) -> bool:
	if at.y < VoxelBlockCatalog.MIN_Y or at.y > VoxelBlockCatalog.SCAN_CEILING:
		return false
	return absi(at.x) < 1 << 22 and absi(at.z) < 1 << 22
