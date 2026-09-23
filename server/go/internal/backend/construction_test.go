package backend

import (
	"fmt"
	"sync"
	"testing"
)

func TestConstructionHTTPAccountingAndRecovery(t *testing.T) {
	a, j, w, d, clock, post := fieldHTTPFixture(t)
	secret := str(a.Config["server_secret"])
	block := str(w["block_id"])
	d["online"] = true
	acquired, code := post("acquire", d, secret)
	if code != 200 {
		t.Fatal(acquired)
	}
	exec(a.DB, "INSERT INTO admitted(generation,player,peer,epoch,active) VALUES(?,?,?,?,1)", d["generation"], "owner", 42, 1)
	exec(a.DB, "INSERT INTO admitted(generation,player,peer,epoch,active) VALUES(?,?,?,?,1)", d["generation"], "observer", 43, 1)
	plan := M{"generation": d["generation"], "world": w, "writer": "writer", "command_id": "plan-one", "actor": "owner", "peer": 42, "epoch": 1, "building": "warehouse", "cell": []any{20, 20}, "rotation": 0, "height": 0, "build_revision": 0}
	if result, _ := post("build_plan", plan, secret); result["error"] != "insufficient_inventory" {
		t.Fatal(result)
	}
	snap := obj(clone(obj(obj(acquired["state"])["field"])["snapshot"]))
	snap["stock"] = n(snap["stock"]) - 8
	snap["delivered"] = 8
	save := obj(clone(d))
	save["command_id"] = "materials"
	save["revision"] = 0
	save["snapshot"] = snap
	if result, code := post("save", save, secret); code != 200 {
		t.Fatal(result)
	}
	bad := obj(clone(plan))
	bad["actor"] = "observer"
	bad["peer"] = 43
	if result, _ := post("build_plan", bad, secret); result["error"] != "owner_required" {
		t.Fatal(result)
	}
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if result, code := post("build_plan", plan, secret); code != 200 {
				t.Error(result)
			}
		}()
	}
	wg.Wait()
	state := obj(j.Read(block)["state"])
	c := obj(state["construction"])
	if n(obj(state["inventory"])["scrap"]) != 4 || n(c["revision"]) != 1 || n(c["collision_revision"]) != 1 {
		t.Fatal(state)
	}
	bad = obj(clone(plan))
	bad["rotation"] = 1
	if result, _ := post("build_plan", bad, secret); result["error"] != "command_id_conflict" {
		t.Fatal(result)
	}
	bad["command_id"] = "overlap"
	bad["building"] = "overlap"
	bad["build_revision"] = 1
	if result, _ := post("build_plan", bad, secret); result["error"] != "build_occupied" {
		t.Fatal(result)
	}
	cancel := obj(clone(plan))
	cancel["command_id"] = "cancel-one"
	cancel["build_revision"] = 1
	for i := 0; i < 2; i++ {
		if result, code := post("build_cancel", cancel, secret); code != 200 {
			t.Fatal(result)
		}
	}
	state = obj(j.Read(block)["state"])
	if n(obj(state["inventory"])["scrap"]) != 8 || n(obj(state["construction"])["collision_revision"]) != 2 {
		t.Fatal(state)
	}
	plan["command_id"] = "plan-two"
	plan["building"] = "second"
	plan["build_revision"] = 2
	if result, code := post("build_plan", plan, secret); code != 200 {
		t.Fatal(result)
	}
	for i := 0; i < 5; i++ {
		*clock += 2
		step := M{"generation": d["generation"], "world": w, "writer": "writer", "command_id": fmt.Sprint("step-", i), "building": "second", "build_revision": 3 + i}
		for retry := 0; retry < 2; retry++ {
			if result, code := post("build_step", step, secret); code != 200 {
				t.Fatal(result)
			}
		}
	}
	state = obj(j.Read(block)["state"])
	c = obj(state["construction"])
	if obj(obj(c["buildings"])["second"])["status"] != "completed" || n(obj(state["inventory"])["scrap"]) != 4 || n(c["collision_revision"]) != 3 {
		t.Fatal(state)
	}
	cancel["command_id"] = "cancel-complete"
	cancel["building"] = "second"
	cancel["build_revision"] = 8
	if result, _ := post("build_cancel", cancel, secret); result["error"] != "building_not_constructing" {
		t.Fatal(result)
	}
	exec(a.DB, "UPDATE admitted SET active=0 WHERE player='owner'")
	if result, _ := post("build_plan", plan, secret); result["error"] != "active_session_required" {
		t.Fatal(result)
	}
	route := a.Register(M{"world": w, "ready": true}, secret)
	restore := obj(clone(d))
	restore["generation"] = route["generation"]
	restore["writer"] = "recovered"
	restore["command_id"] = "recover"
	recovered, code := post("acquire", restore, secret)
	if code != 200 {
		t.Fatal(recovered)
	}
	if !equal(obj(recovered["state"])["construction"], c) || !equal(obj(recovered["state"])["inventory"], state["inventory"]) {
		t.Fatal(recovered)
	}
	j.Replay(block, false)
}

func TestConstructionReceiptAndPartialTaskSurviveReopen(t *testing.T) {
	j, block, acquire, clock := fieldFixture(t)
	acquire["online"] = true
	j.FieldCommand(block, "online", acquire)
	field := obj(obj(j.Read(block)["state"])["field"])
	snapshot := obj(clone(field["snapshot"]))
	snapshot["stock"] = n(snapshot["stock"]) - 4
	snapshot["delivered"] = 4
	j.FieldCommand(block, "materials", M{"type": "field_save", "generation": "gen", "writer": "writer", "revision": 0, "snapshot": snapshot})
	plan := M{"type": "field_build_plan", "generation": "gen", "writer": "writer", "actor": "alice", "building": "one", "cell": []any{12, 12}, "rotation": 1, "height": 0, "build_revision": 0}
	j.FieldCommand(block, "plan", plan)
	*clock += 2
	step := M{"type": "field_build_step", "generation": "gen", "writer": "writer", "building": "one", "build_revision": 1}
	j.FieldCommand(block, "partial", step)
	before := j.Read(block)
	var sequence int
	var name, path string
	must(j.DB.QueryRow("PRAGMA database_list").Scan(&sequence, &name, &path))
	j.Close()
	reopened := NewJournal(path)
	defer reopened.Close()
	reopened.Clock = func() float64 { return *clock }
	if !truth(reopened.FieldCommand(block, "partial", step)["replayed"]) || !truth(reopened.FieldCommand(block, "plan", plan)["replayed"]) || !equal(before, reopened.Read(block)) {
		t.Fatal("reopen changed receipt or accounting")
	}
	*clock += 16
	acquire["generation"] = "gen2"
	acquire["writer"] = "writer2"
	reopened.FieldCommand(block, "takeover", acquire)
	step["build_revision"] = 2
	reject(t, "field_writer_fenced", func() { reopened.FieldCommand(block, "stale", step) })
	step["generation"] = "gen2"
	step["writer"] = "writer2"
	reopened.FieldCommand(block, "resumed", step)
	state := obj(reopened.Read(block)["state"])
	if n(obj(obj(obj(state["construction"])["buildings"])["one"])["progress"]) != 2 || n(obj(state["inventory"])["scrap"]) != 0 {
		t.Fatal(state)
	}
	reopened.Replay(block, false)
}

func TestConstructionValidationAndSleep(t *testing.T) {
	j, b, _, clock := fieldFixture(t)
	state := obj(j.Read(b)["state"])
	f := obj(state["field"])
	f["online"] = true
	obj(state["inventory"])["scrap"] = 8
	base := M{"type": "field_build_plan", "generation": "gen", "writer": "writer", "actor": "owner", "building": "one", "build_revision": 0, "cell": []any{12, 12}, "rotation": 0, "height": 0, "now": int64(*clock)}
	// Use the actual fixture owner, not a parallel test-only authorization path.
	base["actor"] = state["owner"]
	for _, tt := range []struct {
		key    string
		value  any
		reason string
	}{
		{"cell", []any{0, 20}, "invalid_field_integer"}, {"rotation", 4, "invalid_field_integer"},
		{"build_revision", 1, "build_revision_conflict"}, {"writer", "wrong", "field_writer_fenced"},
		{"cell", clone(obj(f["layout"])["depot"]), "build_work_site"},
	} {
		t.Run(tt.key+tt.reason, func(t *testing.T) {
			bad := obj(clone(base))
			bad[tt.key] = tt.value
			reject(t, tt.reason, func() { Apply(state, bad) })
		})
	}
	built := Apply(state, base)
	step := M{"type": "field_build_step", "generation": "gen", "writer": "writer", "building": "one", "build_revision": 1, "now": int64(*clock)}
	reject(t, "construction_not_due", func() { Apply(built, step) })
	step["now"] = int64(*clock) + 2
	partial := Apply(built, step)
	sleep := M{"type": "field_sleep", "generation": "gen", "writer": "writer", "revision": f["revision"], "snapshot": f["snapshot"], "now": int64(*clock) + 3}
	asleep := Apply(partial, sleep)
	advanced := Apply(asleep, M{"type": "advance", "through": n(asleep["cursor"]) + 120})
	if !equal(advanced["construction"], partial["construction"]) {
		t.Fatal("offline construction advanced")
	}
}
