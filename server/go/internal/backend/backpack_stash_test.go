package backend

import "testing"

func stashFixture() (M, M, M) {
	pack := M{"schema": 1, "items": M{"axe": 1, "pickaxe": 1, "sword": 1, "gun": 1, "scrap": 9, "wood": 5}, "slots": []any{"", "", "", "", "", "", "", "", "", ""}, "selected": 0}
	before := M{"resources": M{"scrap": 50}, "construction": M{"buildings": M{}},
		"campaign": M{"block": "here", "assets": M{
			"alice": M{"kind": "ship", "status": "active", "health": 200, "shield": 100, "cell": []any{10, 10}, "inventory": M{"scrap": 3, "alloy": 2}},
			"bob":   M{"kind": "ship", "status": "active", "health": 200, "shield": 100, "cell": []any{20, 20}, "inventory": M{"scrap": 12}}}},
		"industry": M{"revision": 4, "defense": M{"status": "ready"}, "players": M{"alice": M{"health": 100, "backpack": pack}}}}
	after := obj(clone(before))
	inv := obj(obj(obj(obj(after["campaign"])["assets"])["alice"])["inventory"])
	inv["scrap"], inv["wood"] = 12, 5
	items := obj(obj(obj(obj(obj(after["industry"])["players"])["alice"])["backpack"])["items"])
	items["scrap"], items["wood"] = 0, 0
	industry := obj(after["industry"])
	industry["revision"] = 5
	industry["stash_deposited"] = M{"scrap": 9, "wood": 5}
	intent := M{"action": "deposit", "actor": "alice", "items": M{"scrap": 9, "wood": 5}}
	return before, after, intent
}

func TestStashConservationDepositAndWithdraw(t *testing.T) {
	before, after, intent := stashFixture()
	validateRuinSnapshot(before, after, intent)
	next := obj(clone(after))
	inv := obj(obj(obj(obj(next["campaign"])["assets"])["alice"])["inventory"])
	inv["alloy"] = 0
	obj(obj(obj(obj(obj(next["industry"])["players"])["alice"])["backpack"])["items"])["alloy"] = 2
	industry := obj(next["industry"])
	industry["revision"] = 6
	industry["stash_withdrawn"] = M{"alloy": 2}
	validateRuinSnapshot(after, next, M{"action": "withdraw", "actor": "alice", "items": M{"alloy": 2}})
}

func TestStashConservationRejectsForgery(t *testing.T) {
	for _, mutation := range []string{"inflated_base", "kept_backpack", "other_base", "resources", "equipment", "ledger", "revision", "asset_health", "material", "float_amount", "zero", "construction"} {
		t.Run(mutation, func(t *testing.T) {
			before, after, intent := stashFixture()
			code := "snapshot_scope_conflict"
			pack := obj(obj(obj(obj(after["industry"])["players"])["alice"])["backpack"])
			alice := obj(obj(obj(after["campaign"])["assets"])["alice"])
			switch mutation {
			case "inflated_base":
				obj(alice["inventory"])["scrap"] = 13
			case "kept_backpack":
				obj(pack["items"])["wood"] = 5
			case "other_base":
				obj(obj(obj(obj(after["campaign"])["assets"])["bob"])["inventory"])["scrap"] = 11
			case "resources":
				obj(after["resources"])["scrap"] = 49
			case "equipment":
				pack["selected"] = 2
			case "ledger":
				obj(obj(after["industry"])["stash_deposited"])["scrap"] = 8
			case "revision":
				obj(after["industry"])["revision"] = 4
			case "asset_health":
				alice["health"] = 150
			case "material":
				intent["items"] = M{"medicine": 1}
				code = "invalid_stash"
			case "float_amount":
				intent["items"] = M{"scrap": 1.5}
				code = "invalid_stash"
			case "zero":
				intent["items"] = M{"scrap": 0}
				code = "invalid_stash"
			case "construction":
				obj(after["construction"])["buildings"] = M{"x": M{}}
			}
			reject(t, code, func() { validateRuinSnapshot(before, after, intent) })
		})
	}
}

// Mining is per metre now: the swing names a coordinate and the block it broke, the ledger
// records that metre, and the payout is the block's own yield. The old per-building reserve
// no longer moves at all.
func TestMineRecordsDugScrapAgainstTheMetre(t *testing.T) {
	before, _, _ := meleeFixture()
	obj(before["resources"])["dug"] = M{}
	pack := obj(obj(obj(obj(before["industry"])["players"])["alice"])["backpack"])
	pack["selected"] = 2 // pickaxe
	after := obj(clone(before))
	obj(obj(after["resources"])["dug"])["10:3:20"] = 12 // RUIN_REBAR: 2 scrap + 1 part
	obj(after["resources"])["scrap"] = 3
	items := obj(obj(obj(obj(obj(after["industry"])["players"])["alice"])["backpack"])["items"])
	items["scrap"] = n(items["scrap"]) + 2
	items["parts"] = 1
	obj(after["industry"])["mined"] = 1
	intent := M{"action": "melee", "actor": "alice", "melee_targets": []any{M{"kind": "voxel", "id": "10:3:20", "block": 12}}}
	// Without the ledger counters the books cannot balance.
	reject(t, "snapshot_scope_conflict", func() { validateRuinSnapshot(before, after, intent) })
	obj(after["industry"])["dug_scrap"] = 2
	validateRuinSnapshot(before, after, intent)
}

// A ruin target is the retired protocol: refused rather than paid under the old rule.
func TestMeleeRefusesARetiredRuinTarget(t *testing.T) {
	before, _, _ := meleeFixture()
	pack := obj(obj(obj(obj(before["industry"])["players"])["alice"])["backpack"])
	pack["selected"] = 2
	after := obj(clone(before))
	obj(obj(after["resources"])["ruins"])["ruin"] = 1
	obj(after["resources"])["scrap"] = 4
	obj(obj(obj(obj(obj(after["industry"])["players"])["alice"])["backpack"])["items"])["scrap"] = 1
	obj(after["industry"])["dug_scrap"] = 1
	intent := M{"action": "melee", "actor": "alice", "melee_targets": []any{M{"kind": "ruin", "id": "ruin"}}}
	reject(t, "invalid_targets", func() { validateRuinSnapshot(before, after, intent) })
}

// Real Godot reducer + HTTP + PostgreSQL: the backpack lives in the global
// profile and the base stock in the block, so both must commit together.
func TestStashSnapshotPersistenceAndReplay(t *testing.T) {
	a, j, w, d, clock, post := fieldHTTPFixture(t)
	block, secret := str(w["block_id"]), str(a.Config["server_secret"])
	j.EnableExpedition(block)
	j.Command(block, "ship-bob", M{"type": "deploy_ship", "actor": "bob"}, "bob", nil, nil, false)
	d["online"] = true
	if r, code := post("acquire", d, secret); code != 200 {
		t.Fatal(r)
	}
	profile := j.CampaignProfile("bob")
	profile["backpack"] = M{"schema": 1, "items": M{"scrap": 8, "wood": 5}, "slots": []any{"", "", "", "", "", "", "", "", "", ""}, "selected": 0}
	putCampaignProfile(j.DB, "bob", profile)
	worker := gameplayWorker(t)
	inputs := obj(clone(d))
	inputs["actor"] = "bob"
	request := func(action, id string, items M) M {
		t.Helper()
		row, code := post("industry_inputs", inputs, secret)
		if code != 200 {
			t.Fatal(row)
		}
		state := obj(row["state"])
		intent := M{"action": action, "actor": "bob", "command_id": id, "items": items}
		command := obj(clone(intent))
		command["type"] = "field_industry_" + action
		command["now"] = int64(*clock)
		command["generation"] = d["generation"]
		command["writer"] = d["writer"]
		command["industry_revision"] = n(obj(state["industry"])["revision"])
		after := worker.Apply(state, command)
		return M{"generation": d["generation"], "world": w, "writer": d["writer"], "command_id": id, "expected_sequence": row["sequence"], "profile_versions": row["profile_versions"], "state": after, "intent": intent}
	}
	baseScrap := func() int64 {
		return n(obj(obj(obj(obj(obj(j.Read(block)["state"])["campaign"])["assets"])["bob"])["inventory"])["scrap"])
	}
	packItem := func(item string) int64 {
		return n(obj(obj(j.CampaignProfile("bob")["backpack"])["items"])[item])
	}
	deposit := request("deposit", "deposit-scrap", M{"scrap": 8})
	forged := obj(clone(deposit))
	forged["command_id"] = "forged-deposit"
	obj(obj(obj(obj(obj(forged["state"])["campaign"])["assets"])["bob"])["inventory"])["scrap"] = 99
	if r, code := post("industry_snapshot", forged, secret); code != 409 || r["error"] != "snapshot_scope_conflict" {
		t.Fatal("forged deposit accepted", r, code)
	}
	before := j.Read(block)
	injectFailure(j.DB, "stash_fail", "UPDATE", "colonies")
	if _, code := post("industry_snapshot", deposit, secret); code != 500 {
		t.Fatal(code)
	}
	removeFailure(j.DB, "stash_fail")
	if packItem("scrap") != 8 || !equal(before, j.Read(block)) {
		t.Fatal("rollback moved materials")
	}
	for i := 0; i < 2; i++ {
		r, code := post("industry_snapshot", deposit, secret)
		if code != 200 || truth(obj(r["receipt"])["replayed"]) != (i == 1) {
			t.Fatal(r, code)
		}
	}
	if packItem("scrap") != 0 || baseScrap() != 20 || packItem("wood") != 5 {
		t.Fatal("deposit not applied exactly once", packItem("scrap"), baseScrap())
	}
	withdraw := request("withdraw", "withdraw-scrap", M{"scrap": 3})
	if r, code := post("industry_snapshot", withdraw, secret); code != 200 {
		t.Fatal(r, code)
	}
	if packItem("scrap") != 3 || baseScrap() != 17 {
		t.Fatal("withdraw mismatch", packItem("scrap"), baseScrap())
	}
	industry := obj(obj(j.Read(block)["state"])["industry"])
	if n(obj(industry["stash_deposited"])["scrap"]) != 8 || n(obj(industry["stash_withdrawn"])["scrap"]) != 3 {
		t.Fatal(industry)
	}
	j.Replay(block, false)
}
