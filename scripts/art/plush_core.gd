extends Node3D
## Unassembled player core. Shared short-fibre geometry, no gameplay/collision.
const RADIUS := 0.65
const CENTER := Vector3(0, 0.90, 0)
const FUR_COLOR := Color("ecd4b5")
const FIBRE_COUNT := 8200
static var _fur_mesh: ArrayMesh
var floating: Node3D
var phase := 0.0

static func fur_mesh() -> ArrayMesh:
	if _fur_mesh != null: return _fur_mesh
	var rng := RandomNumberGenerator.new()
	rng.seed = 731205
	var surface := SurfaceTool.new()
	surface.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in FIBRE_COUNT:
		var y := rng.randf_range(-1, 1)
		var angle := rng.randf_range(0, TAU)
		var radius := sqrt(1.0 - y * y)
		var normal := Vector3(cos(angle) * radius, y, sin(angle) * radius)
		# Keep the embroidered face clear of fibres.
		if normal.z < -0.84 and normal.y > -0.32 and normal.y < 0.38: continue
		var tangent := normal.cross(Vector3.UP if absf(y) < 0.9 else Vector3.RIGHT).normalized()
		var bitangent := normal.cross(tangent)
		var root := normal * (RADIUS - 0.007)
		var tip := normal * (RADIUS + rng.randf_range(0.014, 0.030)) + tangent * 0.006
		var tint := FUR_COLOR.lightened(rng.randf_range(0.0, 0.18))
		for axis in [tangent, bitangent]:
			for vertex in [root - axis * 0.006, root + axis * 0.006, tip]:
				surface.set_normal(normal)
				var fibre_color := tint
				fibre_color.a = 0.0 if vertex == tip else 0.85
				surface.set_color(fibre_color)
				surface.add_vertex(vertex)
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.vertex_color_is_srgb = true
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.roughness = 1.0
	surface.set_material(material)
	_fur_mesh = surface.commit()
	return _fur_mesh

func _sphere(size: Vector3, at: Vector3, color: Color, unshaded := false) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	var mesh := SphereMesh.new()
	mesh.radius = 0.5
	mesh.height = 1.0
	mesh.radial_segments = 32
	mesh.rings = 16
	node.mesh = mesh
	node.scale = size
	node.position = at
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 1.0
	if unshaded: material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	node.material_override = material
	floating.add_child(node)
	return node

func _ready() -> void:
	name = "PlushCore"
	floating = Node3D.new()
	add_child(floating)
	_sphere(Vector3.ONE * RADIUS * 2, CENTER, FUR_COLOR).name = "RoundBody"
	var fuzz := MeshInstance3D.new()
	fuzz.name = "ShortFur"
	fuzz.mesh = fur_mesh()
	fuzz.position = CENTER
	# Keep the round silhouette at range without paying for subpixel fibres.
	fuzz.visibility_range_end = 45.0
	fuzz.visibility_range_end_margin = 5.0
	fuzz.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	floating.add_child(fuzz)
	for side in [-1.0, 1.0]:
		_sphere(Vector3(0.14, 0.18, 0.07), CENTER + Vector3(side * 0.205, 0.09, -0.608), Color("283443"))
		_sphere(Vector3(0.035, 0.045, 0.018), CENTER + Vector3(side * 0.205 - 0.023, 0.13, -0.645), Color("fff8eb"), true)
		_sphere(Vector3(0.17, 0.085, 0.034), CENTER + Vector3(side * 0.31, -0.10, -0.566), Color("dc9992"))
	_sphere(Vector3(0.085, 0.065, 0.045), CENTER + Vector3(0, -0.065, -0.650), Color("95695d"))
	_sphere(Vector3(0.085, 0.025, 0.022), CENTER + Vector3(0, -0.155, -0.630), Color("674940"))

func present(delta: float, moving: bool) -> void:
	phase += delta * (10.0 if moving else 2.0)
	floating.position.y = sin(phase) * (0.045 if moving else 0.015)
	floating.rotation.z = sin(phase * 0.5) * (0.07 if moving else 0.015)
