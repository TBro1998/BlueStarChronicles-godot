class_name VoxelWorldNode
extends VoxelLodTerrain
## The voxel world: smooth ground a player digs into, and a blocky layer of plants, water and
## placed blocks standing on it. One node that replaced the old Terrain3D surface.
##
## ## Two terrains, one world
##
## The ground is this node: a signed distance field (SDF) meshed by `VoxelMesherTransvoxel`,
## with a material per voxel in the indices channel, drawn by `voxel_terrain.gdshader` as a
## meadow on top and bare rock down every slope. Digging carves it smoothly and a pad flattens
## it smoothly; there are no cubes in the ground any more.
##
## The things that are *things* — a tree a player fells, a crop row, water that flows a metre at
## a time, a wall someone placed — stay blocks, on `objects`, a blocky `VoxelObjectLayer` child
## built from the same block catalog. `block_at()` answers for both, so a reader asking "what is
## at this metre" does not care which layer holds it.
##
## ## The metre convention
##
## This node stands half a metre off the grid, so its voxel (x, y, z) sits at the *centre* of
## the metre cube [x, x + 1) x [y, y + 1) x [z, z + 1), and the metre is solid exactly when that
## voxel's distance is negative. The object layer cancels the offset, so its voxel (x, y, z) is
## the same metre. Every per-metre rule of the blocky world — the `x:y:z` mining target, the
## per-block yield, the `resources.dug` ledger and its Go mirror, the edit log — therefore still
## names whole metres, while the surface between them is smooth.
##
## LOD is pinned to a single level by default. The ground could take more (Transvoxel stitches
## its seams), but a coarser level is not the surface a player stands on, and `covers()` answers
## for metre-accurate data only; see `MAX_VIEW_BLOCKS`.
##
## The node owns no stream and no generator by itself: `configure()` installs the caller's
## stream and ground generator and derives the object layer's from them, so the same node serves
## the live client and the dedicated server.

const Library = preload("res://scripts/world/voxel/voxel_block_library.gd")
const Tiles = preload("res://scripts/world/voxel/voxel_block_tiles.gd")
const TerrainMaterial = preload("res://scripts/world/voxel/voxel_terrain_material.gd")
const ObjectLayer = preload("res://scripts/world/voxel/voxel_object_layer.gd")
const PlantFieldScript = preload("res://scripts/world/voxel/plant_field.gd")

## Voxel count per side of one data block at LOD 0. VoxelLodTerrain fixes this at 16; only
## the *mesh* block size is configurable. The archive format records it so a buffer from a
## different LOD (8 at LOD 1) is rejected instead of silently mis-indexed.
const DATA_BLOCK_SIZE := 16

## Player reach for mining and placing, in metres.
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

## Levels of detail the plugin accepts for this project.
const MAX_LOD_LEVELS := 4

## Binary-search steps a ground raycast takes once it has found the crossing. Six halvings of a
## one-metre step put a column height within 1.6 cm, which is below anything a body or the
## navigation grid can tell apart.
const RAY_REFINE := 6

## --- carving -------------------------------------------------------------------------------
## Distance a carved metre's centre is pushed out to, at least. Positive is air; a quarter metre
## keeps the new surface clearly off the centre so quantisation cannot flip it back.
const CARVE_OPEN := 0.25
## Distance a metre that was *not* named may be raised to while it stays solid. A carve shapes
## the ground around the hole, but it may only remove the metres the swing paid for, so every
## other solid metre keeps a negative distance.
const CARVE_KEEP := -0.15
## Radius added around the named metres: the sphere's surface lies this far past the farthest
## named centre, which is what rounds the hole instead of leaving facets at each metre.
const CARVE_MARGIN := 0.6
## How far past the sphere a voxel can still be affected. Beyond it every voxel is deep enough
## inside the ground that raising it would not move the drawn surface, and touching it would
## only lengthen the edit list.
const CARVE_FALLOFF := 1.2

## Library and mesher of the object layer, mirrored here because callers and tests have always
## found them on the world node.
var library: VoxelBlockyLibrary
var blocky_mesher: VoxelMesherBlocky
## The block library's own report (unreadable atlas, missing material). Kept so a caller can
## print why a world looks flat-coloured instead of hunting through a silent fallback.
var library_issues: Array[String] = []
var configured := false
## Draws the plants on the ground's real surface (`PlantField`). Only where something is drawn: a
## dedicated server and every headless run have no display, and the blocks are all they need.
var plants: PlantFieldScript
## The blocky layer of plants, water and placed blocks. A child of this node.
var objects: VoxelObjectLayer
## Ground generator given to `configure()`, kept so a column can be put back exactly the way it
## was generated (`reseed_column`). `null` in tests that stream a hand-made world.
var ground_generator: VoxelWorldGenerator
## The one viewer this node owns. Voxel data only exists within a viewer's radius: outside
## it `VoxelTool.raycast` returns null and `get_voxel` returns air, which reads as "no
## ground here" rather than "not loaded". Everything that queries the world therefore has
## to keep this viewer over the place it is asking about, so the node moves it rather than
## letting each caller add its own. Viewers are global to the voxel engine, so this one streams
## the object layer too.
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
## `{Vector3i data block: {Vector4i (metre, layer): int value}}`. Client only: another player's
## dig far from this one cannot be written into a block that does not exist here, and dropping it
## left the pristine generator output in its place once this player walked over.
## `flush_deferred()` writes a block's entries the moment it loads. Keyed by metre and layer, so a
## later edit of the same metre replaces the earlier one and the final value is what lands.
var _deferred: Dictionary = {}
var _deferred_due := 0
## How often `flush_deferred()` looks for newly loaded blocks. A block streams in over several
## frames anyway, and checking every frame would cost one editability query per pending block.
const DEFERRED_POLL_MSEC := 200
## `(Vector3i, int) -> void`, told about every edit that reaches the archive, with the metre and
## the value written. The server's flowing water listens here, because this is the one place
## every edit path passes through: a dig, a placed block, a flatten, a felled tree, a restored
## column. Unset on clients.
var on_edit: Callable

## Main-thread tools, made once: `get_voxel_tool()` allocates, and `block_at()` is asked
## hundreds of times per swing, felling and water step. Never handed to a worker thread — a
## reader there gets its own pair from `reader()`.
var _ground_tool: VoxelTool
var _object_tool: VoxelTool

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
##
## `generator` is the ground generator (`VoxelWorldGenerator`); the object layer's generator is
## derived from it, and the object layer's stream from `stream` when it is a `VoxelWorldStream`.
func configure(stream: VoxelStream, world_bounds: AABB,
		generator: VoxelGeneratorScript = null, view_blocks := 2,
		lod_levels := 1, atlas_path := Tiles.TEXTURE_PATH) -> Error:
	var issue := _ensure_library(atlas_path)
	if not issue.is_empty():
		push_error("VoxelWorldNode: %s" % issue)
		return ERR_INVALID_DATA
	if view_blocks < 1 or view_blocks > MAX_VIEW_BLOCKS:
		push_error("VoxelWorldNode: view_blocks=%d outside 1..%d; the readable radius stops at %d m" % [
			view_blocks, MAX_VIEW_BLOCKS, MAX_VIEW_BLOCKS * 32 + 32])
		return ERR_INVALID_PARAMETER
	view_distance_blocks = view_blocks
	# Distance and material: 16-bit distances keep a gentle slope from quantising into terraces,
	# and 8-bit indices hold a catalog id per voxel for the mesher's single-texture mode.
	var voxel_format := VoxelFormat.new()
	voxel_format.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
	voxel_format.set_channel_depth(VoxelBuffer.CHANNEL_INDICES, VoxelBuffer.DEPTH_8_BIT)
	set_format(voxel_format)
	var smooth := VoxelMesherTransvoxel.new()
	smooth.set_texturing_mode(VoxelMesherTransvoxel.TEXTURES_SINGLE_S4)
	# An air voxel's material is whatever was there before it was dug; it must not tint the
	# surface next to it.
	smooth.set_textures_ignore_air_voxels(true)
	set_mesher(smooth)
	set_material(TerrainMaterial.build())
	set_lod_count(clampi(lod_levels, 1, MAX_LOD_LEVELS))
	# 32 m mesh blocks built from 2x2x2 data blocks: fewer draw calls, same 1 m resolution.
	set_mesh_block_size(32)
	set_view_distance(view_distance_blocks)
	set_streaming_system(1)
	set_generate_collisions(true)
	set_collision_layer(1)
	set_collision_mask(2)
	# Voxels are one metre, so the draw distance is a metre count, not a voxel count.
	set_lod_distance(512.0)
	set_voxel_bounds(world_bounds)
	# Half a metre off the grid: voxel (x, y, z) is the centre of metre (x, y, z).
	position = Vector3.ONE * 0.5
	if generator != null:
		set_generator(generator)
		ground_generator = generator as VoxelWorldGenerator
	if stream != null:
		set_stream(stream)
	var object_generator: VoxelGeneratorScript = null
	if ground_generator != null:
		object_generator = ground_generator.objects()
	var object_stream: VoxelStream = null
	if stream is VoxelWorldStream and object_generator != null:
		object_stream = (stream as VoxelWorldStream).sibling(VoxelWorldStream.OBJECTS, object_generator)
	objects.setup(object_stream, world_bounds, object_generator, view_distance_blocks)
	if objects.get_parent() == null:
		add_child(objects)
	viewer = _make_viewer(true)
	add_child(viewer)
	_ground_tool = null
	_object_tool = null
	if plants == null and DisplayServer.get_name() != "headless" and not objects.plant_meshes.is_empty():
		plants = PlantFieldScript.new()
		plants.terrain = self
		plants.meshes = objects.plant_meshes
		# The object layer stands on the metre grid, so the field's transforms are world metres.
		objects.add_child(plants)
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
	viewer.position = to_local(at) if is_inside_tree() else at - position
	_viewer_pending = true

## Whether streaming currently covers this world point. Callers that treat a failed voxel
## read as "nothing here" must ask first: outside the viewer radius every read is empty,
## which is indistinguishable from air.
##
## Two conditions. The geometric radius says where the viewer asked for blocks;
## `LOADING_STATE_LOADED` says one actually arrived — in both layers, because a metre whose
## ground has arrived but whose plants and water have not would read as bare earth.
##
## The geometric bound is taken from `get_lod_distance()` rather than from
## `view_distance * mesh_block_size`. The plugin clamps `lod_distance` to 128 m whatever it is
## asked for, which makes the LOD-0 radius ~144 m however small `view_distance` is (measured,
## see `MAX_VIEW_BLOCKS`): a bound derived from `view_distance` would report 48 m and send
## `flatten()` and the navigation grid to the OSM fallback for a ring of ground that is
## actually streamed and editable. The data-block check still catches the in-flight case, so
## widening this cannot claim loaded ground that is not there.
##
## ## Why this stays a LOD-0 answer even with more levels configured
##
## With two levels the world generates data much further out, but that ground is sampled at 2 m
## per voxel. This function answers "is there metre-accurate data here", because that is the
## question navigation, the build preflight and every `flatten()` caller actually ask. The far
## field is for looking at, not for standing on.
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

## Whether the LOD-0 data block holding this point has arrived in both layers, whichever viewer
## asked for it. This is the half of `covers()` that does not care about `follow_point`: a body on
## the server streams its own ground through `attach_viewer()`, far outside the field-centre
## radius, and the one question asked about that ground — where to put the body back — must read
## it, not guess.
func loaded(at: Vector3) -> bool:
	if not configured:
		return false
	var metre := Vector3(floori(at.x), floori(at.y), floori(at.z))
	if int(debug_get_data_block_info(voxel_to_data_block_position(metre, 0), 0).get("loading_state", 0)) != LOADING_STATE_LOADED:
		return false
	return int(objects.debug_get_data_block_info(objects.voxel_to_data_block_position(metre, 0), 0).get(
		"loading_state", 0)) == LOADING_STATE_LOADED

## Horizontal radius in metres that the streaming system actually delivers, from the plugin's
## own effective LOD distance (which it clamps) rather than from the requested
## `view_distance`. One mesh block of slack keeps the answer honest about the block that is
## being built at the edge.
func _readable_radius() -> float:
	var effective := float(get_lod_distance())
	if effective <= 0.0:
		effective = float(view_distance_blocks * get_mesh_block_size())
	return effective + float(get_mesh_block_size())

## Build the object layer and its block library once. Returns the library's validation report,
## empty when the library is usable.
func _ensure_library(atlas_path := Tiles.TEXTURE_PATH) -> String:
	if objects == null:
		objects = ObjectLayer.new()
	if library == null:
		var issue := objects.build_library(_load_atlas(atlas_path))
		library = objects.library
		blocky_mesher = objects.blocky_mesher
		library_issues = objects.library_issues.duplicate()
		for warning: String in library_issues:
			push_warning("VoxelWorldNode: %s" % warning)
		return issue
	return Library.validate(library)

## World-space AABB covering one OSM block plus the diggable depth and build headroom.
static func bounds_for(samples: WorldSamples) -> AABB:
	if samples == null:
		return AABB()
	return AABB(Vector3(0, FLOOR_MARGIN, 0),
		Vector3(samples.extent_m.x, CEILING_MARGIN - FLOOR_MARGIN, samples.extent_m.y))

## --- tools -------------------------------------------------------------------------------

## Voxel tool for the smooth ground at LOD 0: the distance channel, `MODE_SET`, refined rays.
## Callers must not cache it across frames: the terrain may swap it when the streaming backend
## changes.
##
## The tool's defaults are wrong for this world: `MODE_ADD` would add to the stored distance
## instead of replacing it. Both channel and mode are set here rather than at each call site so
## no path can edit the world with raw defaults.
func tool() -> VoxelTool:
	var editor := get_voxel_tool()
	if editor == null:
		return null
	editor.set_channel(VoxelWorldGenerator.SDF_CHANNEL)
	editor.set_mode(VoxelTool.MODE_SET)
	editor.set_raycast_normal_enabled(true)
	if editor is VoxelToolLodTerrain:
		(editor as VoxelToolLodTerrain).set_raycast_binary_search_iterations(RAY_REFINE)
	return editor

## Voxel tool for the blocky layer: block ids in channel 0, `MODE_SET`.
func object_tool() -> VoxelTool:
	return objects.tool() if objects != null else null

## A ground tool and an object tool for one reader on another thread (`VoxelSurface.read_columns`).
## Made on the main thread, used only by that reader.
func reader() -> Array:
	return [tool(), object_tool(), format]

func _ground() -> VoxelTool:
	if _ground_tool == null:
		_ground_tool = tool()
	return _ground_tool

func _object() -> VoxelTool:
	if _object_tool == null:
		_object_tool = object_tool()
	return _object_tool

## --- reads -------------------------------------------------------------------------------

## Distance stored at the centre of one metre: negative inside the ground.
func sdf_at(at: Vector3i) -> float:
	var editor := _ground()
	return editor.get_voxel_f(at) if editor != null else VoxelBlockCatalog.SDF_LIMIT

## Material of one ground metre, whether or not it is currently solid.
func material_at(at: Vector3i) -> int:
	var editor := _ground()
	if editor == null:
		return VoxelBlockCatalog.AIR
	editor.set_channel(VoxelWorldGenerator.MATERIAL_CHANNEL)
	var material := editor.get_voxel(at)
	editor.set_channel(VoxelWorldGenerator.SDF_CHANNEL)
	return material

## Whether the ground fills one metre: its centre lies under the surface.
func ground_solid(at: Vector3i) -> bool:
	return sdf_at(at) < 0.0

## Block id on the blocky layer at one metre, `AIR` when it holds nothing.
func object_block(at: Vector3i) -> int:
	var editor := _object()
	return editor.get_voxel(at) if editor != null else VoxelBlockCatalog.AIR

## What stands at one metre, in the block vocabulary every reader already speaks: the object
## layer's block when it holds one, otherwise the ground's material when the ground fills the
## metre, otherwise `AIR`.
func block_at(at: Vector3i) -> int:
	var block := object_block(at)
	if block != VoxelBlockCatalog.AIR and not (VoxelBlockCatalog.is_water(block) and ground_solid(at)):
		return block
	if ground_solid(at):
		return material_at(at)
	return block

## Water written into a metre the ground still fills: the bottom metre of every water column, which
## reaches into the bed so its underside and its sides against shallower neighbours are inside the
## ground (`VoxelObjectGenerator._place_water`). It is drawing, not water: `block_at` answers the
## ground there, and a dig opens the ground rather than taking the water out.
func buried_water(at: Vector3i) -> bool:
	return VoxelBlockCatalog.is_water(object_block(at)) and ground_solid(at)

## Height of the smooth ground under one metre column's centre, in metres: the top surface, so a
## tunnel under it does not change the answer. `-INF` when the column is not loaded or has no
## ground in the scanned band.
##
## Read from the voxels themselves rather than cast. The column's centre line runs exactly through
## its voxels, so the drawn surface there is the linear crossing between the highest solid voxel
## and the open one above it — which is what this returns. A refined ray from the scan ceiling
## gave the same number at about 2.8 ms a column (measured: 4760 reads, 13.5 s to build the field
## grid); starting from the generator's own surface and stepping a few metres is a handful of
## reads.
func ground_top(x: int, z: int) -> float:
	var editor := _ground()
	if editor == null:
		return -INF
	if ground_generator == null or not ground_generator.is_configured():
		return _ground_ray(x, z, editor)
	var ceiling := VoxelWorldGenerator.SCAN_CEILING
	var floor_y := VoxelWorldGenerator.MIN_Y - 1
	var y := clampi(VoxelBlockCatalog.surface_of(VoxelWorldGenerator.column_height(ground_generator.samples, x, z)),
		floor_y, ceiling - 1)
	if editor.get_voxel_f(Vector3i(x, y, z)) >= 0.0:
		# Open at the natural surface: either dug out, or covered by a pad a little higher.
		var above := _solid_above(editor, x, y, z, LOOK_UP)
		if above < 0:
			while y > floor_y and editor.get_voxel_f(Vector3i(x, y, z)) >= 0.0:
				y -= 1
			if editor.get_voxel_f(Vector3i(x, y, z)) >= 0.0:
				return -INF
		else:
			y = above
	# `y` is solid: climb to the last solid voxel, stepping over any pocket a tunnel left inside a
	# raised pad, so the answer is the top surface.
	while true:
		while y + 1 < ceiling and editor.get_voxel_f(Vector3i(x, y + 1, z)) < 0.0:
			y += 1
		var next := _solid_above(editor, x, y + 1, z, LOOK_UP)
		if next < 0:
			break
		y = next
	var inside := editor.get_voxel_f(Vector3i(x, y, z))
	var outside := editor.get_voxel_f(Vector3i(x, y + 1, z))
	var gap := outside - inside
	var fraction := 0.5 if gap <= 0.0001 else clampf(-inside / gap, 0.0, 1.0)
	return float(y) + 0.5 + fraction

## Metres looked upwards from an open voxel for more ground: a pad raised over the natural surface
## or a roof left over a tunnel. Pads and tunnels stay within a few metres of the surface.
const LOOK_UP := 12

## First solid voxel within `reach` metres above `y` (inclusive of `y`), or -1.
static func _solid_above(editor: VoxelTool, x: int, y: int, z: int, reach: int) -> int:
	for step in range(0, reach + 1):
		if y + step >= VoxelWorldGenerator.SCAN_CEILING:
			return -1
		if editor.get_voxel_f(Vector3i(x, y + step, z)) < 0.0:
			return y + step
	return -1

## The cast form of `ground_top`, for a world streamed without a generator (a hand-made test).
func _ground_ray(x: int, z: int, editor: VoxelTool) -> float:
	var hit: VoxelRaycastResult = editor.raycast(
		Vector3(float(x) + 0.5, VoxelWorldGenerator.SCAN_CEILING, float(z) + 0.5), Vector3.DOWN,
		VoxelWorldGenerator.SCAN_CEILING - VoxelWorldGenerator.MIN_Y + 1, 0xFFFFFFFF)
	if hit == null:
		return -INF
	return float(VoxelWorldGenerator.SCAN_CEILING) - hit.distance

## Whether a block a body can stand on may be in this column of the object layer: a column an edit
## wrote into (the object stream keeps that list), or one where the generator left a wall standing.
## Without an object stream (a hand-made test world) every column may.
func may_hold_blocks(x: int, z: int) -> bool:
	if objects == null:
		return false
	if ground_generator != null and ground_generator.remnant_at(x, z).y > 0:
		return true
	var archive: VoxelStream = objects.stream
	if archive != null and archive.has_method("has_column"):
		return archive.has_column(x, z)
	return true

## Whether both layers accept edits at one metre.
func editable(at: Vector3i) -> bool:
	var box := AABB(Vector3(at), Vector3.ONE)
	var ground := _ground()
	var blocks := _object()
	return ground != null and blocks != null and ground.is_area_editable(box) and blocks.is_area_editable(box)

## First thing hit by a view ray, plus the empty metre in front of it for placement. Returns {}
## when nothing is in range. The caller supplies the eye position and direction so this stays
## usable from the client, the server and headless tests alike.
##
## Both layers are cast and the nearer hit wins: a trunk in front of a slope is the trunk, the
## slope behind a crop is the slope only once the crop is gone. `point` is where the ray met the
## surface, which a pickaxe needs on smooth ground: the metre it hit is the one whose centre is
## under that point, and the hole is carved around the point, not around the metre.
func aim(eye: Vector3, direction: Vector3, reach := DIG_REACH) -> Dictionary:
	var along := direction.normalized()
	var best: VoxelRaycastResult = null
	var layer := ""
	var ground := _ground()
	if ground != null:
		best = ground.raycast(eye, along, reach, 0xFFFFFFFF)
		if best != null:
			layer = VoxelWorldStream.GROUND
	var blocks := _object()
	if blocks != null:
		blocks.set_raycast_normal_enabled(true)
		var hit: VoxelRaycastResult = blocks.raycast(eye, along, reach, 0xFFFFFFFF)
		if hit != null and (best == null or hit.distance <= best.distance):
			best = hit
			layer = VoxelWorldStream.OBJECTS
	if best == null:
		return {}
	var block := object_block(best.position) if layer == VoxelWorldStream.OBJECTS else material_at(best.position)
	return {"position": best.position, "normal": best.normal, "previous": best.previous_position,
		"block": block, "layer": layer, "point": eye + along * best.distance,
		"distance": eye.distance_to(Vector3(best.position) + Vector3.ONE * 0.5)}

## --- writes ------------------------------------------------------------------------------

## The one place a ground edit becomes a world write, so every edit is also recorded as an
## archive diff. Returns the packed value written, which is what the edit log carries.
func write_ground(at: Vector3i, distance: float, material: int) -> int:
	var editor := _ground()
	if editor == null:
		return 0
	var value := VoxelBlockCatalog.pack_ground(distance, material)
	_write_ground_raw(editor, at, VoxelBlockCatalog.edit_sdf(value), material)
	_record(at, value)
	return value

static func _write_ground_raw(editor: VoxelTool, at: Vector3i, distance: float, material: int) -> void:
	editor.set_channel(VoxelWorldGenerator.SDF_CHANNEL)
	editor.set_voxel_f(at, distance)
	editor.set_channel(VoxelWorldGenerator.MATERIAL_CHANNEL)
	editor.set_voxel(at, material)
	editor.set_channel(VoxelWorldGenerator.SDF_CHANNEL)

## The blocky layer's write gate, recorded like the ground's.
func write_object(at: Vector3i, block: int) -> bool:
	var editor := _object()
	if editor == null:
		return false
	editor.set_voxel(at, block)
	_record(at, block)
	return true

## Write one metre in the block vocabulary. A ground id makes the metre solid ground of that
## material, `AIR` empties it in whichever layer fills it, and anything else is a block on the
## object layer. Previews and tests build scenes with this; gameplay uses the specific edits
## (`dig`, `carve`, `place`, `flatten`).
##
## Returns true when the write happened.
func write(at: Vector3i, block: int) -> bool:
	if VoxelBlockCatalog.is_ground(block):
		var distance := minf(sdf_at(at), -0.5)
		return write_ground(at, distance, block) != 0
	if block == VoxelBlockCatalog.AIR:
		if object_block(at) != VoxelBlockCatalog.AIR:
			return write_object(at, VoxelBlockCatalog.AIR)
		if ground_solid(at):
			return not carve([at] as Array[Vector3i]).is_empty()
		return write_object(at, VoxelBlockCatalog.AIR)
	return write_object(at, block)

## Force one value from the edit log into the world: a block id onto the object layer, a packed
## ground edit into the ground. This is what a replay needs — `place` refuses an occupied metre
## and `dig` refuses air, both correct for a player and wrong for a record of what happened.
## Returns false when the metre's block is not loaded here.
func apply_edit(at: Vector3i, value: int) -> bool:
	var box := AABB(Vector3(at), Vector3.ONE)
	if VoxelBlockCatalog.is_ground_edit(value):
		var editor := _ground()
		if editor == null or not editor.is_area_editable(box):
			return false
		_write_ground_raw(editor, at, VoxelBlockCatalog.edit_sdf(value), VoxelBlockCatalog.edit_material(value))
		_record(at, value)
		return true
	var blocks := _object()
	if blocks == null or not blocks.is_area_editable(box):
		return false
	blocks.set_voxel(at, value)
	_record(at, value)
	return true

## Tell the archive and the water about an edit. Ground edits go to this node's stream, block
## ids to the object layer's.
func _record(at: Vector3i, value: int) -> void:
	if on_edit.is_valid():
		on_edit.call(at, value)
	# A plant may have gone, or the ground under one moved.
	if plants != null:
		plants.invalidate_at([at])
	var target: VoxelStream = stream if VoxelBlockCatalog.is_ground_edit(value) else (objects.stream if objects != null else null)
	if target != null and target.has_method("record_edit"):
		target.record_edit(at, value)

## Announce an edit that a caller made through its own tool, so the archive still sees it.
## Public so the tests can keep their own write path.
func note_edit(at: Vector3i, value: int) -> void:
	_record(at, value)

## Hold a confirmed edit for a metre whose data block is not loaded here, to be written by
## `flush_deferred()` once it is. See `_deferred`.
func defer_edit(at: Vector3i, value: int) -> void:
	var key := voxel_to_data_block_position(Vector3(at), 0)
	var entries: Dictionary = _deferred.get(key, {})
	entries[_deferred_key(at, value)] = value
	_deferred[key] = entries

static func _deferred_key(at: Vector3i, value: int) -> Vector4i:
	return Vector4i(at.x, at.y, at.z, 1 if VoxelBlockCatalog.is_ground_edit(value) else 0)

## Drop a held edit that a newer one of the same layer has just been written over. Without this,
## a metre edited while its block was in flight and edited again once it arrived would get the
## older value back from the next flush.
func forget_deferred(at: Vector3i, value: int = 0) -> void:
	if _deferred.is_empty():
		return
	var key := voxel_to_data_block_position(Vector3(at), 0)
	var entries: Dictionary = _deferred.get(key, {})
	if entries.erase(_deferred_key(at, value)) and entries.is_empty():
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
	for key: Vector3i in _deferred.keys():
		var entries: Dictionary = _deferred[key]
		var probe: Vector4i = entries.keys()[0]
		if not editable(Vector3i(probe.x, probe.y, probe.z)):
			continue
		for entry: Vector4i in entries:
			var at := Vector3i(entry.x, entry.y, entry.z)
			if apply_edit(at, int(entries[entry])):
				landed.append(at)
		_deferred.erase(key)
	return landed

## Remove one metre. Returns what was removed so authority can credit the matching resource, and
## the edits that removal wrote so the session can log and broadcast them; {} means the target
## was air or outside the editable area.
##
## A block on the object layer comes out whole. Ground is carved: the metre opens and the
## surface around it rounds off (`carve`).
func dig(at: Vector3i) -> Dictionary:
	if not editable(at):
		return {}
	var block := object_block(at)
	if block != VoxelBlockCatalog.AIR and not buried_water(at):
		write_object(at, VoxelBlockCatalog.AIR)
		return {"block": block, "position": at, "yield": VoxelBlockCatalog.yield_of(block),
			"edits": [{"position": at, "block": VoxelBlockCatalog.AIR}]}
	if not ground_solid(at):
		return {}
	var material := material_at(at)
	var edits := carve([at] as Array[Vector3i])
	if edits.is_empty():
		return {}
	return {"block": material, "position": at, "yield": VoxelBlockCatalog.yield_of(material), "edits": edits}

## Open a set of ground metres as one smooth hole and return the edits written, as
## `[{position, block}]` with each `block` a packed ground value.
##
## The hole is a sphere through the named metres: centred on their mean, reaching
## `CARVE_MARGIN` past the farthest of them. Inside it the distance field becomes the sphere's
## (`max(old, radius - distance)`, the standard SDF subtraction), with two clamps that keep the
## carve honest to the ledger: every named metre ends with its centre at least `CARVE_OPEN` in
## the air, and every other solid metre stays solid at `CARVE_KEEP` or deeper. So a swing removes
## exactly the metres it paid for, and the surface between them and their neighbours is round.
##
## Only metres that are solid ground are opened; the caller decides which of them may be dug.
## Nothing is written when any affected block is not loaded, because half a hole is a hole the
## edit log could not describe.
func carve(metres: Array[Vector3i]) -> Array[Dictionary]:
	var edits: Array[Dictionary] = []
	var editor := _ground()
	if editor == null or metres.is_empty():
		return edits
	var named := {}
	var centre := Vector3.ZERO
	for at: Vector3i in metres:
		if named.has(at) or not ground_solid(at):
			continue
		named[at] = true
		centre += Vector3(at)
	if named.is_empty():
		return edits
	centre /= float(named.size())
	var radius := 0.0
	for at: Vector3i in named:
		radius = maxf(radius, Vector3(at).distance_to(centre))
	radius += CARVE_MARGIN
	var reach := radius + CARVE_FALLOFF
	var low := Vector3i(floori(centre.x - reach), floori(centre.y - reach), floori(centre.z - reach))
	var high := Vector3i(ceili(centre.x + reach), ceili(centre.y + reach), ceili(centre.z + reach))
	if not editor.is_area_editable(AABB(Vector3(low), Vector3(high - low) + Vector3.ONE)):
		return edits
	for z in range(low.z, high.z + 1):
		for y in range(low.y, high.y + 1):
			for x in range(low.x, high.x + 1):
				var at := Vector3i(x, y, z)
				var away := Vector3(at).distance_to(centre)
				if away > reach:
					continue
				var current := editor.get_voxel_f(at)
				var sphere := radius - away
				var target := current
				if named.has(at):
					target = maxf(current, maxf(sphere, CARVE_OPEN))
				elif current < 0.0:
					target = maxf(current, minf(sphere, CARVE_KEEP))
				else:
					# Already air: leave it, the surface is decided by its solid neighbours.
					continue
				if target - current < 1.0 / VoxelBlockCatalog.SDF_STEP:
					continue
				var value := write_ground(at, target, material_at(at))
				edits.append({"position": at, "block": value})
	var columns := {}
	for edit: Dictionary in edits:
		var at: Vector3i = edit.position
		columns[Vector2i(at.x, at.z)] = true
	edits.append_array(uproot(columns.keys()))
	return edits

## How far a plant's cell floor may stand above the ground before the plant has lost its footing.
## The generator stands a plant on the first open metre, whose floor is at most half a metre over
## the surface; a little past that is the ground having been dug away from under it.
const ROOT_HOLD := 0.6
## Plants that grow out of the ground, as opposed to the canopy a trunk holds up.
const ROOTED := [VoxelBlockCatalog.TRUNK, VoxelBlockCatalog.STUMP, VoxelBlockCatalog.CROP_WHEAT,
	VoxelBlockCatalog.CROP_RICE, VoxelBlockCatalog.BUSH, VoxelBlockCatalog.GRASS_TUFT]
const CANOPY := 2

## Remove every plant whose ground was dug out from under it in these columns, and return the
## removals as edits, the way godot_voxel's instancer drops instances when the surface they stood
## on is edited. Without this a pickaxe left crops and whole trees floating over a hole.
##
## A tree goes whole: its trunk column and the leaves of its crown, found the same way the harvest
## layer finds them. Removal pays nothing — the swing paid for the ground it named — and a felled
## tree's counter is untouched, so the harvest layer simply no longer finds it standing.
func uproot(columns: Array) -> Array[Dictionary]:
	var edits: Array[Dictionary] = []
	for column: Vector2i in columns:
		var top := ground_top(column.x, column.y)
		if not is_finite(top):
			continue
		var base := -1
		for y in range(floori(top) - 1, floori(top) + 7):
			if object_block(Vector3i(column.x, y, column.y)) in ROOTED:
				base = y
				break
		if base < 0 or float(base) - top <= ROOT_HOLD:
			continue
		var block := object_block(Vector3i(column.x, base, column.y))
		if block == VoxelBlockCatalog.TRUNK or block == VoxelBlockCatalog.STUMP:
			var y := base
			while object_block(Vector3i(column.x, y, column.y)) in [VoxelBlockCatalog.TRUNK, VoxelBlockCatalog.STUMP]:
				_clear_plant(Vector3i(column.x, y, column.y), edits)
				y += 1
			# The crown: two metres around the trunk, from four below its top to two above,
			# the band the generator fills and `VoxelHarvest._canopy` clears.
			for cy in range(maxi(base, y - 4), y + 3):
				for dz in range(-CANOPY, CANOPY + 1):
					for dx in range(-CANOPY, CANOPY + 1):
						var at := Vector3i(column.x + dx, cy, column.y + dz)
						if object_block(at) == VoxelBlockCatalog.LEAVES:
							_clear_plant(at, edits)
		else:
			_clear_plant(Vector3i(column.x, base, column.y), edits)
	return edits

func _clear_plant(at: Vector3i, edits: Array[Dictionary]) -> void:
	write_object(at, VoxelBlockCatalog.AIR)
	edits.append({"position": at, "block": VoxelBlockCatalog.AIR})

## Set every column in a disc to a flat top at `height` metres: ground up to it, open above.
## This is the voxel form of the old heightfield "flatten/fill" patch, and it is what the
## build cursor actually does now, so there is no second terrain representation to keep in
## sync. The pad is packed ground (`VoxelBlockCatalog.FILL`), and the plants and water that
## stood where the ground changed are cleared with it.
##
## `radius` is in metres. Returns how many columns changed, so a caller can tell a no-op from a
## real edit and skip invalidating a navigation grid for nothing.
##
## `undo`, when given, receives `[metre, layer value before]` for every voxel written, in write
## order, so `undo()` can put the world back exactly. The build preflight shapes a pad, asks for
## a route and restores the ground; restoring "a column at its old height" would lose the
## material and the shape of a dug slope.
func flatten(center: Vector3, height: float, radius: float, fill_only := false, undo: Array = []) -> int:
	var editor := _ground()
	if editor == null or radius <= 0.0:
		return 0
	var changed := 0
	var reach := ceili(radius)
	for dz in range(-reach, reach + 1):
		for dx in range(-reach, reach + 1):
			if Vector2(dx, dz).length() > radius:
				continue
			var x := floori(center.x) + dx
			var z := floori(center.z) + dz
			# Skip columns outside the streaming radius: their reads are empty, which would make
			# the fill branch build a column from bedrock all the way up to the target.
			if not covers(Vector3(float(x) + 0.5, height, float(z) + 0.5)):
				continue
			if _shape_column(x, z, height, fill_only, undo):
				changed += 1
	return changed

## One column of `flatten`. A column already within a centimetre of the target is left alone:
## a flatten over an already flat pad must not rewrite every voxel and mark the block dirty.
func _shape_column(x: int, z: int, height: float, fill_only: bool, undo: Array) -> bool:
	var current := ground_top(x, z)
	if not is_finite(current):
		current = float(VoxelWorldGenerator.MIN_Y)
	if absf(current - height) < 0.01:
		return false
	if fill_only and current >= height:
		return false
	var limit := VoxelBlockCatalog.SDF_LIMIT
	var bottom := maxi(floori(bounds_floor()), VoxelWorldGenerator.MIN_Y + 1)
	var low := maxi(floori(minf(current, height) - limit) - 1, bottom)
	var high := mini(ceili(maxf(current, height) + limit) + 1, VoxelWorldGenerator.SCAN_CEILING)
	var pad := VoxelBlockCatalog.surface_of(height)
	for y in range(low, high + 1):
		var at := Vector3i(x, y, z)
		var before := sdf_at(at)
		var target := clampf(float(y) + 0.5 - height, -limit, limit)
		if fill_only:
			target = minf(before, target)
		var material := material_at(at)
		# The pad's top metres and every metre that was air are packed fill; deeper ground keeps
		# what it was made of, so a cut into a wreck still exposes the wreck.
		var wanted := material
		if target < 0.0 and (before >= 0.0 or y >= pad - 1):
			wanted = VoxelBlockCatalog.FILL
		if absf(target - before) >= 1.0 / VoxelBlockCatalog.SDF_STEP or wanted != material:
			undo.append([at, VoxelBlockCatalog.pack_ground(before, material)])
			write_ground(at, target, wanted)
		# What stood on the old surface goes with it, and nothing stays inside the new ground.
		var block := object_block(at)
		if block != VoxelBlockCatalog.AIR and (target < 0.0 or not VoxelBlockCatalog.is_water(block)):
			undo.append([at, block])
			write_object(at, VoxelBlockCatalog.AIR)
	return true

## Put back what a `flatten` recorded in its undo list, newest first.
func undo(entries: Array) -> void:
	for index in range(entries.size() - 1, -1, -1):
		var entry: Array = entries[index]
		apply_edit(entry[0], int(entry[1]))

## Height of the smooth ground at one metre column, or `MIN_Y` when nothing is there. Used
## beside `flatten()` by previews and checks that want to know where the surface stands.
func column_top(x: float, z: float) -> float:
	var top := ground_top(floori(x), floori(z))
	return top if is_finite(top) else float(VoxelWorldGenerator.MIN_Y)

## Reshape one column to a flat top at `top` metres, made of packed fill: the single-column form
## of `flatten`, for a caller that knows only the height a column should have.
func restore_column(x: float, z: float, top: float) -> void:
	_shape_column(floori(x), floori(z), top, false, [])

## Put one column's ground back exactly the way the generator made it: distance and material,
## over the band any pad could have changed. A cancelled pad leaves no trace this way. Plants and
## water that the pad cleared do not come back; the generator's ground is the record, the things
## standing on it were removed by an edit like any other. Without a generator the column is put
## back at the OSM height in packed fill.
func reseed_column(x: float, z: float, ground: float) -> void:
	var cx := floori(x)
	var cz := floori(z)
	if ground_generator == null:
		restore_column(x, z, ground)
		return
	var current := ground_top(cx, cz)
	if not is_finite(current):
		current = ground
	var limit := VoxelBlockCatalog.SDF_LIMIT
	var bottom := maxi(floori(bounds_floor()), VoxelWorldGenerator.MIN_Y + 1)
	var low := maxi(floori(minf(current, ground) - limit) - 1, bottom)
	var high := mini(ceili(maxf(current, ground) + limit) + 1, VoxelWorldGenerator.SCAN_CEILING)
	for y in range(low, high + 1):
		var at := Vector3i(cx, y, cz)
		var pristine := ground_generator.ground_at(at)
		if absf(pristine.x - sdf_at(at)) >= 1.0 / VoxelBlockCatalog.SDF_STEP or int(pristine.y) != material_at(at):
			write_ground(at, pristine.x, int(pristine.y))

## Lower limit of the editable column, from the bounds the world was configured with.
func bounds_floor() -> float:
	var bounds := get_voxel_bounds()
	return bounds.position.y if bounds.size.y > 0.0 else FLOOR_MARGIN

## Place one block on the object layer. `previous` is the metre in front of the face the player
## aimed at, which is what `aim()` returns; placing into the hit metre itself would erase it.
##
## Water does not occupy a metre for this purpose: a block placed into it displaces it, which is
## how a player dams a stream or walls off a bank. Solid ground does: a block cannot be placed
## into a metre whose centre is under the surface.
func place(at: Vector3i, block: int) -> bool:
	if block <= VoxelBlockCatalog.AIR or block > VoxelBlockCatalog.MAX_ID:
		return false
	if not editable(at):
		return false
	if not VoxelWorldNode.open_for_placing(block_at(at)):
		return false
	return write_object(at, block)

## Whether a block may be placed into a metre holding `id`: air, or water it will displace.
static func open_for_placing(id: int) -> bool:
	return id == VoxelBlockCatalog.AIR or VoxelBlockCatalog.is_water(id)

## Save both layers. Returns one tracker for the pair, so a caller waiting on the save waits for
## the blocks and the ground alike.
func save_world() -> SaveTracker:
	var tracker := SaveTracker.new()
	tracker.parts.append(save_modified_blocks())
	if objects != null:
		tracker.parts.append(objects.save_modified_blocks())
	return tracker

class SaveTracker extends RefCounted:
	var parts: Array = []

	func is_complete() -> bool:
		for part: Variant in parts:
			if part != null and not (part as VoxelSaveCompletionTracker).is_complete():
				return false
		return true

## Atlas texture, or null when it is not imported yet. Null is a supported state: the blocks
## then draw as flat catalog colour, which is what they looked like before the atlas existed,
## and headless tools that never import a texture keep working.
func _load_atlas(path: String) -> Texture2D:
	if path.is_empty() or not ResourceLoader.exists(path):
		return null
	var loaded := load(path)
	if loaded is Texture2D:
		return loaded
	push_warning("VoxelWorldNode: 图集 %s 不是 Texture2D（%s），方块将只用目录色" % [path, loaded])
	return null
