extends Button
## A single inventory or quickbar cell. The server owns every resulting move.
signal item_dropped(source_slot: int, item: String, target_slot: int)
const Equipment = preload("res://scripts/player/equipment.gd")
var slot_index := -1 # -1 means backpack storage.
var item_id := ""
var draggable := false
var locked := false

func _get_drag_data(_at_position: Vector2) -> Variant:
	if locked or not draggable or item_id.is_empty(): return null
	var preview := Label.new()
	preview.text = text
	preview.add_theme_color_override("font_color", Color.WHITE)
	set_drag_preview(preview)
	return {"source": slot_index, "item": item_id}

func _can_drop_data(_at_position: Vector2, data: Variant) -> bool:
	if locked or not data is Dictionary: return false
	var source := int(data.get("source", -2))
	var item := str(data.get("item", ""))
	if not Equipment.equippable(item): return false
	if slot_index < 0: return source >= 0
	return source != slot_index

func _drop_data(_at_position: Vector2, data: Variant) -> void:
	item_dropped.emit(int(data.source), str(data.item), slot_index)
