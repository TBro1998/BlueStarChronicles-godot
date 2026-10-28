extends RefCounted
## The material of the smooth ground. One `ShaderMaterial` for the whole terrain: unlike the
## blocky layer, whose models each carry their own material, the Transvoxel mesh is a single
## surface whose per-vertex material id (`CUSTOM1`) the shader decodes to pick a palette, and
## whose normal decides meadow on top and rock down the sides.
##
## Loaded by path, like the other voxel scripts, so the rules-only worker image never needs the
## editor class cache to resolve it.

const TerrainShader = preload("res://scripts/art/voxel_terrain.gdshader")

static func build() -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = TerrainShader
	return material
