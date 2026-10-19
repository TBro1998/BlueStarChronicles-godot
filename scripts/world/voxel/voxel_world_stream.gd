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
## Layout: `<root>/<block_id>/<lod>/<x>_<y>_<z>.bin`, written atomically through a temp
## file so a crash mid-write cannot leave a half-block that would corrupt the world.

## `RESULT_ERROR` / `RESULT_BLOCK_FOUND` / `RESULT_BLOCK_NOT_FOUND` come from
## VoxelStreamScript. Do not redeclare them: a GDScript const with the same name as a native
## member fails to parse ("Member redefined"), which silently disables the whole stream.

## Bumped when the on-disk layout changes. v2 records the edge length the file was written
## for, because VoxelLodTerrain hands a *different* buffer size per LOD (16 at LOD 0, 8 at
## LOD 1, ...) and a coordinate valid at one LOD is out of range at another.
const FORMAT_VERSION := 2
## Same channel the generator writes. Saved blocks only ever contain this one.
const CHANNEL := 0

var root := ""
var block_id := ""
var io_error := ""
## Pristine-block source. GodotVoxel hands `_save_voxel_block` the merged result of
## generator output and player edits, so the only way to recover *what the player changed*
## is to regenerate the untouched block and diff against it.
var generator: VoxelGeneratorScript

## Number of blocks written and removed since construction, so a session can report how
## much of the world was actually modified without walking the archive.
var saved_blocks := 0
var removed_blocks := 0

func configure(directory: String, id: String, source: VoxelGeneratorScript) -> Error:
	if not directory.begins_with("user://") and not directory.begins_with("res://"):
		return ERR_INVALID_PARAMETER
	if id.is_empty() or source == null:
		return ERR_INVALID_PARAMETER
	root = directory
	block_id = id
	generator = source
	DirAccess.make_dir_recursive_absolute(root.path_join(_sanitise(id)))
	return OK

func _get_used_channels_mask() -> int:
	return 1 << CHANNEL

func _path_for(position_in_blocks: Vector3i, lod: int) -> String:
	return root.path_join(_sanitise(block_id)).path_join(str(lod)).path_join(
		"%d_%d_%d.bin" % [position_in_blocks.x, position_in_blocks.y, position_in_blocks.z])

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
	# `VoxelBuffer.clear()` also resets the buffer size to zero, which turns every
	# set_voxel below into "Invalid position". `fill` clears the contents and keeps the
	# dimensions the streaming system allocated.
	out_buffer.fill(VoxelBlockCatalog.AIR, CHANNEL)
	for i in count:
		if file.eof_reached():
			io_error = "存档被截断：%s" % path
			return RESULT_ERROR
		var x := file.get_8()
		var y := file.get_8()
		var z := file.get_8()
		var value := file.get_8()
		if x >= edge or y >= edge or z >= edge:
			io_error = "存档坐标越界（%d,%d,%d / %d）：%s" % [x, y, z, edge, path]
			return RESULT_ERROR
		out_buffer.set_voxel(value, x, y, z, CHANNEL)
	return RESULT_BLOCK_FOUND

func _save_voxel_block(buffer: VoxelBuffer, position_in_blocks: Vector3i, lod: int) -> void:
	if lod != 0:
		return
	var size := buffer.get_size()
	var scratch := VoxelBuffer.new()
	scratch.create(size.x, size.y, size.z)
	generator.generate_block(scratch, position_in_blocks, lod)
	var changed: Array[Vector4i] = []
	for z in size.z:
		for y in size.y:
			for x in size.x:
				var value := buffer.get_voxel(x, y, z, CHANNEL)
				if value != scratch.get_voxel(x, y, z, CHANNEL):
					changed.append(Vector4i(x, y, z, value))
	# A block that matches the generator exactly has nothing worth keeping on disk; delete
	# any stale archive instead of writing an empty one.
	if changed.is_empty():
		_remove(position_in_blocks, lod)
		return
	_write(position_in_blocks, lod, changed)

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
		file.store_8(voxel.w)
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
static func directory_for(id: String) -> String:
	return "user://voxel-blocks/" + _sanitise(id)
