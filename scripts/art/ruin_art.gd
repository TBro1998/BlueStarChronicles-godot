extends RefCounted
## Ground-origin Blender ruin scatter pieces, cached once and shared by every rubble chunk.
const ROOT := "res://assets/art/ruins/"
const KIT := ["ruin_chunks", "ruin_slab", "ruin_wall", "ruin_beams", "ruin_overgrowth", "ruin_scrap"]
## sRGB rubble ground tones per building family; mixed per cell so merged heaps stay varied.
const TONES := {
	"residential": ["8E5540", "6A3E30", "BDB29C", "958A76", "675B48"],
	"block": ["98998F", "696C66", "958A76", "4E4538", "98998F"],
	"industrial": ["696C66", "5A3826", "58636A", "4E4538", "8A4D2E"],
	"minor": ["66503A", "675B48", "958A76", "4E4538"],
}
const DIRT := ["675B48", "4E4538"]
static var _meshes: Dictionary = {}
static var _ground: StandardMaterial3D

static func mesh(id: String) -> Mesh:
	assert(id in KIT, "Unknown ruin asset: " + id)
	if not _meshes.has(id):
		var scene := load(ROOT + id + ".glb") as PackedScene
		var root := scene.instantiate() as Node3D
		var node := root.find_children("*", "MeshInstance3D", true, false)[0] as MeshInstance3D
		# Exports bake geometry into ground-origin meshes, with identity node transforms.
		assert(node.transform.is_equal_approx(Transform3D.IDENTITY))
		var result := node.mesh.duplicate() as Mesh
		for surface in result.get_surface_count():
			var mat := result.surface_get_material(surface).duplicate() as StandardMaterial3D
			mat.vertex_color_use_as_albedo = true
			result.surface_set_material(surface, mat)
		_meshes[id] = result
		root.free()
	return _meshes[id]

static func ground_material() -> StandardMaterial3D:
	if _ground == null:
		_ground = StandardMaterial3D.new()
		_ground.vertex_color_use_as_albedo = true
		_ground.vertex_color_is_srgb = true
		_ground.roughness = 1.0
		# Generated faceted rubble: winding differs per facet fold, so draw both sides.
		_ground.cull_mode = BaseMaterial3D.CULL_DISABLED
	return _ground
