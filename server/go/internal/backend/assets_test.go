package backend

import (
	"fmt"
	"net/http/httptest"
	"sync"
	"testing"
	"time"
)

func TestAssetTransferHistorySurvivesNextTransfer(t *testing.T) {
	p, d := assetFixture(t)
	p.Asset("prepare", assetSource, "source", d, 1000)
	p.Asset("accept", assetTarget, "target", M{"asset_id": d["asset_id"], "request_id": "accept1", "transfer_id": "trip1", "revision": 2}, 1000)
	back := M{"asset_id": d["asset_id"], "request_id": "return", "transfer_id": "trip2", "revision": 3, "writer_epoch": 2, "schema": 1, "snapshot": d["snapshot"], "target": assetSource, "target_generation": "source"}
	p.Asset("prepare", assetTarget, "target", back, 1000)
	history := p.Asset("transfer", assetSource, "source", M{"asset_id": d["asset_id"], "transfer_id": "trip1"}, 1000)
	transfer := obj(history["transfer"])
	if transfer["status"] != "accepted" || transfer["snapshot_digest"] != digest(d["snapshot"]) || history["status"] != "frozen" {
		t.Fatal(history)
	}
	p.Asset("accept", assetSource, "source", M{"asset_id": d["asset_id"], "request_id": "accept2", "transfer_id": "trip2", "revision": 4}, 1000)
	d["request_id"] = "reuse-old-transfer"
	d["revision"] = 5
	d["writer_epoch"] = 3
	reject(t, "asset_transfer_id_reused", func() { p.Asset("prepare", assetSource, "source", d, 1000) })
}

func TestAssetSplitAndMergeAtomicity(t *testing.T) {
	p, d := assetFixture(t)
	split := M{"asset_id": d["asset_id"], "request_id": "split", "revision": 1, "writer_epoch": 1, "schema": 1, "snapshot": M{"warehouse": M{"scrap": 8}}, "other_asset_id": "cargo_trip1", "other_schema": 1, "other_snapshot": M{"backpack": M{"scrap": 4}}}
	injectFailure(p.DB, "fail_split_receipt", "INSERT", "asset_receipts")
	func() {
		defer func() {
			if recover() == nil {
				t.Error("split should roll back")
			}
		}()
		p.Asset("split", assetSource, "source", split, 1000)
	}()
	removeFailure(p.DB, "fail_split_receipt")
	if assetRead(p.DB, "cargo_trip1") != nil || !equal(assetRead(p.DB, str(d["asset_id"]))["snapshot"], d["snapshot"]) {
		t.Fatal("partial split")
	}
	result := p.Asset("split", assetSource, "source", split, 1000)
	if n(obj(result["other_state"])["revision"]) != 1 || !truth(p.Asset("split", assetSource, "source", split, 1000)["replayed"]) {
		t.Fatal(result)
	}
	merge := M{"asset_id": d["asset_id"], "request_id": "merge", "revision": 2, "writer_epoch": 1, "schema": 1, "snapshot": d["snapshot"], "other_asset_id": "cargo_trip1", "other_revision": 1, "other_writer_epoch": 1}
	injectFailure(p.DB, "fail_merge_receipt", "INSERT", "asset_receipts")
	func() {
		defer func() {
			if recover() == nil {
				t.Error("merge should roll back")
			}
		}()
		p.Asset("merge", assetSource, "source", merge, 1000)
	}()
	removeFailure(p.DB, "fail_merge_receipt")
	if assetRead(p.DB, "cargo_trip1")["status"] != "active" || n(assetRead(p.DB, str(d["asset_id"]))["revision"]) != 2 {
		t.Fatal("partial merge")
	}
	p.Asset("merge", assetSource, "source", merge, 1000)
	if assetRead(p.DB, "cargo_trip1")["status"] != "consumed" {
		t.Fatal("portable unit not revoked")
	}
	if !truth(p.Asset("merge", assetSource, "source", merge, 1000)["replayed"]) {
		t.Fatal("merge retry")
	}
	merge["request_id"] = "duplicate"
	merge["revision"] = 3
	reject(t, "asset_writer_fenced", func() { p.Asset("merge", assetSource, "source", merge, 1000) })
}

func TestAssetIndependentLocks(t *testing.T) {
	p, d := assetFixture(t)
	tx, err := p.DB.Begin()
	must(err)
	defer tx.Rollback()
	exec(databaseTx{tx}, "SELECT pg_advisory_xact_lock(hashtextextended(current_schema() || ':asset:' || ?, 0))", d["asset_id"])
	done := make(chan any, 1)
	go func() {
		defer func() {
			if err := recover(); err != nil {
				done <- err
			}
		}()
		done <- p.Asset("create", assetSource, "source", M{"asset_id": "independent_block", "request_id": "create", "schema": 1, "snapshot": M{}}, 1000)
	}()
	select {
	case result := <-done:
		if _, ok := result.(M); !ok {
			t.Fatal(result)
		}
	case <-time.After(3 * time.Second):
		tx.Rollback()
		<-done
		t.Fatal("unrelated asset blocked")
	}
}
func TestAssetHTTPGateAndCredentials(t *testing.T) {
	a, w, r, _ := admissionFixture(t)
	service := &AdmissionService{Config: a.Config, Single: a}
	server := httptest.NewServer(service)
	defer server.Close()
	d := M{"asset_id": "colony", "request_id": "create", "schema": 1, "snapshot": M{"warehouse": M{}, "backpacks": M{}}, "generation": r["generation"], "world": w}
	url := server.URL + "/v1/internal/assets/create"
	_, status, err := request(server.Client(), "POST", url, "wrong", d)
	if err != nil || status != 403 {
		t.Fatal(status, err)
	}
	result, status, err := request(server.Client(), "POST", url, str(a.Config["server_secret"]), d)
	if err != nil || status != 409 || result["error"] != "asset_protocol_disabled" {
		t.Fatal(result, status, err)
	}
	a.Config["asset_protocol"] = true
	a.Players.initAssets()
	result, status, err = request(server.Client(), "POST", url, str(a.Config["server_secret"]), d)
	if err != nil || status != 200 || obj(result["state"])["owner"] != a.Config["block_id"] {
		t.Fatal(result, status, err)
	}
}

const assetSource = "grid-v1/3014/1212"
const assetTarget = "grid-v1/3015/1212"

func assetFixture(t *testing.T) (*PlayerStore, M) {
	p := newPlayerStore(M{"database": testDatabase(t), "asset_protocol": true})
	t.Cleanup(func() { p.DB.Close() })
	p.deployment(assetSource, "source", 2000)
	p.deployment(assetTarget, "target", 2000)
	d := M{"asset_id": "player_alice", "request_id": "create", "schema": 1, "snapshot": M{"backpack": M{"scrap": 4}, "warehouse": M{"scrap": 8}}}
	p.Asset("create", assetSource, "source", d, 1000)
	return p, M{"asset_id": "player_alice", "request_id": "transfer", "writer_epoch": 1, "revision": 1, "schema": 1, "snapshot": d["snapshot"], "transfer_id": "trip1", "target": assetTarget, "target_generation": "target"}
}
func TestAssetTransferDurableOwnership(t *testing.T) {
	p, d := assetFixture(t)
	prepared := p.Asset("prepare", assetSource, "source", d, 1000)
	if obj(prepared["state"])["status"] != "frozen" {
		t.Fatal(prepared)
	}
	if !truth(p.Asset("prepare", assetSource, "source", d, 1000)["replayed"]) {
		t.Fatal("lost response retry")
	}
	save := obj(clone(d))
	save["request_id"] = "late-save"
	save["revision"] = 2
	reject(t, "asset_frozen", func() { p.Asset("save", assetSource, "source", save, 1000) })
	// New pool simulates recovery without process-local ownership state.
	reopened := &PlayerStore{DB: OpenDB(p.DB.DSN)}
	defer reopened.DB.Close()
	accept := M{"asset_id": d["asset_id"], "request_id": "accept", "transfer_id": "trip1", "revision": 2}
	result := reopened.Asset("accept", assetTarget, "target", accept, 1000)
	state := obj(result["state"])
	if state["owner"] != assetTarget || n(state["writer_epoch"]) != 2 || !equal(state["snapshot"], d["snapshot"]) {
		t.Fatal(result)
	}
	replay := p.Asset("prepare", assetSource, "source", d, 1000)
	if obj(replay["state"])["owner"] != assetTarget {
		t.Fatal("stale receipt reactivated source")
	}
	reject(t, "asset_writer_fenced", func() { p.Asset("save", assetSource, "source", save, 1000) })
	save["transfer_id"] = "trip1"
	reject(t, "asset_writer_fenced", func() { p.Asset("cancel", assetSource, "source", save, 1000) })
	if !truth(reopened.Asset("accept", assetTarget, "target", accept, 1000)["replayed"]) {
		t.Fatal("accept retry")
	}
	changed := obj(clone(d))
	changed["snapshot"] = M{}
	reject(t, "asset_request_conflict", func() { p.Asset("prepare", assetSource, "source", changed, 1000) })
}
func TestAssetCancelAcceptRace(t *testing.T) {
	p, d := assetFixture(t)
	p.Asset("prepare", assetSource, "source", d, 1000)
	other := &PlayerStore{DB: OpenDB(p.DB.DSN)}
	defer other.DB.Close()
	results := make(chan string, 2)
	var wg sync.WaitGroup
	for _, action := range []string{"cancel", "accept"} {
		wg.Add(1)
		go func(action string) {
			defer wg.Done()
			defer func() {
				if err := recover(); err != nil {
					if _, ok := err.(Fault); !ok {
						t.Errorf("unexpected %v", err)
					}
					results <- "rejected"
				}
			}()
			request := M{"asset_id": d["asset_id"], "request_id": action, "transfer_id": "trip1", "revision": 2, "writer_epoch": 1}
			if action == "cancel" {
				p.Asset(action, assetSource, "source", request, 1000)
			} else {
				other.Asset(action, assetTarget, "target", request, 1000)
			}
			results <- action
		}(action)
	}
	wg.Wait()
	close(results)
	success := 0
	for result := range results {
		if result != "rejected" {
			success++
		}
	}
	if success != 1 {
		t.Fatal("both cancellation and acceptance succeeded", success)
	}
	state := assetRead(p.DB, str(d["asset_id"]))
	if state["status"] != "active" || n(state["revision"]) != 3 {
		t.Fatal(state)
	}
}
func TestAssetRestartRemainsFrozenAndRejectsExpiredTarget(t *testing.T) {
	p, d := assetFixture(t)
	p.Asset("prepare", assetSource, "source", d, 1000)
	p.deployment(assetSource, "new-source", 3000)
	state := obj(p.Asset("recover", assetSource, "new-source", M{"asset_id": d["asset_id"], "request_id": "recover", "revision": 2}, 2001)["state"])
	if state["status"] != "frozen" || n(state["writer_epoch"]) != 2 {
		t.Fatal(state)
	}
	accept := M{"asset_id": d["asset_id"], "request_id": "accept", "transfer_id": "trip1", "revision": 3}
	reject(t, "asset_writer_fenced", func() { p.Asset("accept", assetTarget, "target", accept, 2001) })
	p.deployment(assetTarget, "new-target", 3000)
	reject(t, "asset_transfer_conflict", func() { p.Asset("accept", assetTarget, "new-target", accept, 2001) })
	cancel := M{"asset_id": d["asset_id"], "request_id": "cancel", "transfer_id": "trip1", "revision": 3, "writer_epoch": 2}
	p.Asset("cancel", assetSource, "new-source", cancel, 2001)
	d["request_id"] = "again"
	d["revision"] = 4
	d["writer_epoch"] = 2
	d["target_generation"] = "new-target"
	reject(t, "asset_transfer_id_reused", func() { p.Asset("prepare", assetSource, "new-source", d, 2001) })
}
func TestAssetAtomicSnapshotAndReceipt(t *testing.T) {
	p, d := assetFixture(t)
	injectFailure(p.DB, "fail_asset_receipt", "INSERT", "asset_receipts")
	func() {
		defer func() {
			if recover() == nil {
				t.Error("failure injection did not fire")
			}
		}()
		p.Asset("prepare", assetSource, "source", d, 1000)
	}()
	removeFailure(p.DB, "fail_asset_receipt")
	state := assetRead(p.DB, str(d["asset_id"]))
	if n(state["revision"]) != 1 || state["status"] != "active" {
		t.Fatal(state)
	}
	if truth(p.Asset("prepare", assetSource, "source", d, 1000)["replayed"]) {
		t.Fatal("receipt committed without state")
	}
}
func TestAssetConcurrentSameVersion(t *testing.T) {
	p, d := assetFixture(t)
	other := &PlayerStore{DB: OpenDB(p.DB.DSN)}
	defer other.DB.Close()
	var wg sync.WaitGroup
	results := make(chan bool, 2)
	for i, store := range []*PlayerStore{p, other} {
		wg.Add(1)
		go func(i int, store *PlayerStore) {
			defer wg.Done()
			defer func() {
				if v := recover(); v != nil {
					if f, ok := v.(Fault); !ok || f.Code != "asset_revision_conflict" {
						t.Errorf("unexpected %v", v)
					}
					results <- false
				}
			}()
			request := obj(clone(d))
			request["request_id"] = fmt.Sprint("save", i)
			store.Asset("save", assetSource, "source", request, 1000)
			results <- true
		}(i, store)
	}
	wg.Wait()
	close(results)
	success := 0
	for ok := range results {
		if ok {
			success++
		}
	}
	if success != 1 {
		t.Fatal(success)
	}
}
