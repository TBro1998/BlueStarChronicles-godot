package backend

import "testing"

// Gameplay values are calculated by Godot, not a second recipe implementation
// in Go. Exercise the real persistence boundary for portable body equipment.
func TestBodyEquipmentSnapshotPersistsProfileAndStockExactlyOnce(t *testing.T) {
	a, j, world, deployment, clock, post := fieldHTTPFixture(t)
	block := str(world["block_id"])
	// Existing sleeping production supplies the stock used by the snapshot.
	j.CatchUp(block, n(obj(j.Read(block)["state"])["cursor"])+240)
	deployment["online"] = true
	if result, code := post("acquire", deployment, str(a.Config["server_secret"])); code != 200 {
		t.Fatal(result)
	}
	j.EnableCampaign(block)
	input := obj(clone(deployment))
	input["actor"] = "owner"
	row, code := post("industry_inputs", input, str(a.Config["server_secret"]))
	if code != 200 {
		t.Fatal(row)
	}
	state := obj(clone(row["state"]))
	industry := obj(state["industry"])
	industry["revision"] = n(industry["revision"]) + 1
	industry["armor_scrap_spent"] = 4
	profile := obj(obj(industry["players"])["owner"])
	profile["armor_owned"] = M{"head": true, "torso": true, "left_hand": true, "right_hand": true, "left_foot": true, "right_foot": true, "shield": true}
	profile["armor"] = clone(profile["armor_owned"])
	profile["health"] = 170
	profile["shield_charge"] = 37
	inventory := obj(obj(obj(obj(state["campaign"])["assets"])["owner"])["inventory"])
	if n(inventory["scrap"]) < 4 {
		t.Fatal("fixture did not produce enough scrap", inventory)
	}
	inventory["scrap"] = n(inventory["scrap"]) - 4
	request := M{"generation": deployment["generation"], "writer": deployment["writer"], "world": world,
		"command_id": "body-equipment-result", "expected_sequence": row["sequence"],
		"profile_versions": row["profile_versions"], "state": state,
		"intent": M{"action": "craft_armor", "actor": "owner", "target": "head"}}
	result, code := post("industry_snapshot", request, str(a.Config["server_secret"]))
	if code != 200 || !equal(campaignStoredProfile(j.DB, "owner"), profile) {
		t.Fatal(result)
	}
	retry, code := post("industry_snapshot", request, str(a.Config["server_secret"]))
	if code != 200 || !truth(obj(retry["receipt"])["replayed"]) || !equal(j.Read(block)["state"], state) {
		t.Fatal("replay duplicated stock cost or changed equipment", retry)
	}
	reopened := NewJournal(j.DB.DSN)
	defer reopened.Close()
	reopened.Clock = func() float64 { return *clock }
	reopened.Replay(block, false)
	if !equal(campaignStoredProfile(reopened.DB, "owner"), profile) {
		t.Fatal("equipment or shield charge lost after restart")
	}
}
