package backend

import (
	"net/http/httptest"
	"strings"
	"testing"
)

func TestNormalColonyEntryPermissions(t *testing.T) {
	c := M{"database": testDatabase(t), "server_secret": strings.Repeat("s", 32), "host": "127.0.0.1", "game_host": "127.0.0.1", "game_port": 17937, "multi_block": true}
	s := NewAdmissionService(c)
	defer s.Close()
	s.Single.Identity = func(token string) string { return token }
	block := "grid-v1/3014/1212"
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
	arrive := func(actor string) {
		s.Journal.CampaignArrive(block, actor, strings.Repeat(actor, 40))
	}
	state, code := post("read", "owner", M{})
	if code != 200 || len(obj(obj(obj(state["state"])["campaign"])["assets"])) != 0 {
		t.Fatal("reading a block must not grant an asset", state, code)
	}
	if b, err := post("command", "owner", M{"command_id": "removed-claim", "command": M{"type": "claim"}}); err != 409 || b["error"] != "block_claim_removed" {
		t.Fatal(b, err)
	}
	// Arriving at a block is what admits a player and what grants their first
	// ship. There is no registration command and no ownership gate.
	state, code = post("read", "owner", M{})
	if code != 200 || !truth(state["can_deploy_ship"]) || truth(state["can_manage"]) || has(state, "can_claim") {
		t.Fatal(state, code)
	}
	if b, err := post("command", "owner", M{"command_id": "removed-register", "command": M{"type": "register", "resident": "worker"}}); err != 409 || b["error"] != "command_forbidden" {
		t.Fatal(b, err)
	}
	for _, actor := range []string{"owner", "visitor"} {
		arrive(actor)
	}
	state, code = post("read", "owner", M{})
	if code != 200 || !truth(state["can_manage"]) {
		t.Fatal("arriving must deploy exactly one base", state, code)
	}
	assets := obj(campaignOf(block, s)["assets"])
	if len(assets) != 2 {
		t.Fatal("each arriving player gets their own ship", assets)
	}
	s.Journal.Replay(block, false)
}

// The one-active-ship rule survives arrival-driven deployment, so a player who
// already flies a ship does not accumulate a second one by travelling.
func TestArrivalDeploysShipOnlyOnce(t *testing.T) {
	j, home, _, _ := fieldFixture(t)
	j.EnableExpedition(home)
	target := "grid-v1/3009/1214"
	j.Create(target, M{"scrap": 100})
	j.EnableExpedition(target)
	// The fixture's own player already holds the ship at home.
	j.CampaignArrive(target, "alice", strings.Repeat("a", 40))
	if profile := j.CampaignProfile("alice"); profile["ship_block"] != home || profile["ship_status"] != "active" {
		t.Fatal("travelling must not move or duplicate the existing ship", profile)
	}
	if len(obj(obj(obj(j.Read(target)["state"])["campaign"])["assets"])) != 0 {
		t.Fatal("no second ship may be granted in the target block")
	}
	// A player who owns nothing receives exactly one ship where they arrive.
	j.CampaignArrive(target, "bob", strings.Repeat("b", 40))
	profile := j.CampaignProfile("bob")
	if profile["ship_block"] != target || profile["ship_status"] != "active" {
		t.Fatal("a shipless player must be given one on arrival", profile)
	}
	if len(obj(obj(obj(j.Read(target)["state"])["campaign"])["assets"])) != 1 {
		t.Fatal("exactly one ship per arriving shipless player")
	}
	j.Replay(target, false)
}

func campaignOf(block string, s *AdmissionService) M {
	return obj(obj(s.Journal.Read(block)["state"])["campaign"])
}