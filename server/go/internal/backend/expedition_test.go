package backend

import (
	"fmt"
	"sync"
	"testing"
)

// Frozen historical oracle: preserve replay of saves created before menu removal.
func TestLegacyExpeditionCargoOutpostEscapeAndColdReplay(t *testing.T) {
	path := testDatabase(t)
	j := NewJournal(path)
	defer func() { j.Close() }()
	a, b, c := "grid-v1/6030/2424", "grid-v1/6031/2424", "grid-v1/6032/2424"
	for _, block := range []string{a, b, c} {
		j.Create(block, M{"scrap": 100})
		j.EnableExpedition(block)
	}
	command := func(block, id, kind, actor string) M {
		return j.Command(block, id, M{"type": kind, "actor": actor}, actor, nil, nil, retiredMenuCommand(kind))
	}
	arrival := 0
	arrive := func(block, actor string) { arrival++; j.CampaignArrive(block, actor, fmt.Sprintf("%032d", arrival)) }
	command(a, "ship-a", "deploy_ship", "alice")
	command(b, "ship-b", "deploy_ship", "bob")
	reject(t, "cargo_at_current_block", func() { command(a, "remote", "load_scrap", "alice") })
	arrive(a, "alice")
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() { defer wg.Done(); command(a, "cargo", "load_scrap", "alice") }()
	}
	wg.Wait()
	if n(obj(j.CampaignProfile("alice")["items"])["scrap"]) != 4 {
		t.Fatal("duplicated cargo")
	}
	arrive(b, "alice")
	command(b, "outpost", "establish_outpost", "alice")
	command(b, "outpost", "establish_outpost", "alice")
	inv := campaignInventory(obj(j.Read(b)["state"]), "alice")
	if n(inv["scrap"]) != 0 || n(inv["food"]) != 0 {
		t.Fatal("outpost issued free supplies", inv)
	}
	reject(t, "cargo_required", func() { command(c, "free", "establish_outpost", "alice") })
	reject(t, "cargo_at_current_block", func() { command(a, "remote-again", "load_scrap", "alice") })
	arrive(a, "alice")
	command(a, "cargo2", "load_scrap", "alice")
	arrive(b, "alice")
	command(b, "unload", "unload_scrap", "alice")
	if n(campaignInventory(obj(j.Read(b)["state"]), "alice")["scrap"]) != 4 {
		t.Fatal("cargo lost")
	}
	// Real damage reducer under a fenced field lease; no profile or inventory writes.
	_, _, acquire, _ := fieldFixture(t)
	acquire["online"] = true
	j.FieldCommand(a, "acquire", acquire)
	for i := 0; i < 12; i++ {
		// Different shooters avoid relying on elapsed wall time for weapon cooldown.
		actor := fmt.Sprint("attacker-", i)
		s := obj(j.Read(a)["state"])
		j.FieldCommand(a, fmt.Sprint("hit-", i), M{"type": "field_industry_attack_base", "actor": actor, "target": "alice", "generation": "gen", "writer": "writer", "industry_revision": obj(s["industry"])["revision"]})
	}
	if j.CampaignProfile("alice")["ship_status"] != "escaping" {
		t.Fatal("ship did not escape")
	}
	industry := func(kind, actor, target string) {
		s := obj(j.Read(a)["state"])
		j.FieldCommand(a, "life-"+kind+actor, M{"type": "field_industry_" + kind, "actor": actor, "target": target, "generation": "gen", "writer": "writer", "industry_revision": obj(s["industry"])["revision"]})
	}
	for i := 0; i < 4; i++ {
		industry("attack_player", fmt.Sprint("pvp-", i), "alice")
	}
	reject(t, "player_incapacitated", func() { command(c, "downed-rebuild", "deploy_ship", "alice") })
	arrive(b, "alice")
	if j.CampaignProfile("alice")["life"] != "downed" {
		t.Fatal("travel healed downed player")
	}
	industry("die", "alice", "")
	arrive(c, "alice")
	if j.CampaignProfile("alice")["life"] != "dead" {
		t.Fatal("travel resurrected dead player")
	}
	reject(t, "choose_new_ship_block", func() { command(a, "same-block", "deploy_ship", "alice") })
	command(c, "rebuild", "deploy_ship", "alice")
	command(c, "rebuild", "deploy_ship", "alice")
	if j.CampaignProfile("alice")["life"] != "dead" || n(j.CampaignProfile("alice")["health"]) != 0 {
		t.Fatal("rebuild healed dead player")
	}
	j.FieldCommand(c, "acquire-new", acquire)
	j.FieldCommand(c, "respawn", M{"type": "field_industry_respawn", "actor": "alice", "generation": "gen", "writer": "writer", "industry_revision": 0})
	arrive(a, "alice")
	if n(j.CampaignProfile("alice")["respawns"]) != 1 || n(j.CampaignProfile("alice")["health"]) != 100 || j.CampaignProfile("alice")["ship_block"] != c {
		t.Fatal("old block overwrote respawn")
	}

	if n(j.CampaignProfile("alice")["ship_supply_grants"]) != 2 {
		t.Fatal("duplicated reconstruction supplies")
	}
	if n(campaignInventory(obj(j.Read(b)["state"]), "alice")["scrap"]) != 4 {
		t.Fatal("old outpost inventory changed")
	}
	reject(t, "ship_already_deployed", func() { command(a, "third-ship", "deploy_ship", "alice") })
	before := j.ExpeditionOverview("alice")
	if len(arr(before["assets"])) != 3 {
		t.Fatal(before)
	}
	for _, block := range []string{a, b, c} {
		j.Replay(block, false)
	}
	j.Close()
	j = NewJournal(path)
	if !equal(before, j.ExpeditionOverview("alice")) {
		t.Fatal("cold recovery changed identity or assets")
	}
	for _, block := range []string{a, b, c} {
		j.Replay(block, false)
	}
}

func TestExpeditionMigrationPreservesM7Events(t *testing.T) {
	j, b, _, _ := campaignFixture(t)
	j.Command(b, "legacy-ship", M{"type": "deploy_ship", "actor": "bob"}, "bob", nil, nil, false)
	old := j.Replay(b, false)
	j.EnableExpedition(b)
	j.EnableExpedition(b)
	if n(j.Read(b)["sequence"]) != n(old["sequence"])+1 {
		t.Fatal("migration duplicated")
	}
	j.Replay(b, false)
}
