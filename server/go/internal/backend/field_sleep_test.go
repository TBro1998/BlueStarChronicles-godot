package backend

import (
	"sync"
	"sync/atomic"
	"testing"
)

func sleepFixture(t *testing.T) (*Admission, *Journal, M, M, *float64) {
	a, j, w, d, clock, post := fieldHTTPFixture(t)
	d["online"] = true
	acquired, status := post("acquire", d, str(a.Config["server_secret"]))
	if status != 200 {
		t.Fatal(acquired)
	}
	snapshot := obj(clone(obj(obj(acquired["state"])["field"])["snapshot"]))
	snapshot["stock"] = n(snapshot["stock"]) - 1
	obj(obj(snapshot["units"])["alice"])["cargo"] = 1
	a.Config["scheduler"] = M{"token": "token"}
	body := M{"generation": d["generation"], "world": w, "revision": 0, "players": M{}, "field": M{"command_id": "sleep-one", "writer": "writer", "revision": 0, "snapshot": snapshot}}
	return a, j, d, body, clock
}

func TestResidentSleepWakeConservation(t *testing.T) {
	for _, advance := range []bool{false, true} {
		t.Run(map[bool]string{false: "immediate-wake", true: "abstract-completion"}[advance], func(t *testing.T) {
			a, j, d, body, clock := sleepFixture(t)
			secret := str(a.Config["server_secret"])
			block := str(a.Config["block_id"])
			result := a.Checkpoint(body, secret, true, true)
			if !truth(result["sleeping"]) {
				t.Fatal(result)
			}
			state := obj(j.Read(block)["state"])
			if has(state, "field") || n(obj(state["resources"])["scrap"]) != 29 || n(obj(state["inventory"])["scrap"]) != 0 {
				t.Fatal(state)
			}
			if !equal(result, a.Checkpoint(body, secret, true, true)) {
				t.Fatal("lost-response retry")
			}
			reject(t, "lease_expired", func() { a.Field(d, secret, "save") })
			if advance {
				*clock += 60
				j.CatchUp(block, nil)
			}
			before := obj(j.Read(block)["state"])
			delete(a.Config, "scheduler")
			route := a.Register(M{"world": d["world"], "ready": false}, secret)
			d["generation"] = route["generation"]
			d["command_id"] = "wake"
			d["writer"] = "new-writer"
			recovered := obj(a.Field(d, secret, "acquire")["state"])
			if !equal(before["inventory"], recovered["inventory"]) || has(recovered, "dormant_field") {
				t.Fatal(recovered)
			}
			unit := obj(obj(obj(obj(recovered["field"])["snapshot"])["units"])["alice"])
			if advance && n(unit["cargo"]) != 0 || !advance && n(unit["cargo"]) != 1 {
				t.Fatal(unit)
			}
			f := obj(recovered["field"])
			inv := n(obj(recovered["inventory"])["scrap"])
			resources := n(obj(recovered["resources"])["scrap"])
			if inv+resources+n(f["budget"]) != 30 {
				t.Fatal("conservation", recovered)
			}
			j.Replay(block, false)
		})
	}
}

func TestReservedGoodsSurviveSleepAndCompleteOnce(t *testing.T) {
	a, j, _, body, clock := sleepFixture(t)
	secret := str(a.Config["server_secret"])
	block := str(a.Config["block_id"])
	snapshot := obj(obj(body["field"])["snapshot"])
	unit := obj(obj(snapshot["units"])["alice"])
	unit["cargo"] = 0
	unit["reserved"] = true
	a.Checkpoint(body, secret, true, true)
	state := obj(j.Read(block)["state"])
	if !truth(obj(obj(obj(state["dormant_field"])["units"])["alice"])["reserved"]) {
		t.Fatal(state)
	}
	j.Command(block, "stop", M{"type": "assign", "resident": "alice", "work": nil}, "owner", nil, nil, false)
	*clock += 60
	j.CatchUp(block, nil)
	state = obj(j.Read(block)["state"])
	if n(obj(state["inventory"])["scrap"]) != 1 || n(obj(state["resources"])["scrap"]) != 29 {
		t.Fatal(state)
	}
	*clock += 60
	j.CatchUp(block, nil)
	if n(obj(obj(j.Read(block)["state"])["inventory"])["scrap"]) != 1 {
		t.Fatal("reserved good duplicated")
	}
	j.Replay(block, false)
}

func TestResidentSleepIntentCrashRecovery(t *testing.T) {
	for _, stage := range []string{"domain", "checkpoint"} {
		t.Run(stage, func(t *testing.T) {
			a, j, d, body, clock := sleepFixture(t)
			secret := str(a.Config["server_secret"])
			block := str(a.Config["block_id"])
			db := j.DB
			table := "events"
			if stage == "checkpoint" {
				db = a.DB
				table = "checkpoints"
			}
			exec(db, "CREATE TRIGGER injected BEFORE INSERT ON "+table+" BEGIN SELECT RAISE(ABORT,'injected'); END")
			func() {
				defer func() {
					if recover() == nil {
						t.Error("expected injected failure")
					}
				}()
				a.Checkpoint(body, secret, true, true)
			}()
			route := a.route()
			if !has(route, "field_sleep_intent") || truth(route["ready"]) || num(route["lease_until"]) != 0 {
				t.Fatal(route)
			}
			reject(t, "lease_expired", func() { a.Field(d, secret, "acquire") })
			exec(db, "DROP TRIGGER injected")
			// Reopen both databases; no process-local recovery information is needed.
			other := NewAdmission(a.Config)
			defer other.Close()
			other.Clock = a.Clock
			reopened := NewJournal(str(journalPath(t, j)))
			defer reopened.Close()
			reopened.Clock = j.Clock
			other.Journal = reopened
			*clock += 30
			other.Mu.Lock()
			other.finishFieldSleep(other.route())
			other.Mu.Unlock()
			if !truth(other.route()["sleeping"]) {
				t.Fatal(other.route())
			}
			if !truth(other.Checkpoint(body, secret, true, true)["saved"]) {
				t.Fatal("retry")
			}
			var count int
			must(j.DB.QueryRow("SELECT COUNT(*) FROM events WHERE command_id='sleep-one'").Scan(&count))
			if count != 1 {
				t.Fatal(count)
			}
			reopened.Replay(block, false)
		})
	}
}

func journalPath(t *testing.T, j *Journal) string {
	t.Helper()
	var seq int
	var name, path string
	must(j.DB.QueryRow("PRAGMA database_list").Scan(&seq, &name, &path))
	return path
}

func TestResidentSleepAdmissionRace(t *testing.T) {
	a, _, d, body, _ := sleepFixture(t)
	a.Scheduler = func(bool) M { return M{"state": "ready", "allocation": nil} }
	var successes atomic.Int32
	var wg sync.WaitGroup
	for i := 0; i < 2; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			defer func() {
				if p := recover(); p != nil {
					f, ok := p.(Fault)
					if !ok || (f.Code != "sleep_blocked" && f.Code != "world_not_ready") {
						t.Error(p)
					}
				}
			}()
			if i == 0 {
				issue(a, obj(d["world"]), "alice")
			} else {
				a.Checkpoint(body, str(a.Config["server_secret"]), true, true)
			}
			successes.Add(1)
		}(i)
	}
	wg.Wait()
	if successes.Load() != 1 {
		t.Fatal("admission and handoff both won", successes.Load())
	}
}

func TestDormantPendingGoodsAndExhaustedWake(t *testing.T) {
	a, j, d, body, clock := sleepFixture(t)
	secret := str(a.Config["server_secret"])
	block := str(a.Config["block_id"])
	a.Checkpoint(body, secret, true, true)
	// Stopping asleep does not discard the resident's hand-held good.
	j.Command(block, "stop-asleep", M{"type": "assign", "resident": "alice", "work": nil}, "owner", nil, nil, false)
	reject(t, "resident_has_pending_goods", func() {
		j.Command(block, "remove-pending", M{"type": "unregister", "resident": "alice"}, "owner", nil, nil, false)
	})
	*clock += 60
	j.CatchUp(block, nil)
	s := obj(j.Read(block)["state"])
	if n(obj(s["inventory"])["scrap"]) != 1 {
		t.Fatal(s)
	}
	*clock += 60
	j.CatchUp(block, nil)
	if n(obj(obj(j.Read(block)["state"])["inventory"])["scrap"]) != 1 {
		t.Fatal("pending good credited twice")
	}
	delete(a.Config, "scheduler")
	route := a.Register(M{"world": d["world"], "ready": false}, secret)
	d["generation"] = route["generation"]
	d["writer"] = "wake"
	d["command_id"] = "wake"
	recovered := obj(a.Field(d, secret, "acquire")["state"])
	if obj(obj(recovered["residents"])["alice"])["work"] != nil {
		t.Fatal(recovered)
	}
	j.Replay(block, false)
	// Zero stock must still allow an online colony to wake with visible idle residents.
	zero := initial(0, M{"scrap": 0})
	zero = Apply(zero, M{"type": "claim", "owner": "owner"})
	zero = Apply(zero, M{"type": "register", "resident": "alice"})
	cmd := M{"type": "field_acquire", "now": 0, "writer": "w", "generation": "g", "world": d["world"], "layout": d["layout"], "online": true}
	zero = Apply(zero, cmd)
	if n(obj(zero["field"])["budget"]) != 0 {
		t.Fatal(zero)
	}
}

func TestResidentSleepRejectsPlayersTicketsAndMissingSnapshot(t *testing.T) {
	a, j, d, body, _ := sleepFixture(t)
	secret := str(a.Config["server_secret"])
	exec(a.DB, "INSERT INTO admitted(generation,player,peer,epoch,active) VALUES(?,?,?,?,1)", d["generation"], "owner", 42, 1)
	reject(t, "sleep_blocked", func() { a.Checkpoint(body, secret, true, true) })
	exec(a.DB, "UPDATE admitted SET active=0")
	exec(a.DB, "INSERT INTO tickets(digest,player,generation,world,expires,consumed) VALUES(?,?,?,?,?,0)", "ticket", "owner", d["generation"], canonical(d["world"]), a.Clock()+10)
	reject(t, "sleep_blocked", func() { a.Checkpoint(body, secret, true, true) })
	exec(a.DB, "DELETE FROM tickets")
	missing := obj(clone(body))
	delete(missing, "field")
	reject(t, "field_handoff_required", func() { a.Checkpoint(missing, secret, true, true) })
	bad := obj(clone(body))
	obj(obj(bad["field"])["snapshot"])["stock"] = 100
	reject(t, "invalid_field_integer", func() { a.Checkpoint(bad, secret, true, true) })
	collision := obj(clone(body))
	obj(collision["field"])["command_id"] = "acquire"
	reject(t, "command_id_conflict", func() { a.Checkpoint(collision, secret, true, true) })
	if !truth(a.route()["ready"]) || !has(obj(j.Read(str(a.Config["block_id"]))["state"]), "field") {
		t.Fatal("rejection changed authority")
	}
}
