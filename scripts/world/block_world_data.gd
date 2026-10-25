class_name BlockWorldData
extends RefCounted

const BUNDLE := "res://data/shanghai_preview/"

static func bundled_payload(block: Dictionary) -> Dictionary:
	var meta: Variant = JSON.parse_string(FileAccess.get_file_as_string(BUNDLE + "manifest.json"))
	if not meta is Dictionary or meta.get("block_id") != block.get("block_id"):
		return {}
	var payload := {"block_id": block.block_id, "source": "内置上海地理数据", "playable_admission": false}
	for item in [["snapshot.json", "snapshot_revision", "terrain", "snapshot"], ["water.json", "water_revision", "water", "solution"]]:
		var revision := str(meta.get(item[1], ""))
		if revision.length() != 64 or FileAccess.get_sha256(BUNDLE + item[0]) != revision:
			return {"error": "内置区块数据校验失败"}
		var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(BUNDLE + item[0]))
		if not data is Dictionary:
			return {"error": "内置区块数据格式错误"}
		payload[item[2]] = {"revision": revision, item[3]: data}
	return payload

static func validate_payload(block: Dictionary, payload: Dictionary) -> String:
	if WorldTravel.validate_selection(block).is_empty() or payload.get("block_id") != block.get("block_id"):
		return "世界数据与选区不一致"
	var envelope: Variant = payload.get("terrain", {})
	if not envelope is Dictionary or not envelope.get("snapshot") is Dictionary:
		return "区块地表数据缺失"
	var snapshot: Dictionary = envelope.snapshot
	if snapshot.get("block_id") != block.block_id:
		return "地形编号与选区不一致"
	var bounds: Variant = snapshot.get("bbox", [])
	if not bounds is Array or bounds.size() != 4:
		return "区块边界数据错误"
	var expected: Dictionary = WorldTravel.validate_selection(block)
	for index in 4:
		if not (bounds[index] is float or bounds[index] is int) or not is_finite(float(bounds[index])) or absf(float(bounds[index]) - float(expected.bbox[index])) > 0.000001:
			return "地形边界与选区不一致"
	if payload.get("water") != null and not payload.water is Dictionary:
		return "区块水体数据格式错误"
	return ""

static func prepare(block: Dictionary, payload: Dictionary) -> Dictionary:
	var issue := validate_payload(block, payload)
	if not issue.is_empty():
		return {"error": issue}
	var samples := WorldSamples.new()
	var result := samples.configure(payload.terrain)
	var water: GeographicWaterMesh
	if result == OK and payload.get("water") != null:
		result = samples.configure_water(payload.water)
		if result == OK:
			water = GeographicWaterMesh.new()
			result = water.configure(samples, payload.water.solution)
	var ground := GeographicTerrain.new()
	if result == OK:
		result = ground.configure(samples)
	if result != OK:
		return {"error": "区块地表或水体未通过校验：" + error_string(result)}
	# Preview-only terrain around the block, passed through untouched: it is not part of the
	# locked snapshot, so it is never validated as one, and the far-terrain layer that reads it
	# rejects a malformed ring on its own without costing the world.
	var ring: Variant = payload.get("surroundings")
	return {"samples": samples, "ground": ground, "water": water,
		"surroundings": ring if ring is Dictionary else {}}
