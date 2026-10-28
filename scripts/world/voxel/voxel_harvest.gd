class_name VoxelHarvest
extends RefCounted
## The harvestable part of the 1 m voxel world: which tree or crop a
## `kind:tile_x:tile_z:index` id names, whether it still stands, and what felling it removes.
## Replaces `harvest_resources.gd`, which answered the same question from a separate
## MultiMesh layer that did not exist in the world at all.
##
## ## The id grammar did not change
##
## A harvest target is still `kind:tile_x:tile_z:index`, still four integer parts, still
## `tree` or `crop`. The dedicated server validates that grammar, caps tree hits at three and
## crop hits at one, and credits the final hit only; restarting that contract to carry raw
## voxel coordinates would mean a new Go validator and a protocol change for nothing. What
## changed is where the index points: it names a metre column inside the tile instead of a
## draw call inside a MultiMesh.
##
## ## Tree index
##
## Trees are decided on a global 8 m cell (`VoxelWorldGenerator.TREE_CELL`) so a trunk that
## straddles a chunk border is generated identically by both neighbours. A 24 m tile is
## exactly three cells per side and a jittered trunk never leaves its own cell, so index
## `0..8` is that cell's row-major position inside the tile. A tree id therefore survives a
## reload, a regenerate and a teleport.
##
## ## Crop index
##
## Crops are per-metre and a tile holds 576 metres, so index is the metre column itself:
## `(local_x * TILE) + local_z`.
##
## ## Felling follows the counter, not a second protocol
##
## A tree keeps standing for all three chops and disappears on the last one, which is what
## the reducer's hit counter already means (`resources.harvested[id]`). Both sides therefore
## derive the same felling from the same number: `reconcile()` walks the counters and removes
## the blocks for everything that reached its limit. The dedicated server runs it after the
## accepted command, the client runs it on every `resident_view`, and a rejoin replays it
## from the counters — no dedicated RPC, and no way for the two ends to disagree, because
## neither end is told what to delete. Free-form digging is a separate problem (item 3) and
## this does not pretend to solve it.

## Metres per harvest tile. Unchanged from the layer this replaced, so an id captured before
## the voxel world still parses and still names the same cell.
const TILE := 24.0
## Tree cells per tile side: 24 m / 8 m.
const TREE_CELLS := 3
## Trunk metres a tree may be tall (`VoxelBlockCatalog.trunk_height` returns 4..7). Bounds
## the scan so a corrupt column cannot walk the world.
const MAX_TRUNK := 8
## Canopy radius the generator writes around a trunk. Only metres inside this are cleared, so
## felling one tree cannot take a neighbour's leaves with it.
const CANOPY := 2

var surface: VoxelSurface
## Resource the felling of each kind pays out. Must match `voxel_block_catalog.gd` and the
## reducer's table; declared here only so the two are easy to compare side by side.
const KIND_YIELD := {"tree": "wood", "crop": "wheat"}
## Ids this harness has already felled, so `reconcile()` costs one dictionary hit per view
## instead of a world scan per view.
var _felled: Dictionary = {}

func _init(source: VoxelSurface) -> void:
	surface = source

## Decode one id into the metre column it names. `{}` when the id is malformed, when nothing
## harvestable stands there any more, or when the committed counters already exhausted it.
## Returns `{id, kind, position, blocks, canopy}`.
func resolve(id: String, counters: Dictionary = {}) -> Dictionary:
	if surface == null:
		return {}
	var parts := id.split(":")
	if parts.size() != 4 or parts[0] not in ["tree", "crop"]:
		return {}
	for index in range(1, 4):
		if not parts[index].is_valid_int():
			return {}
	if exhausted(id, parts[0], counters):
		return {}
	var tile := Vector2i(int(parts[1]), int(parts[2]))
	var slot := int(parts[3])
	var entry := _tree(tile, slot) if parts[0] == "tree" else _crop(tile, slot)
	if entry.is_empty() or str(entry.id) != id:
		return {}
	return entry

## Whether the id still stands in the world. Authority asks this before accepting a harvest,
## so a stale click on a stump is answered by the blocks rather than by a counter.
func standing(id: String, counters: Dictionary = {}) -> bool:
	return not resolve(id, counters).is_empty()

## Remove everything one fully harvested target consists of. Idempotent: the blocks are gone
## after the first call and every later call is a failed lookup, so replaying a reload is
## free. Resources are *not* credited here — the reducer owns the payout table the dedicated
## server validates, and crediting twice is the bug this split exists to prevent.
##
## Returns how many metres changed, which is what a caller logs; the credit decision stays in
## `industry_authority.gd`.
func fell(id: String) -> int:
	if _felled.has(id):
		return 0
	var entry := resolve(id)

	if entry.is_empty():
		# Already gone, or never existed. Marking it stops a repeated scan on every view.
		_felled[id] = true
		return 0
	var editor := _tool()
	var changed := 0
	for at: Vector3i in entry.blocks:
		if clear_block(editor, at):
			changed += 1
	for at: Vector3i in entry.canopy:
		if clear_block(editor, at):
			changed += 1
	if entry.kind == "tree":
		stump(editor, entry.blocks[entry.blocks.size() - 1])
	_felled[id] = true
	# A felled tree changes one trunk column and the metres around it, not the whole field.
	surface.refresh_area(entry.position, float(CANOPY) + 1.0)
	return changed

## Fell every target the counters have exhausted. Both ends call this: the server after an
## accepted command, the client on each `resident_view`. A counter that is already at its
## limit but whose blocks are still present means this end is behind — for example a peer that
## just joined — so the loop is the catch-up path as well as the fast path.
func reconcile(counters: Dictionary) -> int:
	var changed := 0
	for id: String in counters:
		if _felled.has(id):
			continue
		var parts := id.split(":")
		if parts.size() != 4 or parts[0] not in ["tree", "crop"]:
			continue
		if exhausted(id, parts[0], counters):
			changed += fell(id)
	return changed

## Harvestable targets within `radius` metres, nearest first. `kind` narrows to `tree` or
## `crop`; `""` scans both. The melee sweep and the vehicle harvester both need this, and both
## need it to agree with what is on screen, which is why it reads blocks and not a parallel RNG.
func targets(center: Vector3, radius: float, kind := "", counters: Dictionary = {}) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	if surface == null or not surface.covers(center.x, center.z):
		return found
	if kind != "crop":
		var reach := ceili(radius / float(VoxelWorldGenerator.TREE_CELL)) + 1
		var home := Vector2i(floori(center.x / VoxelWorldGenerator.TREE_CELL),
			floori(center.z / VoxelWorldGenerator.TREE_CELL))
		for gz in range(home.y - reach, home.y + reach + 1):
			for gx in range(home.x - reach, home.x + reach + 1):
				var entry := _tree_cell(Vector2i(gx, gz))
				if entry.is_empty() or center.distance_to(entry.position) > radius:
					continue
				if exhausted(str(entry.id), "tree", counters):
					continue
				found.append(entry)
	if kind != "tree":
		var span := ceili(radius)
		var ox := floori(center.x)
		var oz := floori(center.z)
		for z in range(oz - span, oz + span + 1):
			for x in range(ox - span, ox + span + 1):
				if Vector2(x - ox, z - oz).length() > radius:
					continue
				var entry := _crop_at(Vector2i(x, z))
				if entry.is_empty() or exhausted(str(entry.id), "crop", counters):
					continue
				found.append(entry)
	found.sort_custom(func(a: Dictionary, b: Dictionary):
		return center.distance_squared_to(a.position) < center.distance_squared_to(b.position))
	return found

## Hits already recorded against an id compared against its limit: three for a tree, one for
## a crop. Exposed so no caller redeclares the numbers the reducer and the Go validator use.
func exhausted(id: String, kind: String, counters: Dictionary) -> bool:
	return int(counters.get(id, 0)) >= limit(kind)

func limit(kind: String) -> int:
	return 3 if kind == "tree" else 1

## Forget the "already felled" bookkeeping. Only a test or a world swap needs this: the world
## itself remembers, because the blocks are gone from the archive.
func reset() -> void:
	_felled.clear()

## One tree inside a tile, addressed by its row-major cell slot.
func _tree(tile: Vector2i, slot: int) -> Dictionary:
	if slot < 0 or slot >= TREE_CELLS * TREE_CELLS:
		return {}
	# A 24 m tile is exactly 3 x 3 tree cells and every tile origin is a multiple of 8 m, so
	# the cell is the tile's own grid plus the slot: no rounding and no border ownership
	# question.
	var cell := tile * TREE_CELLS + Vector2i(slot % TREE_CELLS, slot / TREE_CELLS)
	var entry := _tree_cell(cell)
	if entry.is_empty() or str(entry.id) != "tree:%d:%d:%d" % [tile.x, tile.y, slot]:
		return {}
	return entry

## One tree by global cell, carrying the id of whichever tile owns its trunk column. Both
## entry points go through here, so an id and a scan cannot disagree about a border trunk.
func _tree_cell(cell: Vector2i) -> Dictionary:
	# Same base and jitter as `VoxelWorldGenerator._place_tree`, through the same stable
	# value: this resolves the column the generator wrote without re-deriving its
	# land-cover decision.
	var base := Vector2(cell) * VoxelWorldGenerator.TREE_CELL + Vector2.ONE * (VoxelWorldGenerator.TREE_CELL * 0.5)
	var at := base + Vector2(
		float(VoxelBlockCatalog.stable_value(Vector3i(cell.x, cell.y, 11)) % 5) - 2.0,
		float(VoxelBlockCatalog.stable_value(Vector3i(cell.x, cell.y, 23)) % 5) - 2.0)
	var x := floori(at.x)
	var z := floori(at.y)
	if not surface.covers(at.x, at.y) or surface.samples == null:
		return {}
	# The generator's trunk stands on the first empty metre above the smooth ground, found through
	# the same static height it used, so the two cannot drift apart.
	var base_y := VoxelBlockCatalog.surface_of(VoxelWorldGenerator.column_height(surface.samples, x, z)) + 1
	var trunk := _trunk(x, z, base_y)
	if trunk.is_empty():
		return {}
	# Trunk and crown are written around the trunk's own ground metre, so the canopy band is
	# the same range the generator used, not a guess.
	var canopy := _canopy(x, z, base_y, base_y + VoxelBlockCatalog.trunk_height(Vector2i(x, z)))
	return {"id": _tree_id(cell, x, z), "kind": "tree", "blocks": trunk, "canopy": canopy,
		"position": Vector3(x + 0.5, float(base_y), z + 0.5)}

## Trunk metres still standing in one column, bottom-up. The generator replaces the top soil
## block with the trunk, so the trunk starts at the ground metre; reading the blocks
## confirms it instead of trusting the formula, so a trunk a player already mined out comes
## back empty.
func _trunk(x: int, z: int, base_y: int) -> Array[Vector3i]:
	var blocks: Array[Vector3i] = []
	for dy in MAX_TRUNK:
		if surface.block_at(Vector3i(x, base_y + dy, z)) != VoxelBlockCatalog.TRUNK:
			break
		blocks.append(Vector3i(x, base_y + dy, z))
	return blocks

## Leaves around a trunk, from two metres below its top up to two above. Only LEAVES are
## collected: a neighbour's trunk stays out of it because the minimum spacing between trees is
## 8 m and the radius here is 2.
func _canopy(x: int, z: int, base_y: int, top_y: int) -> Array[Vector3i]:
	var blocks: Array[Vector3i] = []
	for y in range(maxi(base_y, top_y - 4), top_y + 3):
		for dz in range(-CANOPY, CANOPY + 1):
			for dx in range(-CANOPY, CANOPY + 1):
				if absi(dx) == CANOPY and absi(dz) == CANOPY:
					continue
				var at := Vector3i(x + dx, y, z + dz)
				if surface.block_at(at) == VoxelBlockCatalog.LEAVES:
					blocks.append(at)
	return blocks

## The tile a trunk's column falls in plus that column's slot inside it.
func _tree_id(cell: Vector2i, x: int, z: int) -> String:
	var tile := Vector2i(floori(float(x) / TILE), floori(float(z) / TILE))
	var local := Vector2i(cell.x - tile.x * TREE_CELLS, cell.y - tile.y * TREE_CELLS)
	if local.x < 0 or local.y < 0 or local.x >= TREE_CELLS or local.y >= TREE_CELLS:
		# Only reachable if a tile origin stopped being a multiple of 8 m. Fall back to the
		# cell's own tile rather than emit an id that would decode somewhere else.
		tile = Vector2i(floorf(float(cell.x) / TREE_CELLS), floorf(float(cell.y) / TREE_CELLS))
		local = Vector2i(cell.x - tile.x * TREE_CELLS, cell.y - tile.y * TREE_CELLS)
	return "tree:%d:%d:%d" % [tile.x, tile.y, local.x + local.y * TREE_CELLS]

## One crop by tile slot, where the slot is the metre column inside the tile.
func _crop(tile: Vector2i, slot: int) -> Dictionary:
	if slot < 0 or slot >= int(TILE) * int(TILE):
		return {}
	return _crop_at(Vector2i(tile.x * int(TILE) + slot / int(TILE), tile.y * int(TILE) + slot % int(TILE)))

## The crop standing on one metre column, or `{}`. Crops sit one block above the soil
## (`VoxelWorldGenerator._place_ground_cover`), so this is a single block test: a harvested
## crop reads as air immediately, and a crop on a column another player already dug shows up
## at its real height rather than at the generator's.
func _crop_at(at: Vector2i) -> Dictionary:
	if surface == null or surface.samples == null or not surface.covers(float(at.x) + 0.5, float(at.y) + 0.5):
		return {}
	var y := VoxelBlockCatalog.surface_of(VoxelWorldGenerator.column_height(surface.samples, at.x, at.y)) + 1
	var block := surface.block_at(Vector3i(at.x, y, at.y))
	if block != VoxelBlockCatalog.CROP_WHEAT and block != VoxelBlockCatalog.CROP_RICE:
		return {}
	return {"id": _crop_id(at), "kind": "crop", "blocks": [Vector3i(at.x, y, at.y)] as Array[Vector3i],
		"canopy": [] as Array[Vector3i], "position": Vector3(at.x + 0.5, float(y), at.y + 0.5)}

func _crop_id(at: Vector2i) -> String:
	var tile := Vector2i(floori(float(at.x) / TILE), floori(float(at.y) / TILE))
	var slot: int = (at.x - tile.x * int(TILE)) * int(TILE) + (at.y - tile.y * int(TILE))
	return "crop:%d:%d:%d" % [tile.x, tile.y, slot]

## Remove one metre if it is something a harvest may clear. Player-built blocks are left
## alone, so a chop cannot mine somebody's wall out from under them; every harvestable block
## class is in `MINEABLE`, which is the same list the dig path uses.
func clear_block(editor: VoxelTool, at: Vector3i) -> bool:
	if editor == null:
		# No tool reachable (a stub surface, or a column outside streaming). Report "nothing
		# changed" rather than claiming a block was removed, so `fell()` stays honest and the
		# target is not marked felled for a world that never saw the edit.
		return false
	var block := editor.get_voxel(at)
	if block == VoxelBlockCatalog.AIR or not VoxelBlockCatalog.is_mineable(block):
		return false
	editor.set_voxel(at, VoxelBlockCatalog.AIR)
	# Felling and harvesting are edits too: the world has to remember the missing trunk the
	# next time the block is saved, so the archive records it like a dig does.
	if surface.terrain != null:
		surface.terrain.note_edit(at, VoxelBlockCatalog.AIR)
	return true

func stump(editor: VoxelTool, at: Vector3i) -> void:
	if editor != null:
		editor.set_voxel(at, VoxelBlockCatalog.STUMP)
		if surface.terrain != null:
			surface.terrain.note_edit(at, VoxelBlockCatalog.STUMP)

func _tool() -> VoxelTool:
	if surface == null or surface.terrain == null:
		return null
	# Plants are blocks on the object layer, so felling writes through that layer's tool.
	return surface.terrain.object_tool()
