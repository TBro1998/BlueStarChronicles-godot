class_name VoxelWorldStream
extends VoxelStreamScript
## Per-block voxel archive. One file per 16 m data block holding only the voxels that
## differ from the generator output.
##
## Storing diffs instead of full blocks matters here: one 16³ data block is 4096 voxels and
## a 9.5 km OSM block spans roughly 1.8 million of them, so full snapshots would be
## gigabytes. The generator is deterministic, so "no file" already means "pristine OSM
## terrain" and a player's edits are the only thing that needs to touch disk.
##
## ## Two layers, one format
##
## The world is two terrains (`VoxelWorldNode`): the smooth ground, whose voxels carry a
## distance and a material, and the blocky layer of plants, water and placed blocks, whose
## voxels carry a block id. Each has its own stream, made by `configure()` for the ground and by
## `sibling("objects", …)` for the blocks, writing under its own folder. An archived value is
## the integer the edit log already uses for that layer: a block id, or a ground edit packed by
## `VoxelBlockCatalog.pack_ground`, so the journal, the file and the sync log agree on what one
## changed metre is.
##
## Layout: `<root>/<block_id>/<layer>/<lod>/<x>_<y>_<z>.bin`, written atomically through a
## temp file so a crash mid-write cannot leave a half-block that would corrupt the world.

## `RESULT_ERROR` / `RESULT_BLOCK_FOUND` / `RESULT_BLOCK_NOT_FOUND` come from
## VoxelStreamScript. Do not redeclare them: a GDScript const with the same name as a native
## member fails to parse ("Member redefined"), which silently disables the whole stream.

## Bumped when the on-disk layout changes. v2 recorded the edge length the file was written
## for, because VoxelLodTerrain hands a *different* buffer size per LOD (16 at LOD 0, 8 at
## LOD 1, ...) and a coordinate valid at one LOD is out of range at another. v3 widens each
## value to 32 bits, because a smooth-ground edit is a packed distance and material rather than
## a one-byte block id.
const FORMAT_VERSION := 3
## Channel of the blocky layer. The ground uses the distance and material channels instead.
const CHANNEL := 0
const GROUND := "ground"
const OBJECTS := "objects"

var root := ""
var block_id := ""
var io_error := ""
## Which terrain this stream serves: `GROUND` or `OBJECTS`. Decides the channels a block is
## read and written in.
var layer := GROUND
## Pristine-block source. The archive holds differences from it, so a load generates the
## block first and lays the stored edits over it.
var generator: VoxelGeneratorScript

## Number of blocks written and removed since construction, so a session can report how
## much of the world was actually modified without walking the archive.
var saved_blocks := 0
var removed_blocks := 0

## The player's changes, as `{Vector3i data block: {int local index: int value}}`.
##
## This *is* the archive content. Saving used to regenerate the untouched block and diff the
## merged buffer against it, which cost one full `generate_block` (measured 1.77 ms) plus
## 8192 `get_voxel` calls for every block written, to discover a handful of differences the
## edit path already knew. Recording at the moment of the write removes both.
##
## Seeded from the file in `_load_voxel_block`, so an archive written by an earlier session
## survives a re-save: without that, saving a block would write only this session's edits
## and silently drop everything the player did last time.
##
## Access is mutex-guarded because `_save_voxel_block` and `_load_voxel_block` run on
## streaming threads while edits arrive on the main thread.
var _journal: Dictionary = {}
var _journal_mutex := Mutex.new()
## Object layer only: every metre column a block other than water was ever written into, from
## this session's edits and from the archive as it loads, as `{Vector2i: true}`. The generator
## never puts anything a body can stand on into the object layer, so a column missing here holds
## no placed block, and `VoxelSurface` can skip the object layer's ray for it — that ray was 1.8 ms
## of a 2 ms column read (measured). Guarded by `_journal_mutex` with the journal it is built from.
var _columns: Dictionary = {}

func configure(directory: String, id: String, source: VoxelGeneratorScript, which := GROUND) -> Error:
	if not directory.begins_with("user://") and not directory.begins_with("res://"):
		return ERR_INVALID_PARAMETER
	if id.is_empty() or source == null:
		return ERR_INVALID_PARAMETER
	if which != GROUND and which != OBJECTS:
		return ERR_INVALID_PARAMETER
	root = directory
	block_id = id
	generator = source
	layer = which
	DirAccess.make_dir_recursive_absolute(root.path_join(_sanitise(id)).path_join(layer))
	return OK

## The stream of the other layer of the same world: same root and block, its own folder and
## generator. `VoxelWorldNode` asks for it so a caller configures one stream and gets both.
func sibling(which: String, source: VoxelGeneratorScript) -> VoxelWorldStream:
	var made := VoxelWorldStream.new()
	if made.configure(root, block_id, source, which) != OK:
		return null
	return made

func _get_used_channels_mask() -> int:
	if layer == GROUND:
		return (1 << VoxelBuffer.CHANNEL_SDF) | (1 << VoxelBuffer.CHANNEL_INDICES)
	return 1 << CHANNEL

## Record one player edit so it can be written without regenerating the block.
##
## `world_position` is the metre (voxel at LOD 0). Called for every edit, from every path:
## dig, place, flatten, restore, the harvest layer and the sync replay. A repeated edit of
## the same metre overwrites its entry rather than growing the journal.
func record_edit(world_position: Vector3i, value: int) -> void:
	var edge := VoxelWorldNode.DATA_BLOCK_SIZE
	var block_position := Vector3i(
		floori(float(world_position.x) / edge), floori(float(world_position.y) / edge),
		floori(float(world_position.z) / edge))
	var local := world_position - block_position * edge
	var index := local.x + local.y * edge + local.z * edge * edge
	_journal_mutex.lock()
	var entries: Dictionary = _journal.get(block_position, {})
	entries[index] = value
	_journal[block_position] = entries
	_note_column(world_position.x, world_position.z, value)
	_journal_mutex.unlock()

## Recorded edits for one data block as `[Vector4i(x, y, z, value)]`, sorted by position so
## two saves of the same world produce byte-identical files.
func _entries_for(position_in_blocks: Vector3i) -> Array[Vector4i]:
	var edge := VoxelWorldNode.DATA_BLOCK_SIZE
	var entries: Array[Vector4i] = []
	_journal_mutex.lock()
	var stored: Dictionary = _journal.get(position_in_blocks, {})
	for index: int in stored:
		var value := int(stored[index])
		var z := index / (edge * edge)
		var rest := index - z * edge * edge
		var y := rest / edge
		var x := rest - y * edge
		entries.append(Vector4i(x, y, z, value))
	_journal_mutex.unlock()
	entries.sort_custom(func(a: Vector4i, b: Vector4i):
		return (a.z * edge * edge + a.y * edge + a.x) < (b.z * edge * edge + b.y * edge + b.x))
	return entries

func journal_blocks() -> int:
	_journal_mutex.lock()
	var count := _journal.size()
	_journal_mutex.unlock()
	return count

func _seed_journal(position_in_blocks: Vector3i, voxels: Array[Vector4i]) -> void:
	var edge := VoxelWorldNode.DATA_BLOCK_SIZE
	var entries: Dictionary = {}
	for voxel in voxels:
		entries[voxel.x + voxel.y * edge + voxel.z * edge * edge] = voxel.w
	_journal_mutex.lock()
	_journal[position_in_blocks] = entries
	for voxel in voxels:
		_note_column(position_in_blocks.x * edge + voxel.x, position_in_blocks.z * edge + voxel.z, voxel.w)
	_journal_mutex.unlock()

## Caller holds `_journal_mutex`.
func _note_column(x: int, z: int, value: int) -> void:
	if layer != OBJECTS or value == VoxelBlockCatalog.AIR or VoxelBlockCatalog.is_water(value):
		return
	_columns[Vector2i(x, z)] = true

## Whether any block other than water was ever written into this column of the object layer.
func has_column(x: int, z: int) -> bool:
	_journal_mutex.lock()
	var found := _columns.has(Vector2i(x, z))
	_journal_mutex.unlock()
	return found

func _path_for(position_in_blocks: Vector3i, lod: int) -> String:
	return root.path_join(_sanitise(block_id)).path_join(layer).path_join(str(lod)).path_join(
		"%d_%d_%d.bin" % [position_in_blocks.x, position_in_blocks.y, position_in_blocks.z])

## Lay one archived value into a buffer, in whichever channels this layer keeps.
func _apply(out_buffer: VoxelBuffer, x: int, y: int, z: int, value: int) -> void:
	if layer == GROUND:
		out_buffer.set_voxel_f(VoxelBlockCatalog.edit_sdf(value), x, y, z, VoxelBuffer.CHANNEL_SDF)
		out_buffer.set_voxel(VoxelBlockCatalog.edit_material(value), x, y, z, VoxelBuffer.CHANNEL_INDICES)
	else:
		out_buffer.set_voxel(value, x, y, z, CHANNEL)

## A block on disk is a sparse list of changed voxels, so the file stays small even when
## the player only removed a tunnel.
##
## The return value is VoxelStream::Result, not Godot's Error enum: RESULT_BLOCK_FOUND (2),
## RESULT_BLOCK_NOT_FOUND (1), RESULT_ERROR (0). The extension indexes a 3-entry table with
## it, so returning an Error such as ERR_DOES_NOT_EXIST (33) is out of bounds and logs
## "Index res = 33 is out of bounds".
func _load_voxel_block(out_buffer: VoxelBuffer, position_in_blocks: Vector3i, lod: int) -> int:
	# Player edits only ever exist at full resolution. Coarse blocks are derived by the
	# extension from LOD 0 data, so an archive lookup at LOD > 0 would return a block whose
	# coordinates mean something else entirely.
	if lod != 0:
		return RESULT_BLOCK_NOT_FOUND
	var path := _path_for(position_in_blocks, lod)
	if not FileAccess.file_exists(path):
		# No archive: let the generator produce untouched OSM terrain.
		return RESULT_BLOCK_NOT_FOUND
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		io_error = "读取失败：%s" % path
		return RESULT_ERROR
	if file.get_8() != FORMAT_VERSION:
		io_error = "存档版本不符：%s" % path
		return RESULT_ERROR
	var edge := file.get_8()
	var size := out_buffer.get_size()
	if edge != size.x or edge != size.y or edge != size.z:
		io_error = "存档尺寸不符（%d vs %d）：%s" % [edge, size.x, path]
		return RESULT_ERROR
	var count := file.get_32()
	# The file holds only the metres the player changed, so the rest of the block is the
	# generator's: generate it first, then lay the changes over it. Returning "found" tells the
	# terrain this buffer is the whole block — it does not run the generator on top — and an
	# earlier version that only filled air here reloaded every edited block as empty space around
	# its edits (measured: a dug bank came back with the sea beside it and the ground under it
	# gone). `fill`, not `clear()`, when there is no generator: `clear()` also resets the buffer
	# size to zero, which turns every set_voxel below into "Invalid position".
	if generator != null:
		generator.generate_block(out_buffer, _origin_of(position_in_blocks, out_buffer), lod)
	elif layer == GROUND:
		out_buffer.fill_f(VoxelBlockCatalog.SDF_LIMIT, VoxelBuffer.CHANNEL_SDF)
	else:
		out_buffer.fill(VoxelBlockCatalog.AIR, CHANNEL)
	var entries: Array[Vector4i] = []
	for i in count:
		if file.eof_reached():
			io_error = "存档被截断：%s" % path
			return RESULT_ERROR
		var x := file.get_8()
		var y := file.get_8()
		var z := file.get_8()
		var value := int(file.get_32())
		if x >= edge or y >= edge or z >= edge:
			io_error = "存档坐标越界（%d,%d,%d / %d）：%s" % [x, y, z, edge, path]
			return RESULT_ERROR
		_apply(out_buffer, x, y, z, value)
		entries.append(Vector4i(x, y, z, value))
	# Seeding the journal here is what lets this session re-save the block without
	# regenerating it: the file's entries are the diff, and the diff is what a save writes.
	_seed_journal(position_in_blocks, entries)
	return RESULT_BLOCK_FOUND

func _save_voxel_block(buffer: VoxelBuffer, position_in_blocks: Vector3i, lod: int) -> void:
	if lod != 0:
		return
	# Written straight from the recorded diff. `buffer` is the merged result of generator
	# output and edits, but re-deriving that diff here would cost a whole regeneration per
	# saved block, and the edit path already knows exactly which metres it touched.
	#
	# Known trade: a metre the player edits back to its pristine value keeps a redundant
	# entry, so the file is not deleted in that case the way the old diff-and-delete path
	# would have. A few wasted bytes beat a full `generate_block` per save.
	var changed := _entries_for(position_in_blocks)
	if not changed.is_empty():
		_write(position_in_blocks, lod, changed)
		return
	# No recorded edits but the terrain says this block is modified: some path wrote voxels
	# without recording them. Falling back to the old regenerate-and-diff keeps that edit
	# instead of silently dropping it on save. This should be unreachable in the game — the
	# journal is fed by every edit path — so treat it as a defect and say so rather than
	# paying the full generation cost quietly on every save.
	var derived := _derive_diff(buffer, position_in_blocks, lod)
	if derived.is_empty():
		_remove(position_in_blocks, lod)
		return
	push_warning("VoxelWorldStream: %s block %s was saved with unrecorded edits (%d metres); " % [
		layer, position_in_blocks, derived.size()] + "an edit path is bypassing VoxelWorldNode.write()/note_edit()")
	_write(position_in_blocks, lod, derived)

## The old save path, kept only as the safety net above. Regenerates the pristine block and
## diffs the merged buffer against it. A ground distance counts as changed once it moved by
## more than the archive's own resolution, so quantisation noise is not mistaken for an edit.
func _derive_diff(buffer: VoxelBuffer, position_in_blocks: Vector3i, lod: int) -> Array[Vector4i]:
	var size := buffer.get_size()
	var scratch := VoxelBuffer.new()
	scratch.create(size.x, size.y, size.z)
	generator.generate_block(scratch, _origin_of(position_in_blocks, buffer), lod)
	var changed: Array[Vector4i] = []
	for z in size.z:
		for y in size.y:
			for x in size.x:
				if layer == GROUND:
					var distance := buffer.get_voxel_f(x, y, z, VoxelBuffer.CHANNEL_SDF)
					var material := buffer.get_voxel(x, y, z, VoxelBuffer.CHANNEL_INDICES)
					if absf(distance - scratch.get_voxel_f(x, y, z, VoxelBuffer.CHANNEL_SDF)) > 2.0 / VoxelBlockCatalog.SDF_STEP \
							or material != scratch.get_voxel(x, y, z, VoxelBuffer.CHANNEL_INDICES):
						changed.append(Vector4i(x, y, z, VoxelBlockCatalog.pack_ground(distance, material)))
				else:
					var value := buffer.get_voxel(x, y, z, CHANNEL)
					if value != scratch.get_voxel(x, y, z, CHANNEL):
						changed.append(Vector4i(x, y, z, value))
	return changed

## The generator wants the block's first voxel, not its block coordinate. Both call sites used
## to pass the block coordinate, which generated the block sixteen times closer to the origin.
static func _origin_of(position_in_blocks: Vector3i, buffer: VoxelBuffer) -> Vector3i:
	return position_in_blocks * buffer.get_size().x

func _remove(position_in_blocks: Vector3i, lod: int) -> void:
	var path := _path_for(position_in_blocks, lod)
	if not FileAccess.file_exists(path):
		return
	var directory := DirAccess.open(path.get_base_dir())
	if directory != null:
		directory.remove(path.get_file())
	removed_blocks += 1

func _write(position_in_blocks: Vector3i, lod: int, voxels: Array[Vector4i]) -> void:
	var path := _path_for(position_in_blocks, lod)
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	# Temp file + rename: a half-written block is worse than a missing one, because a
	# missing block silently regenerates while a corrupt one crashes the load.
	var temp := path + ".tmp"
	var file := FileAccess.open(temp, FileAccess.WRITE)
	if file == null:
		io_error = "写入失败：%s" % temp
		return
	file.store_8(FORMAT_VERSION)
	# Always the full block edge, not the extents of the changed voxels: a later load needs
	# to know which coordinate space the file was written in before it reads any coordinate.
	file.store_8(VoxelWorldNode.DATA_BLOCK_SIZE)
	file.store_32(voxels.size())
	for voxel in voxels:
		file.store_8(voxel.x)
		file.store_8(voxel.y)
		file.store_8(voxel.z)
		file.store_32(voxel.w)
	file.close()
	var directory := DirAccess.open(path.get_base_dir())
	if directory != null and directory.file_exists(path.get_file()):
		directory.remove(path.get_file())
	if DirAccess.rename_absolute(temp, path) != OK:
		io_error = "存档改名失败：%s" % path
		return
	saved_blocks += 1

## True when the archive holds an edit for this block, used by the server to skip
## regenerating untouched terrain during a checkpoint.
func has_block(position_in_blocks: Vector3i, lod: int) -> bool:
	return FileAccess.file_exists(_path_for(position_in_blocks, lod))

static func _sanitise(id: String) -> String:
	return id.replace("/", "_").replace(":", "_").replace("\\", "_")

## Directory name for one OSM block. Kept next to the stream so the client and the
## dedicated server agree on where a block's edits live.
##
## `voxel-sdf`, not the `voxel-blocks` root the blocky world wrote: an archive is a list of
## differences from *its* generator, and laying a blocky world's diffs over smooth ground would
## put cubes of stone in the air and holes in the hills.
static func directory_for(id: String) -> String:
	return "user://voxel-sdf/" + _sanitise(id)
