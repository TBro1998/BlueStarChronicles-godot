package backend

import (
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
)

func TestNormalColonyEntryPermissions(t *testing.T) {
	c := M{"database": filepath.Join(t.TempDir(), "root.sqlite"), "server_secret": strings.Repeat("s", 32), "host": "127.0.0.1", "game_host": "127.0.0.1", "game_port": 17937, "multi_block": true}
	s := NewAdmissionService(c)
	defer s.Close()
	s.Single.Identity = func(token string) string { return token }
	block := "grid-v1/6029/2424"
	s.Journal.Create(block, M{"scrap": 30})
	server := httptest.NewServer(s)
	defer server.Close()
	post := func(action, actor string, data M) (M, int) {
		result, code, err := request(server.Client(), "POST", server.URL+"/b/"+block+"/v1/domain/"+action, actor, data)
		if err != nil {
			t.Fatal(err)
		}
		return result, code
	}
	state, code := post("read", "owner", M{})
	if code != 200 || !truth(state["can_deploy_ship"]) || truth(state["can_manage"]) {
		t.Fatal(state, code)
	}
	if b, err := post("command", "owner", M{"command_id": "removed-claim", "command": M{"type": "claim"}}); err != 409 || b["error"] != "block_claim_removed" {
		t.Fatal(b, err)
	}
	claim := M{"command_id": "ship", "command": M{"type": "deploy_ship"}}
	for i := 0; i < 2; i++ {
		if r, c := post("command", "owner", claim); c != 200 {
			t.Fatal(r, c)
		}
	}
	if r, c := post("command", "visitor", claim); c != 409 || r["error"] != "command_id_conflict" {
		t.Fatal(r, c)
	}
	state, code = post("read", "visitor", M{})
	if code != 200 || !truth(state["can_deploy_ship"]) || truth(state["can_manage"]) || has(state, "can_claim") {
		t.Fatal(state, code)
	}
	reg := M{"command_id": "register", "command": M{"type": "register", "resident": "worker"}}
	if r, c := post("command", "visitor", reg); c != 409 || r["error"] != "asset_required" {
		t.Fatal(r, c)
	}
	for i := 0; i < 2; i++ {
		if r, c := post("command", "owner", reg); c != 200 {
			t.Fatal(r, c)
		}
	}
	state, code = post("read", "owner", M{})
	if code != 200 || !truth(state["can_manage"]) || len(obj(obj(state["state"])["residents"])) != 1 {
		t.Fatal(state, code)
	}
	s.Journal.Replay(block, false)
}
