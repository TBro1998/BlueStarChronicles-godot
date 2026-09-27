extends Node3D
## Nearby ruins use existing scrap meshes; empty sites retain a low rubble remnant.
const Art = preload("res://scripts/art/batch_01.gd")
var samples: WorldSamples
var session: Node
var visible_ruins: Dictionary = {}
var due := 0

func _process(_delta: float) -> void:
	if samples == null or Time.get_ticks_msec() < due: return
	due = Time.get_ticks_msec() + 300
	var camera := get_viewport().get_camera_3d()
	if camera == null: return
	var center := Vector2(camera.global_position.x, camera.global_position.z)
	var candidates: Array = []
	for id in samples.ruins:
		var p: Array = samples.ruins[id].position
		var distance := center.distance_squared_to(Vector2(p[0], p[1]))
		if distance < 8100.0: candidates.append([distance, str(id)])
	candidates.sort()
	var keep := {}
	for entry in candidates.slice(0, 192):
		var id: String = entry[1]
		var p: Array = samples.ruins[id].position
		if samples.water_column_at(p[0], p[1]).x < 0: continue
		keep[id] = true
		var remaining := int(samples.ruins[id].remaining)
		var known := session == null
		if session != null:
			known = session.resident_view.get("ruins", {}).has(id)
			remaining = int(session.resident_view.get("ruins", {}).get(id, 0))
		if not visible_ruins.has(id):
			var root := Node3D.new()
			root.position = Vector3(p[0], samples.ground_at(p[0], p[1]), p[1])
			var rubble := MeshInstance3D.new()
			rubble.name = "Rubble"
			rubble.mesh = Art.mesh("scrap_large")
			root.add_child(rubble)
			var label := Label3D.new()
			label.name = "Caption"
			label.position.y = 2.2
			label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
			label.font_size = 24
			label.pixel_size = 0.008
			root.add_child(label)
			add_child(root)
			visible_ruins[id] = root
		var node: Node3D = visible_ruins[id]
		node.get_node("Rubble").scale = Vector3.ONE * (1.0 if remaining > 0 or not known else 0.25)
		node.get_node("Caption").visible = entry[0] < 1600
		node.get_node("Caption").text = ("废墟 · 废料 %d · 靠近按 F 挖掘" % remaining if remaining > 0 else "废墟 · 已挖空") if known and session != null else "建筑废墟 · 地理预览"
	for id in visible_ruins.keys():
		if not keep.has(id):
			visible_ruins[id].queue_free()
			visible_ruins.erase(id)
