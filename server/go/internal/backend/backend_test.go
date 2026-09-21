package backend

import (
	"database/sql"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
)

func reject(t *testing.T, code string, fn func()) {
	t.Helper()
	defer func() {
		p := recover()
		if p == nil {
			t.Errorf("expected %s", code)
			return
		}
		f, ok := p.(Fault)
		if !ok || f.Code != code {
			t.Errorf("expected %s got %v", code, p)
		}
	}()
	fn()
}
func worldFixture() M {
	return M{"protocol": "block-net-v1", "block_id": "grid-v1/6029/2424", "engine": "test-engine", "snapshot": strings.Repeat("a", 64), "water": strings.Repeat("b", 64), "heightfield": strings.Repeat("c", 64), "collision": strings.Repeat("d", 64)}
}
func admissionFixture(t *testing.T) (*Admission, M, M, *float64) {
	t.Helper()
	clock := 1000.0
	c := M{"database": filepath.Join(t.TempDir(), "admission.sqlite"), "server_secret": strings.Repeat("secret", 8), "block_id": "grid-v1/6029/2424", "game_host": "127.0.0.1", "game_port": 17937, "capacity": 2, "ticket_ttl": 45}
	a := NewAdmission(c)
	a.Clock = func() float64 { return clock }
	a.Identity = func(token string) string {
		if token != "alice" && token != "bob" && token != "eve" {
			fail(401, "identity_rejected")
		}
		return token
	}
	w := worldFixture()
	r := a.Register(M{"world": w, "ready": true}, str(c["server_secret"]))
	t.Cleanup(a.Close)
	return a, w, r, &clock
}
func issue(a *Admission, w M, player string) M {
	return a.Issue(M{"block_id": w["block_id"], "world": w}, player)
}
func redeemData(ticket, r, w M, peer any) M {
	return M{"ticket": ticket["ticket"], "generation": r["generation"], "world": w, "ready": true, "peer": peer}
}
func TestAdmissionConcurrentRedemption(t *testing.T) {
	a, w, r, _ := admissionFixture(t)
	ticket := issue(a, w, "alice")
	var successes, replays atomic.Int32
	var wg sync.WaitGroup
	for i := 0; i < 12; i++ {
		wg.Add(1)
		go func(peer int) {
			defer wg.Done()
			defer func() {
				if p := recover(); p != nil {
					if f, ok := p.(Fault); ok && f.Code == "ticket_replayed" {
						replays.Add(1)
					} else {
						t.Errorf("unexpected %v", p)
					}
				}
			}()
			a.Redeem(redeemData(ticket, r, w, peer), str(a.Config["server_secret"]))
			successes.Add(1)
		}(42 + i)
	}
	wg.Wait()
	if successes.Load() != 1 || replays.Load() != 11 {
		t.Fatal(successes.Load(), replays.Load())
	}
}
func TestAdmissionSessionsCapacityAndFencing(t *testing.T) {
	a, w, r, clock := admissionFixture(t)
	secret := str(a.Config["server_secret"])
	old := issue(a, w, "alice")
	first := a.Redeem(redeemData(issue(a, w, "alice"), r, w, 42), secret)
	reject(t, "identity_or_peer_already_admitted", func() { a.Redeem(redeemData(issue(a, w, "alice"), r, w, 43), secret) })
	a.Redeem(redeemData(issue(a, w, "bob"), r, w, 43), secret)
	reject(t, "block_full", func() { a.Redeem(redeemData(issue(a, w, "eve"), r, w, 44), secret) })
	a.Release(first, secret)
	a.Release(first, secret)
	reject(t, "ticket_session_stale", func() { a.Redeem(redeemData(old, r, w, 44), secret) })
	second := a.Redeem(redeemData(issue(a, w, "alice"), r, w, 44), secret)
	if n(second["epoch"]) != 2 {
		t.Fatal(second)
	}
	reject(t, "stale_session", func() { a.Release(first, secret) })
	*clock += 21
	reject(t, "lease_expired", func() { a.Heartbeat(M{"generation": r["generation"]}, secret) })
	a.Register(M{"world": w, "ready": true}, secret)
	reject(t, "generation_mismatch", func() { a.Release(second, secret) })
}
func TestAdmissionValidationAndRestart(t *testing.T) {
	a, w, r, clock := admissionFixture(t)
	secret := str(a.Config["server_secret"])
	reject(t, "identity_rejected", func() { issue(a, w, "invalid") })
	reject(t, "server_credentials_required", func() { a.Register(M{"world": w}, "bad") })
	ticket := issue(a, w, "alice")
	for _, p := range []any{1, -1, true, "42", 1.0} {
		reject(t, "invalid_redemption", func() { a.Redeem(redeemData(ticket, r, w, p), secret) })
	}
	bad := redeemData(ticket, r, w, 42)
	bad["ready"] = false
	reject(t, "collision_not_ready", func() { a.Redeem(bad, secret) })
	bad = redeemData(ticket, r, M{}, 42)
	reject(t, "world_mismatch", func() { a.Redeem(bad, secret) })
	a.Close()
	restarted := NewAdmission(a.Config)
	defer restarted.Close()
	restarted.Clock = a.Clock
	restarted.Identity = a.Identity
	if num(restarted.route()["lease_until"]) != 1020 {
		t.Fatal("restart extended lease")
	}
	joined := restarted.Redeem(redeemData(ticket, r, w, 42), secret)
	if !equal(joined, restarted.Redeem(redeemData(ticket, r, w, 42), secret)) {
		t.Fatal("same-peer redemption retry changed result")
	}
	reject(t, "ticket_replayed", func() { restarted.Redeem(redeemData(ticket, r, w, 43), secret) })
	*clock = 1021
	reject(t, "world_not_ready", func() { issue(restarted, w, "alice") })
}
func TestScheduledRegistration(t *testing.T) {
	a, w, _, clock := admissionFixture(t)
	a.Config["scheduler"] = M{"token": "token"}
	a.Scheduler = func(bool) M { return M{"state": "starting", "allocation": "allocation", "container_id": "container"} }
	*clock += 21
	secret := str(a.Config["server_secret"])
	d := M{"world": w, "ready": true, "allocation": "allocation", "boot_id": strings.Repeat("a", 32)}
	r := a.Register(d, secret)
	if a.Register(d, secret)["generation"] != r["generation"] {
		t.Fatal("not idempotent")
	}
	d["boot_id"] = strings.Repeat("b", 32)
	reject(t, "world_not_ready", func() { a.Register(d, secret) })
	*clock += 21
	if a.Register(d, secret)["generation"] == r["generation"] {
		t.Fatal("not fenced")
	}
}
func TestCheckpointTransactionsAndSleep(t *testing.T) {
	a, w, r, _ := admissionFixture(t)
	secret := str(a.Config["server_secret"])
	d := M{"generation": r["generation"], "world": w, "players": M{}, "revision": 0}
	a.Checkpoint(d, secret, true, false)
	if n(a.Checkpoint(d, secret, true, false)["revision"]) != 1 {
		t.Fatal("retry")
	}
	bad := obj(clone(d))
	bad["revision"] = 2
	reject(t, "checkpoint_revision_conflict", func() { a.Checkpoint(bad, secret, true, false) })
	a.Config["scheduler"] = M{"token": "token"}
	exec(a.DB, `CREATE TRIGGER fail_checkpoint BEFORE INSERT ON checkpoints BEGIN SELECT RAISE(ABORT,'injected'); END`)
	d["revision"] = 1
	func() {
		defer func() {
			if recover() == nil {
				t.Error("expected SQL fault")
			}
		}()
		a.Checkpoint(d, secret, true, true)
	}()
	if !truth(a.route()["ready"]) || n(a.Checkpoint(d, secret, false, false)["revision"]) != 1 {
		t.Fatal("partial commit")
	}
	exec(a.DB, "DROP TRIGGER fail_checkpoint")
	result := a.Checkpoint(d, secret, true, true)
	if !truth(result["sleeping"]) || truth(a.route()["ready"]) {
		t.Fatal(result)
	}
	reject(t, "lease_expired", func() { a.Heartbeat(M{"generation": r["generation"]}, secret) })
}
func TestCheckpointSleepRace(t *testing.T) {
	a, w, r, _ := admissionFixture(t)
	a.Config["scheduler"] = M{"token": "token"}
	a.Scheduler = func(bool) M { return M{"state": "ready", "allocation": nil} }
	secret := str(a.Config["server_secret"])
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
						t.Errorf("%v", p)
					}
				}
			}()
			if i == 0 {
				issue(a, w, "alice")
			} else {
				a.Checkpoint(M{"generation": r["generation"], "world": w, "revision": 0, "players": M{}}, secret, true, true)
			}
			successes.Add(1)
		}(i)
	}
	wg.Wait()
	if successes.Load() != 1 {
		t.Fatal("both issue and sleep succeeded")
	}
}
func TestLegacyPythonCompatibility(t *testing.T) {
	dir := t.TempDir()
	source := filepath.Join("testdata", "legacy-python")
	manifestRaw, err := os.ReadFile(filepath.Join(source, "manifest.json"))
	must(err)
	manifest := obj(decode(manifestRaw))
	for name, expected := range obj(manifest["files"]) {
		data, err := os.ReadFile(filepath.Join(source, name))
		must(err)
		if hash(string(data)) != expected {
			t.Fatalf("legacy fixture changed: %s", name)
		}
	}
	for _, name := range []string{"admission", "domain", "scheduler"} {
		extension := ".sqlite3"
		if name == "scheduler" {
			extension = ".sqlite"
		}
		dump, err := os.ReadFile(filepath.Join(source, name+".sql"))
		must(err)
		db := OpenDB(filepath.Join(dir, name+extension))
		exec(db, string(dump))
		must(db.Close())
	}
	raw, e := os.ReadFile(filepath.Join(source, "fixtures.json"))
	must(e)
	fixtures := obj(decode(raw))
	if fixtures["rules_digest"] != RulesDigest {
		t.Fatal("rules digest changed")
	}
	for _, v := range arr(fixtures["canonical"]) {
		m := obj(v)
		if canonical(m["value"]) != m["text"] {
			t.Fatalf("canonical mismatch %s != %s", canonical(m["value"]), m["text"])
		}
	}
	for i, v := range arr(fixtures["vectors"]) {
		m := obj(v)
		t.Run(fmt.Sprintf("vector-%03d", i), func(t *testing.T) {
			fn := func() {
				got := Apply(obj(m["state"]), obj(m["command"]))
				if canonical(got) != m["canonical"] {
					t.Fatalf("rule output mismatch\n%s\n%s", canonical(got), m["canonical"])
				}
			}
			if has(m, "error") {
				reject(t, str(m["error"]), fn)
			} else {
				fn()
			}
		})
	}
	config := obj(fixtures["config"])
	config["database"] = filepath.Join(dir, "admission.sqlite3")
	a := NewAdmission(config)
	a.Clock = func() float64 { return 1000 }
	defer a.Close()
	r, w := obj(fixtures["route"]), obj(fixtures["world"])
	secret := str(a.Config["server_secret"])
	joined := a.Redeem(redeemData(obj(fixtures["ticket"]), r, w, 42), secret)
	if !equal(obj(joined["player_save"])["state"], obj(fixtures["players"])["alice"]) {
		t.Fatal("legacy player migration mismatch")
	}
	loaded := a.Checkpoint(M{"generation": r["generation"], "world": w}, secret, false, false)
	if len(obj(loaded["players"])) != 0 {
		t.Fatal("block checkpoint still contains player authority")
	}
	j := NewJournal(filepath.Join(dir, "domain.sqlite3"))
	j.Clock = func() float64 { return 1001 }
	defer j.Close()
	block := str(w["block_id"])
	if !equal(j.Replay(block, false), fixtures["projection"]) {
		t.Fatal("legacy projection mismatch")
	}
	field := obj(obj(j.Read(block)["state"])["field"])
	receipt := j.FieldCommand(block, "release-go", M{"type": "field_release", "generation": "gen", "writer": "writer", "revision": field["revision"], "snapshot": field["snapshot"]})
	if !equal(receipt, fixtures["release_receipt"]) || !equal(j.Replay(block, false), fixtures["released_projection"]) {
		t.Fatal("Go continuation differs from frozen Python receipt/projection")
	}
	j.Close()
	reopened := NewJournal(filepath.Join(dir, "domain.sqlite3"))
	defer reopened.Close()
	if !equal(reopened.Replay(block, false), fixtures["released_projection"]) {
		t.Fatal("Go continuation failed to survive reopen")
	}
	scheduler := NewScheduler(M{"database": filepath.Join(dir, "scheduler.sqlite"), "name": "legacy", "owner": "owner", "block_id": block, "spec": M{"Image": "sha256:test"}}, newFakeDocker())
	defer scheduler.Close()
	status := scheduler.Status(block, false)
	if status["state"] != "sleeping" || status["allocation"] != "allocation" {
		t.Fatal("legacy scheduler intent changed", status)
	}
}
func TestJournalRecoveryAndAtomicity(t *testing.T) {
	j := NewJournal(filepath.Join(t.TempDir(), "domain.sqlite"))
	defer j.Close()
	j.Clock = func() float64 { return 1000 }
	b := "grid-v1/6029/2424"
	j.Create(b, M{"scrap": 100})
	j.Command(b, "claim", M{"type": "claim", "owner": "alice"}, "alice", nil, nil, false)
	before := j.Read(b)
	exec(j.DB, `CREATE TRIGGER fail_projection BEFORE UPDATE ON colonies BEGIN SELECT RAISE(ABORT,'injected'); END`)
	func() {
		defer func() {
			if recover() == nil {
				t.Error("expected SQL failure")
			}
		}()
		j.Command(b, "register", M{"type": "register", "resident": "one"}, "alice", nil, nil, false)
	}()
	exec(j.DB, "DROP TRIGGER fail_projection")
	if !equal(before, j.Replay(b, false)) {
		t.Fatal("partial journal commit")
	}
	j.Command(b, "register", M{"type": "register", "resident": "one"}, "alice", nil, nil, false)
	if !truth(j.Command(b, "register", M{"type": "register", "resident": "one"}, "alice", nil, 0, false)["replayed"]) {
		t.Fatal("not idempotent")
	}
	reject(t, "command_id_conflict", func() { j.Command(b, "register", M{"type": "register", "resident": "two"}, "alice", nil, nil, false) })
	exec(j.DB, "UPDATE colonies SET state=? WHERE block=?", canonical(initial(1000, M{})), b)
	reject(t, "snapshot_mismatch", func() { j.Replay(b, false) })
	j.Replay(b, true)
	exec(j.DB, "UPDATE events SET result='bad' WHERE seq=1")
	reject(t, "event_payload_corrupt", func() { j.Replay(b, true) })
}
func TestHTTPIdentityAndBody(t *testing.T) {
	nakama := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v2/account" || r.Header.Get("Authorization") != "Bearer session" {
			reply(w, 401, M{})
			return
		}
		reply(w, 200, M{"user": M{"id": "alice"}})
	}))
	defer nakama.Close()
	a, w, r, _ := admissionFixture(t)
	a.Config["nakama_url"] = nakama.URL
	a.Identity = a.identity
	s := &AdmissionService{Config: a.Config, Single: a}
	server := httptest.NewServer(s)
	defer server.Close()
	m, status, e := request(server.Client(), "POST", server.URL+"/v1/admissions", "session", M{"block_id": w["block_id"], "world": w, "player_id": "eve"})
	if e != nil || status != 200 {
		t.Fatal(m, status, e)
	}
	got, status, e := request(server.Client(), "POST", server.URL+"/v1/internal/redeem", str(a.Config["server_secret"]), redeemData(m, r, w, 42))
	if e != nil || status != 200 || got["player_id"] != "alice" {
		t.Fatal(got, status, e)
	}
	for _, b := range []string{"[]", "{} {}", "{", "{\"x\":NaN}"} {
		req := httptest.NewRequest("POST", "/v1/admissions", strings.NewReader(b))
		rec := httptest.NewRecorder()
		s.ServeHTTP(rec, req)
		if rec.Code != 400 {
			t.Fatalf("%s: %d", b, rec.Code)
		}
	}
}
func TestInspectReadOnly(t *testing.T) {
	path := filepath.Join(t.TempDir(), "test.sqlite")
	db := OpenDB(path)
	exec(db, "CREATE TABLE test(value TEXT)")
	db.Close()
	ro, e := openReadOnly(path)
	if e != nil {
		t.Fatal(e)
	}
	defer ro.Close()
	if _, e = ro.Exec("INSERT INTO test VALUES('no')"); e == nil {
		t.Fatal("read-only inspection allowed mutation")
	}
	var count int
	must(ro.QueryRow("SELECT COUNT(*) FROM test").Scan(&count))
	if count != 0 {
		t.Fatal(count)
	}
	_ = sql.ErrNoRows
}
