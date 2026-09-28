class_name WorldTravel
extends RefCounted
## Session-only navigation state. Saved selection is never admission authority.
static var selection: Dictionary = {}
static var map_center := Vector2(121.475, 31.225)
static var notice := ""
static var client_config: Dictionary = {}
static var identity_slot := 1
static var map_zoom := 3
static var auto_enter_current_block := false
static var auto_resume_checked := false

static func validate_selection(record: Dictionary) -> Dictionary:
	var longitude: Variant = record.get("longitude")
	var latitude: Variant = record.get("latitude")
	if not (longitude is float or longitude is int) or not (latitude is float or latitude is int):
		return {}
	var block := MapCoordinates.block_at(float(longitude), float(latitude))
	if block.is_empty() or not block.covered or block.block_id != record.get("block_id"):
		return {}
	return block
