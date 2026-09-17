class_name GeographicWaterGenerator
extends VoxelGeneratorScript
## Attach to a separate bounded VoxelLodTerrain with a water material and collisions disabled.
## Water surface extraction uses CHANNEL_SDF; it must never become solid ground collision.
const Samples = preload("res://scripts/world/world_samples.gd")
var _samples: Samples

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
	for z in size.z:
		for x in size.x:
			for y in size.y:
				var position := origin_in_voxels + Vector3i(x, y, z) * stride
				out_buffer.set_voxel_f(_samples.water_sdf_at(position.x, position.y, position.z) / stride,
					x, y, z, VoxelBuffer.CHANNEL_SDF)
