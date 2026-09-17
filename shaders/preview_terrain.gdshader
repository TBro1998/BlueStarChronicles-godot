shader_type spatial;
// Voxel Tools Transvoxel CUSTOM0 layout (Zylann/godot_voxel, MIT).
uniform int u_transition_mask;
uniform sampler2D cover_map : source_color, filter_nearest, repeat_disable;
uniform vec2 block_extent;
varying vec3 world_position;
void vertex() {
	int data = floatBitsToInt(CUSTOM0.a);
	int mask = u_transition_mask & 255;
	float secondary = float((mask & (data & 63)) != 0 && (((data >> 8) & 63) & ~mask) == 0);
	VERTEX = mix(VERTEX, CUSTOM0.xyz, secondary);
	int transition = (data >> 16) & 255;
	VERTEX *= float(transition == 0 || (transition & u_transition_mask) != 0);
	world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}
void fragment() {
	if (world_position.x < 0.0 || world_position.z < 0.0 || world_position.x > block_extent.x || world_position.z > block_extent.y) { discard; }
	vec3 color = texture(cover_map, world_position.xz / block_extent).rgb;
	float detail = sin(world_position.x * 0.37) * sin(world_position.z * 0.41);
	ALBEDO = color * (0.96 + detail * 0.04);
	ROUGHNESS = 0.92;
}
