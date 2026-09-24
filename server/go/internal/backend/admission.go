package backend

import (
	"crypto/rand"
	"database/sql"
	"encoding/base64"
	"net/http"
	"strings"
	"sync"
	"time"
)

type Admission struct {
	Config      M
	DB          *sql.DB
	Mu          sync.Mutex
	Clock       func() float64
	Identity    func(string) string
	Scheduler   func(bool) M
	Client      *http.Client
	Journal     *Journal
	Players     *PlayerStore
	ownsPlayers bool
}

func NewAdmission(c M) *Admission { return newAdmission(c, nil) }
func newAdmission(c M, players *PlayerStore) *Admission {
	a := &Admission{Config: c, DB: OpenDB(str(c["database"])), Clock: now, Client: &http.Client{Timeout: 6 * time.Second}}
	exec(a.DB, `CREATE TABLE IF NOT EXISTS checkpoints(block TEXT PRIMARY KEY,revision INTEGER NOT NULL,world TEXT NOT NULL,payload TEXT NOT NULL,digest TEXT NOT NULL,saved_at REAL NOT NULL);
 CREATE TABLE IF NOT EXISTS deployment(singleton INTEGER PRIMARY KEY CHECK(singleton=1),payload TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS tickets(digest TEXT PRIMARY KEY,player TEXT NOT NULL,generation TEXT NOT NULL,world TEXT NOT NULL,expires REAL NOT NULL,consumed INTEGER NOT NULL DEFAULT 0);
 CREATE TABLE IF NOT EXISTS admitted(generation TEXT NOT NULL,player TEXT NOT NULL,peer INTEGER NOT NULL,PRIMARY KEY(generation,player),UNIQUE(generation,peer));`)
	for _, migration := range []struct{ table, col, decl string }{{"tickets", "target_epoch", "INTEGER NOT NULL DEFAULT 1"}, {"admitted", "epoch", "INTEGER NOT NULL DEFAULT 1"}, {"admitted", "active", "INTEGER NOT NULL DEFAULT 1"}} {
		rows, e := a.DB.Query("PRAGMA table_info(" + migration.table + ")")
		must(e)
		found := false
		for rows.Next() {
			var id, notnull, pk int
			var name, typ string
			var def any
			must(rows.Scan(&id, &name, &typ, &notnull, &def, &pk))
			found = found || name == migration.col
		}
		must(rows.Close())
		if !found {
			exec(a.DB, "ALTER TABLE "+migration.table+" ADD COLUMN "+migration.col+" "+migration.decl)
		}
	}
	a.Identity = a.identity
	a.Scheduler = a.scheduler
	a.Players = players
	if a.Players == nil {
		a.Players = newPlayerStore(c)
		a.ownsPlayers = true
	}
	if r := a.route(); r != nil {
		a.Players.deployment(str(c["block_id"]), str(r["generation"]), num(r["lease_until"]))
	}
	return a
}
func (a *Admission) Close() {
	a.DB.Close()
	if a.ownsPlayers {
		a.Players.DB.Close()
	}
}
func (a *Admission) route() M {
	return jsonRow(a.DB, "SELECT payload FROM deployment WHERE singleton=1")
}
func saveRoute(db DB, r M) {
	exec(db, "INSERT OR REPLACE INTO deployment(singleton,payload) VALUES(1,?)", canonical(r))
}
func (a *Admission) requireServer(token string) {
	if !secretEqual(token, str(a.Config["server_secret"])) {
		fail(403, "server_credentials_required")
	}
}
func (a *Admission) identity(token string) string {
	if len(token) < 1 || len(token) > 8192 {
		fail(401, "identity_required")
	}
	m, status, e := request(a.Client, "GET", strings.TrimRight(str(a.Config["nakama_url"]), "/")+"/v2/account", token, nil)
	if status >= 400 {
		if status == 401 || status == 403 {
			fail(401, "identity_rejected")
		}
		fail(503, "identity_rejected")
	}
	if e != nil || str(obj(m["user"])["id"]) == "" {
		fail(503, "identity_unavailable")
	}
	return str(obj(m["user"])["id"])
}
func (a *Admission) scheduler(ensure bool) M {
	s := obj(a.Config["scheduler"])
	if len(s) == 0 {
		return nil
	}
	path := "status"
	if ensure {
		path = "ensure"
	}
	m, status, e := request(a.Client, "POST", "http://scheduler:8770/"+path, str(s["token"]), M{"block_id": a.Config["block_id"]})
	if e != nil || status >= 400 {
		fail(503, "scheduler_unavailable")
	}
	if m["state"] == "failed" {
		fail(503, "block_start_failed")
	}
	return m
}
func (a *Admission) Reconcile() {
	a.Mu.Lock()
	func() {
		defer a.Mu.Unlock()
		r := a.route()
		if r != nil {
			a.finishFieldSleep(r)
		}
	}()
	a.Mu.Lock()
	r := a.route()
	a.Mu.Unlock()
	s := obj(a.Config["scheduler"])
	if r != nil && truth(r["sleeping"]) && len(s) > 0 {
		_, status, e := request(a.Client, "POST", "http://scheduler:8770/sleep", str(s["token"]), M{"block_id": a.Config["block_id"], "allocation": r["allocation"]})
		if e != nil || status >= 400 {
			fail(503, "scheduler_unavailable")
		}
	}
}
func (a *Admission) Status(d M, t string) M {
	a.Identity(t)
	if d["block_id"] != a.Config["block_id"] {
		fail(404, "block_not_supported")
	}
	s := a.Scheduler(false)
	scheduled := s != nil
	if s == nil {
		s = M{"state": "sleeping"}
	}
	a.Mu.Lock()
	defer a.Mu.Unlock()
	r := a.route()
	ready := r != nil && truth(r["ready"]) && num(r["lease_until"]) > a.Clock()
	if scheduled {
		ready = ready && r["allocation"] == s["allocation"] && s["state"] == "ready"
	}
	state := s["state"]
	var generation any
	if ready {
		state = "ready"
		generation = r["generation"]
	} else if state == "ready" {
		state = "starting"
	}
	return M{"block_id": a.Config["block_id"], "state": state, "generation": generation}
}
func publicRoute(r M) M { v := obj(clone(r)); delete(v, "lease_until"); return v }
func (a *Admission) Register(d M, t string) M {
	a.requireServer(t)
	w, ok := d["world"].(map[string]any)
	if !ok || w["block_id"] != a.Config["block_id"] {
		fail(400, "invalid_world")
	}
	for _, k := range []string{"snapshot", "water", "heightfield", "collision"} {
		v := str(w[k])
		if len(v) != 64 || strings.Trim(v, "0123456789abcdef") != "" {
			fail(400, "invalid_revision")
		}
	}
	_, ok = w["engine"].(string)
	if w["protocol"] != "block-net-v1" || !ok {
		fail(400, "invalid_protocol")
	}
	if a.Journal != nil {
		current := a.Journal.CatchUp(str(a.Config["block_id"]), nil)
		state := obj(current["state"])
		if !has(state, "field") && num(state["cursor"])+60 <= a.Clock() {
			fail(503, "catchup_pending")
		}
	}
	var scheduled M
	if len(obj(a.Config["scheduler"])) > 0 {
		scheduled = a.Scheduler(false)
	}
	if scheduled != nil && (d["allocation"] != scheduled["allocation"] || str(scheduled["container_id"]) == "") {
		fail(409, "deployment_not_authorized")
	}
	if scheduled != nil && len(str(d["boot_id"])) != 32 {
		fail(400, "invalid_boot_id")
	}
	a.Mu.Lock()
	defer a.Mu.Unlock()
	previous := a.route()
	if previous != nil {
		a.finishFieldSleep(previous)
	}
	if scheduled != nil && previous != nil {
		if truth(previous["sleeping"]) && previous["allocation"] == d["allocation"] {
			fail(409, "world_not_ready")
		}
		if num(previous["lease_until"]) > a.Clock() {
			if previous["allocation"] == d["allocation"] && previous["boot_id"] == d["boot_id"] {
				previous["lease_until"] = a.Clock() + 20
				previous["ready"] = truth(d["ready"])
				if a.Journal != nil && has(scheduled, "port") {
					previous["port"] = scheduled["port"]
				}
				saveRoute(a.DB, previous)
				a.Players.deployment(str(a.Config["block_id"]), str(previous["generation"]), num(previous["lease_until"]))
				return publicRoute(previous)
			}
			fail(409, "world_not_ready")
		}
	}
	idle := int64(0)
	if scheduled != nil {
		idle = n(fallback(a.Config, "idle_sleep_seconds", 60))
		idle = max(10, min(3600, idle))
	}
	r := M{"generation": randomHex(16), "world": w, "allocation": d["allocation"], "boot_id": d["boot_id"], "host": a.Config["game_host"], "port": a.Config["game_port"], "idle_sleep_seconds": idle, "lease_until": a.Clock() + 20, "ready": truth(d["ready"])}
	if a.Journal != nil && scheduled != nil && has(scheduled, "port") {
		r["port"] = scheduled["port"]
	}
	saveRoute(a.DB, r)
	a.Players.deployment(str(a.Config["block_id"]), str(r["generation"]), num(r["lease_until"]))
	return publicRoute(r)
}
func (a *Admission) Heartbeat(d M, t string) M {
	a.requireServer(t)
	a.Mu.Lock()
	defer a.Mu.Unlock()
	r := a.route()
	if r == nil || d["generation"] != r["generation"] {
		fail(409, "generation_mismatch")
	}
	if num(r["lease_until"]) <= a.Clock() {
		fail(409, "lease_expired")
	}
	r["lease_until"] = a.Clock() + 20
	r["ready"] = truth(d["ready"])
	saveRoute(a.DB, r)
	a.Players.deployment(str(a.Config["block_id"]), str(r["generation"]), num(r["lease_until"]))
	return M{"ok": true}
}
func (a *Admission) liveRoute() M {
	r := a.route()
	if r == nil || !truth(r["ready"]) || num(r["lease_until"]) <= a.Clock() {
		fail(409, "world_not_ready")
	}
	return r
}
func (a *Admission) Issue(d M, t string) M {
	player := a.Identity(t)
	if d["block_id"] != a.Config["block_id"] {
		fail(409, "block_mismatch")
	}
	scheduled := a.Scheduler(true)
	if scheduled != nil && scheduled["state"] != "ready" {
		fail(409, "world_not_ready")
	}
	a.Mu.Lock()
	defer a.Mu.Unlock()
	r := a.liveRoute()
	if scheduled != nil && r["allocation"] != scheduled["allocation"] {
		fail(409, "world_not_ready")
	}
	if d["block_id"] != obj(r["world"])["block_id"] {
		fail(409, "block_mismatch")
	}
	if !equal(d["world"], r["world"]) {
		fail(409, "world_mismatch")
	}
	b := make([]byte, 32)
	_, e := rand.Read(b)
	must(e)
	ticket := base64.RawURLEncoding.EncodeToString(b)
	expires := a.Clock() + num(fallback(a.Config, "ticket_ttl", 45))
	exec(a.DB, "DELETE FROM tickets WHERE expires < ?", a.Clock()-60)
	var epoch int64
	e = a.DB.QueryRow("SELECT epoch FROM admitted WHERE generation=? AND player=?", r["generation"], player).Scan(&epoch)
	if e != sql.ErrNoRows {
		must(e)
	}
	exec(a.DB, "INSERT INTO tickets(digest,player,generation,world,expires,target_epoch) VALUES(?,?,?,?,?,?)", hash(ticket), player, r["generation"], canonical(r["world"]), expires, epoch+1)
	return M{"ticket": ticket, "expires": expires, "generation": r["generation"], "world": r["world"], "host": r["host"], "port": r["port"]}
}
func (a *Admission) Redeem(d M, t string) M {
	a.requireServer(t)
	token := str(d["ticket"])
	peer := d["peer"]
	if len(token) < 20 || len(token) > 256 || !integer(peer) || n(peer) <= 1 {
		fail(400, "invalid_redemption")
	}
	a.Mu.Lock()
	defer a.Mu.Unlock()
	r := a.liveRoute()
	if !truth(d["ready"]) {
		fail(409, "collision_not_ready")
	}
	if d["generation"] != r["generation"] {
		fail(409, "generation_mismatch")
	}
	if !equal(d["world"], r["world"]) {
		fail(409, "world_mismatch")
	}
	var player, generation, world string
	var expires float64
	var consumed, target int64
	e := a.DB.QueryRow("SELECT player,generation,world,expires,consumed,target_epoch FROM tickets WHERE digest=?", hash(token)).Scan(&player, &generation, &world, &expires, &consumed, &target)
	if e == sql.ErrNoRows || expires <= a.Clock() {
		fail(401, "ticket_invalid_or_expired")
	}
	must(e)
	if generation != r["generation"] || world != canonical(r["world"]) {
		fail(409, "ticket_binding_mismatch")
	}
	if consumed != 0 {
		// Only the exact original live peer/session may recover a lost response.
		// Reusing the ticket on another peer or after release remains forbidden.
		var originalPeer, originalEpoch, active int64
		err := a.DB.QueryRow("SELECT peer,epoch,active FROM admitted WHERE generation=? AND player=?", generation, player).Scan(&originalPeer, &originalEpoch, &active)
		if err != sql.ErrNoRows {
			must(err)
		}
		require(err == nil && active == 1 && originalPeer == n(peer) && originalEpoch == target, "ticket_replayed")
		playerState := a.Players.acquire(player, r, n(peer), target, hash(token), a.Clock())
		if a.Journal != nil {
			a.Journal.CampaignArrive(str(a.Config["block_id"]), player, hash(token))
		}
		return M{"player_id": player, "peer": peer, "epoch": target, "generation": r["generation"], "world": r["world"], "player_save": playerState, "campaign_profile": a.campaignProfile(player)}
	}
	var epoch int64
	var playerState M
	transaction(a.DB, func(db DB) {
		var active int64
		err := db.QueryRow("SELECT epoch,active FROM admitted WHERE generation=? AND player=?", generation, player).Scan(&epoch, &active)
		previous := err == nil
		if err != sql.ErrNoRows {
			must(err)
		}
		if active != 0 {
			fail(409, "identity_or_peer_already_admitted")
		}
		var count int
		must(db.QueryRow("SELECT COUNT(*) FROM admitted WHERE generation=? AND active=1", generation).Scan(&count))
		if count >= int(n(fallback(a.Config, "capacity", 2))) {
			fail(409, "block_full")
		}
		epoch++
		if target != epoch {
			fail(409, "ticket_session_stale")
		}
		var resultErr error
		if previous {
			_, resultErr = db.Exec("UPDATE admitted SET peer=?,epoch=?,active=1 WHERE generation=? AND player=?", n(peer), epoch, generation, player)
		} else {
			_, resultErr = db.Exec("INSERT INTO admitted(generation,player,peer,epoch,active) VALUES(?,?,?,?,1)", generation, player, n(peer), epoch)
		}
		if resultErr != nil {
			if strings.Contains(resultErr.Error(), "UNIQUE constraint failed") {
				fail(409, "identity_or_peer_already_admitted")
			}
			must(resultErr)
		}
		playerState = a.Players.acquire(player, r, n(peer), epoch, hash(token), a.Clock())
		exec(db, "UPDATE tickets SET consumed=1 WHERE digest=? AND consumed=0", hash(token))
	})
	if a.Journal != nil {
		a.Journal.CampaignArrive(str(a.Config["block_id"]), player, hash(token))
	}
	return M{"player_id": player, "peer": peer, "epoch": epoch, "generation": r["generation"], "world": r["world"], "player_save": playerState, "campaign_profile": a.campaignProfile(player)}
}
func (a *Admission) campaignProfile(player string) M {
	if a.Journal != nil {
		return a.Journal.CampaignProfile(player)
	}
	return M{}
}
func (a *Admission) Release(d M, t string) M {
	a.requireServer(t)
	_, ok := d["player_id"].(string)
	if !integer(d["peer"]) || !integer(d["epoch"]) || !ok {
		fail(400, "invalid_release")
	}
	a.Mu.Lock()
	defer a.Mu.Unlock()
	r := a.liveRoute()
	if d["generation"] != r["generation"] {
		fail(409, "generation_mismatch")
	}
	var peer, epoch int64
	e := a.DB.QueryRow("SELECT peer,epoch FROM admitted WHERE generation=? AND player=?", r["generation"], d["player_id"]).Scan(&peer, &epoch)
	if e == sql.ErrNoRows || peer != n(d["peer"]) || epoch != n(d["epoch"]) {
		fail(409, "stale_session")
	}
	must(e)
	a.Players.release(d, str(a.Config["block_id"]), a.Clock())
	exec(a.DB, "UPDATE admitted SET active=0 WHERE generation=? AND player=? AND peer=? AND epoch=?", r["generation"], d["player_id"], peer, epoch)
	return M{"released": true, "epoch": epoch}
}
func ValidateDeployment(c M) string {
	host := str(fallback(c, "host", "127.0.0.1"))
	if c["deployment"] == "docker-private" {
		if host != "0.0.0.0" || c["nakama_url"] != "http://nakama:7350" || c["game_host"] != "127.0.0.1" {
			panic("invalid private deployment")
		}
	} else if host != "127.0.0.1" {
		panic("only loopback HTTP is supported")
	}
	if len(str(c["server_secret"])) < 32 {
		panic("server secret must contain at least 32 characters")
	}
	return host
}
