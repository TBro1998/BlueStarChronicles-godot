class_name GeographicVoxelGenerator
extends VoxelGeneratorScript
## Pure sampling only: no HTTP, disk access, resource initialization or node mutation.
## Attach after configure(), and set terrain bounds to the selected cell's local extent.

const Samples = preload("res://scripts/world/world_samples.gd")
var _samples: Samples

func configure(samples: Samples) -> Error:
	if _samples != null:
		return ERR_ALREADY_IN_USE
	if samples == null or samples.extent_m.x <= 0.0:
		return ERR_INVALID_DATA
	if not samples.generation_issues.is_empty():
		return ERR_UNAVAILABLE
	samples.seal()
	_samples = samples
	return OK

func _get_used_channels_mask() -> int:
	return VoxelBuffer.CHANNEL_SDF_BIT | VoxelBuffer.CHANNEL_DATA5_BIT | VoxelBuffer.CHANNEL_DATA6_BIT

func _generate_block(out_buffer: VoxelBuffer, origin_in_voxels: Vector3i, lod: int) -> void:
	assert(_samples != null, "Configure geographic samples before generation")
	var size := out_buffer.get_size()
	var stride := 1 << lod
	out_buffer.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_32_BIT)
	out_buffer.set_channel_depth(VoxelBuffer.CHANNEL_DATA6, VoxelBuffer.DEPTH_32_BIT)
	var sdf := PackedFloat32Array()
	var liquid_values := PackedFloat32Array()
	var covers := PackedByteArray()
	var count := size.x * size.y * size.z
	sdf.resize(count)
	liquid_values.resize(count)
	covers.resize(count)
	# VoxelBuffer channel bytes are ordered ZXY (Y is contiguous).
	for z in size.z:
		var world_z := float(origin_in_voxels.z + z * stride)
		for x in size.x:
			var world_x := float(origin_in_voxels.x + x * stride)
			var column := _samples.water_column_at(world_x, world_z)
			var height := column.z
			var cover := _samples.class_at(world_x, world_z)
			for y in size.y:
				var world_y := float(origin_in_voxels.y + y * stride)
				var index := (z * size.x + x) * size.y + y
				sdf[index] = (world_y - height) / stride
				covers[index] = cover
				# Independent liquid SDF: never merge water into solid terrain/collision.
				var liquid := maxf(column.x, 0.001) if column.x >= 0.0 else maxf(column.x, maxf(world_y - column.y, column.z - world_y))
				liquid_values[index] = liquid / stride
	out_buffer.set_channel_from_byte_array(VoxelBuffer.CHANNEL_SDF, sdf.to_byte_array())
	if out_buffer.get_channel_depth(VoxelBuffer.CHANNEL_DATA5) == VoxelBuffer.DEPTH_8_BIT:
		out_buffer.set_channel_from_byte_array(VoxelBuffer.CHANNEL_DATA5, covers)
	else:
		# Preserve a caller's wider categorical channel format.
		for z in size.z:
			for x in size.x:
				out_buffer.fill_area(covers[(z * size.x + x) * size.y], Vector3i(x, 0, z), Vector3i(x + 1, size.y, z + 1), VoxelBuffer.CHANNEL_DATA5)
	out_buffer.set_channel_from_byte_array(VoxelBuffer.CHANNEL_DATA6, liquid_values.to_byte_array())
