package backend

import (
	"fmt"
	"path/filepath"
	"sync"
	"testing"
)

func TestMedicalValidationAndLegacyState(t *testing.T) {
	j, block, acquire, clock := fieldFixture(t)
	acquire["online"] = true
	j.FieldCommand(block, "online", acquire)
	s := obj(j.Read(block)["state"])
	s["construction"] = M{"buildings": M{"store": M{"status": "completed"}}}
	obj(s["inventory"])["alloy"] = 4
	cmd := M{"type": "field_industry_heal", "now": int64(*clock), "generation": "gen", "writer": "writer", "actor": s["owner"], "industry_revision": 0, "building": "store", "target": s["owner"]}
	// A legacy colony with no industry/player record means full health, not zero.
	reject(t, "medical_full_health", func() { industryTransition(obj(clone(s)), cmd) })
	s["industry"] = M{"schema": 1, "revision": 0, "order": M{"phase": "input", "progress": 2}, "defense": M{"status": "won"}, "players": M{str(s["owner"]): M{"health": 70, "last_shot": 12}, "observer": M{"health": 0, "last_shot": -1}}}
	for _, tc := range []struct {
		name   string
		change func(M, M)
	}{
		{"owner_required", func(s, c M) { c["actor"] = "observer" }},
		{"field_writer_fenced", func(s, c M) { c["writer"] = "old" }},
		{"industry_revision_conflict", func(s, c M) { c["industry_revision"] = 9 }},
		{"medical_danger", func(s, c M) { obj(obj(s["industry"])["defense"])["status"] = "active" }},
		{"building_not_completed", func(s, c M) { c["building"] = "missing" }},
		{"building_not_completed", func(s, c M) { obj(obj(obj(s["construction"])["buildings"])["store"])["status"] = "constructing" }},
		{"medical_requires_alive", func(s, c M) { c["target"] = "observer" }},
		{"medical_requires_dead", func(s, c M) { c["type"] = "field_industry_revive" }},
		{"medical_full_health", func(s, c M) { c["target"] = "unknown" }},
		{"alloy_required", func(s, c M) { obj(s["inventory"])["alloy"] = 0 }},
	} {
		t.Run(tc.name, func(t *testing.T) {
			state, command := obj(clone(s)), obj(clone(cmd))
			tc.change(state, command)
			before := clone(state)
			reject(t, tc.name, func() { industryTransition(state, command) })
			if !equal(before, state) {
				t.Fatal("rejection mutated state")
			}
		})
	}
	industryTransition(s, cmd)
	m := obj(s["industry"])
	if n(obj(obj(m["players"])[str(s["owner"])])["health"]) != 100 || n(m["medical_alloy_spent"]) != 1 || n(obj(s["inventory"])["alloy"]) != 3 {
		t.Fatal(s)
	}
	if n(obj(obj(m["players"])[str(s["owner"])])["last_shot"]) != 12 || n(obj(m["order"])["progress"]) != 2 {
		t.Fatal("medical changed shot cooldown or escrow")
	}
	cmd["type"], cmd["target"], cmd["industry_revision"] = "field_industry_revive", "observer", 1
	industryTransition(s, cmd)
	if n(obj(obj(m["players"])["observer"])["health"]) != 50 || n(m["medical_alloy_spent"]) != 2 {
		t.Fatal(s)
	}
	cmd["type"], cmd["industry_revision"] = "field_industry_heal", 2
	industryTransition(s, cmd)
	if n(obj(obj(m["players"])["observer"])["health"]) != 100 {
		t.Fatal(s)
	}
}

func TestMedicalHTTPConcurrencyRecoveryAndPermissions(t *testing.T) {
	a, j, w, d, clock, post := fieldHTTPFixture(t)
	secret, block := str(a.Config["server_secret"]), str(w["block_id"])
	d["online"] = true
	if r, code := post("acquire", d, secret); code != 200 {
		t.Fatal(r)
	}
	for i, id := range []string{"owner", "observer"} {
		exec(a.DB, "INSERT INTO admitted(generation,player,peer,epoch,active) VALUES(?,?,?,?,1)", d["generation"], id, 42+i, 1)
	}
	seq := 0
	body := func(extra M) M {
		seq++
		b := obj(clone(d))
		b["command_id"] = fmt.Sprint("medical-", seq)
		b["actor"], b["peer"], b["epoch"] = "owner", 42, 1
		b["industry_revision"] = n(obj(obj(j.Read(block)["state"])["industry"])["revision"])
		for k, v := range extra {
			b[k] = v
		}
		return b
	}
	call := func(action string, extra M) M {
		t.Helper()
		b := body(extra)
		a.Heartbeat(M{"generation": d["generation"], "ready": true}, secret)
		r, code := post(action, b, secret)
		if code != 200 {
			t.Fatalf("%s: %v", action, r)
		}
		return r
	}
	snapshot := obj(clone(obj(obj(obj(j.Read(block)["state"])["field"])["snapshot"])))
	snapshot["stock"], snapshot["delivered"] = 0, 12
	save := func() {
		f := obj(obj(j.Read(block)["state"])["field"])
		call("save", M{"revision": f["revision"], "snapshot": snapshot})
	}
	save()
	call("build_plan", M{"building": "store", "cell": []any{20, 20}, "height": 0, "rotation": 0, "build_revision": 0})
	for i := 0; i < 5; i++ {
		*clock += 2
		call("build_step", M{"building": "store", "build_revision": i + 1})
	}
	call("industry_configure", M{"building": "store", "resident": "alice", "enabled": true})
	for batch := 0; batch < 4; batch++ {
		save()
		call("industry_pickup", M{})
		for i := 0; i < 3; i++ {
			*clock++
			call("industry_process", M{})
		}
		call("industry_deliver", M{})
	}
	call("industry_start", M{"cell": []any{3, 8}})
	for i := 0; i < 90; i++ {
		if i%8 == 0 {
			save()
		}
		*clock++
		target := ""
		if i < 10 {
			target = "owner"
		} else if i == 10 {
			target = "observer"
		}
		call("industry_tick", M{"cell": []any{3, 8}, "target": target})
	}
	for _, tc := range []struct {
		want  string
		extra M
		token string
	}{
		{"owner_required", M{"actor": "observer", "peer": 43}, secret},
		{"active_session_required", M{"epoch": 99}, secret},
		{"active_target_required", M{"target": "offline"}, secret},
		{"field_writer_fenced", M{"writer": "stale"}, secret},
		{"industry_revision_conflict", M{"industry_revision": 999}, secret},
	} {
		b := body(M{"target": "owner", "building": "store"})
		for k, v := range tc.extra {
			b[k] = v
		}
		before := j.Read(block)
		if r, _ := post("industry_revive", b, tc.token); r["error"] != tc.want {
			t.Fatalf("%s: %v", tc.want, r)
		}
		if !equal(before, j.Read(block)) {
			t.Fatal("rejected HTTP changed state")
		}
	}
	b := body(M{"target": "owner", "building": "store"})
	beforeRevision := b["industry_revision"]
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if r, c := post("industry_revive", b, secret); c != 200 {
				t.Error(r)
			}
		}()
	}
	wg.Wait()
	s := obj(j.Read(block)["state"])
	m := obj(s["industry"])
	if n(obj(s["inventory"])["alloy"]) != 3 || n(m["medical_alloy_spent"]) != 1 || n(obj(obj(m["players"])["owner"])["health"]) != 50 {
		t.Fatal(s)
	}
	stale := body(M{"target": "owner", "building": "store", "industry_revision": beforeRevision})
	if r, _ := post("industry_heal", stale, secret); r["error"] != "industry_revision_conflict" {
		t.Fatal(r)
	}
	heal := body(M{"target": "observer", "building": "store"})
	for i := 0; i < 2; i++ {
		if r, c := post("industry_heal", heal, secret); c != 200 {
			t.Fatal(r)
		}
	}
	s = obj(j.Read(block)["state"])
	m = obj(s["industry"])
	if n(obj(s["inventory"])["alloy"]) != 2 || n(m["medical_alloy_spent"]) != 2 || n(obj(obj(m["players"])["observer"])["health"]) != 100 {
		t.Fatal(s)
	}
	// Active-target checking applies even when a player still has saved health.
	exec(a.DB, "UPDATE admitted SET active=0 WHERE player='observer'")
	if r, _ := post("industry_heal", body(M{"target": "observer", "building": "store"}), secret); r["error"] != "active_target_required" {
		t.Fatal(r)
	}
	before := clone(m)
	f := obj(s["field"])
	j.FieldCommand(block, "medical-sleep", M{"type": "field_sleep", "generation": d["generation"], "writer": d["writer"], "revision": f["revision"], "snapshot": f["snapshot"]})
	*clock += 5
	call("acquire", M{"online": true})
	if !equal(before, obj(j.Read(block)["state"])["industry"]) {
		t.Fatal("sleep/wake changed medical state")
	}
	j.Replay(block, false)
	path := filepath.Join(t.TempDir(), "medical-reopen.sqlite3")
	exec(j.DB, "VACUUM INTO ?", path)
	reopened := NewJournal(path)
	defer reopened.Close()
	reopened.Clock = j.Clock
	if !equal(j.Read(block), reopened.Read(block)) {
		t.Fatal("reopen changed state")
	}
	if !truth(reopened.FieldCommand(block, str(b["command_id"]), M{"type": "field_industry_revive", "generation": d["generation"], "writer": d["writer"], "actor": "owner", "peer": 42, "epoch": 1, "industry_revision": beforeRevision, "building": "store", "target": "owner"})["replayed"]) {
		t.Fatal("medical receipt lost")
	}
	reopened.Replay(block, false)
}
