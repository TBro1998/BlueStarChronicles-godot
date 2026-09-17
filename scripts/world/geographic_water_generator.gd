class_name GeographicWaterGenerator
extends VoxelGeneratorScript
## Attach to a separate bounded VoxelLodTerrain with a water material and collisions disabled.
## Water surface extraction uses CHANNEL_SDF; it must never become solid ground collision.
const Samples = preload("res://scripts/world/world_samples.gd")
var _samples: Samples
# Visual top-surface extraction avoids losing a shallow volume between coarse Y samples.
# Default remains the full liquid SDF used by existing sampling tests.
@export var surface_only := false

func configure(samples: Samples) -> Error:
	if _samples != null:
		return ERR_ALREADY_IN_USE
	if samples == null or samples.water_revision.is_empty() or not samples.generation_issues.is_empty():
		return ERR_UNAVAILABLE
	samples.seal()
	_samples = samples
	return OK

func _get_used_channels_mask() -> int:
	return VoxelBuffer.CHANNEL_SDF_BIT

func _generate_block(out_buffer: VoxelBuffer, origin_in_voxels: Vector3i, lod: int) -> void:
	assert(_samples != null, "Configure solved water samples before generation")
	var size := out_buffer.get_size()
	var stride := 1 << lod
	out_buffer.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_32_BIT)
	var values := PackedFloat32Array()
	values.resize(size.x * size.y * size.z)
	for z in size.z:
		for x in size.x:
			var column := _samples.water_column_at(origin_in_voxels.x + x * stride, origin_in_voxels.z + z * stride)
			for y in size.y:
				var world_y := float(origin_in_voxels.y + y * stride)
				var liquid := maxf(column.x, 0.001) if column.x >= 0.0 else maxf(column.x, maxf(world_y - column.y, column.z - world_y))
				if surface_only:
					liquid = maxf(column.x, world_y - column.y)
				values[(z * size.x + x) * size.y + y] = liquid / stride
	out_buffer.set_channel_from_byte_array(VoxelBuffer.CHANNEL_SDF, values.to_byte_array())
