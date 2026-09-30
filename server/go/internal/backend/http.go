package backend

import (
	"context"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

type AdmissionService struct {
	Config         M
	Single         *Admission
	Journal        *Journal
	Services       map[string]*Admission
	Mu             sync.Mutex
	Dir            string
	Client         *http.Client
	worldDownloads chan struct{}
}

func NewAdmissionService(c M) *AdmissionService {
	ValidateDeployment(c)
	s := &AdmissionService{Config: c, Single: NewAdmission(c), Services: map[string]*Admission{}, Client: &http.Client{Timeout: 10 * time.Second}}
	if truth(c["multi_block"]) {
		s.Dir = str(c["database"])
		s.Journal = NewJournal(scopedDatabase(s.Dir, "domain"))
		s.Journal.Gameplay = NewGodotGameplay(c)
		s.Journal.attachPlayerAssets(s.Single.Players)
		for _, b := range s.Journal.Blocks() {
			s.Journal.Replay(b, false)
			s.service(b)
		}
	} else if path := str(c["journal_database"]); path != "" {
		s.Journal = NewJournal(path)
		s.Journal.Gameplay = NewGodotGameplay(c)
		s.Journal.attachPlayerAssets(s.Single.Players)
		for _, b := range s.Journal.Blocks() {
			s.Journal.Replay(b, false)
		}
		s.Single.Journal = s.Journal
	}
	return s
}
func (s *AdmissionService) service(block string) *Admission {
	key := BlockKey(block)
	s.Mu.Lock()
	defer s.Mu.Unlock()
	if a := s.Services[block]; a != nil {
		return a
	}
	c := obj(clone(s.Config))
	c["database"] = scopedDatabase(s.Dir, "block_"+key)
	c["block_id"] = block
	c["server_secret"] = BlockSecret(str(c["server_secret"]), block)
	a := newAdmission(c, s.Single.Players)
	a.Journal = s.Journal
	s.Services[block] = a
	return a
}
func (s *AdmissionService) Close() {
	for _, a := range s.Services {
		a.Close()
	}
	if s.Journal != nil {
		s.Journal.Close()
	}
	s.Single.Close()
}
func (s *AdmissionService) Reconcile() {
	if !truth(s.Config["multi_block"]) {
		s.Single.Reconcile()
		if s.Journal != nil {
			s.Journal.CatchUp(str(s.Config["block_id"]), nil)
		}
		return
	}
	s.Mu.Lock()
	services := map[string]*Admission{}
	for b, a := range s.Services {
		services[b] = a
	}
	s.Mu.Unlock()
	for b, a := range services {
		quiet(a.Reconcile)
		quiet(func() { s.Journal.CatchUp(b, nil) })
	}
}
func (s *AdmissionService) World(ctx context.Context, d M, t string) M {
	s.Single.Identity(t)
	block := str(d["block_id"])
	BlockKey(block)
	parts := strings.Split(block, "/")
	x, _ := strconv.Atoi(parts[1])
	y, _ := strconv.Atoi(parts[2])
	longitude, latitude := BlockCenter(x, y)
	r := s.requestWorld(ctx, "/v1/worlds", M{"block_id": block, "longitude": longitude, "latitude": latitude})
	if r["state"] == "ready" {
		summary := s.requestWorld(ctx, "/v1/worlds/"+block+"/summary", nil)
		if summary["state"] != "ready" || summary["block_id"] != block {
			fail(503, "world_data_unavailable")
		}
		s.Journal.Create(block, worldResources(obj(summary["resources"])))
		s.service(block)
	}
	return r
}
func (s *AdmissionService) Domain(block string, d M, t string, write bool) M {
	actor := s.Single.Identity(t)
	j := s.Journal
	j.EnableExpedition(block)
	current := j.Read(block)
	state := obj(current["state"])
	if write {
		current = j.CatchUp(block, nil)
		state = obj(current["state"])
		command := obj(fallback(d, "command", M{}))
		kind := str(command["type"])
		if kind == "claim" {
			fail(409, "block_claim_removed")
		}
		if retiredMenuCommand(kind) {
			fail(409, "menu_command_removed")
		}
		if kind != "deploy_ship" {
			require(!has(state, "field"), "field_executor_active")
		}
		if !has(state, "field") && num(state["cursor"])+60 <= j.Clock() {
			fail(503, "catchup_pending")
		}
		command, ok := fallback(d, "command", M{}).(map[string]any)
		if !ok {
			fail(400, "invalid_command")
		}
		command = obj(clone(command))
		command["actor"] = actor
		return j.Command(block, d["command_id"], command, actor, nil, d["expected_sequence"], false)
	}
	a := s.service(block)
	a.Mu.Lock()
	r := a.route()
	a.Mu.Unlock()
	current["mode"] = "sleeping"
	if r != nil && truth(r["ready"]) && num(r["lease_until"]) > a.Clock() {
		current["mode"] = "active"
	}
	current["executor"] = "master"
	if has(state, "field") {
		current["executor"] = "field"
	}
	current["generation"] = nil
	if r != nil {
		current["generation"] = r["generation"]
	}
	asset := obj(obj(obj(state["campaign"])["assets"])[actor])
	current["can_manage"] = asset["status"] == "active"
	current["profile"] = j.CampaignProfile(actor)
	j.Mu.Lock()
	handoff := handoffRead(j.DB, actor)
	j.Mu.Unlock()
	if obj(handoff)["status"] == "prepared" {
		current["player_handoff"] = handoff
	}
	current["asset"] = asset
	profile := obj(current["profile"])
	current["can_deploy_ship"] = profile["life"] != "downed" && profile["ship_status"] != "active" && asset["status"] != "active" && !(profile["ship_status"] == "escaping" && profile["ship_block"] == block)
	current["actor"] = actor
	return current
}

var blockRoute = regexp.MustCompile(`^/b/(grid-v1/\d{1,4}/\d{1,4})(/v1/.*)$`)

func (s *AdmissionService) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	defer recoverHTTP(w, 500, "internal_error")
	path := r.URL.Path
	if r.Method == "GET" {
		if path == "/health" {
			reply(w, 200, M{"service": "block-admission-v1"})
		} else {
			reply(w, 404, M{"error": "not_found"})
		}
		return
	}
	if r.Method != "POST" {
		reply(w, 405, M{"error": "method_not_allowed"})
		return
	}
	limit := int64(16384)
	if strings.Contains(path, "/v1/internal/checkpoint/") || strings.HasSuffix(path, "/v1/internal/players/save") {
		limit = 65536
	}
	if strings.Contains(path, "/v1/internal/assets/") || strings.Contains(path, "/v1/internal/player-transfer/") || strings.HasSuffix(path, "/v1/internal/field/construction_snapshot") || strings.HasSuffix(path, "/v1/internal/field/industry_snapshot") {
		limit = 1 << 20
	}
	d := body(r, limit)
	t := bearer(r)
	if path == "/v1/campaign/overview" {
		actor := s.Single.Identity(t)
		require(s.Journal != nil, "campaign_unavailable")
		reply(w, 200, s.Journal.ExpeditionOverview(actor))
		return
	}
	a := s.Single
	block := ""
	if truth(s.Config["multi_block"]) {
		if path == "/v1/worlds/data" {
			s.StreamWorld(w, r, d, t)
			return
		}
		if path == "/v1/worlds/prepare" {
			reply(w, 200, s.World(r.Context(), d, t))
			return
		}
		match := blockRoute.FindStringSubmatch(path)
		if match == nil {
			fail(404, "block_route_required")
		}
		block, path = match[1], match[2]
		func() {
			defer func() {
				if p := recover(); p != nil {
					if _, ok := p.(Fault); ok {
						fail(409, "world_not_ready")
					}
					panic(p)
				}
			}()
			s.Journal.Read(block)
		}()
		a = s.service(block)
	}
	var result M
	switch path {
	case "/v1/admissions":
		result = a.Issue(d, t)
	case "/v1/blocks/status":
		result = a.Status(d, t)
	case "/v1/transfers/target":
		result = a.TransferTarget(d, t)
	case "/v1/internal/register":
		result = a.Register(d, t)
	case "/v1/internal/heartbeat":
		result = a.Heartbeat(d, t)
	case "/v1/internal/redeem":
		result = a.Redeem(d, t)
	case "/v1/internal/release":
		result = a.Release(d, t)
	case "/v1/internal/players/save":
		result = a.SavePlayers(d, t)
	case "/v1/internal/checkpoint/load", "/v1/internal/checkpoint/save", "/v1/internal/checkpoint/sleep":
		result = a.Checkpoint(d, t, !strings.HasSuffix(path, "/load"), strings.HasSuffix(path, "/sleep"))
	case "/v1/domain/read", "/v1/domain/command":
		if !truth(s.Config["multi_block"]) {
			fail(404, "not_found")
		}
		result = s.Domain(block, d, t, strings.HasSuffix(path, "/command"))
	default:
		if strings.HasPrefix(path, "/v1/internal/player-transfer/") {
			result = a.PlayerTransfer(d, t, strings.TrimPrefix(path, "/v1/internal/player-transfer/"))
		} else if strings.HasPrefix(path, "/v1/internal/assets/") {
			result = a.Asset(d, t, strings.TrimPrefix(path, "/v1/internal/assets/"))
		} else if a.Journal != nil && strings.HasPrefix(path, "/v1/internal/field/") {
			result = a.Field(d, t, path[strings.LastIndex(path, "/")+1:])
		} else {
			fail(404, "not_found")
		}
	}
	reply(w, 200, result)
}

type Scheduling interface {
	Status(string, bool) M
	Suspend(string, string) M
	Close()
}
type SchedulerService struct {
	Config  M
	Backend Scheduling
}

func NewSchedulerService(c M, d DockerAPI) *SchedulerService {
	var s Scheduling
	if truth(c["multi_block"]) {
		s = NewMultiScheduler(c, d)
	} else {
		s = NewScheduler(c, d)
	}
	return &SchedulerService{c, s}
}
func (s *SchedulerService) Close() { s.Backend.Close() }
func (s *SchedulerService) Reconcile() {
	if m, ok := s.Backend.(*MultiScheduler); ok {
		m.Reconcile()
	} else {
		s.Backend.Status(str(s.Config["block_id"]), false)
	}
}
func (s *SchedulerService) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	defer recoverHTTP(w, 503, "scheduler_unavailable")
	path := r.URL.Path
	if r.Method == "GET" {
		status := 404
		if path == "/health" {
			status = 200
		}
		reply(w, status, M{"service": "restricted-block-scheduler"})
		return
	}
	if r.Method != "POST" {
		reply(w, 405, M{"error": "method_not_allowed"})
		return
	}
	if !secretEqual(r.Header.Get("Authorization"), "Bearer "+str(s.Config["token"])) {
		fail(403, "scheduler_credentials_required")
	}
	if path != "/ensure" && path != "/status" && path != "/sleep" {
		fail(404, "not_found")
	}
	d := body(r, 1024)
	valid := exact(d, "block_id")
	if path == "/sleep" {
		valid = exact(d, "block_id", "allocation")
	}
	if !valid {
		fail(400, "invalid_body")
	}
	var result M
	if path == "/sleep" {
		result = s.Backend.Suspend(str(d["block_id"]), str(d["allocation"]))
	} else {
		result = s.Backend.Status(str(d["block_id"]), path == "/ensure")
	}
	reply(w, 200, result)
}
