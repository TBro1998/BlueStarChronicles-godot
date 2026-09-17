shader_type spatial;
uniform int u_transition_mask;
uniform vec2 block_extent;
varying vec3 world_position;
varying float top_face;
void vertex() {
	int data = floatBitsToInt(CUSTOM0.a);
	int mask = u_transition_mask & 255;
	float secondary = float((mask & (data & 63)) != 0 && (((data >> 8) & 63) & ~mask) == 0);
	VERTEX = mix(VERTEX, CUSTOM0.xyz, secondary);
	int transition = (data >> 16) & 255;
	VERTEX *= float(transition == 0 || (transition & u_transition_mask) != 0);
	world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	top_face = NORMAL.y;
}
void fragment() {
	if (top_face < 0.15 || world_position.x < 0.0 || world_position.z < 0.0 || world_position.x > block_extent.x || world_position.z > block_extent.y) { discard; }
	float footprint = max(length(dFdx(world_position.xz)), length(dFdy(world_position.xz)));
	float ripple = sin(world_position.x * 0.7 + TIME * 0.6) * cos(world_position.z * 0.5 - TIME * 0.4) * (1.0 - smoothstep(0.5, 2.0, footprint));
	ALBEDO = vec3(0.035, 0.28, 0.32) + vec3(0.012, 0.022, 0.02) * ripple;
	ROUGHNESS = 0.24;
	METALLIC = 0.15;
}
