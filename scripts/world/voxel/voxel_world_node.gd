class_name VoxelWorldNode
extends VoxelLodTerrain
## The voxel world: one node that replaces the old Terrain3D surface and the surface rubble
## decal at once. Every block is 1 m, so `mesh_block_size` and `lod_distance` are in metres.
##
## LOD is pinned to a single level for now. GodotVoxel remeshes block seams when a viewer
## crosses an LOD boundary, which is the one place a blocky world visibly breaks, and the
## player digs in the near field where resolution must not change. Raising `lod_count` is a
## separate decision that needs a seam and distance-budget measurement first.
##
## The node owns no stream and no generator by itself: `configure()` wires in the
## blocky mesher for this project's block catalog and installs the caller's stream and
## generator, so the same node serves the live client and the dedicated server.

const Library = preload("res://scripts/world/voxel/voxel_block_library.gd")
const Tiles = preload("res://scripts/world/voxel/voxel_block_tiles.gd")

## Voxel count per side of one data block at LOD 0. VoxelLodTerrain fixes this at 16; only
## the *mesh* block size is configurable. The archive format records it so a buffer from a
## different LOD (8 at LOD 1) is rejected instead of silently mis-indexed.
const DATA_BLOCK_SIZE := 16

## Player reach for mining and placing, in metres. Voxel LOD 0 is 1 m, so this is also the
## maximum number of blocks a single dig can span.
const DIG_REACH := 5.0

## Vertical extent of the editable world relative to the block's own datum. The Shanghai
## block tops out near +40 m and the sea bed is slightly below zero, so this leaves room to
## dig down and build up without letting a player leave the world.
const FLOOR_MARGIN := -32.0
const CEILING_MARGIN := 96.0

## Largest streaming radius that actually delivers blocks, in mesh blocks.
##
## Measured (`tools/benchmark_voxel_world.gd`): the readable radius stops growing at about
## 144 m no matter what `view_distance` asks for, because at one LOD level the generated area
## is bounded by `lod_distance`, and that property clamps to 128 m however it is set. So
## asking for 8 mesh blocks (256 m) does not stream 256 m — it streams 144 m while `covers()`
## promises 240 m, which is the one direction of error that matters: callers treat "covered"
## as "readable" and would navigate on air. 4 mesh blocks (112 m promised, 144 m delivered)
## is the largest radius that stays honest.
const MAX_VIEW_BLOCKS := 4

## `debug_get_data_block_info().loading_state` for "this block holds data". 0 is not loaded,
## 1 is loading, 2 is loaded. Named here because `covers()` depends on the value and a bare 2
## at the call site would read like an arbitrary number.
const LOADING_STATE_LOADED := 2

## Levels of detail the plugin accepts for this project. Four is enough to cover the 128 m
## readable radius in bands of 8 m / 16 m / 32 m beyond LOD 0 without the seam work costing
## more than the triangles it saves; the plugin itself accepts up to `MAX_LOD`.
const MAX_LOD_LEVELS := 4

var library: VoxelBlockyLibrary
var blocky_mesher: VoxelMesherBlocky
## The block library's own report (unreadable atlas, missing material). Kept so a caller can
## print why a world looks flat-coloured instead of hunting through a silent fallback.
var library_issues: Array[String] = []
var configured := false
## The one viewer this node owns. Voxel data only exists within a viewer's radius: outside
## it `VoxelTool.raycast` returns null and `get_voxel` returns air, which reads as "no
## ground here" rather than "not loaded". Everything that queries the world therefore has
## to keep this viewer over the place it is asking about, so the node moves it rather than
## letting each caller add its own.
var viewer: VoxelViewer
## Streaming centre in metres. `view_distance` is in mesh blocks (32 m here), so 2 means
## roughly 64 m of guaranteed data around this point.
var follow_point := Vector3.ZERO
## Streaming radius in mesh blocks, captured by `configure()` so `covers()` and the viewer
## cannot disagree about how far the world is guaranteed to exist.
var view_distance_blocks := 2
## True once `follow()` has placed the viewer; until then there is no streaming centre and
## `covers()` answers false.
var _viewer_pending := false
## Viewers `attach_viewer()` hung on bodies. `covers()` answers for the ground under each of
## them as well as for `follow_point`, so a player anywhere in the block can dig and place on
## the server. Untyped on purpose: a body freed with its viewer leaves a freed entry behind,
## which `covers()` prunes, and a typed array cannot be reassigned from `filter()`.
var _body_viewers: Array = []
## Confirmed edits that arrived for a data block this end has not loaded, as
## `{Vector3i data block: {Vector3i metre: int block}}`. Client only: another player's dig far
## from this one cannot be written into a block that does not exist here, and dropping it left
## the pristine generator output in its place once this player walked over. `flush_deferred()`
## writes a block's entries the moment it loads. Keyed by metre, so a later edit of the same
## metre replaces the earlier one and the final value is what lands.
var _deferred: Dictionary = {}
var _deferred_due := 0
## How often `flush_deferred()` looks for newly loaded blocks. A block streams in over several
## frames anyway, and checking every frame would cost one editability query per pending block.
const DEFERRED_POLL_MSEC := 200
## `(Vector3i, int) -> void`, told about every edit that reaches the archive. The server's
## flowing water listens here, because this is the one place every edit path passes through:
## a dig, a placed block, a flatten, a felled tree, a restored column. Unset on clients.
var on_edit: Callable

## Build the mesher and, when given, the streaming backend and generator. `world_bounds` must
## be the block extent in metres (0..extent.x, FLOOR..CEILING, 0..extent.y).
##
## `view_blocks` is the streaming radius in 32 m mesh blocks, and it is a configure-time
## argument on purpose: raising `view_distance` on a live terrain leaves every block already
## in flight at the old radius, so a caller that bumps it afterwards gets the old world with a
## wider `covers()` — a coverage report that is wrong in the one direction that matters, since
## callers treat "covered" as "readable".
##
## Returns `ERR_INVALID_PARAMETER` when `view_blocks` exceeds `MAX_VIEW_BLOCKS` rather than
## clamping silently: the caller asked for a radius that would make `covers()` lie, and a
## failure at configuration time is visible, while a quiet clamp is discovered by navigating
## across a cliff that was never generated.
func configure(stream: VoxelStream, world_bounds: AABB,
		generator: VoxelGeneratorScript = null, view_blocks := 2,
		lod_levels := 1, atlas_path := Tiles.TEXTURE_PATH) -> Error:
	_ensure_library(atlas_path)
	var issue := Library.validate(library)
	if not issue.is_empty():
		push_error("VoxelWorldNode: %s" % issue)
		return ERR_INVALID_DATA
	if view_blocks < 1 or view_blocks > MAX_VIEW_BLOCKS:
		push_error("VoxelWorldNode: view_blocks=%d outside 1..%d; the readable radius stops at %d m" % [
			view_blocks, MAX_VIEW_BLOCKS, MAX_VIEW_BLOCKS * 32 + 32])
		return ERR_INVALID_PARAMETER
	view_distance_blocks = view_blocks
	# No terrain-wide material. `VoxelLodTerrain.material` is not a fallback: it replaces the
	# material of every surface it draws (measured — water drew as opaque grey atlas, because the
	# fluid's flow UVs were sampled as atlas coordinates, and the plants lost their authored
	# palettes the same way). Every model carries its own material, which `Library.validate()`
	# already refuses to build without, so each surface draws with the one its block chose.
	set_material(null)
	# LOD count is a *level of detail* count, not a draw distance: `lod_distance` is clamped to
	# 128 m by the plugin no matter what is asked for or how many levels exist (measured; see
	# `MAX_VIEW_BLOCKS`). More levels therefore take area away from LOD 0 without adding
	# visible distance, which is only worth it once the near field is cheap enough to spare.
	set_lod_count(clampi(lod_levels, 1, MAX_LOD_LEVELS))
	# 32 m mesh blocks built from 2x2x2 data blocks: fewer draw calls, same 1 m resolution.
	set_mesh_block_size(32)
	set_view_distance(view_distance_blocks)
	set_streaming_system(1)
	set_generate_collisions(true)
	set_collision_layer(1)
	set_collision_mask(2)
	# Blocks are one metre, so the draw distance is a metre count, not a voxel count.
	set_lod_distance(512.0)
	set_voxel_bounds(world_bounds)
	set_mesher(blocky_mesher)
	if generator != null:
		set_generator(generator)
	if stream != null:
		set_stream(stream)
	viewer = _make_viewer(true)
	add_child(viewer)
	configured = true
	return OK

func _make_viewer(visuals: bool) -> VoxelViewer:
	var made := VoxelViewer.new()
	made.view_distance = view_distance_blocks
	made.requires_visuals = visuals
	# Authority reads voxel blocks for navigation and mining even where nothing is drawn,
	# so collisions stay required on both sides.
	made.requires_collisions = true
	made.requires_data_block_notifications = false
	return made

## Stream collision around one more body, for as long as that body exists. The server needs
## this: it simulates every player's capsule, but its own viewer sits on the field centre, so
## a player who walks past the readable radius would fall through ground the server never
## generated and the correction would drag the client down with it. The clipbox streaming
## system takes any number of viewers; the viewer is a child of the body, so it moves and is
## freed with it. Collision-only, because a dedicated server draws nothing.
##
## `covers()` answers for these viewers too. Their data is the same LOD-0, metre-accurate data
## the field centre streams, so a dig or a harvest next to a player 3 km from the field is as
## readable as one beside the depot; refusing it there is what kept the server from accepting
## any edit outside the field.
func attach_viewer(body: Node3D) -> VoxelViewer:
	if not configured or body == null:
		return null
	var extra := _make_viewer(false)
	extra.name = "VoxelViewer"
	body.add_child(extra)
	_body_viewers.append(extra)
	return extra

## Keep voxel data generated around `at` (world metres). Cheap to call every frame: it only
## touches the viewer when the point left a half-block dead zone, because moving a viewer
## forces the streaming system to re-evaluate every block in range.
func follow(at: Vector3) -> void:
	if viewer == null:
		return
	if _viewer_pending and follow_point.distance_squared_to(at) <= 256.0:
		return
	follow_point = at
	viewer.position = to_local(at) if is_inside_tree() else at
	_viewer_pending = true

## Whether streaming currently covers this world point. Callers that treat a failed voxel
## read as "nothing here" must ask first: outside the viewer radius every read is empty,
## which is indistinguishable from air.
##
## Two conditions, and the second is the one that was missing. The geometric radius says where
## the viewer asked for blocks; `LOADING_STATE_LOADED` says one actually arrived. The radius
## alone is not enough in either direction: it is optimistic while a block is in flight (the
## frame the viewer moves), and it is pessimistic once the radius is large, because at one LOD
## level the generated area is bounded by the plugin's own clamp rather than by
## `view_distance`. Asking the data block itself is the only answer that tracks the world.
##
## The geometric bound is therefore taken from `get_lod_distance()` rather than from
## `view_distance * mesh_block_size`. The plugin clamps `lod_distance` to 128 m whatever it is
## asked for, which makes the LOD-0 radius ~144 m however small `view_distance` is (measured,
## see `MAX_VIEW_BLOCKS`): a bound derived from `view_distance` would report 48 m and send
## `flatten()` and the navigation grid to the OSM fallback for a ring of ground that is
## actually streamed and editable. The data-block check below still catches the in-flight
## case, so widening this cannot claim loaded ground that is not there.
##
## ## Why this stays a LOD-0 answer even with more levels configured
##
## With two levels the world generates data much further out — measured, a ray still hits ground
## at 264 m where one level stops at 152 m — but that ground is sampled at 2 m per voxel. This
## function answers "is there metre-accurate data here", because that is the question navigation,
## the build preflight and every `flatten()` caller actually ask: a 2 m block is not the surface
## a player stands on, and reporting it as covered would let the authority path across ground
## that reads half a metre off. The far field is for looking at, not for standing on.
##
## ## Which viewers count
##
## `follow_point` and every body viewer from `attach_viewer()`. The server keeps its own viewer
## on the field centre, so without the body viewers every read next to a player who walked out
## of the field was "uncovered", and the server refused that player's digs as out of range.
func covers(at: Vector3) -> bool:
	if viewer == null or not _viewer_pending:
		return false
	var radius := _readable_radius()
	var near := _within(follow_point, at, radius)
	if not near:
		for index in range(_body_viewers.size() - 1, -1, -1):
			var body_viewer: Variant = _body_viewers[index]
			if not is_instance_valid(body_viewer):
				_body_viewers.remove_at(index)
				continue
			if (body_viewer as VoxelViewer).is_inside_tree() and _within((body_viewer as VoxelViewer).global_position, at, radius):
				near = true
				break
	if not near:
		return false
	return loaded(at)

static func _within(centre: Vector3, at: Vector3, radius: float) -> bool:
	return Vector2(centre.x, centre.z).distance_to(Vector2(at.x, at.z)) <= radius

## Whether the LOD-0 data block holding this point has arrived, whichever viewer asked for it.
## This is the half of `covers()` that does not care about `follow_point`: a body on the server
## streams its own ground through `attach_viewer()`, far outside the field-centre radius, and the
## one question asked about that ground — where to put the body back — must read it, not guess.
func loaded(at: Vector3) -> bool:
	if not configured:
		return false
	var block := voxel_to_data_block_position(Vector3i(floori(at.x), floori(at.y), floori(at.z)), 0)
	return int(debug_get_data_block_info(block, 0).get("loading_state", 0)) == LOADING_STATE_LOADED

## Horizontal radius in metres that the streaming system actually delivers, from the plugin's
## own effective LOD distance (which it clamps) rather than from the requested
## `view_distance`. One mesh block of slack keeps the answer honest about the block that is
## being built at the edge.
func _readable_radius() -> float:
	var effective := float(get_lod_distance())
	if effective <= 0.0:
		effective = float(view_distance_blocks * get_mesh_block_size())
	return effective + float(get_mesh_block_size())

func _ensure_library(atlas_path := Tiles.TEXTURE_PATH) -> VoxelBlockyLibrary:
	if library != null:
		return library
	var builder := Library.new()
	var atlas := _load_atlas(atlas_path)
	library = builder.build(true, atlas)
	library_issues = builder.issues.duplicate()
	for issue: String in library_issues:
		push_warning("VoxelWorldNode: %s" % issue)
	blocky_mesher = VoxelMesherBlocky.new()
	blocky_mesher.library = library
	# Ambient occlusion is what makes a blocky surface readable without textures. It stays
	# on: the alternative, flat per-face colour, reads as a grey mass at 1 m scale.
	blocky_mesher.occlusion_enabled = true
	blocky_mesher.occlusion_darkness = 0.7
	return library

## World-space AABB covering one OSM block plus the diggable depth and build headroom.
static func bounds_for(samples: WorldSamples) -> AABB:
	if samples == null:
		return AABB()
	return AABB(Vector3(0, FLOOR_MARGIN, 0),
		Vector3(samples.extent_m.x, CEILING_MARGIN - FLOOR_MARGIN, samples.extent_m.y))

## Voxel tool for raycasting and editing at LOD 0. Callers must not cache it across frames:
## the terrain may swap it when the streaming backend changes.
##
## The tool's defaults are wrong for a blocky world: channel 1 and MODE_ADD. Channel 0 is
## where the block id lives, and MODE_ADD would add to the numeric id instead of replacing
## it, so a dig would blend two block ids into a nonexistent one. Both are set here rather
## than at each call site so no path can edit the world with raw defaults.
func tool() -> VoxelTool:
	var editor := get_voxel_tool()
	if editor == null:
		return null
	editor.set_channel(VoxelWorldGenerator.CHANNEL)
	editor.set_mode(VoxelTool.MODE_SET)
	return editor

## First solid block hit by a view ray, plus the empty metre in front of it for placement.
## Returns {} when nothing is in range. The caller supplies the eye position and direction so
## this stays usable from the client, the server and headless tests alike.
func aim(eye: Vector3, direction: Vector3, reach := DIG_REACH) -> Dictionary:
	var editor := tool()
	if editor == null:
		return {}
	editor.set_raycast_normal_enabled(true)
	var hit: VoxelRaycastResult = editor.raycast(eye, direction.normalized(), reach, 0xFFFFFFFF)
	if hit == null:
		return {}
	var block := editor.get_voxel(hit.position)
	return {"position": hit.position, "normal": hit.normal, "previous": hit.previous_position,
		"block": block, "distance": eye.distance_to(Vector3(hit.position) + Vector3.ONE * 0.5)}

## The one place a block edit becomes a world write, so every edit is also recorded as an
## archive diff. Paths that would call `tool().set_voxel` directly on a metre that is part of
## the archived world must come through here instead; the stream's journal is the only record
## of what the player changed, so an edit that bypasses it is lost on the next save.
##
## Returns true when the write happened.
func write(at: Vector3i, block: int) -> bool:
	var editor := tool()
	if editor == null:
		return false
	editor.set_voxel(at, block)
	_record(at, block)
	return true

## Tell the stream an edit happened without going through `write()`. Only for the sync replay
## and the harvest layer, which reach the terrain through a `VoxelTool` they were handed.
func _record(at: Vector3i, block: int) -> void:
	if on_edit.is_valid():
		on_edit.call(at, block)
	if stream == null:
		return
	if stream.has_method("record_edit"):
		stream.record_edit(at, block)

## Announce an edit that a caller made through its own tool, so the archive still sees it.
## Public so `VoxelSync`, the harvest layer and the tests can keep their own write path.
func note_edit(at: Vector3i, block: int) -> void:
	_record(at, block)

## Hold a confirmed edit for a metre whose data block is not loaded here, to be written by
## `flush_deferred()` once it is. See `_deferred`.
func defer_edit(at: Vector3i, block: int) -> void:
	var key := voxel_to_data_block_position(at, 0)
	var entries: Dictionary = _deferred.get(key, {})
	entries[at] = block
	_deferred[key] = entries

## Drop a held edit that a newer one has just been written over. Without this, a metre edited
## while its block was in flight and edited again once it arrived would get the older value
## back from the next flush.
func forget_deferred(at: Vector3i) -> void:
	if _deferred.is_empty():
		return
	var key := voxel_to_data_block_position(at, 0)
	var entries: Dictionary = _deferred.get(key, {})
	if entries.erase(at) and entries.is_empty():
		_deferred.erase(key)

func deferred_count() -> int:
	var count := 0
	for key: Vector3i in _deferred:
		count += (_deferred[key] as Dictionary).size()
	return count

## Write every held edit whose data block has loaded since, and return the metres written so
## the caller can re-read the heights and grass there. Cheap to call every frame: it only looks
## every `DEFERRED_POLL_MSEC`, and costs one editability query per pending block when it does.
##
## One metre per block is enough to ask about: editability is a property of the whole data
## block, and every entry under one key lives in that block.
func flush_deferred() -> Array[Vector3i]:
	var landed: Array[Vector3i] = []
	if _deferred.is_empty() or Time.get_ticks_msec() < _deferred_due:
		return landed
	_deferred_due = Time.get_ticks_msec() + DEFERRED_POLL_MSEC
	var editor := tool()
	if editor == null:
		return landed
	for key: Vector3i in _deferred.keys():
		var entries: Dictionary = _deferred[key]
		var probe: Vector3i = entries.keys()[0]
		if not editor.is_area_editable(AABB(Vector3(probe), Vector3.ONE)):
			continue
		for at: Vector3i in entries:
			var block := int(entries[at])
			editor.set_voxel(at, block)
			_record(at, block)
			landed.append(at)
		_deferred.erase(key)
	return landed

## Remove one block. Returns what was removed so authority can credit the matching resource;
## {} means the target was air or outside the editable area.
func dig(at: Vector3i) -> Dictionary:
	var editor := tool()
	if editor == null or not editor.is_area_editable(AABB(Vector3(at), Vector3.ONE)):
		return {}
	var block := editor.get_voxel(at)
	if block == VoxelBlockCatalog.AIR:
		return {}
	editor.set_voxel(at, VoxelBlockCatalog.AIR)
	_record(at, VoxelBlockCatalog.AIR)
	return {"block": block, "position": at, "yield": VoxelBlockCatalog.yield_of(block)}

## Set every column in a disc to a flat top at `height` metres: solid up to it, air above.
## This is the voxel form of the old heightfield "flatten/fill" patch, and it is what the
## build cursor actually does now, so there is no second terrain representation to keep in
## sync.
##
## `radius` is in metres. Returns how many metres changed, so a caller can tell a no-op
## from a real edit and skip invalidating a navigation grid for nothing.
func flatten(center: Vector3, height: float, radius: float, fill_only := false) -> int:
	var editor := tool()
	if editor == null or radius <= 0.0:
		return 0
	var top := floori(height)
	var changed := 0
	# The bottom of the editable column is bedrock or unbreakable rock, so a flatten never
	# digs below the floor the world set: a player cannot erode the map into nothing.
	var bottom := maxi(floori(bounds_floor()), VoxelWorldGenerator.MIN_Y + 1)
	var reach := ceili(radius)
	for dz in range(-reach, reach + 1):
		for dx in range(-reach, reach + 1):
			if Vector2(dx, dz).length() > radius:
				continue
			var at := Vector3i(floori(center.x) + dx, 0, floori(center.z) + dz)
			# Skip columns outside the streaming radius. _column_top on an unloaded
			# column returns MIN_Y (no solid block found), which would cause the fill
			# branch to write from bedrock all the way up to the target height.
			if not covers(Vector3(float(at.x) + 0.5, height, float(at.z) + 0.5)):
				continue
			# One read per column, then compare against the target: a flatten over an
			# already flat pad must not rewrite every voxel and mark the block dirty.
			var current := _column_top(at.x, at.z, editor)
			if current == top:
				continue
			if fill_only and current > top:
				continue
			changed += 1
			if current < top:
				# Fill: place from the current top up to the target.
				for y in range(maxi(current, bottom), top):
					write(Vector3i(at.x, y, at.z), VoxelBlockCatalog.BLOCK_FLOOR)
			else:
				# Cut: remove from the target up to the current top.
				for y in range(top, mini(current, VoxelWorldGenerator.SCAN_CEILING)):
					write(Vector3i(at.x, y, at.z), VoxelBlockCatalog.AIR)
	return changed

## Highest solid voxel top in one column, read through the shared tool. Kept here rather
## than in the editor so flatten() costs one tool call per column instead of one per block.
func _column_top(x: int, z: int, editor: VoxelTool) -> int:
	var hit: VoxelRaycastResult = editor.raycast(
		Vector3(x + 0.5, VoxelWorldGenerator.SCAN_CEILING, z + 0.5), Vector3.DOWN,
		VoxelWorldGenerator.SCAN_CEILING - VoxelWorldGenerator.MIN_Y, 0xFFFFFFFF)
	if hit == null:
		return VoxelWorldGenerator.MIN_Y
	return hit.position.y + 1

## The top metre of one column, or `MIN_Y` when nothing solid is there. Used beside
## `flatten()` so a caller can capture what it is about to overwrite and put it back.
func column_top(x: float, z: float) -> int:
	var editor := tool()
	if editor == null:
		return VoxelWorldGenerator.MIN_Y
	return _column_top(floori(x), floori(z), editor)

## Restore one column to a captured top: solid filler up to `top`, air above. This is the
## undo a terrain preflight needs, not a general edit path, so it writes the same filler
## block `flatten()` does and never depends on what was there before.
func restore_column(x: float, z: float, top: int) -> void:
	var editor := tool()
	if editor == null:
		return
	var cx := floori(x)
	var cz := floori(z)
	var current := _column_top(cx, cz, editor)
	var floor_y := maxi(floori(bounds_floor()), VoxelWorldGenerator.MIN_Y + 1)
	if current < top:
		for y in range(maxi(current, floor_y), top):
			write(Vector3i(cx, y, cz), VoxelBlockCatalog.BLOCK_FLOOR)
	elif current > top:
		for y in range(top, mini(current, VoxelWorldGenerator.SCAN_CEILING)):
			write(Vector3i(cx, y, cz), VoxelBlockCatalog.AIR)

## Lower limit of the editable column, from the bounds the world was configured with.
func bounds_floor() -> float:
	var bounds := get_voxel_bounds()
	return bounds.position.y if bounds.size.y > 0.0 else FLOOR_MARGIN

## Place one block. `previous` is the metre in front of the face the player aimed at, which
## is what `aim()` returns; placing into the hit block itself would erase it.
##
## Water does not occupy a metre for this purpose: a block placed into it displaces it, which is
## how a player dams a stream or walls off a bank.
func place(at: Vector3i, block: int) -> bool:
	var editor := tool()
	if editor == null or block <= VoxelBlockCatalog.AIR or block > VoxelBlockCatalog.MAX_ID:
		return false
	if not editor.is_area_editable(AABB(Vector3(at), Vector3.ONE)):
		return false
	if not VoxelWorldNode.open_for_placing(editor.get_voxel(at)):
		return false
	editor.set_voxel(at, block)
	_record(at, block)
	return true

## Whether a block may be placed into a metre holding `id`: air, or water it will displace.
static func open_for_placing(id: int) -> bool:
	return id == VoxelBlockCatalog.AIR or VoxelBlockCatalog.is_water(id)

## Atlas texture, or null when it is not imported yet. Null is a supported state: the world
## then draws as flat catalog colour, which is what it looked like before the atlas existed,
## and headless tools that never import a texture keep working.
func _load_atlas(path: String) -> Texture2D:
	if path.is_empty() or not ResourceLoader.exists(path):
		return null
	var loaded := load(path)
	if loaded is Texture2D:
		return loaded
	push_warning("VoxelWorldNode: 图集 %s 不是 Texture2D（%s），方块将只用目录色" % [path, loaded])
	return null
