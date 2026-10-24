// Water for the voxel fluid models (`VoxelBlockyModelFluid`).
//
// The blocky mesher does not give a fluid face texture coordinates. It stores flow instead:
// UV.x is the axis the face is projected on (0 = x, 1 = y, 2 = z) and UV.y the flow state,
// 0..7 an angle in eighths of a turn starting at +X and turning towards -Z, 8 for still water.
// Side faces always flow down. So the ripples are procedural and projected from world space,
// and they drift along the flow the mesher worked out from the neighbouring levels.
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, specular_schlick_ggx;

uniform vec4 water_color : source_color = vec4(0.12, 0.30, 0.48, 0.74);
uniform vec4 crest_color : source_color = vec4(0.58, 0.76, 0.88, 1.0);
// Metres per second the ripples travel on moving water.
uniform float flow_speed = 0.9;
// Ripples per metre.
uniform float ripple_scale = 1.4;

varying vec3 world_position;
varying flat vec2 flow;

void vertex() {
	world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	flow = UV;
}

// Gentle swell for still water: two crossing waves, so no direction reads as a current.
float swell(vec2 p) {
	return 0.5 + 0.25 * sin(p.x * 2.1 + sin(p.y * 1.3)) + 0.25 * sin(p.y * 1.7 - p.x * 0.7);
}

// Thin streaks running with the current, wavering a little so they do not read as stripes.
float streaks(vec2 p, vec2 direction) {
	vec2 across_axis = vec2(-direction.y, direction.x);
	float along = dot(p, direction);
	float across = dot(p, across_axis);
	return 0.5 + 0.5 * sin(across * 4.5 + sin(along * 0.9) * 1.8);
}

void fragment() {
	int axis = int(round(flow.x));
	vec2 plane;
	vec2 direction = vec2(0.0);
	if (axis == 1) {
		plane = world_position.xz;
		if (flow.y < 7.5) {
			float angle = flow.y * PI * 0.25;
			direction = vec2(cos(angle), -sin(angle));
		}
	} else {
		plane = axis == 0 ? world_position.zy : world_position.xy;
		direction = vec2(0.0, -1.0);
	}
	float crest;
	if (length(direction) > 0.5) {
		vec2 p = (plane - direction * TIME * flow_speed) * ripple_scale;
		crest = smoothstep(0.86, 1.0, streaks(p, direction)) * 0.4;
	} else {
		vec2 p = (plane + vec2(TIME * 0.05, TIME * 0.03)) * ripple_scale;
		crest = smoothstep(0.8, 1.0, swell(p)) * 0.12;
	}
	ALBEDO = mix(water_color.rgb, crest_color.rgb, crest);
	ALPHA = mix(water_color.a, 0.9, crest);
	ROUGHNESS = 0.08;
	SPECULAR = 0.6;
}
