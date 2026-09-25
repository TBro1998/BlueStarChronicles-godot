extends SceneTree
const Inventory = preload("res://scripts/simulation/inventory_authority.gd")
var failures := 0

func check(condition: bool, message: String) -> void:
	if not condition:
		push_error(message)
		failures += 1

func _initialize() -> void:
	var original := {"schema": 1, "revision": 0, "inventories": {
		"backpack": {"owner": "alice", "capacity": 20, "items": {"scrap": 4}},
		"warehouse": {"owner": "alice", "capacity": 100, "items": {"scrap": 8}}}}
	var result: Dictionary = Inventory.transfer(original, "alice", "warehouse", "backpack", "scrap", 4, 0)
	check(not result.has("error"), "transfer should succeed")
	check(original.inventories.backpack.items.scrap == 4 and original.inventories.warehouse.items.scrap == 8, "uncommitted operation mutated original")
	var updated: Dictionary = result.snapshot
	check(updated.inventories.backpack.items.scrap == 8 and updated.inventories.warehouse.items.scrap == 4, "transfer failed conservation")
	check(Inventory.transfer(updated, "alice", "warehouse", "backpack", "scrap", 4, 0).get("error") == "inventory_revision_conflict", "stale intent applied twice")
	check(Inventory.transfer(original, "eve", "warehouse", "backpack", "scrap", 4, 0).get("error") == "inventory_owner_required", "unauthorized inventory transfer")
	for quantity in [0, -1, 0.5, INF, NAN, true, "4"]:
		check(Inventory.transfer(original, "alice", "warehouse", "backpack", "scrap", quantity, 0).has("error"), "invalid quantity accepted")
	check(Inventory.transfer(original, "alice", "warehouse", "backpack", "scrap", 9, 0).get("error") == "inventory_insufficient", "overspending accepted")
	var full := original.duplicate(true)
	full.inventories.backpack.capacity = 4
	check(Inventory.transfer(full, "alice", "warehouse", "backpack", "scrap", 1, 0).get("error") == "inventory_capacity", "capacity overflow accepted")
	var restored: Dictionary = JSON.parse_string(JSON.stringify(updated))
	check(Inventory.validate(restored).is_empty(), "JSON float integers must restore")
	var reversed: Dictionary = Inventory.transfer(restored, "alice", "backpack", "warehouse", "scrap", 4, 1)
	check(not reversed.has("error"), "restored reverse transfer rejected")
	if not reversed.has("error"):
		check(reversed.snapshot.inventories.backpack.items.scrap == 4 and reversed.snapshot.inventories.warehouse.items.scrap == 8, "restored reverse transfer changed totals")
	print("INVENTORY_AUTHORITY_TEST failures=", failures)
	quit(0 if failures == 0 else 1)
