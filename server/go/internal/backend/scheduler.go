package backend

import (
	"context"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"
)

type DockerAPI interface{ Call(string, string, any) M }
type Docker struct{ Client *http.Client }

func NewDocker() *Docker {
	return &Docker{Client: &http.Client{Timeout: 5 * time.Second, Transport: &http.Transport{DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "unix", "/var/run/docker.sock")
	}}}}
}
func (d *Docker) Call(method, path string, body any) M {
	var reader *strings.Reader
	if body == nil {
		reader = strings.NewReader("")
	} else {
		reader = strings.NewReader(canonical(body))
	}
	r, e := http.NewRequest(method, "http://docker/v1.45"+path, reader)
	must(e)
	r.Header.Set("Content-Type", "application/json")
	resp, e := d.Client.Do(r)
	if e != nil {
		fail(503, "docker_operation_failed")
	}
	defer resp.Body.Close()
	if resp.StatusCode == 404 {
		return nil
	}
	if resp.StatusCode >= 400 {
		fail(503, "docker_operation_failed")
	}
	if resp.StatusCode == 204 {
		return M{}
	}
	var v any
	dec := newDecoder(resp.Body)
	e = dec.Decode(&v)
	if e != nil {
		if e.Error() == "EOF" {
			return M{}
		}
		fail(503, "docker_operation_failed")
	}
	return obj(v)
}

type Scheduler struct {
	Config M
	DB     *Database
	Docker DockerAPI
	Clock  func() float64
	Mu     sync.Mutex
}

func NewScheduler(c M, d DockerAPI) *Scheduler {
	if d == nil {
		d = NewDocker()
	}
	s := &Scheduler{Config: c, DB: OpenDB(str(c["database"])), Docker: d, Clock: now}
	exec(s.DB, "CREATE TABLE IF NOT EXISTS job(id INTEGER PRIMARY KEY CHECK(id=1),payload TEXT NOT NULL)")
	return s
}
func (s *Scheduler) Close() { s.DB.Close() }
func (s *Scheduler) save(job M) {
	exec(s.DB, "INSERT INTO job VALUES(1,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload", canonical(job))
}
func (s *Scheduler) inspect(job M) M {
	c := s.Docker.Call("GET", "/containers/"+url.PathEscape(str(s.Config["name"]))+"/json", nil)
	if c != nil {
		labels := obj(obj(c["Config"])["Labels"])
		require(labels["bsc.scheduler"] == s.Config["owner"] && labels["bsc.allocation"] == job["allocation"], "container_ownership_conflict")
		require(c["Image"] == obj(s.Config["spec"])["Image"], "container_image_conflict")
	}
	return c
}
func (s *Scheduler) stop(c M) {
	if c != nil && (truth(obj(c["State"])["Running"]) || truth(obj(c["State"])["Restarting"])) {
		s.Docker.Call("POST", "/containers/"+str(c["Id"])+"/stop?t=3", nil)
	}
}
func (s *Scheduler) Suspend(block, allocation string) M {
	if block != s.Config["block_id"] {
		fail(404, "block_not_supported")
	}
	s.Mu.Lock()
	defer s.Mu.Unlock()
	job := jsonRow(s.DB, "SELECT payload FROM job WHERE id=1")
	require(job != nil && job["allocation"] == allocation, "allocation_mismatch")
	c := s.inspect(job)
	require(job["state"] != "failed", "block_start_failed")
	job["state"] = "sleeping"
	s.save(job)
	s.stop(c)
	return s.public(job, c)
}
func (s *Scheduler) Status(block string, ensure bool) M {
	if block != s.Config["block_id"] {
		fail(404, "block_not_supported")
	}
	s.Mu.Lock()
	defer s.Mu.Unlock()
	job := jsonRow(s.DB, "SELECT payload FROM job WHERE id=1")
	fresh := func() M {
		j := M{"allocation": randomHex(16), "started": s.Clock(), "state": "starting"}
		s.save(j)
		return j
	}
	if job == nil {
		if !ensure {
			return M{"state": "sleeping", "block_id": block}
		}
		job = fresh()
	}
	c := s.inspect(job)
	if job["state"] == "sleeping" {
		s.stop(c)
		if !ensure {
			return s.public(job, c)
		}
		if c != nil {
			s.Docker.Call("DELETE", "/containers/"+str(c["Id"]), nil)
		}
		job = fresh()
		c = nil
	}
	if job["state"] == "failed" {
		s.stop(c)
		return s.public(job, c)
	}
	if c == nil && !ensure {
		return M{"state": "missing", "block_id": block, "allocation": job["allocation"]}
	}
	if c == nil {
		if job["state"] == "ready" {
			job = fresh()
		}
		spec := obj(clone(s.Config["spec"]))
		spec["Labels"] = M{"bsc.scheduler": s.Config["owner"], "bsc.allocation": job["allocation"]}
		spec["Env"] = append(arr(spec["Env"]), "BSC_ALLOCATION="+str(job["allocation"]))
		s.Docker.Call("POST", "/containers/create?name="+url.QueryEscape(str(s.Config["name"])), spec)
		c = s.inspect(job)
		if c == nil {
			fail(503, "container_create_pending")
		}
	}
	state := obj(c["State"])
	if n(c["RestartCount"]) >= 5 || (job["state"] == "starting" && s.Clock()-num(job["started"]) > 120) {
		job["state"] = "failed"
		s.save(job)
		s.Docker.Call("POST", "/containers/"+str(c["Id"])+"/stop?t=3", nil)
		return s.public(job, c)
	}
	if truth(state["Running"]) && obj(state["Health"])["Status"] == "healthy" {
		job["state"] = "ready"
		s.save(job)
	} else if !truth(state["Running"]) && !truth(state["Restarting"]) && ensure {
		job["state"] = "starting"
		job["started"] = s.Clock()
		s.save(job)
		s.Docker.Call("POST", "/containers/"+str(c["Id"])+"/start", nil)
	}
	return s.public(job, c)
}
func (s *Scheduler) public(job, c M) M {
	state := job["state"]
	if state != "failed" && state != "sleeping" && c != nil {
		status := obj(c["State"])
		state = "starting"
		if truth(status["Running"]) && obj(status["Health"])["Status"] == "healthy" {
			state = "ready"
		}
	}
	var id any
	if c != nil {
		id = c["Id"]
	}
	return M{"block_id": s.Config["block_id"], "state": state, "allocation": job["allocation"], "container_id": id}
}

type MultiScheduler struct {
	Config   M
	DB       *Database
	Docker   DockerAPI
	Dir      string
	Mu       sync.Mutex
	Services map[string]*Scheduler
}

func NewMultiScheduler(c M, d DockerAPI) *MultiScheduler {
	dir := str(c["database"])
	s := &MultiScheduler{Config: c, Dir: dir, DB: OpenDB(scopedDatabase(dir, "registry")), Docker: d, Services: map[string]*Scheduler{}}
	exec(s.DB, "CREATE TABLE IF NOT EXISTS registry(block TEXT PRIMARY KEY,port INTEGER NOT NULL)")
	return s
}
func (s *MultiScheduler) service(block string, port int64) *Scheduler {
	key := BlockKey(block)
	c := obj(clone(s.Config))
	c["database"] = scopedDatabase(s.Dir, "block_"+key)
	c["block_id"] = block
	// Defaults preserve existing deployments; isolated stacks must never reuse
	// another installation's container names or published-world volume.
	c["name"] = str(fallback(c, "container_prefix", "bsc-world-")) + key
	spec := obj(c["spec"])
	host := obj(spec["HostConfig"])
	host["PortBindings"] = M{"17937/udp": []any{M{"HostIp": "127.0.0.1", "HostPort": strconv.FormatInt(port, 10)}}}
	mounts := []any{}
	for _, m := range arr(host["Mounts"]) {
		if obj(m)["Target"] != "/run/secrets/block_config" && obj(m)["Target"] != "/worlds" {
			mounts = append(mounts, m)
		}
	}
	host["Mounts"] = append(mounts, M{"Type": "volume", "Source": str(fallback(c, "world_payload_volume", "bsc-block_world-payloads")), "Target": "/worlds", "ReadOnly": true})
	env := []any{}
	for _, v := range arr(spec["Env"]) {
		e := str(v)
		if !strings.HasPrefix(e, "BSC_BLOCK_ID=") && !strings.HasPrefix(e, "BSC_SERVER_SECRET=") && !strings.HasPrefix(e, "BSC_WORLD_PAYLOAD=") {
			env = append(env, v)
		}
	}
	spec["Env"] = append(env, "BSC_BLOCK_ID="+block, "BSC_SERVER_SECRET="+BlockSecret(str(c["block_secret"]), block), "BSC_WORLD_PAYLOAD=/worlds/"+key+".json")
	if old := s.Services[block]; old != nil {
		if equal(obj(obj(old.Config["spec"])["HostConfig"])["PortBindings"], host["PortBindings"]) {
			return old
		}
		old.Close()
	}
	v := NewScheduler(c, s.Docker)
	s.Services[block] = v
	return v
}
func (s *MultiScheduler) registry() map[string]int64 {
	rows, e := s.DB.Query("SELECT block,port FROM registry ORDER BY block")
	must(e)
	defer rows.Close()
	m := map[string]int64{}
	for rows.Next() {
		var b string
		var p int64
		must(rows.Scan(&b, &p))
		m[b] = p
	}
	must(rows.Err())
	return m
}
func (s *MultiScheduler) Status(block string, ensure bool) M {
	BlockKey(block)
	s.Mu.Lock()
	defer s.Mu.Unlock()
	registry := s.registry()
	port, exists := registry[block]
	if !exists && !ensure {
		return M{"block_id": block, "state": "sleeping"}
	}
	if ensure {
		busy := map[int64]bool{}
		for other, p := range registry {
			if other != block {
				state := s.service(other, p).Status(other, false)["state"]
				if state != "sleeping" && state != "failed" && state != "missing" {
					busy[p] = true
				}
			}
		}
		start, end := n(fallback(s.Config, "port_start", 17950)), n(fallback(s.Config, "port_end", 17957))
		if int64(len(busy)) >= end-start+1 {
			fail(503, "host_capacity")
		}
		if !exists || busy[port] {
			for p := start; p <= end; p++ {
				if !busy[p] {
					port = p
					break
				}
			}
		}
		exec(s.DB, "INSERT INTO registry VALUES(?,?) ON CONFLICT(block) DO UPDATE SET port=excluded.port", block, port)
	}
	result := s.service(block, port).Status(block, ensure)
	result["port"] = port
	result["host"] = "127.0.0.1"
	return result
}
func (s *MultiScheduler) Suspend(block, allocation string) M {
	s.Mu.Lock()
	defer s.Mu.Unlock()
	registry := s.registry()
	port, ok := registry[block]
	require(ok, "allocation_mismatch")
	return s.service(block, port).Suspend(block, allocation)
}
func (s *MultiScheduler) Reconcile() {
	s.Mu.Lock()
	registry := s.registry()
	s.Mu.Unlock()
	for b := range registry {
		quiet(func() { s.Status(b, false) })
	}
}
func (s *MultiScheduler) Close() {
	for _, v := range s.Services {
		v.Close()
	}
	s.DB.Close()
}
func quiet(fn func()) { defer func() { recover() }(); fn() }
