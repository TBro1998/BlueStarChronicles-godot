shader_type spatial;
// Far terrain: vertex-coloured, unlit by specular, and absent where the voxel world draws.
//
// Inside the block the voxels own the near field, so the far surface is cut away in a disc around
// the voxel streaming centre. Outside the block there are no voxels at all, so it is drawn right up
// to the edge. Distance fog comes from the environment, which is what hides where it ends.
render_mode cull_back, diffuse_lambert, specular_disabled;

uniform vec2 extent = vec2(0.0);
uniform vec3 focus = vec3(0.0);
uniform float inner_radius = 112.0;
uniform float atlas_mean = 0.76;

varying vec3 world;

void vertex() {
	world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	bool inside = world.x >= 0.0 && world.z >= 0.0 && world.x <= extent.x && world.z <= extent.y;
	if (inside && distance(world.xz, focus.xz) < inner_radius) {
		discard;
	}
	// As the voxel material has it: palette colour taken as linear, times the atlas's brightness.
	ALBEDO = COLOR.rgb * atlas_mean;
	ROUGHNESS = 1.0;
}
