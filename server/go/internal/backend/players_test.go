package backend

import (
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
)

func motion(x int) M {
	return M{"position": []any{x, 2, 3}, "velocity": []any{0, 0, 0}, "jump_held": false}
}
func playerWrite(join M, state M) M {
	p := obj(join["player_save"])
	return M{"revision": p["revision"], "writer_epoch": p["writer_epoch"], "state": state}
}
func finalRelease(join M, state M) M {
	d := M{"generation": join["generation"], "player_id": join["player_id"], "peer": join["peer"], "epoch": join["epoch"]}
	for k, v := range playerWrite(join, state) {
		d[k] = v
	}
	return d
}
func secondBlock(t *testing.T, a *Admission) (*Admission, M, M) {
	t.Helper()
	c := obj(clone(a.Config))
	c["database"] = filepath.Join(filepath.Dir(str(c["database"])), "second.sqlite3")
	c["block_id"] = "grid-v1/6030/2424"
	b := newAdmission(c, a.Players)
	b.Clock = a.Clock
	b.Identity = a.Identity
	t.Cleanup(b.Close)
	w := obj(clone(worldFixture()))
	w["block_id"] = c["block_id"]
	return b, w, b.Register(M{"world": w, "ready": true}, str(c["server_secret"]))
}
func TestGlobalPlayerCrossBlockAndStaleWrites(t *testing.T) {
	a, w, route, _ := admissionFixture(t)
	b, bw, br := secondBlock(t, a)
	secret := str(a.Config["server_secret"])
	first := a.Redeem(redeemData(issue(a, w, "alice"), route, w, 42), secret)
	reject(t, "player_already_active", func() { b.Redeem(redeemData(issue(b, bw, "alice"), br, bw, 42), secret) })
	// Future persistent character fields are independent of block-local movement.
	a.Players.Mu.Lock()
	record := a.Players.read(a.Players.DB, "alice")
	record["character"] = M{"inventory": []any{"ore"}, "health": 73}
	a.Players.put(a.Players.DB, "alice", record)
	a.Players.Mu.Unlock()
	release := finalRelease(first, motion(12))
	a.Release(release, secret)
	second := b.Redeem(redeemData(issue(b, bw, "alice"), br, bw, 42), secret)
	save := obj(second["player_save"])
	if save["state"] != nil || save["current_block_id"] != bw["block_id"] || n(save["writer_epoch"]) <= n(obj(first["player_save"])["writer_epoch"]) || n(obj(save["character"])["health"]) != 73 {
		t.Fatal(save)
	}
	// Lost release response retried AFTER arrival cannot revoke the new owner.
	a.Release(release, secret)
	old := M{"generation": route["generation"], "world": w, "request_id": "late", "players": M{"alice": playerWrite(first, motion(99))}}
	reject(t, "stale_player_writer", func() { a.SavePlayers(old, secret) })
	b.Release(finalRelease(second, motion(27)), secret)
	third := a.Redeem(redeemData(issue(a, w, "alice"), route, w, 43), secret)
	if obj(third["player_save"])["state"] != nil {
		t.Fatal("returned to historical A snapshot")
	}
	a.Release(finalRelease(third, motion(31)), secret)
	fourth := a.Redeem(redeemData(issue(a, w, "alice"), route, w, 44), secret)
	if !equal(obj(fourth["player_save"])["state"], motion(31)) {
		t.Fatal("same-block reconnect lost state")
	}
	if len(obj(a.Checkpoint(M{"generation": route["generation"], "world": w}, secret, false, false)["players"])) != 0 {
		t.Fatal("block still loads players")
	}
	reject(t, "player_checkpoint_removed", func() {
		a.Checkpoint(M{"generation": route["generation"], "world": w, "players": M{"alice": motion(0)}, "revision": 0}, secret, true, false)
	})
}
func TestGlobalPlayerConcurrentAcquisition(t *testing.T) {
	a, w, r, _ := admissionFixture(t)
	b, bw, br := secondBlock(t, a)
	secret := str(a.Config["server_secret"])
	at, bt := issue(a, w, "alice"), issue(b, bw, "alice")
	var wins atomic.Int32
	var wg sync.WaitGroup
	for _, f := range []func(){func() { a.Redeem(redeemData(at, r, w, 42), secret) }, func() { b.Redeem(redeemData(bt, br, bw, 42), secret) }} {
		wg.Add(1)
		go func(f func()) {
			defer wg.Done()
			defer func() {
				if p := recover(); p != nil {
					if e, ok := p.(Fault); !ok || e.Code != "player_already_active" {
						t.Errorf("%v", p)
					}
				}
			}()
			f()
			wins.Add(1)
		}(f)
	}
	wg.Wait()
	if wins.Load() != 1 {
		t.Fatal(wins.Load())
	}
}
func TestPlayerSaveBatchAtomicityAndRetry(t *testing.T) {
	a, w, r, _ := admissionFixture(t)
	secret := str(a.Config["server_secret"])
	alice := a.Redeem(redeemData(issue(a, w, "alice"), r, w, 42), secret)
	bob := a.Redeem(redeemData(issue(a, w, "bob"), r, w, 43), secret)
	d := M{"generation": r["generation"], "world": w, "request_id": "batch", "players": M{"alice": playerWrite(alice, motion(10)), "bob": playerWrite(bob, motion(20))}}
	obj(obj(d["players"])["bob"])["revision"] = 999
	reject(t, "player_revision_conflict", func() { a.SavePlayers(d, secret) })
	if a.Players.read(a.Players.DB, "alice")["state"] != nil {
		t.Fatal("partial batch")
	}
	obj(obj(d["players"])["bob"])["revision"] = obj(bob["player_save"])["revision"]
	saved := a.SavePlayers(d, secret)
	if !equal(saved, a.SavePlayers(d, secret)) {
		t.Fatal("retry changed revision")
	}
	changed := obj(clone(d))
	obj(obj(changed["players"])["alice"])["state"] = motion(11)
	reject(t, "player_request_conflict", func() { a.SavePlayers(changed, secret) })
	changed["request_id"] = "different"
	reject(t, "player_revision_conflict", func() { a.SavePlayers(changed, secret) })
	// Unknown player / unowned ID cannot be injected by a block.
	changed["players"] = M{"eve": playerWrite(alice, motion(99))}
	reject(t, "stale_player_writer", func() { a.SavePlayers(changed, secret) })
}
func TestPlayerLeaseRecoveryAndRestart(t *testing.T) {
	a, w, r, clock := admissionFixture(t)
	b, bw, br := secondBlock(t, a)
	secret := str(a.Config["server_secret"])
	first := a.Redeem(redeemData(issue(a, w, "alice"), r, w, 42), secret)
	d := M{"generation": r["generation"], "world": w, "request_id": "save", "players": M{"alice": playerWrite(first, motion(17))}}
	a.SavePlayers(d, secret)
	*clock += 19
	b.Heartbeat(M{"generation": br["generation"], "ready": true}, secret)
	*clock += 2
	second := b.Redeem(redeemData(issue(b, bw, "alice"), br, bw, 42), secret)
	reject(t, "lease_expired", func() { a.SavePlayers(d, secret) })
	b.Release(finalRelease(second, motion(25)), secret)
	// Reopening the global database does not restore block-local historical copies.
	reopened := newPlayerStore(a.Config)
	defer reopened.DB.Close()
	record := reopened.read(reopened.DB, "alice")
	if record["current_block_id"] != bw["block_id"] || !equal(record["state"], motion(25)) || str(record["owner_generation"]) != "" {
		t.Fatal(record)
	}
}
func TestPlayerReleaseCrashRecovery(t *testing.T) {
	a, w, r, _ := admissionFixture(t)
	b, bw, br := secondBlock(t, a)
	secret := str(a.Config["server_secret"])
	first := a.Redeem(redeemData(issue(a, w, "alice"), r, w, 42), secret)
	d := finalRelease(first, motion(10))
	exec(a.DB, `CREATE TRIGGER fail_release BEFORE UPDATE ON admitted BEGIN SELECT RAISE(ABORT,'injected'); END`)
	func() {
		defer func() {
			if recover() == nil {
				t.Error("expected SQL failure")
			}
		}()
		a.Release(d, secret)
	}()
	// Final state and ownership release survived; local projection failure cannot
	// prevent safe target acquisition or cause old release retries to overwrite it.
	second := b.Redeem(redeemData(issue(b, bw, "alice"), br, bw, 42), secret)
	exec(a.DB, "DROP TRIGGER fail_release")
	a.Release(d, secret)
	if a.Players.read(a.Players.DB, "alice")["owner_generation"] != second["generation"] {
		t.Fatal("late release revoked B")
	}
}
func TestPlayerAcquireCrashRecovery(t *testing.T) {
	a, w, r, _ := admissionFixture(t)
	secret := str(a.Config["server_secret"])
	ticket := issue(a, w, "alice")
	d := redeemData(ticket, r, w, 42)
	exec(a.DB, `CREATE TRIGGER fail_ticket BEFORE UPDATE ON tickets BEGIN SELECT RAISE(ABORT,'injected'); END`)
	func() {
		defer func() {
			if recover() == nil {
				t.Error("expected SQL failure")
			}
		}()
		a.Redeem(d, secret)
	}()
	before := a.Players.read(a.Players.DB, "alice")
	exec(a.DB, "DROP TRIGGER fail_ticket")
	joined := a.Redeem(d, secret)
	if n(obj(joined["player_save"])["writer_epoch"]) != n(before["writer_epoch"]) {
		t.Fatal("reservation was not recovered")
	}
}
func TestMultiblockServiceSharesPlayerAuthority(t *testing.T) {
	c := M{"database": filepath.Join(t.TempDir(), "root.sqlite3"), "multi_block": true, "server_secret": strings.Repeat("secret", 8), "game_host": "127.0.0.1", "game_port": 17937, "capacity": 2}
	s := NewAdmissionService(c)
	defer s.Close()
	a := s.service("grid-v1/6029/2424")
	b := s.service("grid-v1/6030/2424")
	if a.Players != b.Players || a.Players != s.Single.Players {
		t.Fatal("per-block player stores")
	}
	for _, v := range []*Admission{a, b} {
		v.Identity = func(token string) string { return "alice" }
		s.Journal.Create(str(v.Config["block_id"]), M{})
	}
	w := worldFixture()
	bw := obj(clone(w))
	bw["block_id"] = b.Config["block_id"]
	ar := a.Register(M{"world": w, "ready": true}, str(a.Config["server_secret"]))
	br := b.Register(M{"world": bw, "ready": true}, str(b.Config["server_secret"]))
	server := httptest.NewServer(s)
	defer server.Close()
	post := func(block, path, token string, d M, status int) M {
		t.Helper()
		result, code, e := request(server.Client(), "POST", server.URL+"/b/"+block+path, token, d)
		if e != nil || code != status {
			t.Fatalf("%s: %d %v %v", path, code, result, e)
		}
		return result
	}
	first := post(str(w["block_id"]), "/v1/internal/redeem", str(a.Config["server_secret"]), redeemData(issue(a, w, "alice"), ar, w, 42), 200)
	targetTicket := issue(b, bw, "alice")
	post(str(bw["block_id"]), "/v1/internal/redeem", str(b.Config["server_secret"]), redeemData(targetTicket, br, bw, 42), 409)
	post(str(w["block_id"]), "/v1/internal/release", str(a.Config["server_secret"]), finalRelease(first, motion(15)), 200)
	second := post(str(bw["block_id"]), "/v1/internal/redeem", str(b.Config["server_secret"]), redeemData(targetTicket, br, bw, 42), 200)
	if second["player_id"] != first["player_id"] || obj(second["player_save"])["previous_block_id"] != w["block_id"] {
		t.Fatal(second)
	}
}

func TestPlayerTerrainChangeKeepsCharacter(t *testing.T) {
	a, w, r, _ := admissionFixture(t)
	secret := str(a.Config["server_secret"])
	first := a.Redeem(redeemData(issue(a, w, "alice"), r, w, 42), secret)
	a.Release(finalRelease(first, motion(9)), secret)
	a.Checkpoint(M{"generation": r["generation"], "world": w, "players": M{}, "revision": 0}, secret, true, false)
	changed := obj(clone(w))
	changed["heightfield"] = strings.Repeat("e", 64)
	next := a.Register(M{"world": changed, "ready": true}, secret)
	loaded := a.Checkpoint(M{"generation": next["generation"], "world": changed}, secret, false, false)
	if n(loaded["revision"]) != 1 {
		t.Fatal(loaded)
	}
	joined := a.Redeem(redeemData(issue(a, changed, "alice"), next, changed, 43), secret)
	if obj(joined["player_save"])["state"] != nil {
		t.Fatal("stale terrain position restored")
	}
}

func TestGlobalPlayerHTTPContract(t *testing.T) {
	a, w, r, _ := admissionFixture(t)
	secret := str(a.Config["server_secret"])
	server := httptest.NewServer(&AdmissionService{Config: a.Config, Single: a})
	defer server.Close()
	post := func(path, token string, d M, status int) M {
		t.Helper()
		result, code, e := request(server.Client(), "POST", server.URL+path, token, d)
		if e != nil || code != status {
			t.Fatalf("%s: %d %v %v", path, code, result, e)
		}
		return result
	}
	ticket := post("/v1/admissions", "alice", M{"block_id": w["block_id"], "world": w}, 200)
	joined := post("/v1/internal/redeem", secret, redeemData(ticket, r, w, 42), 200)
	d := M{"generation": r["generation"], "world": w, "request_id": "http-save", "players": M{"alice": playerWrite(joined, motion(7))}}
	post("/v1/internal/players/save", "alice", d, 403)
	saved := post("/v1/internal/players/save", secret, d, 200)
	if !equal(saved, post("/v1/internal/players/save", secret, d, 200)) {
		t.Fatal("HTTP retry changed result")
	}
	obj(joined["player_save"])["revision"] = obj(saved["revisions"])["alice"]
	released := finalRelease(joined, motion(8))
	post("/v1/internal/release", secret, released, 200)
	post("/v1/internal/release", secret, released, 200)
	post("/v1/internal/redeem", secret, redeemData(ticket, r, w, 42), 409)
	if !equal(a.Players.read(a.Players.DB, "alice")["state"], motion(8)) {
		t.Fatal("final state missing")
	}
}

func TestSleepRejectsOrphanedGlobalWriter(t *testing.T) {
	a, w, r, _ := admissionFixture(t)
	secret := str(a.Config["server_secret"])
	first := a.Redeem(redeemData(issue(a, w, "alice"), r, w, 42), secret)
	exec(a.DB, "UPDATE admitted SET active=0") // Simulate an incomplete local projection.
	a.Config["scheduler"] = M{"token": "token"}
	d := M{"generation": r["generation"], "world": w, "revision": 0, "players": M{}}
	reject(t, "sleep_blocked", func() { a.Checkpoint(d, secret, true, true) })
	a.Release(finalRelease(first, motion(5)), secret)
	result := a.Checkpoint(d, secret, true, true)
	if !truth(result["sleeping"]) || !equal(result, a.Checkpoint(d, secret, true, true)) {
		t.Fatal(result)
	}
}

func TestLegacySleepIntentPlayerMigration(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "admission.sqlite3")
	db := OpenDB(path)
	exec(db, `CREATE TABLE checkpoints(block TEXT PRIMARY KEY,revision INTEGER,world TEXT,payload TEXT,digest TEXT,saved_at REAL);
 CREATE TABLE deployment(singleton INTEGER PRIMARY KEY,payload TEXT);`)
	w := worldFixture()
	payload := canonical(M{"alice": motion(1)})
	exec(db, "INSERT INTO checkpoints VALUES(?,?,?,?,?,?)", w["block_id"], 1, canonical(w), payload, hash(payload), 1000)
	saveRoute(db, M{"world": w, "field_sleep_intent": M{"players": M{"alice": motion(2)}}})
	db.Close()
	p := newPlayerStore(M{"database": path})
	defer p.DB.Close()
	if !equal(p.read(p.DB, "alice")["state"], motion(2)) {
		t.Fatal("final legacy intent lost")
	}
}

func TestPlayerMigrationConflictAndArchive(t *testing.T) {
	dir := t.TempDir()
	root := filepath.Join(dir, "admission.sqlite3")
	db := OpenDB(root)
	db.Close()
	blocks := []string{"grid-v1/6029/2424", "grid-v1/6030/2424"}
	for i, block := range blocks {
		path := filepath.Join(dir, "blocks", BlockKey(block)+".sqlite3")
		db := OpenDB(path)
		exec(db, `CREATE TABLE checkpoints(block TEXT PRIMARY KEY,revision INTEGER,world TEXT,payload TEXT,digest TEXT,saved_at REAL)`)
		w := worldFixture()
		w["block_id"] = block
		payload := canonical(M{"alice": motion(i + 1)})
		exec(db, "INSERT INTO checkpoints VALUES(?,?,?,?,?,?)", block, 1, canonical(w), payload, hash(payload), 1000+i)
		db.Close()
	}
	c := M{"database": root, "multi_block": true}
	func() {
		defer func() {
			if p := recover(); p == nil || !strings.Contains(p.(error).Error(), "legacy_player_location_conflict") {
				t.Errorf("%v", p)
			}
		}()
		newPlayerStore(c)
	}()
	c["legacy_player_locations"] = M{"alice": blocks[1]}
	p := newPlayerStore(c)
	defer p.DB.Close()
	if !equal(p.read(p.DB, "alice")["state"], motion(2)) {
		t.Fatal("wrong migration choice")
	}
	var count int
	must(p.DB.QueryRow("SELECT COUNT(*) FROM legacy_player_archive").Scan(&count))
	if count != 2 {
		t.Fatal(count)
	}
	record := p.read(p.DB, "alice")
	record["state"] = motion(99)
	p.put(p.DB, "alice", record)
	p.migrate(c)
	if !equal(p.read(p.DB, "alice")["state"], motion(99)) {
		t.Fatal("legacy data resurrected")
	}
}
