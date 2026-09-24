package backend

import (
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

type fakeDocker struct {
	mu                     sync.Mutex
	containers             map[string]M
	creates, starts, stops int
	loseCreate, failStop   bool
}

func newFakeDocker() *fakeDocker { return &fakeDocker{containers: map[string]M{}} }
func (d *fakeDocker) Call(method, path string, v any) M {
	d.mu.Lock()
	defer d.mu.Unlock()
	u, _ := url.Parse(path)
	name := strings.TrimPrefix(u.Path, "/containers/")
	name = strings.TrimSuffix(name, "/json")
	if method == "GET" {
		if c := d.containers[name]; c != nil {
			return obj(clone(c))
		}
		return nil
	}
	if strings.Contains(path, "/create?") {
		name = u.Query().Get("name")
		spec := obj(clone(v))
		d.creates++
		d.containers[name] = M{"Id": name, "Image": spec["Image"], "Config": spec, "State": M{"Running": false}, "RestartCount": 0}
		if d.loseCreate {
			d.loseCreate = false
			fail(503, "docker_operation_failed")
		}
		return M{"Id": name}
	}
	if method == "DELETE" {
		delete(d.containers, name)
		return M{}
	}
	if strings.HasSuffix(u.Path, "/start") {
		name = strings.TrimSuffix(name, "/start")
		d.starts++
		obj(d.containers[name]["State"])["Running"] = true
	}
	if strings.HasSuffix(u.Path, "/stop") {
		if d.failStop {
			fail(503, "docker_operation_failed")
		}
		name = strings.TrimSuffix(name, "/stop")
		d.stops++
		obj(d.containers[name]["State"])["Running"] = false
	}
	return M{}
}
func schedulerFixture(t *testing.T) (*Scheduler, *fakeDocker, *float64) {
	clock := 1000.0
	d := newFakeDocker()
	c := M{"database": filepath.Join(t.TempDir(), "scheduler.sqlite"), "name": "fixed", "block_id": "block", "owner": "owner", "spec": M{"Image": "sha256:fixed"}}
	s := NewScheduler(c, d)
	s.Clock = func() float64 { return clock }
	t.Cleanup(s.Close)
	return s, d, &clock
}
func TestSchedulerConcurrencyAndRecovery(t *testing.T) {
	s, d, _ := schedulerFixture(t)
	if s.Status("block", false)["state"] != "sleeping" {
		t.Fatal("woke unused block")
	}
	reject(t, "block_not_supported", func() { s.Status("bad", true) })
	var wg sync.WaitGroup
	results := make(chan M, 16)
	for i := 0; i < 16; i++ {
		wg.Add(1)
		go func() { defer wg.Done(); results <- s.Status("block", true) }()
	}
	wg.Wait()
	close(results)
	allocation := ""
	for r := range results {
		if allocation == "" {
			allocation = str(r["allocation"])
		}
		if r["allocation"] != allocation {
			t.Fatal("duplicate allocation")
		}
	}
	if d.creates != 1 || d.starts != 1 {
		t.Fatal(d.creates, d.starts)
	}
	obj(d.containers["fixed"]["State"])["Health"] = M{"Status": "healthy"}
	s.Close()
	restart := NewScheduler(s.Config, d)
	defer restart.Close()
	restart.Clock = s.Clock
	if r := restart.Status("block", false); r["state"] != "ready" || r["allocation"] != allocation {
		t.Fatal(r)
	}
	delete(d.containers, "fixed")
	if restart.Status("block", true)["allocation"] == allocation {
		t.Fatal("deleted container not fenced")
	}
}
func TestSchedulerLostResponseAndOwnership(t *testing.T) {
	s, d, _ := schedulerFixture(t)
	d.loseCreate = true
	reject(t, "docker_operation_failed", func() { s.Status("block", true) })
	s.Status("block", true)
	if d.creates != 1 || d.starts != 1 {
		t.Fatal("created duplicate")
	}
	obj(obj(d.containers["fixed"]["Config"])["Labels"])["bsc.scheduler"] = "foreign"
	reject(t, "container_ownership_conflict", func() { s.Status("block", true) })
	if d.stops != 0 || d.starts != 1 {
		t.Fatal("mutated foreign container")
	}
}
func TestSchedulerSleepFailureAndWake(t *testing.T) {
	s, d, _ := schedulerFixture(t)
	first := s.Status("block", true)
	d.failStop = true
	reject(t, "docker_operation_failed", func() { s.Suspend("block", str(first["allocation"])) })
	s.Close()
	restart := NewScheduler(s.Config, d)
	restart.Clock = s.Clock
	defer restart.Close()
	d.failStop = false
	if restart.Status("block", false)["state"] != "sleeping" || truth(obj(d.containers["fixed"]["State"])["Running"]) {
		t.Fatal("did not reconcile retirement")
	}
	second := restart.Status("block", true)
	if second["allocation"] == first["allocation"] {
		t.Fatal("wake reused allocation")
	}
	reject(t, "allocation_mismatch", func() { restart.Suspend("block", str(first["allocation"])) })
	if !truth(obj(d.containers["fixed"]["State"])["Running"]) {
		t.Fatal("stale sleep stopped new container")
	}
}
func TestSchedulerFailureDeadline(t *testing.T) {
	for _, storm := range []bool{false, true} {
		t.Run(map[bool]string{false: "deadline", true: "storm"}[storm], func(t *testing.T) {
			s, d, clock := schedulerFixture(t)
			s.Status("block", true)
			if storm {
				d.containers["fixed"]["RestartCount"] = 5
			} else {
				*clock += 121
			}
			d.failStop = true
			reject(t, "docker_operation_failed", func() { s.Status("block", false) })
			d.failStop = false
			if s.Status("block", false)["state"] != "failed" {
				t.Fatal("failure not persisted")
			}
			s.Status("block", true)
			if d.starts != 1 || truth(obj(d.containers["fixed"]["State"])["Running"]) {
				t.Fatal("restart loop")
			}
		})
	}
}
func TestMultiSchedulerPortsAndIsolation(t *testing.T) {
	d := newFakeDocker()
	c := M{"database": filepath.Join(t.TempDir(), "scheduler.sqlite"), "owner": "owner", "block_secret": "master", "port_start": 17950, "port_end": 17951, "spec": M{"Image": "sha256:fixed", "HostConfig": M{"Mounts": []any{M{"Target": "/run/secrets/block_config"}}}}}
	s := NewMultiScheduler(c, d)
	defer s.Close()
	b1, b2, b3 := "grid-v1/6029/2424", "grid-v1/6028/2424", "grid-v1/6027/2424"
	one := s.Status(b1, true)
	two := s.Status(b2, true)
	if equal(one["port"], two["port"]) {
		t.Fatal("port collision")
	}
	reject(t, "host_capacity", func() { s.Status(b3, true) })
	s.Suspend(b1, str(one["allocation"]))
	three := s.Status(b3, true)
	if !equal(three["port"], one["port"]) {
		t.Fatal("port not reclaimed")
	}
	for _, block := range []string{"grid-v1/01/600", "grid-v1/1/599", "grid-v1/1/3455", "../../bad", "grid-v1/7200/600"} {
		reject(t, "block_not_supported", func() { s.Status(block, true) })
	}
	if BlockSecret("master", b1) == BlockSecret("master", b2) {
		t.Fatal("shared credentials")
	}
}
func TestMultiSchedulerExplicitRuntimeIsolation(t *testing.T) {
	d := newFakeDocker()
	block := "grid-v1/6029/2424"
	for _, prefix := range []string{"qa-one-", "qa-two-"} {
		c := M{"database": filepath.Join(t.TempDir(), "scheduler.sqlite"), "owner": prefix,
			"block_secret": prefix, "container_prefix": prefix, "world_payload_volume": prefix + "worlds",
			"spec": M{"Image": "sha256:fixed", "HostConfig": M{"Mounts": []any{M{"Target": "/worlds", "Source": "must-not-leak"}}}}}
		s := NewMultiScheduler(c, d)
		s.Status(block, true)
		container := d.containers[prefix+BlockKey(block)]
		config := obj(container["Config"])
		mounts := arr(obj(config["HostConfig"])["Mounts"])
		if len(mounts) != 1 || obj(mounts[0])["Source"] != prefix+"worlds" || !truth(obj(mounts[0])["ReadOnly"]) {
			t.Fatal("shared or duplicate world payload mount", mounts)
		}
		if obj(config["Labels"])["bsc.scheduler"] != prefix {
			t.Fatal("shared scheduler ownership", config)
		}
		s.Close()
	}
	if d.creates != 2 || len(d.containers) != 2 || d.stops != 0 {
		t.Fatal("same block in two isolated installations interfered")
	}
}

func TestMultiAdmissionHTTPIsolation(t *testing.T) {
	c := M{"database": filepath.Join(t.TempDir(), "root.sqlite"), "server_secret": strings.Repeat("s", 32), "host": "127.0.0.1", "game_host": "127.0.0.1", "game_port": 17937, "multi_block": true}
	s := NewAdmissionService(c)
	defer s.Close()
	s.Single.Identity = func(string) string { return "alice" }
	b1, b2 := "grid-v1/6029/2424", "grid-v1/6028/2424"
	s.Journal.Create(b1, M{"scrap": 100})
	s.Journal.Create(b2, M{"scrap": 100})
	server := httptest.NewServer(s)
	defer server.Close()
	for index, block := range []string{b1, b2} {
		kind := "deploy_ship"
		if index == 1 {
			s.Journal.CampaignArrive(b1, "alice", strings.Repeat("a", 32))
			_, code, err := request(server.Client(), "POST", server.URL+"/b/"+b1+"/v1/domain/command", "session", M{"command_id": "load", "command": M{"type": "load_scrap"}})
			if err != nil || code != 200 {
				t.Fatal("cargo load failed", code, err)
			}
			kind = "establish_outpost"
		}
		m, status, e := request(server.Client(), "POST", server.URL+"/b/"+block+"/v1/domain/command", "session", M{"command_id": "deploy", "command": M{"type": kind, "actor": "spoofed"}})
		if e != nil || status != 200 {
			t.Fatal(m, status, e)
		}
		assets := obj(obj(obj(s.Journal.Read(block)["state"])["campaign"])["assets"])
		if !has(assets, "alice") || has(assets, "spoofed") {
			t.Fatal("spoofed asset identity")
		}
	}
	overview, code, err := request(server.Client(), "POST", server.URL+"/v1/campaign/overview", "session", M{"actor": "spoofed"})
	if err != nil || code != 200 || len(arr(overview["assets"])) != 2 || obj(overview["profile"])["ship_block"] != b1 {
		t.Fatal("overview identity isolation", overview, code, err)
	}
	for _, item := range arr(overview["assets"]) {
		if has(obj(item), "inventory") {
			t.Fatal("overview exposed inventory")
		}
	}
	w := worldFixture()
	m, status, e := request(server.Client(), "POST", server.URL+"/b/"+b1+"/v1/internal/register", BlockSecret(str(c["server_secret"]), b2), M{"world": w, "ready": true})
	if e != nil || status != 403 || m["error"] != "server_credentials_required" {
		t.Fatal(m, status, e)
	}
	_, status, _ = request(server.Client(), "POST", server.URL+"/b/grid-v1/6027/2424/v1/domain/read", "session", M{})
	if status != 409 {
		t.Fatal(status)
	}
}
