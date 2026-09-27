package backend

import "testing"

func TestRuinSnapshotPersistenceAndReplay(t *testing.T) {
	a, j, world, deployment, _, post := fieldHTTPFixture(t)
	deployment["online"] = true
	row, code := post("acquire", deployment, str(a.Config["server_secret"]))
	if code != 200 {
		t.Fatal(row)
	}
	state := obj(clone(row["state"]))
	obj(state["resources"])["ruins"] = M{"way/1": 2}
	body := M{"generation": deployment["generation"], "writer": deployment["writer"], "world": world, "command_id": "seed-ruins", "expected_sequence": row["sequence"], "state": state, "intent": M{"action": "seed_ruins"}}
	row, code = post("industry_snapshot", body, str(a.Config["server_secret"]))
	if code != 200 {
		t.Fatal(row)
	}
	state = obj(clone(row["state"]))
	resources := obj(state["resources"])
	before := n(resources["scrap"])
	obj(resources["ruins"])["way/1"] = 1
	resources["scrap"] = before - 1
	obj(state["inventory"])["scrap"] = n(obj(state["inventory"])["scrap"]) + 1
	body["command_id"], body["expected_sequence"], body["state"] = "dig-once", row["sequence"], state
	body["intent"] = M{"action": "dig", "target": "way/1"}
	row, code = post("industry_snapshot", body, str(a.Config["server_secret"]))
	if code != 200 {
		t.Fatal(row)
	}
	retry, code := post("industry_snapshot", body, str(a.Config["server_secret"]))
	if code != 200 || !truth(obj(retry["receipt"])["replayed"]) {
		t.Fatal(retry)
	}
	if n(obj(obj(retry["state"])["resources"])["scrap"]) != before-1 {
		t.Fatal("duplicate dig")
	}
	j.Replay(str(world["block_id"]), false)
	body["command_id"], body["expected_sequence"] = "forged-dig", row["sequence"]
	obj(resources["ruins"])["way/1"] = 2
	_, code = post("industry_snapshot", body, str(a.Config["server_secret"]))
	if code != 409 {
		t.Fatal("accepted replenished ruin", code)
	}
}

func TestRuinReservesExcludedFromGathering(t *testing.T) {
	if looseScrap(M{"scrap": 6, "ruins": M{"a": 2, "b": 2}}) != 2 {
		t.Fatal("ruins not reserved")
	}
	if looseScrap(M{"scrap": 1, "ruins": M{"a": 2}}) != 0 {
		t.Fatal("negative loose scrap")
	}
}
