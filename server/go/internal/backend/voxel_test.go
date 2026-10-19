package backend

import "testing"

// A state shaped like the one the industry snapshot carries: one player, a backpack, the
// block's shared resources and the counters the field batch uses.
func mineState() M {
	return M{
		"inventory": M{"scrap": 0},
		"resources": M{"scrap": 50, "ruins": M{}, "dug": M{}},
		"industry": M{"revision": 1, "mined": 0, "dug_scrap": 0, "players": M{
			"alice": M{"life": "alive", "health": 100, "backpack": M{"schema": 1,
				"items": M{"axe": 1, "pickaxe": 1, "sword": 1, "gun": 1}, "slots": []any{"", "", "", "", "", "", "", "", "", ""}, "selected": 1}},
		}},
	}
}

func mineIntent(target string, block int64) M {
	return M{"action": "melee", "actor": "alice",
		"melee_targets": []any{M{"kind": "voxel", "id": target, "block": block}}}
}

// Break one metre and settle the books the way the reducer does, so the validator sees a
// snapshot rather than a command.
func mine(s M, target string, block, paid int64, credited map[string]int64) M {
	next := obj(clone(s))
	obj(next["resources"])["scrap"] = n(obj(next["resources"])["scrap"]) - paid
	obj(obj(next["resources"])["dug"])[target] = block
	items := obj(obj(obj(obj(next["industry"])["players"])["alice"])["backpack"])["items"]
	for material, amount := range credited {
		obj(items)[material] = n(obj(items)[material]) + amount
	}
	obj(next["industry"])["mined"] = n(obj(next["industry"])["mined"]) + 1
	obj(next["industry"])["dug_scrap"] = n(obj(next["industry"])["dug_scrap"]) + paid
	return next
}

func TestMinePaysTheBlockItBroke(t *testing.T) {
	before := mineState()
	// RUIN_REBAR: 2 scrap and 1 part.
	after := mine(before, "10:3:20", 12, 2, map[string]int64{"scrap": 2, "parts": 1})
	validateMineSnapshot(before, after, mineIntent("10:3:20", 12))
	if n(obj(obj(after["industry"])["players"])["alice"].(M)["backpack"].(M)["items"].(M)["parts"]) != 1 {
		t.Fatal("parts not credited")
	}
}

func TestMineRefusesABlockItAlreadyRecorded(t *testing.T) {
	before := mineState()
	obj(obj(before["resources"])["dug"])["10:3:20"] = 12
	after := mine(before, "10:3:20", 12, 2, map[string]int64{"scrap": 2, "parts": 1})
	reject(t, "block_already_mined", func() { validateMineSnapshot(before, after, mineIntent("10:3:20", 12)) })
}

func TestMineRefusesABlockThatCannotBeMined(t *testing.T) {
	before := mineState()
	// 18 is TRUNK: a tree is chopped, not mined, and must not pay from the block table.
	after := mine(before, "1:2:3", 18, 0, nil)
	reject(t, "block_not_diggable", func() { validateMineSnapshot(before, after, mineIntent("1:2:3", 18)) })
}

func TestMineRefusesATargetThatIsNotAMetre(t *testing.T) {
	before := mineState()
	after := mine(before, "1:2:3", 11, 1, map[string]int64{"scrap": 1})
	for _, bad := range []string{"1:2", "1:2:3:4", "a:b:c", "tree:1:1:0"} {
		intent := mineIntent(bad, 11)
		reject(t, "invalid_field_integer", func() { validateMineSnapshot(before, after, intent) })
	}
}

func TestMineRefusesADepthOutsideTheEditableColumn(t *testing.T) {
	before := mineState()
	after := mine(before, "1:-99:3", 11, 1, map[string]int64{"scrap": 1})
	reject(t, "invalid_field_integer", func() { validateMineSnapshot(before, after, mineIntent("1:-99:3", 11)) })
}

func TestMineRefusesMoreScrapThanTheBlockIsWorth(t *testing.T) {
	before := mineState()
	// RUIN_CONCRETE is worth 1 scrap; crediting 2 is the duplicated-payout bug this check exists
	// to catch.
	after := mine(before, "5:1:5", 11, 2, map[string]int64{"scrap": 2})
	reject(t, "snapshot_scope_conflict", func() { validateMineSnapshot(before, after, mineIntent("5:1:5", 11)) })
}

func TestMinePaysWhatThePoolHoldsWhenThePoolIsEmpty(t *testing.T) {
	before := mineState()
	obj(before["resources"])["scrap"] = 0
	// ORE_SCRAP promises 2 scrap but the pool is empty, so the reducer credits nothing and the
	// pool stays at zero. The validator has to accept that rather than demand 2.
	after := mine(before, "5:1:5", 15, 0, nil)
	validateMineSnapshot(before, after, mineIntent("5:1:5", 15))
}

func TestMineAllowsOreThatNeverLivedInThePool(t *testing.T) {
	before := mineState()
	obj(before["resources"])["scrap"] = 0
	// RUIN_SLAG yields alloy only: no pool, no problem.
	after := mine(before, "7:2:7", 13, 0, map[string]int64{"alloy": 1})
	validateMineSnapshot(before, after, mineIntent("7:2:7", 13))
}

func TestMineRefusesACreditThatCameFromNowhere(t *testing.T) {
	before := mineState()
	// A dirt metre yields nothing, so any credited scrap is minted.
	after := mine(before, "3:1:3", 2, 0, map[string]int64{"scrap": 5})
	reject(t, "snapshot_scope_conflict", func() { validateMineSnapshot(before, after, mineIntent("3:1:3", 2)) })
}

func TestMineRefusesATouchedResourceOutsideTheLedger(t *testing.T) {
	before := mineState()
	after := mine(before, "3:1:3", 2, 0, nil)
	obj(after["resources"])["alloy"] = 4
	reject(t, "snapshot_scope_conflict", func() { validateMineSnapshot(before, after, mineIntent("3:1:3", 2)) })
}

func placeState() M {
	state := mineState()
	state["resources"] = M{"scrap": 50, "ruins": M{}, "dug": M{}, "placed": M{}}
	items := obj(obj(obj(obj(state["industry"])["players"])["alice"])["backpack"])["items"]
	obj(items)["scrap"] = 3
	return state
}

func TestPlaceChargesOneScrapAndRecordsTheMetre(t *testing.T) {
	before := placeState()
	after := obj(clone(before))
	obj(obj(obj(obj(after["industry"])["players"])["alice"])["backpack"])["items"].(M)["scrap"] = 2
	obj(obj(after["resources"])["placed"])["8:4:8"] = 25
	validatePlaceSnapshot(before, after, M{"action": "place", "actor": "alice", "target": "8:4:8", "block": 25})
}

func TestPlaceRefusesABlockOutsideTheBuildSet(t *testing.T) {
	before := placeState()
	after := obj(clone(before))
	obj(obj(after["resources"])["placed"])["8:4:8"] = 1
	// STONE is terrain: placing it would rewrite what the generator derives from OSM.
	reject(t, "block_not_placeable", func() {
		validatePlaceSnapshot(before, after, M{"action": "place", "actor": "alice", "target": "8:4:8", "block": 1})
	})
}

func TestPlaceRefusesTheSameMetreTwice(t *testing.T) {
	before := placeState()
	obj(obj(before["resources"])["placed"])["8:4:8"] = 25
	after := obj(clone(before))
	obj(obj(obj(obj(after["industry"])["players"])["alice"])["backpack"])["items"].(M)["scrap"] = 2
	obj(obj(after["resources"])["placed"])["8:4:8"] = 26
	reject(t, "block_already_placed", func() {
		validatePlaceSnapshot(before, after, M{"action": "place", "actor": "alice", "target": "8:4:8", "block": 26})
	})
}

func TestPlaceRefusesAPaymentThatDoesNotMatch(t *testing.T) {
	before := placeState()
	after := obj(clone(before))
	items := obj(obj(obj(obj(after["industry"])["players"])["alice"])["backpack"])["items"]
	obj(items)["scrap"] = 3 // nothing paid
	obj(obj(after["resources"])["placed"])["8:4:8"] = 25
	reject(t, "snapshot_scope_conflict", func() {
		validatePlaceSnapshot(before, after, M{"action": "place", "actor": "alice", "target": "8:4:8", "block": 25})
	})
}
