package backend

import (
	"os"
	"strings"
	"testing"
)

func gameplayWorker(t *testing.T) *GodotGameplay {
	t.Helper()
	if os.Getenv("BSC_GAMEPLAY_GODOT") == "" || os.Getenv("BSC_GAMEPLAY_PROJECT") == "" {
		t.Skip("set BSC_GAMEPLAY_GODOT and BSC_GAMEPLAY_PROJECT for real Godot IPC")
	}
	g := NewGodotGameplay(M{})
	t.Cleanup(g.Close)
	return g
}

func TestGodotGameplayLargeIPCAndRestart(t *testing.T) {
	g := gameplayWorker(t)
	s := initial(1000, M{"scrap": 10})
	s["opaque_extension"] = strings.Repeat("arbitrary opaque data ", 8192)
	cmd := M{"type": "claim", "owner": "alice"}
	expected := Apply(s, cmd)
	for i := 0; i < 3; i++ {
		if result := g.Apply(s, cmd); !equal(result, expected) {
			t.Fatal("IPC snapshot mismatch")
		}
		if i == 1 {
			g.Close()
		}
	}
	reject(t, "colony_owned", func() { g.Apply(expected, M{"type": "claim", "owner": "bob"}) })
	if !equal(g.Apply(s, cmd), expected) {
		t.Fatal("rule rejection desynchronized IPC")
	}
}

func TestGodotGameplayHTTPPersistenceAndFences(t *testing.T) {
	g := gameplayWorker(t)
	a, j, w, d, clock, post := fieldHTTPFixture(t)
	j.Gameplay = g
	d["online"] = true
	token := str(a.Config["server_secret"])
	block := str(w["block_id"])
	active, code := post("acquire", d, token)
	if code != 200 {
		t.Fatal(active, code)
	}
	f := obj(obj(active["state"])["field"])
	snapshot := obj(clone(f["snapshot"]))
	snapshot["stock"] = 0
	snapshot["delivered"] = f["budget"]
	body := M{"generation": d["generation"], "world": w, "writer": d["writer"], "revision": f["revision"], "snapshot": snapshot, "command_id": "godot-refill"}
	refilled, code := post("refill", body, token)
	if code != 200 {
		t.Fatal(refilled, code)
	}
	retry, code := post("refill", body, token)
	if code != 200 || !truth(obj(retry["receipt"])["replayed"]) || !equal(refilled["state"], retry["state"]) {
		t.Fatal(retry, code)
	}
	changed := obj(clone(body))
	obj(changed["snapshot"])["dropped"] = 1
	rejected, code := post("refill", changed, token)
	if code != 409 || rejected["error"] != "command_id_conflict" {
		t.Fatal(rejected, code)
	}
	// An unavailable worker cannot advance the persisted sequence or fall back.
	before := j.Read(block)
	j.Gameplay = NewGodotGameplay(M{"gameplay_godot": "nonexistent-godot-executable"})
	reject(t, "gameplay_executor_unavailable", func() { j.FieldCommand(block, "failed-save", M{"type": "field_save"}) })
	if !equal(j.Read(block), before) {
		t.Fatal("failed worker changed state")
	}
	j.Gameplay = g
	f = obj(obj(refilled["state"])["field"])
	sleep := M{"type": "field_sleep", "generation": d["generation"], "writer": d["writer"], "revision": f["revision"], "snapshot": f["snapshot"], "now": int64(*clock)}
	j.Command(block, "godot-sleep", sleep, nil, nil, nil, true)
	*clock += 60
	j.CatchUp(block, nil)
	j.Replay(block, false)
	// A binary/configuration rollback is read-only once executor selection commits.
	j.Gameplay = nil
	reject(t, "gameplay_executor_required", func() {
		j.Command(block, "old-command", M{"type": "advance", "through": int64(*clock) + 60}, nil, nil, nil, true)
	})
	j.Replay(block, false)
	exec(j.DB, "DELETE FROM domain_executors WHERE block=? AND domain='gameplay'", block)
	reject(t, "domain_executor_missing", func() { j.Replay(block, false) })
	j.Replay(block, true)
	reject(t, "gameplay_executor_required", func() {
		j.Command(block, "after-repair", M{"type": "advance", "through": int64(*clock) + 60}, nil, nil, nil, true)
	})
	j.Gameplay = g
}

func TestGodotGameplayJournalRollbackAndMenuRetry(t *testing.T) {
	g := gameplayWorker(t)
	_, j, w, _, _, _ := fieldHTTPFixture(t)
	j.Gameplay = g
	block := str(w["block_id"])
	j.EnableExpedition(block)
	before := j.Read(block)
	cmd := M{"type": "deploy_ship", "actor": "bob"}
	injectFailure(j.DB, "gameplay_fail", "UPDATE", "colonies")
	func() {
		defer func() {
			if recover() == nil {
				t.Error("expected database failure")
			}
		}()
		j.Command(block, "deploy-bob", cmd, "bob", nil, before["sequence"], false)
	}()
	removeFailure(j.DB, "gameplay_fail")
	if !equal(before, j.Read(block)) || campaignStoredProfile(j.DB, "bob")["ship_status"] != "unplaced" {
		t.Fatal("partial rule/profile commit")
	}
	first := j.Command(block, "deploy-bob", cmd, "bob", nil, before["sequence"], false)
	second := j.Command(block, "deploy-bob", cmd, "bob", nil, before["sequence"], false)
	if !truth(second["replayed"]) || first["sequence"] != second["sequence"] {
		t.Fatal(second)
	}
	if n(campaignStoredProfile(j.DB, "bob")["ship_supply_grants"]) != 1 {
		t.Fatal("duplicate supply")
	}
	j.Replay(block, false)
}
