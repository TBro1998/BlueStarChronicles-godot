package backend

import (
	"net/http/httptest"
	"path/filepath"
	"testing"
)

// Preserve the retired Python field HTTP regression cases against the real Go handler.
func fieldHTTPFixture(t *testing.T) (*Admission, *Journal, M, M, *float64, func(string, M, string) (M, int)) {
	t.Helper()
	a, w, r, clock := admissionFixture(t)
	j := NewJournal(filepath.Join(t.TempDir(), "domain.sqlite3"))
	t.Cleanup(j.Close)
	j.Clock = a.Clock
	block := str(w["block_id"])
	j.Create(block, M{"scrap": 30})
	j.Command(block, "claim", M{"type": "claim", "owner": "owner"}, "owner", nil, nil, false)
	j.Command(block, "register", M{"type": "register", "resident": "alice"}, "owner", nil, nil, false)
	j.Command(block, "assign", M{"type": "assign", "resident": "alice", "work": "gather_scrap"}, "owner", nil, nil, false)
	a.Journal = j
	server := httptest.NewServer(&AdmissionService{Config: a.Config, Single: a, Journal: j})
	t.Cleanup(server.Close)
	d := M{"world": w, "generation": r["generation"], "writer": "writer", "command_id": "acquire", "layout": M{"origin": []any{0, 0}, "source": []any{3, 8}, "depot": []any{28, 8}, "terrain": w["heightfield"]}}
	post := func(action string, data M, secret string) (M, int) {
		t.Helper()
		result, status, err := request(server.Client(), "POST", server.URL+"/v1/internal/field/"+action, secret, data)
		if err != nil {
			t.Fatal(err)
		}
		return result, status
	}
	return a, j, w, d, clock, post
}
func TestFieldHTTPRouteFencing(t *testing.T) {
	a, _, _, d, clock, post := fieldHTTPFixture(t)
	secret := str(a.Config["server_secret"])
	if _, status := post("acquire", d, "client-token"); status != 403 {
		t.Fatal(status)
	}
	wrong := obj(clone(d))
	wrong["world"] = M{}
	if result, _ := post("acquire", wrong, secret); result["error"] != "world_mismatch" {
		t.Fatal(result)
	}
	wrong = obj(clone(d))
	wrong["generation"] = "old"
	if result, _ := post("acquire", wrong, secret); result["error"] != "generation_mismatch" {
		t.Fatal(result)
	}
	*clock += 21
	if result, _ := post("load", d, secret); result["error"] != "lease_expired" {
		t.Fatal(result)
	}
}
func TestFieldHTTPRetryDoesNotExtendLease(t *testing.T) {
	a, _, w, d, clock, post := fieldHTTPFixture(t)
	secret := str(a.Config["server_secret"])
	acquired, status := post("acquire", d, secret)
	if status != 200 || num(acquired["lease_remaining_seconds"]) != 15 {
		t.Fatal(acquired, status)
	}
	snapshot := obj(clone(obj(obj(acquired["state"])["field"])["snapshot"]))
	snapshot["stock"] = n(snapshot["stock"]) - 1
	snapshot["delivered"] = 1
	save := obj(clone(d))
	save["command_id"] = "save"
	save["revision"] = 0
	save["snapshot"] = snapshot
	if result, status := post("save", save, secret); status != 200 {
		t.Fatal(result, status)
	}
	*clock += 10
	replay, status := post("save", save, secret)
	if status != 200 || !truth(obj(replay["receipt"])["replayed"]) || num(replay["lease_remaining_seconds"]) != 5 || n(obj(obj(replay["state"])["inventory"])["scrap"]) != 1 {
		t.Fatal(replay, status)
	}
	wrong := obj(clone(save))
	wrong["snapshot"] = M{}
	if result, _ := post("save", wrong, secret); result["error"] != "command_id_conflict" {
		t.Fatal(result)
	}
	a.Register(M{"world": w, "ready": true}, secret)
	if result, _ := post("save", save, secret); result["error"] != "generation_mismatch" {
		t.Fatal(result)
	}
}
func TestFieldHTTPReleaseAndFallbackIdempotency(t *testing.T) {
	a, j, w, d, clock, post := fieldHTTPFixture(t)
	secret := str(a.Config["server_secret"])
	acquired, status := post("acquire", d, secret)
	if status != 200 {
		t.Fatal(acquired, status)
	}
	release := obj(clone(d))
	release["command_id"] = "release"
	release["revision"] = 0
	release["snapshot"] = obj(obj(acquired["state"])["field"])["snapshot"]
	if result, status := post("release", release, secret); status != 200 {
		t.Fatal(result, status)
	}
	if result, _ := post("release", release, secret); !truth(obj(result["receipt"])["replayed"]) {
		t.Fatal(result)
	}
	state := obj(j.Read(str(w["block_id"]))["state"])
	if has(state, "field") || n(obj(state["resources"])["scrap"]) != 30 {
		t.Fatal(state)
	}
	d["command_id"] = "acquire2"
	if result, status := post("acquire", d, secret); status != 200 {
		t.Fatal(result, status)
	}
	*clock += 16
	d["command_id"] = "fallback"
	if result, status := post("fallback", d, secret); status != 200 || has(obj(result["state"]), "field") {
		t.Fatal(result, status)
	}
	if result, _ := post("fallback", d, secret); !truth(obj(result["receipt"])["replayed"]) {
		t.Fatal(result)
	}
}
