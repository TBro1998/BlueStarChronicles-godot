package backend

import (
	"sync"
	"testing"
)

func TestFieldRefillAtomicRetryAndRecovery(t *testing.T) {
	a, j, w, d, _, post := fieldHTTPFixture(t)
	secret := str(a.Config["server_secret"])
	d["online"] = true
	acquired, code := post("acquire", d, secret)
	if code != 200 {
		t.Fatal(acquired, code)
	}
	snapshot := obj(clone(obj(obj(acquired["state"])["field"])["snapshot"]))
	refill := obj(clone(d))
	refill["command_id"] = "refill"
	refill["revision"] = 0
	refill["snapshot"] = snapshot
	if r, _ := post("refill", refill, secret); r["error"] != "field_batch_not_exhausted" {
		t.Fatal(r)
	}
	snapshot["stock"] = 0
	snapshot["delivered"] = 12
	// A failed SQL commit cannot debit resources or credit delivery.
	exec(j.DB, "CREATE TRIGGER fail_refill BEFORE UPDATE ON colonies BEGIN SELECT RAISE(ABORT, 'injected'); END")
	if _, c := post("refill", refill, secret); c != 500 {
		t.Fatal(c)
	}
	before := obj(j.Read(str(w["block_id"]))["state"])
	if n(obj(before["resources"])["scrap"]) != 18 || n(obj(before["inventory"])["scrap"]) != 0 {
		t.Fatal(before)
	}
	exec(j.DB, "DROP TRIGGER fail_refill")
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if r, c := post("refill", refill, secret); c != 200 {
				t.Error(r, c)
			}
		}()
	}
	wg.Wait()
	current := obj(j.Read(str(w["block_id"]))["state"])
	if n(obj(current["resources"])["scrap"]) != 6 || n(obj(current["inventory"])["scrap"]) != 12 || n(obj(current["field"])["budget"]) != 24 {
		t.Fatal(current)
	}
	var count int
	must(j.DB.QueryRow("SELECT COUNT(*) FROM events WHERE command_id='refill'").Scan(&count))
	if count != 1 {
		t.Fatal(count)
	}
	bad := obj(clone(refill))
	bad["revision"] = 1
	if r, _ := post("refill", bad, secret); r["error"] != "command_id_conflict" {
		t.Fatal(r)
	}
	// New writer restores the committed stock after a lost response/process crash.
	route := a.Register(M{"world": w, "ready": true}, secret)
	d["generation"] = route["generation"]
	d["writer"] = "restored"
	d["command_id"] = "recover"
	restored, c := post("acquire", d, secret)
	if c != 200 {
		t.Fatal(restored, c)
	}
	f := obj(obj(restored["state"])["field"])
	if n(obj(f["snapshot"])["stock"]) != 12 {
		t.Fatal(f)
	}
	if r, _ := post("refill", refill, secret); r["error"] != "generation_mismatch" {
		t.Fatal(r)
	}
	snapshot = obj(clone(f["snapshot"]))
	snapshot["stock"] = 0
	snapshot["delivered"] = 24
	refill = obj(clone(d))
	refill["command_id"] = "last-batch"
	refill["revision"] = 1
	refill["snapshot"] = snapshot
	last, c := post("refill", refill, secret)
	if c != 200 {
		t.Fatal(last, c)
	}
	f = obj(obj(last["state"])["field"])
	if n(obj(f["snapshot"])["stock"]) != 6 || n(obj(obj(last["state"])["resources"])["scrap"]) != 0 {
		t.Fatal(last)
	}
	snapshot = obj(clone(f["snapshot"]))
	snapshot["stock"] = 0
	snapshot["delivered"] = 30
	refill["command_id"] = "empty"
	refill["revision"] = 2
	refill["snapshot"] = snapshot
	if r, _ := post("refill", refill, secret); r["error"] != "field_resources_exhausted" {
		t.Fatal(r)
	}
	refill["command_id"] = "final-save"
	if r, c := post("save", refill, secret); c != 200 {
		t.Fatal(r, c)
	}
	current = obj(j.Read(str(w["block_id"]))["state"])
	if n(obj(current["inventory"])["scrap"]) != 30 {
		t.Fatal(current)
	}
	j.Replay(str(w["block_id"]), false)
}
