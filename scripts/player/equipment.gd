extends RefCounted
## Shared item catalogue and portable, server-owned player backpack.
const ITEMS := {
	"": {"name": "拳击", "reach": 2.2, "damage": 10, "angle": 100.0},
	"axe": {"name": "斧头", "reach": 3.2, "damage": 20, "angle": 110.0},
	"pickaxe": {"name": "镐子", "reach": 3.0, "damage": 15, "angle": 90.0},
	"sword": {"name": "剑", "reach": 3.6, "damage": 30, "angle": 130.0},
	"gun": {"name": "枪械", "reach": 24.0, "damage": 25, "angle": 0.0}}
const MATERIAL_NAMES := {"wood": "木材", "wheat": "小麦", "scrap": "废料"}
const SLOT_ORDER := [1, 2, 3, 4, 5, 6, 7, 8, 9, 0]
const CAPACITY := 100
const STACK_SIZE := 100

static func material(item: String) -> bool:
	return not equippable(item)

static func stored_count(pack: Dictionary, item: String) -> int:
	return maxi(0, int(pack.get("items", {}).get(item, 0)) - pack.get("slots", []).count(item)) if equippable(item) else maxi(0, int(pack.get("items", {}).get(item, 0)))

static func occupied(pack: Dictionary) -> int:
	var count := 0
	for key in pack.get("items", {}):
		var quantity := stored_count(pack, str(key))
		count += (quantity + STACK_SIZE - 1) / STACK_SIZE if material(str(key)) else quantity
	return count

static func can_store(pack: Dictionary) -> bool:
	return occupied(pack) <= CAPACITY

static func starter() -> Dictionary:
	return {"schema": 1, "items": {"axe": 1, "pickaxe": 1, "sword": 1, "gun": 1},
		"slots": ["", "", "", "", "", "", "", "", "", ""], "selected": 0}

static func backpack(profile: Dictionary) -> Dictionary:
	return profile.get("backpack", starter())

static func ensure(profile: Dictionary) -> Dictionary:
	if not profile.has("backpack"): profile.backpack = starter()
	return profile.backpack

static func equippable(item: String) -> bool:
	return not item.is_empty() and ITEMS.has(item)

static func equipped(pack: Dictionary) -> String:
	var slot := int(pack.get("selected", 0))
	var slots: Array = pack.get("slots", [])
	if slot < 0 or slot >= slots.size(): return ""
	var item := str(slots[slot])
	return item if equippable(item) and int(pack.get("items", {}).get(item, 0)) > 0 else ""

static func title(item: String) -> String:
	return str(ITEMS[item].name) if ITEMS.has(item) else str(MATERIAL_NAMES.get(item, item))

static func in_sector(from: Vector3, aim: Vector3, target: Vector3, item: String) -> bool:
	if not ITEMS.has(item) or item == "gun": return false
	var offset := target - from
	if absf(offset.y) > 2.5: return false
	var planar := Vector2(offset.x, offset.z)
	var direction := Vector2(aim.x - from.x, aim.z - from.z)
	if direction.length_squared() < 0.0001 or planar.length() > float(ITEMS[item].reach): return false
	return planar.length_squared() < 0.01 or direction.normalized().dot(planar.normalized()) >= cos(deg_to_rad(float(ITEMS[item].angle) * 0.5))
