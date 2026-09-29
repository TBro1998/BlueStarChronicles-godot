extends GutTest
## Client rubble dressing: merged debris between neighbours, 250m streaming, no colliders.
const Field = preload("res://scripts/world/ruin_field.gd")
const Presentation = preload("res://scripts/world/ruin_presentation.gd")
const Resources = preload("res://scripts/world/ruin_resources.gd")

class FlatBlock extends WorldSamples:
	func _init() -> void:
		extent_m = Vector2(1024, 1024)
		block_id = "ruin-test"
	func class_at(_x: float, _z: float) -> int: return 50
	func ground_at(_x: float, _z: float) -> float: return 1.0
	func water_column_at(x: float, _z: float) -> Vector3:
		return Vector3(-1.0 if x > 900.0 else 100.0, 0, 1.0)

class FakeSession extends Node:
	var resident_view := {}

func _site(samples: WorldSamples, id: String, center: Vector2, size: Vector2, height: float = 9.0) -> void:
	samples.ruins[id] = {"position": [center.x - size.x * 0.5, center.y - size.y * 0.5], "remaining": 2,
		"building": "apartments", "footprint": {"center": [center.x, center.y], "size": [size.x, size.y], "angle": 0.0}, "height": height}

func test_catalog_keeps_authority_point_and_adds_visual_footprint() -> void:
	var snapshot := {"bbox": [0.0, 0.0, 0.01, 0.01], "osm": {"features": [{"id": "way/7", "geometry": {"type": "Point", "coordinates": [0.002, 0.008]},
		"properties": {"building": "industrial", "ruin_height_m": 12.0, "ruin_footprint": {"center": [0.0025, 0.0075], "length_m": 40.0, "width_m": 12.0, "angle_deg": 90.0}}}]}}
	var ruin: Dictionary = Resources.catalog(snapshot, Vector2(1000, 1000))["way/7"]
	assert_almost_eq(float(ruin.position[0]), 200.0, 0.01, "dig point stays on the representative node")
	assert_almost_eq(float(ruin.position[1]), 200.0, 0.01)
	assert_eq(ruin.remaining, Resources.YIELD)
	assert_eq(ruin.building, "industrial")
	assert_almost_eq(float(ruin.footprint.center[0]), 250.0, 0.01)
	assert_almost_eq(float(ruin.footprint.center[1]), 250.0, 0.01)
	assert_almost_eq(float(ruin.footprint.angle), -PI / 2, 0.001, "geographic CCW angle maps to local X east, Z south")
	assert_eq(ruin.height, 12.0)

func test_neighbouring_footprints_merge_into_one_debris_field() -> void:
	var samples := FlatBlock.new()
	# Two 12m buildings with a 6m street gap merge; a third 60m away stays separate.
	_site(samples, "a", Vector2(100, 100), Vector2(12, 12))
	_site(samples, "b", Vector2(118, 100), Vector2(12, 12))
	_site(samples, "c", Vector2(190, 100), Vector2(12, 12))
	var field = Field.new(samples)
	for x in range(100, 119, 2):
		assert_gt(field.thickness_at(Vector2(x, 100)), 0.1, "continuous rubble across the gap at x=%d" % x)
	assert_eq(field.thickness_at(Vector2(155, 100)), 0.0, "distant buildings keep bare ground between them")
	assert_gt(field.thickness_at(Vector2(190, 100)), 0.1)
	# A taller building spreads farther than a hut of the same footprint.
	var tall := FlatBlock.new()
	_site(tall, "t", Vector2(100, 100), Vector2(10, 10), 30.0)
	var low := FlatBlock.new()
	_site(low, "l", Vector2(100, 100), Vector2(10, 10), 3.0)
	assert_gt(Field.new(tall).sites[0].spread, Field.new(low).sites[0].spread)
	assert_gt(Field.new(tall).sites[0].peak, Field.new(low).sites[0].peak)
	# Chunk borders share nodes, so heaps across a 64m boundary have no seam.
	_site(samples, "edge", Vector2(128, 60), Vector2(20, 10))
	field = Field.new(samples)
	var left: Dictionary = field.chunk(Vector2i(1, 0))
	var right: Dictionary = field.chunk(Vector2i(2, 0))
	for z in Field.SIDE:
		assert_eq(left.thickness[z * Field.SIDE + Field.SIDE - 1], right.thickness[z * Field.SIDE], "shared border row %d" % z)

func test_streaming_stays_client_side_within_250m() -> void:
	var samples := FlatBlock.new()
	for i in 40: _site(samples, "r%d" % i, Vector2(40 + (i % 8) * 16, 40 + (i / 8) * 90), Vector2(10, 8))
	_site(samples, "far", Vector2(700, 700), Vector2(10, 10))
	_site(samples, "wet", Vector2(950, 100), Vector2(10, 10))
	var session := FakeSession.new()
	add_child_autofree(session)
	session.resident_view = {"ruins": {"r0": 0, "r1": 2}}
	var ruins: Node3D = Presentation.new()
	ruins.samples = samples
	ruins.session = session
	# Lambdas capture locals by value, so the moving focus lives in a shared dictionary.
	var spot := {"at": Vector3(80, 1, 200)}
	var at: Vector3 = spot.at
	ruins.focus = func() -> Vector3: return spot.at
	add_child_autofree(ruins)
	ruins.set_process(false)
	for i in 40: ruins._process(0.0)
	assert_gt(ruins.chunks.size(), 0)
	for key: Vector2i in ruins.chunks:
		assert_lte(ruins._distance(Vector2(at.x, at.z), key), Presentation.RANGE)
		assert_eq(ruins.chunks[key].find_children("*", "CollisionObject3D", true, false).size(), 0, "rubble is visual only")
	assert_false(ruins.chunks.has(Vector2i(10, 10)), "ruins beyond 250m are not built")
	ruins.refresh(Vector2(at.x, at.z))
	assert_false(ruins.markers.has("r0"), "emptied ruins drop their scrap marker")
	assert_true(ruins.markers.has("r1"))
	assert_true(ruins.markers.has("r9"), "unreported ruins inside 250m keep their marker")
	assert_false(ruins.markers.has("far"))
	assert_lte(ruins.markers.size(), Presentation.MARKER_LIMIT)
	assert_eq(ruins.marker_instance.multimesh.instance_count, ruins.markers.size())
	var shown: Array = ruins.labels.filter(func(label: Label3D) -> bool: return label.visible)
	assert_lte(shown.size(), Presentation.LABELS)
	# Moving away evicts distant chunks; authority state is never written.
	spot.at = Vector3(700, 1, 700)
	for i in 40: ruins._process(0.0)
	assert_false(ruins.chunks.has(Vector2i(1, 3)), "chunks beyond range are evicted")
	assert_eq(session.resident_view, {"ruins": {"r0": 0, "r1": 2}})
