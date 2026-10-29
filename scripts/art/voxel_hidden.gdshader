// Draws nothing. The blocky layer still holds every plant as a block — that block is what the
// crosshair hits, what a trunk collides with and what the harvest layer removes — but the plant
// itself is drawn by `PlantField` on the smooth ground's real surface. A block model can only sit
// on its metre's floor, which left plants hanging over the downhill side of every slope.
//
// Every vertex goes outside the clip volume, so the surface costs a vertex pass and no pixels,
// in the colour pass and the shadow pass alike.
shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled;

void vertex() {
	POSITION = vec4(2.0, 2.0, 2.0, 1.0);
}

void fragment() {
	discard;
}
