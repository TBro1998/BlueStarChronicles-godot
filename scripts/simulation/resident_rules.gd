extends RefCounted
## Ship-born residents: shared constants for the authoritative reducer, the
## executor and the management panel. Go mirrors these in resident_spawn.go.
# Taken from the ship's base stock in this block; food is the ship's supply.
const COST := {"food": 20, "scrap": 2}
const SEXES := ["male", "female"]
const SEX_NAMES := {"male": "雄性", "female": "雌性"}
const SEX_SYMBOLS := {"male": "♂", "female": "♀"}
# Same per-block field roster limit field_acquire uses; every new resident
# joins the live field and works immediately, never a benched roster entry.
const FIELD_CAP := 3
const ROSTER_LIMIT := 500

static func sex_label(sex: Variant) -> String:
	return "%s %s" % [SEX_NAMES[sex], SEX_SYMBOLS[sex]] if sex in SEXES else ""

static func cost_text() -> String:
	return "%d 食物 + %d 废料" % [COST.food, COST.scrap]

## Missing materials for one resident, as a player-facing hint; "" when affordable.
static func shortfall(stock: Dictionary) -> String:
	var missing := PackedStringArray()
	for item in COST:
		var lack := int(COST[item]) - int(stock.get(item, 0))
		if lack > 0: missing.append("%s %d" % [{"food": "食物", "scrap": "废料"}[item], lack])
	return "" if missing.is_empty() else "还缺 " + "、".join(missing)
