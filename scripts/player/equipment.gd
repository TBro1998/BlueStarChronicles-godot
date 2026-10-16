extends RefCounted
## Shared item catalogue and portable, server-owned player backpack.
# Movement and view ranges; keep identical on the client and authoritative server.
const BASE_MOVE_SPEED := 4.5
const BOOT_SPEED_BONUS := 0.75
const SPRINT_SPEED := 9.0
const BASE_VIEW_DISTANCE := 100.0
const HEAD_VIEW_DISTANCE := 200.0
## Shoulder-camera booms. The plain helmet is a close over-the-shoulder lens; the
## recon head is what makes a long boom readable, so it still gates the far end.
const BASE_BOOM := 5.0
const HEAD_BOOM := 9.0
const CAMERA_FAR := 1200.0
const ITEMS := {
	"": {"name": "拳击", "reach": 2.2, "damage": 10, "angle": 100.0},
	"axe": {"name": "斧头", "reach": 3.2, "damage": 20, "angle": 110.0},
	"pickaxe": {"name": "镐子", "reach": 3.0, "damage": 15, "angle": 90.0},
	"sword": {"name": "剑", "reach": 3.6, "damage": 30, "angle": 130.0},
	"gun": {"name": "枪械", "reach": 24.0, "damage": 25, "angle": 0.0}}
# Body equipment is permanent personal gear, independent of the held-tool bar.
const ARMOR_ORDER := ["torso", "head", "left_hand", "right_hand", "left_foot", "right_foot", "shield"]
const ATTACHMENTS := ["head", "left_hand", "right_hand", "left_foot", "right_foot"]
const ARMOR := {
	"head": {"name": "侦察头部", "cost": 4, "effect": "最远缩放 100 → 200；需先安装躯体"},
	"torso": {"name": "中心躯体", "cost": 6, "effect": "生命上限 100 → 200；解锁头部和四肢"},
	"left_hand": {"name": "左手动力臂", "cost": 2, "effect": "攻击 +5；需要先装备躯体"},
	"right_hand": {"name": "右手动力臂", "cost": 2, "effect": "攻击 +5；需要先装备躯体"},
	"left_foot": {"name": "左脚疾行靴", "cost": 2, "effect": "移速 +0.75；双脚齐备解锁奔跑"},
	"right_foot": {"name": "右脚疾行靴", "cost": 2, "effect": "移速 +0.75；双脚齐备解锁奔跑"},
	"shield": {"name": "能量护盾", "cost": 6, "effect": "吸收 100 伤害；工坊 2 废料充能"}}
const SHIELD_CAPACITY := 100
const WORKSHOP := "equipment_workshop"
const MATERIAL_NAMES := {"wood": "木材", "wheat": "小麦", "scrap": "废料", "alloy": "加工材料"}
# Materials that move between the backpack and the player's base stock in this block.
const STASH_MATERIALS := ["scrap", "alloy", "wood", "wheat"]
const STASH_REACH := 8.0
const STASH_LIMIT := 10000
const SLOT_ORDER := [1, 2, 3, 4, 5, 6, 7, 8, 9, 0]
const CAPACITY := 100
const STACK_SIZE := 100

static func _part_flag(flags: Dictionary, part: String) -> bool:
	# Old paired equipment becomes two independently owned parts, never a free torso.
	var legacy := "hands" if part in ["left_hand", "right_hand"] else ("feet" if part in ["left_foot", "right_foot"] else "")
	return flags.get(part, flags.get(legacy, false) if not legacy.is_empty() else false) == true

static func owned(profile: Dictionary, part: String) -> bool:
	return ARMOR.has(part) and _part_flag(profile.get("armor_owned", {}), part)

static func wearing(profile: Dictionary, part: String) -> bool:
	if not owned(profile, part) or not _part_flag(profile.get("armor", {}), part): return false
	return part not in ATTACHMENTS or wearing(profile, "torso")

static func ensure_armor(profile: Dictionary) -> void:
	for key in ["armor_owned", "armor"]:
		if not profile.has(key): profile[key] = {}
		var flags: Dictionary = profile[key]
		for part in ["left_hand", "right_hand", "left_foot", "right_foot"]:
			if not flags.has(part) and _part_flag(flags, part): flags[part] = true
		flags.erase("hands")
		flags.erase("feet")
	# Legacy orphan attachments remain owned but need explicit installation after torso.
	if not wearing(profile, "torso"):
		for part in ATTACHMENTS: profile.armor[part] = false

static func installation_error(profile: Dictionary, part: String, enabled: bool) -> String:
	if not ARMOR.has(part): return "invalid_armor"
	if not owned(profile, part): return "armor_not_owned"
	if enabled and part in ATTACHMENTS and not wearing(profile, "torso"): return "torso_required"
	if not enabled and part == "torso":
		for attachment in ATTACHMENTS:
			if wearing(profile, attachment): return "torso_has_attachments"
	return ""

static func humanoid_complete(profile: Dictionary) -> bool:
	if not wearing(profile, "torso"): return false
	for part in ATTACHMENTS:
		if not wearing(profile, part): return false
	return true

static func feet_count(profile: Dictionary) -> int:
	return int(wearing(profile, "left_foot")) + int(wearing(profile, "right_foot"))

static func max_health(profile: Dictionary) -> int:
	return 200 if wearing(profile, "torso") else 100

static func max_distance(profile: Dictionary) -> float:
	return HEAD_VIEW_DISTANCE if wearing(profile, "head") else BASE_VIEW_DISTANCE

## Longest shoulder boom this profile may pull out. Replaces the retired top-down
## orbit limit: the same reconnaissance head that once unlocked a 200m overhead
## view now unlocks the long over-the-shoulder lens.
static func max_boom(profile: Dictionary) -> float:
	return HEAD_BOOM if wearing(profile, "head") else BASE_BOOM

static func attack_damage(profile: Dictionary, item: String) -> int:
	return int(ITEMS.get(item, ITEMS[""]).damage) + 5 * (int(wearing(profile, "left_hand")) + int(wearing(profile, "right_hand")))

static func shield_points(profile: Dictionary) -> int:
	return clampi(int(profile.get("shield_charge", 0)), 0, SHIELD_CAPACITY) if wearing(profile, "shield") else 0

static func move_speed(boots: int, sprint: bool) -> float:
	var count := clampi(boots, 0, 2)
	return SPRINT_SPEED if count == 2 and sprint else BASE_MOVE_SPEED + BOOT_SPEED_BONUS * count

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
