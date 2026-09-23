package backend

import (
	"fmt"
	"path/filepath"
	"sync"
	"testing"
)

func TestIndustryHTTPProductionDefenseAndReplay(t *testing.T) {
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
	sequence := 0
	call := func(action string, extra M) M {
		t.Helper()
		sequence++
		body := obj(clone(d))
		body["command_id"] = fmt.Sprint("industry-", sequence)
		body["actor"] = "owner"
		body["peer"] = 42
		body["epoch"] = 1
		state := obj(j.Read(block)["state"])
		body["industry_revision"] = n(obj(state["industry"])["revision"])
		for k, v := range extra {
			body[k] = v
		}
		result, status := post(action, body, secret)
		if status != 200 {
			t.Fatalf("%s: %v", action, result)
		}
		replayed, replayStatus := post(action, body, secret)
		if replayStatus != 200 || !truth(obj(replayed["receipt"])["replayed"]) || !equal(result["state"], replayed["state"]) {
			t.Fatalf("%s retry changed state: %v", action, replayed)
		}
		return result
	}
	snap := obj(clone(obj(obj(acquired["state"])["field"])["snapshot"]))
	snap["stock"] = 0
	snap["delivered"] = 12
	call("save", M{"revision": 0, "snapshot": snap})
	call("build_plan", M{"building": "store", "cell": []any{20, 20}, "height": 0, "rotation": 0, "build_revision": 0})
	for i := 0; i < 5; i++ {
		*clock += 2
		call("build_step", M{"building": "store", "build_revision": i + 1})
	}
	call("industry_configure", M{"building": "store", "resident": "alice", "enabled": true})
	pickup := obj(clone(d))
	pickup["command_id"] = "pickup-once"
	pickup["industry_revision"] = 1
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if r, c := post("industry_pickup", pickup, secret); c != 200 {
				t.Error(r)
			}
		}()
	}
	wg.Wait()
	state := obj(j.Read(block)["state"])
	if n(obj(state["inventory"])["scrap"]) != 6 || obj(obj(state["industry"])["order"])["phase"] != "input" {
		t.Fatal(state)
	}
	// Pausing retains escrow and still permits the in-flight batch to finish.
	call("industry_configure", M{"enabled": false})
	for i := 0; i < 3; i++ {
		*clock++
		if i == 1 {
			call("save", M{"revision": 1, "snapshot": snap})
		}
		call("industry_process", M{})
	}
	call("industry_deliver", M{})
	state = obj(j.Read(block)["state"])
	if n(obj(state["inventory"])["alloy"]) != 1 || n(obj(state["inventory"])["scrap"]) != 6 {
		t.Fatal(state)
	}
	call("industry_start", M{"cell": []any{3, 8}})
	*clock++
	call("industry_tick", M{"cell": []any{4, 8}, "target": "observer", "command_id": "tick-once"})
	bad := obj(clone(d))
	bad["command_id"] = "observer-shot"
	bad["actor"] = "observer"
	bad["peer"] = 43
	bad["epoch"] = 1
	bad["industry_revision"] = n(obj(obj(j.Read(block)["state"])["industry"])["revision"])
	if r, _ := post("industry_shoot", bad, secret); r["error"] != "owner_required" {
		t.Fatal(r)
	}
	for i := 0; i < 4; i++ {
		*clock++
		call("industry_shoot", M{})
	}
	state = obj(j.Read(block)["state"])
	industry := obj(state["industry"])
	if obj(industry["defense"])["status"] != "won" || n(obj(obj(industry["players"])["observer"])["health"]) != 90 {
		t.Fatal(state)
	}
	// Old receipts return current state without charging escrow again.
	if r, c := post("industry_pickup", pickup, secret); c != 200 || !truth(obj(r["receipt"])["replayed"]) {
		t.Fatal(r)
	}
	exec(a.DB, "UPDATE admitted SET active=0 WHERE player='owner'")
	bad["actor"] = "owner"
	bad["peer"] = 42
	if r, _ := post("industry_shoot", bad, secret); r["error"] != "active_session_required" {
		t.Fatal(r)
	}
	j.Replay(block, false)
	// Copy a consistent database to prove receipts and dead/alive state survive process reopen.
	path := filepath.Join(t.TempDir(), "industry-reopened.sqlite3")
	exec(j.DB, "VACUUM INTO ?", path)
	reopened := NewJournal(path)
	defer reopened.Close()
	reopened.Clock = j.Clock
	before := reopened.Read(block)
	if !equal(before, j.Read(block)) {
		t.Fatal("reopen changed industry state")
	}
	if !truth(reopened.FieldCommand(block, "pickup-once", M{"type": "field_industry_pickup", "generation": d["generation"], "writer": "writer", "industry_revision": 1})["replayed"]) {
		t.Fatal("receipt lost")
	}
	reopened.Replay(block, false)
}

func TestIndustrySleepRecoveryAndValidation(t *testing.T) {
	j, block, acquire, clock := fieldFixture(t)
	acquire["online"] = true
	j.FieldCommand(block, "online", acquire)
	s := obj(j.Read(block)["state"])
	obj(s["inventory"])["scrap"] = 8
	s["construction"] = M{"world": clone(obj(s["field"])["world"]), "layout": clone(obj(s["field"])["layout"]), "buildings": M{"store": M{"status": "completed"}}}
	base := M{"type": "field_industry_configure", "now": int64(*clock), "generation": "gen", "writer": "writer", "actor": s["owner"], "industry_revision": 0, "building": "store", "resident": "resident-0", "enabled": true}
	for id := range obj(obj(obj(s["field"])["snapshot"])["units"]) {
		base["resident"] = id
		break
	}
	industryTransition(s, base)
	apply := func(action string, extra M) {
		t.Helper()
		c := obj(clone(base))
		c["type"] = "field_industry_" + action
		c["industry_revision"] = n(obj(s["industry"])["revision"])
		c["now"] = int64(*clock)
		for k, v := range extra {
			c[k] = v
		}
		industryTransition(s, c)
	}
	reject(t, "field_writer_fenced", func() { apply("pickup", M{"writer": "stale"}) })
	reject(t, "industry_revision_conflict", func() { apply("pickup", M{"industry_revision": 999}) })
	obj(s["inventory"])["alloy"] = 20
	reject(t, "alloy_capacity", func() { apply("pickup", M{}) })
	obj(s["inventory"])["alloy"] = 0
	obj(s["inventory"])["scrap"] = 1
	reject(t, "insufficient_inventory", func() { apply("pickup", M{}) })
	obj(s["inventory"])["scrap"] = 8
	apply("pickup", M{})
	reject(t, "industry_in_transit", func() { apply("configure", M{}) })
	reject(t, "industry_not_due", func() { apply("process", M{}) })
	before := clone(s["industry"])
	f := obj(s["field"])
	fieldTransition(s, M{"type": "field_sleep", "now": int64(*clock), "generation": "gen", "writer": "writer", "revision": f["revision"], "snapshot": clone(f["snapshot"])})
	if !equal(before, s["industry"]) {
		t.Fatal("sleep changed escrow")
	}
	wake := obj(clone(acquire))
	wake["now"] = int64(*clock)
	fieldTransition(s, wake)
	if !equal(before, s["industry"]) {
		t.Fatal("wake changed escrow")
	}
	for i := 0; i < 3; i++ {
		*clock++
		apply("process", M{})
	}
	apply("deliver", M{})
	apply("start", M{"cell": []any{3, 8}})
	reject(t, "danger_paused", func() { apply("pickup", M{}) })
	reject(t, "defense_already_started", func() { apply("start", M{"cell": []any{3, 8}}) })
	for i := 0; i < 10; i++ {
		*clock++
		apply("tick", M{"cell": []any{3, 8}, "target": s["owner"]})
	}
	reject(t, "player_dead", func() { apply("shoot", M{}) })
	// An active defense sleeps without advancing damage, then resumes at its exact remaining steps.
	before = clone(s["industry"])
	f = obj(s["field"])
	fieldTransition(s, M{"type": "field_sleep", "now": int64(*clock), "generation": "gen", "writer": "writer", "revision": f["revision"], "snapshot": clone(f["snapshot"])})
	*clock += 1000
	wake["now"] = int64(*clock)
	fieldTransition(s, wake)
	if !equal(before, s["industry"]) {
		t.Fatal("offline damage or timer advanced")
	}
	for i := 10; i < 90; i++ {
		*clock++
		obj(s["field"])["lease_until"] = int64(*clock) + 15
		apply("tick", M{"cell": []any{3, 8}, "target": ""})
	}
	if obj(obj(s["industry"])["defense"])["status"] != "retreated" {
		t.Fatal("unbounded defense")
	}
	reject(t, "defense_inactive", func() { apply("tick", M{"cell": []any{3, 8}, "target": ""}) })
	if n(obj(obj(obj(s["industry"])["players"])[str(s["owner"])])["health"]) != 0 {
		t.Fatal(s)
	}
}
