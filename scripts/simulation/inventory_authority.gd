class_name InventoryAuthority
extends RefCounted
## Pure dedicated-server reducer. A single aggregate contains all inventories
## that must recover together; no mutations are published before persistence.
## Quantities and capacity are item counts, not weight or equipment rules.
const MAX_QUANTITY := 1000000000

static func valid_quantity(value: Variant, allow_zero: bool = true) -> bool:
	if not (value is int or value is float): return false
	if not is_finite(float(value)): return false
	return float(value) == floor(float(value)) and value >= (0 if allow_zero else 1) and value <= MAX_QUANTITY

static func validate(snapshot: Dictionary) -> String:
	if snapshot.get("schema") != 1 or not valid_quantity(snapshot.get("revision")): return "inventory_schema_invalid"
	if not snapshot.get("inventories") is Dictionary: return "inventories_required"
	for id in snapshot.inventories:
		if not id is String or id.is_empty(): return "inventory_id_invalid"
		var inventory: Variant = snapshot.inventories[id]
		if not inventory is Dictionary or not inventory.get("owner") is String: return "inventory_owner_invalid"
		if not valid_quantity(inventory.get("capacity")) or not inventory.get("items") is Dictionary: return "inventory_invalid"
		var total := 0
		for item in inventory.items:
			if not item is String or item.is_empty() or not valid_quantity(inventory.items[item]): return "inventory_item_invalid"
			total += int(inventory.items[item])
			if total > int(inventory.capacity): return "inventory_capacity"
	return ""

static func extract(snapshot: Dictionary, actor: String, inventory_id: String, expected_revision: int) -> Dictionary:
	var error := validate(snapshot)
	if not error.is_empty(): return {"error": error}
	if int(snapshot.revision) != expected_revision: return {"error": "inventory_revision_conflict"}
	if not snapshot.inventories.has(inventory_id): return {"error": "inventory_missing"}
	if actor.is_empty() or snapshot.inventories[inventory_id].owner != actor: return {"error": "inventory_owner_required"}
	var source := snapshot.duplicate(true)
	var carried := {"schema": 1, "revision": 0, "inventories": {inventory_id: source.inventories[inventory_id].duplicate(true)}}
	source.inventories.erase(inventory_id)
	source.revision = expected_revision + 1
	return {"snapshot": source, "other_snapshot": carried}

static func attach(snapshot: Dictionary, carried: Dictionary, actor: String, expected_revision: int) -> Dictionary:
	for input: Dictionary in [snapshot, carried]:
		var error := validate(input)
		if not error.is_empty(): return {"error": error}
	if int(snapshot.revision) != expected_revision: return {"error": "inventory_revision_conflict"}
	if carried.inventories.is_empty(): return {"error": "inventory_missing"}
	for id in carried.inventories:
		if actor.is_empty() or carried.inventories[id].owner != actor: return {"error": "inventory_owner_required"}
		if snapshot.inventories.has(id): return {"error": "inventory_exists"}
	var merged := snapshot.duplicate(true)
	merged.inventories.merge(carried.inventories.duplicate(true))
	merged.revision = expected_revision + 1
	return {"snapshot": merged}

static func transfer(snapshot: Dictionary, actor: String, source: String, target: String, item: String, quantity: Variant, expected_revision: int) -> Dictionary:
	var error := validate(snapshot)
	if not error.is_empty(): return {"error": error}
	if int(snapshot.revision) != expected_revision: return {"error": "inventory_revision_conflict"}
	if not valid_quantity(quantity, false) or item.is_empty(): return {"error": "inventory_quantity_invalid"}
	if source == target: return {"error": "inventory_same_container"}
	if not snapshot.inventories.has(source) or not snapshot.inventories.has(target): return {"error": "inventory_missing"}
	var from: Dictionary = snapshot.inventories[source]
	var to: Dictionary = snapshot.inventories[target]
	if actor.is_empty() or from.owner != actor or to.owner != actor: return {"error": "inventory_owner_required"}
	if int(from.items.get(item, 0)) < int(quantity): return {"error": "inventory_insufficient"}
	var occupied := 0
	for count in to.items.values(): occupied += int(count)
	if occupied + int(quantity) > int(to.capacity): return {"error": "inventory_capacity"}
	var updated := snapshot.duplicate(true)
	updated.inventories[source].items[item] = int(from.items[item]) - int(quantity)
	updated.inventories[target].items[item] = int(to.items.get(item, 0)) + int(quantity)
	updated.revision = expected_revision + 1
	return {"snapshot": updated}
