package backend

import (
	"sync"
	"testing"
)

func TestOnlineOptInPreservesLegacyEscrow(t *testing.T) {
	a, j, w, d, _, post := fieldHTTPFixture(t)
	secret := str(a.Config["server_secret"])
	old, code := post("acquire", d, secret)
	if code != 200 {
		t.Fatal(old, code)
	}
	prior := obj(obj(old["state"])["field"])
	d["online"] = true
	d["command_id"] = "online-upgrade"
	upgraded, code := post("acquire", d, secret)
	if code != 200 {
		t.Fatal(upgraded, code)
	}
	field := obj(obj(upgraded["state"])["field"])
	if !truth(field["online"]) || !equal(field["snapshot"], prior["snapshot"]) || !equal(field["budget"], prior["budget"]) || !equal(field["residents"], prior["residents"]) {
		t.Fatal(field)
	}
	j.Replay(str(w["block_id"]), false)
}

func TestOnlineResidentTaskAuthority(t *testing.T) {
	a, j, w, d, _, post := fieldHTTPFixture(t)
	secret := str(a.Config["server_secret"])
	block := str(w["block_id"])
	j.Command(block, "idle", M{"type": "assign", "resident": "alice", "work": nil}, "owner", nil, nil, false)
	d["online"] = true
	acquired, status := post("acquire", d, secret)
	if status != 200 {
		t.Fatal(acquired, status)
	}
	field := obj(obj(acquired["state"])["field"])
	if !truth(field["online"]) || len(arr(field["residents"])) != 1 {
		t.Fatal(field)
	}
	task := M{"generation": d["generation"], "world": w, "writer": "writer", "command_id": "task-one", "actor": "owner", "peer": 42, "epoch": 1, "resident": "alice", "work": "gather_scrap", "task_revision": 0}
	if result, _ := post("task", task, secret); result["error"] != "active_session_required" {
		t.Fatal(result)
	}
	exec(a.DB, "INSERT INTO admitted(generation,player,peer,epoch,active) VALUES(?,?,?,?,1)", d["generation"], "owner", 42, 1)
	exec(a.DB, "INSERT INTO admitted(generation,player,peer,epoch,active) VALUES(?,?,?,?,1)", d["generation"], "observer", 43, 1)
	bad := obj(clone(task))
	bad["actor"] = "observer"
	bad["peer"] = 43
	if result, _ := post("task", bad, secret); result["error"] != "owner_required" {
		t.Fatal(result)
	}
	if _, code := post("task", task, "player-token"); code != 403 {
		t.Fatal(code)
	}
	// Concurrent identical intents append one event, not two assignments.
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			result, code := post("task", task, secret)
			if code != 200 {
				t.Error(result, code)
			}
		}()
	}
	wg.Wait()
	current := obj(j.Read(block)["state"])
	if n(obj(current["field"])["task_revision"]) != 1 || n(obj(current["inventory"])["scrap"]) != 0 {
		t.Fatal(current)
	}
	var count int
	must(j.DB.QueryRow("SELECT COUNT(*) FROM events WHERE command_id='task-one'").Scan(&count))
	if count != 1 {
		t.Fatal(count)
	}
	bad = obj(clone(task))
	bad["work"] = nil
	if result, _ := post("task", bad, secret); result["error"] != "command_id_conflict" {
		t.Fatal(result)
	}
	bad["command_id"] = "stale-task"
	if result, _ := post("task", bad, secret); result["error"] != "task_revision_conflict" {
		t.Fatal(result)
	}
	bad["task_revision"] = 1
	if result, code := post("task", bad, secret); code != 200 {
		t.Fatal(result, code)
	}
	// Saving movement and delivery cannot overwrite a concurrently confirmed work order.
	snapshot := obj(clone(field["snapshot"]))
	snapshot["stock"] = n(snapshot["stock"]) - 1
	snapshot["delivered"] = 1
	save := obj(clone(d))
	save["command_id"] = "delivery"
	save["revision"] = 0
	save["snapshot"] = snapshot
	for i := 0; i < 2; i++ {
		if result, code := post("save", save, secret); code != 200 {
			t.Fatal(result, code)
		}
	}
	current = obj(j.Read(block)["state"])
	if obj(obj(current["residents"])["alice"])["work"] != nil || n(obj(current["inventory"])["scrap"]) != 1 {
		t.Fatal(current)
	}
	// Disconnect and epoch changes fence even an otherwise idempotent old request.
	exec(a.DB, "UPDATE admitted SET active=0 WHERE player='owner'")
	if result, _ := post("task", task, secret); result["error"] != "active_session_required" {
		t.Fatal(result)
	}
	exec(a.DB, "UPDATE admitted SET active=1,epoch=2 WHERE player='owner'")
	if result, _ := post("task", task, secret); result["error"] != "active_session_required" {
		t.Fatal(result)
	}
	// New deployment restores the task and checkpoint without another inventory credit.
	route := a.Register(M{"world": w, "ready": true}, secret)
	restore := obj(clone(d))
	restore["generation"] = route["generation"]
	restore["writer"] = "restored-writer"
	restore["command_id"] = "restore-online"
	recovered, code := post("acquire", restore, secret)
	if code != 200 {
		t.Fatal(recovered, code)
	}
	recoveredState := obj(recovered["state"])
	if !equal(recoveredState["inventory"], current["inventory"]) || !equal(recoveredState["residents"], current["residents"]) || !equal(obj(recoveredState["field"])["snapshot"], obj(current["field"])["snapshot"]) {
		t.Fatal(recoveredState)
	}
	if result, _ := post("task", task, secret); result["error"] != "generation_mismatch" {
		t.Fatal(result)
	}
	j.Replay(block, false)
}
