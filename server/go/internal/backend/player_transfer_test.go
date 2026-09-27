package backend

import (
	"net/http/httptest"
	"os"
	osexec "os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
)

type travelFixture struct {
	a, b                        *Admission
	j                           *Journal
	w, bw, r, br, join, prepare M
	secret                      string
}

func formalTravelFixture(t *testing.T) travelFixture {
	a, w, r, _ := admissionFixture(t)
	b, bw, br := secondBlock(t, a)
	j := NewJournal(testDatabase(t))
	t.Cleanup(j.Close)
	j.Clock = a.Clock
	j.attachPlayerAssets(a.Players)
	j.Gameplay = gameplayWorker(t)
	// These tests exercise storage with oracle inputs. The standalone Godot test
	// executes the actual client/server split and merge reducer separately.
	a.Journal = j
	b.Journal = j
	for _, world := range []M{w, bw} {
		block := str(world["block_id"])
		j.Create(block, M{"scrap": 100})
		j.EnableExpedition(block)
	}
	secret := str(a.Config["server_secret"])
	block := str(w["block_id"])
	j.Command(block, "deploy", M{"type": "deploy_ship", "actor": "alice"}, "alice", nil, nil, false)
	join := a.Redeem(redeemData(issue(a, w, "alice"), r, w, 42), secret)
	// Storage oracle input: the portable entity backpack, not retired menu cargo.
	profile := j.CampaignProfile("alice")
	profile["backpack"] = M{"schema": 1, "items": M{"scrap": 4, "wood": 3}, "slots": []any{"", "", "", "", "", "", "", "", "", ""}, "selected": 0}
	putCampaignProfile(j.DB, "alice", profile)
	prepare := finalRelease(join, motion(12))
	prepare["world"] = w
	inputs := a.PlayerTransfer(prepare, secret, "inputs")
	source := obj(clone(inputs["state"]))
	delete(obj(obj(source["industry"])["players"]), "alice")
	prepare["source_state"], prepare["expected_sequence"], prepare["profile_version"] = source, inputs["sequence"], inputs["profile_version"]
	prepare["portable"] = M{"player_id": "alice", "profile": inputs["profile"], "state": prepare["state"], "world": w}
	prepare["target"], prepare["target_generation"], prepare["command_id"] = bw["block_id"], br["generation"], "travel-one"
	return travelFixture{a, b, j, w, bw, r, br, join, prepare, secret}
}
func mergeRequest(handoff, ticket, r, w M, id string) M {
	state := obj(clone(handoff["state"]))
	profile := obj(clone(obj(obj(handoff["asset"])["snapshot"])["profile"]))
	profile["current_block"] = w["block_id"]
	obj(obj(state["industry"])["players"])["alice"] = profile
	h := obj(handoff["handoff"])
	return M{"generation": r["generation"], "world": w, "ticket": ticket["ticket"], "command_id": id, "asset_id": h["asset_id"], "transfer_id": h["transfer_id"], "asset_revision": obj(handoff["asset"])["revision"], "expected_sequence": handoff["sequence"], "cancel": handoff["cancel"], "target_state": state}
}
func TestFormalPlayerTravelSplitPrepareAcceptMerge(t *testing.T) {
	f := formalTravelFixture(t)
	first := f.a.PlayerTransfer(f.prepare, f.secret, "prepare")
	if !truth(first["released"]) {
		t.Fatal(first)
	}
	if !truth(f.a.PlayerTransfer(f.prepare, f.secret, "prepare")["replayed"]) {
		t.Fatal("prepare retry")
	}
	reject(t, "player_transfer_pending", func() {
		f.j.Command(str(f.w["block_id"]), "late-register", M{"type": "register", "actor": "alice", "resident": "late"}, "alice", nil, nil, false)
	})
	if has(obj(obj(obj(f.j.Read(str(f.w["block_id"]))["state"])["industry"])["players"]), "alice") {
		t.Fatal("source still owns portable")
	}
	if f.a.Players.read(f.a.Players.DB, "alice")["owner_generation"] != "" {
		t.Fatal("source writer not revoked")
	}
	targetTicket := issue(f.b, f.bw, "alice")
	redemption := redeemData(targetTicket, f.br, f.bw, 43)
	response := f.b.Redeem(redemption, f.secret)
	if !has(response, "player_handoff") || has(response, "player_save") {
		t.Fatal(response)
	}
	merge := mergeRequest(obj(response["player_handoff"]), targetTicket, f.br, f.bw, "merge-one")
	f.b.PlayerTransfer(merge, f.secret, "arrive")
	if !truth(f.b.PlayerTransfer(merge, f.secret, "arrive")["replayed"]) {
		t.Fatal("merge retry")
	}
	joined := f.b.Redeem(redemption, f.secret)
	if joined["player_id"] != "alice" || obj(joined["player_save"])["state"] != nil {
		t.Fatal(joined)
	}
	if n(obj(obj(obj(joined["campaign_profile"])["backpack"])["items"])["scrap"]) != 4 {
		t.Fatal("lost cargo")
	}
	unit := assetRead(f.a.Players.DB, str(obj(first["handoff"])["asset_id"]))
	if unit["status"] != "consumed" || unit["snapshot"] != nil {
		t.Fatal("portable still usable")
	}
	f.a.PlayerTransfer(f.prepare, f.secret, "prepare")
	if f.a.Players.read(f.a.Players.DB, "alice")["owner_block"] != f.bw["block_id"] {
		t.Fatal("old retry revoked target")
	}
	// Neither a released target nor an expired deployment permits legacy teleport.
	f.b.Release(finalRelease(joined, motion(20)), f.secret)
	reject(t, "player_transfer_required", func() { f.a.Redeem(redeemData(issue(f.a, f.w, "alice"), f.r, f.w, 44), f.secret) })
	f.j.Replay(str(f.w["block_id"]), false)
	f.j.Replay(str(f.bw["block_id"]), false)
}
func TestFormalTravelAtomicRollbackAndSourceRecovery(t *testing.T) {
	f := formalTravelFixture(t)
	before := f.j.Read(str(f.w["block_id"]))
	injectFailure(f.j.DB, "travel_fail", "UPDATE", "colonies")
	func() {
		defer func() {
			if recover() == nil {
				t.Error("expected failure")
			}
		}()
		f.a.PlayerTransfer(f.prepare, f.secret, "prepare")
	}()
	removeFailure(f.j.DB, "travel_fail")
	if !equal(f.j.Read(str(f.w["block_id"])), before) || f.a.Players.read(f.a.Players.DB, "alice")["owner_generation"] != f.r["generation"] || handoffRead(f.j.DB, "alice") != nil {
		t.Fatal("partial split/release")
	}
	f.a.PlayerTransfer(f.prepare, f.secret, "prepare")
	// Simulate target generation replacement: old prepared assets remain frozen.
	newTarget := f.b.Register(M{"world": f.bw, "ready": true}, f.secret)
	reject(t, "asset_target_generation_changed", func() { f.b.Redeem(redeemData(issue(f.b, f.bw, "alice"), newTarget, f.bw, 43), f.secret) })
	sourceRoute := f.a.Register(M{"world": f.w, "ready": true}, f.secret)
	sourceTicket := issue(f.a, f.w, "alice")
	response := f.a.Redeem(redeemData(sourceTicket, sourceRoute, f.w, 44), f.secret)
	h := obj(response["player_handoff"])
	if !truth(h["cancel"]) {
		t.Fatal("source recovery not cancellation")
	}
	merge := mergeRequest(h, sourceTicket, sourceRoute, f.w, "cancel-merge")
	f.a.PlayerTransfer(merge, f.secret, "arrive")
	join := f.a.Redeem(redeemData(sourceTicket, sourceRoute, f.w, 44), f.secret)
	if !equal(obj(join["player_save"])["state"], motion(12)) || n(obj(obj(obj(join["campaign_profile"])["backpack"])["items"])["scrap"]) != 4 {
		t.Fatal(join)
	}
}
func TestFormalTravelScopeAndTargetMergeRollback(t *testing.T) {
	f := formalTravelFixture(t)
	forged := obj(clone(f.prepare))
	obj(obj(forged["source_state"])["resources"])["scrap"] = 999
	reject(t, "snapshot_scope_conflict", func() { f.a.PlayerTransfer(forged, f.secret, "prepare") })
	f.a.PlayerTransfer(f.prepare, f.secret, "prepare")
	ticket := issue(f.b, f.bw, "alice")
	redemption := redeemData(ticket, f.br, f.bw, 43)
	h := obj(f.b.Redeem(redemption, f.secret)["player_handoff"])
	merge := mergeRequest(h, ticket, f.br, f.bw, "merge-rollback")
	forged = obj(clone(merge))
	obj(obj(obj(obj(forged["target_state"])["industry"])["players"])["alice"])["health"] = 500
	reject(t, "player_transfer_snapshot_conflict", func() { f.b.PlayerTransfer(forged, f.secret, "arrive") })
	injectFailure(f.j.DB, "merge_fail", "UPDATE", "colonies")
	func() {
		defer func() {
			if recover() == nil {
				t.Error("expected failure")
			}
		}()
		f.b.PlayerTransfer(merge, f.secret, "arrive")
	}()
	removeFailure(f.j.DB, "merge_fail")
	if !handoffPending(f.j.DB, "alice") || assetRead(f.a.Players.DB, str(merge["asset_id"]))["status"] != "frozen" {
		t.Fatal("partial merge")
	}
	f.b.PlayerTransfer(merge, f.secret, "arrive")
	f.b.Redeem(redemption, f.secret)
}

func TestFormalTravelAcceptCancelRace(t *testing.T) {
	f := formalTravelFixture(t)
	f.a.PlayerTransfer(f.prepare, f.secret, "prepare")
	at, bt := issue(f.a, f.w, "alice"), issue(f.b, f.bw, "alice")
	ah := obj(f.a.Redeem(redeemData(at, f.r, f.w, 44), f.secret)["player_handoff"])
	bh := obj(f.b.Redeem(redeemData(bt, f.br, f.bw, 43), f.secret)["player_handoff"])
	am := mergeRequest(ah, at, f.r, f.w, "source-cancel-race")
	bm := mergeRequest(bh, bt, f.br, f.bw, "target-accept-race")
	var wins atomic.Int32
	var wg sync.WaitGroup
	for _, action := range []func(){func() { f.a.PlayerTransfer(am, f.secret, "arrive") }, func() { f.b.PlayerTransfer(bm, f.secret, "arrive") }} {
		wg.Add(1)
		go func(action func()) {
			defer wg.Done()
			defer func() {
				if p := recover(); p != nil {
					fault, ok := p.(Fault)
					if !ok || fault.Code != "asset_transfer_conflict" {
						t.Errorf("unexpected rejection: %v", p)
					}
				}
			}()
			action()
			wins.Add(1)
		}(action)
	}
	wg.Wait()
	if wins.Load() != 1 {
		t.Fatal("accept/cancel must have exactly one winner")
	}
	unit := assetRead(f.a.Players.DB, str(am["asset_id"]))
	if unit["status"] != "consumed" || unit["snapshot"] != nil {
		t.Fatal("portable was not consumed")
	}
	if n(obj(obj(f.j.CampaignProfile("alice")["backpack"])["items"])["scrap"]) != 4 {
		t.Fatal("race changed cargo")
	}
}

func TestFormalTravelGodotHTTP(t *testing.T) {
	f := formalTravelFixture(t)
	source := httptest.NewServer(&AdmissionService{Config: f.a.Config, Single: f.a, Journal: f.j})
	defer source.Close()
	target := httptest.NewServer(&AdmissionService{Config: f.b.Config, Single: f.b, Journal: f.j})
	defer target.Close()
	ticket := issue(f.b, f.bw, "alice")
	release := finalRelease(f.join, motion(12))
	release["world"] = f.w
	config := M{"source": source.URL, "target": target.URL, "secret": f.secret, "release": release, "target_world": f.bw, "target_generation": f.br["generation"], "ticket": ticket["ticket"]}
	path := filepath.Join(t.TempDir(), "transfer.private.json")
	must(os.WriteFile(path, []byte(canonical(config)), 0600))
	_, file, _, _ := runtime.Caller(0)
	root := filepath.Clean(filepath.Join(filepath.Dir(file), "../../../.."))
	project := filepath.Join(t.TempDir(), "godot-http")
	must(os.MkdirAll(project, 0700))
	must(os.WriteFile(filepath.Join(project, "project.godot"), []byte("config_version=5\n"), 0600))
	for _, relative := range []string{"scripts/network/block_http.gd", "scripts/network/player_transfer.gd", "tests/godot/test_player_transfer_http.gd"} {
		destination := filepath.Join(project, relative)
		must(os.MkdirAll(filepath.Dir(destination), 0700))
		content, err := os.ReadFile(filepath.Join(root, relative))
		must(err)
		must(os.WriteFile(destination, content, 0600))
	}
	cmd := osexec.Command(os.Getenv("BSC_GAMEPLAY_GODOT"), "--headless", "--path", project, "--script", "tests/godot/test_player_transfer_http.gd", "--", path)
	output, err := cmd.CombinedOutput()
	if err != nil || !strings.Contains(string(output), "PLAYER_TRANSFER_HTTP failures=0") || strings.Contains(string(output), "SCRIPT ERROR") {
		t.Fatalf("Godot HTTP: %v\n%s", err, output)
	}
	f.j.Replay(str(f.w["block_id"]), false)
	f.j.Replay(str(f.bw["block_id"]), false)
	if f.a.Players.read(f.a.Players.DB, "alice")["owner_block"] != f.bw["block_id"] {
		t.Fatal("target ownership")
	}
}
