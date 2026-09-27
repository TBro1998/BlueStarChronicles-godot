package backend

import (
	"fmt"
	"testing"
)

func TestHarvestSnapshotPersistenceReplayAndExhaustion(t *testing.T) {
	a, j, world, deployment, _, post := fieldHTTPFixture(t)
	deployment["online"] = true
	row, code := post("acquire", deployment, str(a.Config["server_secret"]))
	if code != 200 {
		t.Fatal(row)
	}
	for hit := int64(1); hit <= 3; hit++ {
		state := obj(clone(row["state"]))
		obj(state["resources"])["harvested"] = M{"tree:2:2:0": hit}
		if hit == 3 {
			obj(state["inventory"])["wood"] = 3
		}
		body := M{"generation": deployment["generation"], "writer": deployment["writer"], "world": world, "command_id": fmt.Sprintf("chop-%d", hit), "expected_sequence": row["sequence"], "state": state, "intent": M{"action": "chop", "target": "tree:2:2:0"}}
		row, code = post("industry_snapshot", body, str(a.Config["server_secret"]))
		if code != 200 {
			t.Fatal(row)
		}
		retry, status := post("industry_snapshot", body, str(a.Config["server_secret"]))
		if status != 200 || !truth(obj(retry["receipt"])["replayed"]) {
			t.Fatal(retry)
		}
		if !equal(retry["state"], row["state"]) {
			t.Fatal("retry changed stock")
		}
	}
	state := obj(clone(row["state"]))
	obj(obj(state["resources"])["harvested"])["crop:2:2:7"] = 1
	obj(state["inventory"])["wheat"] = 1
	body := M{"generation": deployment["generation"], "writer": deployment["writer"], "world": world, "command_id": "harvest-once", "expected_sequence": row["sequence"], "state": state, "intent": M{"action": "harvest", "target": "crop:2:2:7"}}
	row, code = post("industry_snapshot", body, str(a.Config["server_secret"]))
	if code != 200 {
		t.Fatal(row)
	}
	j.Replay(str(world["block_id"]), false)
	body["command_id"], body["expected_sequence"] = "duplicate-crop", row["sequence"]
	_, code = post("industry_snapshot", body, str(a.Config["server_secret"]))
	if code != 409 {
		t.Fatal("accepted exhausted crop", code)
	}
}

func TestHarvestSnapshotRejectsUnrelatedMutations(t *testing.T) {
	for _, mutation := range []string{"early_reward", "other_resource", "other_deposit", "other_inventory"} {
		t.Run(mutation, func(t *testing.T) {
			a, _, world, deployment, _, post := fieldHTTPFixture(t)
			deployment["online"] = true
			row, code := post("acquire", deployment, str(a.Config["server_secret"]))
			if code != 200 {
				t.Fatal(row)
			}
			state := obj(clone(row["state"]))
			obj(state["resources"])["harvested"] = M{"tree:2:2:0": 1}
			switch mutation {
			case "early_reward":
				obj(state["inventory"])["wood"] = 3
			case "other_resource":
				obj(state["resources"])["scrap"] = 0
			case "other_deposit":
				obj(obj(state["resources"])["harvested"])["crop:2:2:7"] = 1
			case "other_inventory":
				obj(state["inventory"])["food"] = 999
			}
			body := M{"generation": deployment["generation"], "writer": deployment["writer"], "world": world, "command_id": "forged-chop", "expected_sequence": row["sequence"], "state": state, "intent": M{"action": "chop", "target": "tree:2:2:0"}}
			_, code = post("industry_snapshot", body, str(a.Config["server_secret"]))
			if code != 409 {
				t.Fatal("accepted forged harvest", mutation, code)
			}
		})
	}
}
