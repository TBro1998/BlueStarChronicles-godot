package backend

import (
	"fmt"
	"sync"
	"testing"
)

func campaignFixture(t *testing.T) (*Journal, string, M, *float64) {
	t.Helper()
	j, b, acquire, clock := fieldFixture(t)
	j.EnableCampaign(b)
	acquire["online"] = true
	j.FieldCommand(b, "online-m7", acquire)
	return j, b, acquire, clock
}
func TestCampaignActiveBlockRejectsRetiredMenuCommands(t *testing.T) {
	j, b, _, clock := campaignFixture(t)
	home := "grid-v1/6032/2424"
	j.Create(home, M{"scrap": 100})
	j.EnableExpedition(home)
	j.Command(home, "bob-home", M{"type": "deploy_ship", "actor": "bob"}, "bob", nil, nil, false)
	j.CampaignArrive(home, "bob", "01234567890123456789012345678901aa")
	*clock += 120
	service := &AdmissionService{Journal: j, Single: &Admission{Identity: func(token string) string { return token }}}
	j.EnableExpedition(b)
	before := j.Read(b)
	for _, kind := range []string{"establish_outpost", "load_scrap", "unload_scrap"} {
		reject(t, "menu_command_removed", func() { service.Domain(b, M{"command_id": kind, "command": M{"type": kind}}, "bob", true) })
		reject(t, "menu_command_removed", func() { j.Command(b, kind, M{"type": kind, "actor": "bob"}, "bob", nil, nil, false) })
	}
	if !equal(before, j.Read(b)) {
		t.Fatal("retired commands changed state")
	}
	j.Replay(b, false)
}

func TestCampaignCapacityAndDeliveryCounters(t *testing.T) {
	j, b, _, _ := campaignFixture(t)
	for i := 0; i < 15; i++ {
		id := fmt.Sprint("captain-", i)
		j.Command(b, id, M{"type": "deploy_ship", "actor": id}, id, nil, nil, false)
	}
	cells := map[string]bool{}
	for _, value := range obj(obj(obj(j.Read(b)["state"])["campaign"])["assets"]) {
		cell := canonical(obj(value)["cell"])
		if cells[cell] {
			t.Fatal("duplicate base cell", cell)
		}
		cells[cell] = true
	}
	reject(t, "asset_capacity", func() {
		j.Command(b, "overflow", M{"type": "deploy_ship", "actor": "overflow"}, "overflow", nil, nil, false)
	})
	s := obj(j.Read(b)["state"])
	f := obj(s["field"])
	snapshot := obj(clone(f["snapshot"]))
	snapshot["stock"] = n(snapshot["stock"]) - 1
	snapshot["delivered"] = 1
	snapshot["delivered_by"] = M{"worker": 1}
	j.FieldCommand(b, "delivery", M{"type": "field_save", "generation": "gen", "writer": "writer", "revision": f["revision"], "snapshot": snapshot})
	delete(obj(snapshot["delivered_by"]), "worker")
	reject(t, "delivery_reversal", func() {
		j.FieldCommand(b, "erase-delivery", M{"type": "field_save", "generation": "gen", "writer": "writer", "revision": n(f["revision"]) + 1, "snapshot": snapshot})
	})
	j.Replay(b, false)
}

func TestCampaignSleepPendingGoodsAndLegacyReplay(t *testing.T) {
	j, b, acquire, clock := campaignFixture(t)
	s := obj(j.Read(b)["state"])
	f := obj(s["field"])
	snapshot := obj(clone(f["snapshot"]))
	snapshot["stock"] = n(snapshot["stock"]) - 1
	obj(obj(snapshot["units"])["worker"])["reserved"] = true
	j.FieldCommand(b, "sleep", M{"type": "field_sleep", "generation": "gen", "writer": "writer", "revision": f["revision"], "snapshot": snapshot})
	*clock += 60
	j.CatchUp(b, nil)
	if n(campaignInventory(obj(j.Read(b)["state"]), "alice")["scrap"]) != 1 {
		t.Fatal("sleep cargo lost")
	}
	*clock += 60
	j.CatchUp(b, nil)
	if n(campaignInventory(obj(j.Read(b)["state"]), "alice")["scrap"]) != 1 {
		t.Fatal("sleep cargo duplicated")
	}
	j.FieldCommand(b, "wake", acquire)
	j.Replay(b, false)
	second := "grid-v1/6030/2424"
	j.Create(second, M{"scrap": 100})
	j.Command(second, "legacy-claim", M{"type": "claim", "owner": "alice"}, "alice", nil, nil, false)
	j.EnableCampaign(second)
	if j.CampaignProfile("alice")["ship_block"] != b || obj(obj(obj(obj(j.Read(second)["state"])["campaign"])["assets"])["alice"])["kind"] != "outpost" {
		t.Fatal("legacy second colony created another main ship")
	}
	j.Replay(second, false)
}

func TestCampaignHTTPIdentityFencesAndRepeatedRaidReceipt(t *testing.T) {
	a, j, w, d, _, post := fieldHTTPFixture(t)
	b, secret := str(w["block_id"]), str(a.Config["server_secret"])
	j.EnableCampaign(b)
	d["online"] = true
	if r, c := post("acquire", d, secret); c != 200 {
		t.Fatal(r)
	}
	for i, id := range []string{"owner", "visitor"} {
		exec(a.DB, "INSERT INTO admitted(generation,player,peer,epoch,active) VALUES(?,?,?,?,1)", d["generation"], id, 42+i, 1)
	}
	start := obj(clone(d))
	start["command_id"] = "m7-start"
	start["actor"] = "owner"
	start["peer"] = 42
	start["epoch"] = 1
	start["industry_revision"] = 0
	start["cell"] = []any{3, 8}
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if r, c := post("industry_start", start, secret); c != 200 {
				t.Error(r, c)
			}
		}()
	}
	wg.Wait()
	if n(obj(obj(obj(j.Read(b)["state"])["industry"])["defense"])["round"]) != 1 {
		t.Fatal("duplicate round")
	}
	for _, tc := range []struct {
		action, want string
		extra        M
	}{
		{"industry_shoot", "active_session_required", M{"actor": "owner", "peer": 43}},
		{"industry_shoot", "field_writer_fenced", M{"writer": "stale"}},
		{"industry_heal", "active_target_required", M{"target": "offline"}},
		{"industry_start", "asset_required", M{"actor": "visitor", "peer": 43}},
		{"industry_crop", "farm_required", M{"building": "missing", "target": "herbs"}},
	} {
		command := obj(clone(start))
		command["command_id"] = tc.want
		command["industry_revision"] = 1
		for k, v := range tc.extra {
			command[k] = v
		}
		before := j.Read(b)
		if r, _ := post(tc.action, command, secret); r["error"] != tc.want {
			t.Fatalf("%s: %v", tc.want, r)
		}
		if !equal(before, j.Read(b)) {
			t.Fatal("rejected HTTP changed state")
		}
	}
	j.Replay(b, false)
}

func TestLegacyCampaignIndependentAssetsAndCrossBlockShip(t *testing.T) {
	j, b, _, _ := campaignFixture(t)
	second := "grid-v1/6030/2424"
	j.Create(second, M{"scrap": 100})
	j.EnableCampaign(second)
	cmd := func(block, id, kind, actor string) {
		t.Helper()
		// Historical oracle fixture only; public menu commands are now rejected.
		j.Command(block, id, M{"type": kind, "actor": actor}, actor, nil, nil, retiredMenuCommand(kind))
	}
	cmd(second, "ship-bob", "deploy_ship", "bob")
	cmd(b, "outpost-bob", "establish_outpost", "bob")
	s := obj(j.Read(b)["state"])
	if has(s, "owner") || len(obj(obj(s["campaign"])["assets"])) != 2 {
		t.Fatal(s)
	}
	reject(t, "ship_already_deployed", func() { cmd(b, "duplicate-ship", "deploy_ship", "bob") })
	reject(t, "asset_owner_required", func() {
		j.FieldCommand(b, "steal-task", M{"type": "field_task", "generation": "gen", "writer": "writer", "actor": "bob", "resident": "r1", "task_revision": 0, "work": nil})
	})
	if j.CampaignProfile("bob")["ship_block"] != second {
		t.Fatal("ship moved")
	}
	cmd(b, "ship-carol", "deploy_ship", "carol")
	if len(obj(obj(obj(j.Read(b)["state"])["campaign"])["assets"])) != 3 {
		t.Fatal("multiple ships rejected")
	}
	j.Replay(b, false)
	j.Replay(second, false)
}
func TestCampaignAgricultureMedicineRepeatsEscapeAndRecovery(t *testing.T) {
	j, b, acquire, clock := campaignFixture(t)
	sequence := 0
	state := func() M { return obj(j.Read(b)["state"]) }
	call := func(kind string, extra M) M {
		t.Helper()
		sequence++
		f := obj(state()["field"])
		if kind != "save" {
			j.FieldCommand(b, fmt.Sprint("save-", sequence), M{"type": "field_save", "generation": "gen", "writer": "writer", "revision": f["revision"], "snapshot": f["snapshot"]})
		}
		cmd := M{"type": "field_" + kind, "generation": "gen", "writer": "writer", "actor": "alice", "industry_revision": obj(state()["industry"])["revision"], "build_revision": obj(state()["construction"])["revision"]}
		if cmd["build_revision"] == nil {
			cmd["build_revision"] = 0
		}
		for k, v := range extra {
			cmd[k] = v
		}
		j.FieldCommand(b, fmt.Sprint("command-", sequence), cmd)
		return state()
	}
	// Real conserved salvage funds the three buildings.
	f := obj(state()["field"])
	snapshot := obj(clone(f["snapshot"]))
	snapshot["stock"] = 0
	snapshot["delivered"] = 12
	snapshot["delivered_by"] = M{"worker": 12}
	call("save", M{"revision": f["revision"], "snapshot": snapshot})
	for i, kind := range []string{"farm", "hospital", "scrap_store"} {
		call("build_plan", M{"building": kind, "building_type": kind, "cell": []any{5 + i*6, 8}, "height": 0, "rotation": 0})
		for step := 0; step < 5; step++ {
			*clock += 2
			call("build_step", M{"building": kind})
		}
	}
	call("industry_produce", M{"building": "farm"})
	call("industry_crop", M{"building": "farm", "target": "fruit"})
	*clock += 10
	call("industry_produce", M{"building": "farm"})
	call("industry_crop", M{"building": "farm", "target": "herbs"})
	for i := 0; i < 4; i++ {
		*clock += 10
		call("industry_produce", M{"building": "farm"})
	}
	call("industry_produce", M{"building": "hospital"})
	*clock += 10
	call("industry_produce", M{"building": "hospital"})
	inv := campaignInventory(state(), "alice")
	if n(inv["wheat"]) != 1 || n(inv["fruit"]) != 1 || n(inv["herbs"]) != 0 || n(inv["medicine"]) != 2 {
		t.Fatal(inv)
	}
	for i := 0; i < 4; i++ {
		*clock++
		call("industry_attack_player", M{"target": "bob"})
	}
	if j.CampaignProfile("bob")["life"] != "downed" {
		t.Fatal("zero must be downed")
	}
	before := j.Read(b)
	reject(t, "player_incapacitated", func() {
		j.Command(b, "downed-deploy", M{"type": "deploy_ship", "actor": "bob"}, "bob", nil, nil, false)
	})
	reject(t, "player_incapacitated", func() {
		j.FieldCommand(b, "downed-self-heal", M{"type": "field_industry_heal", "generation": "gen", "writer": "writer", "actor": "bob", "target": "bob", "industry_revision": obj(state()["industry"])["revision"]})
	})
	if !equal(before, j.Read(b)) {
		t.Fatal("rejection changed state")
	}
	call("industry_take_medicine", M{})
	call("industry_revive", M{"target": "bob"})
	if n(j.CampaignProfile("bob")["health"]) != 50 || n(campaignInventory(state(), "alice")["medicine"]) != 1 {
		t.Fatal(state())
	}
	for round := 0; round < 2; round++ {
		call("industry_start", M{"cell": []any{3, 8}})
		for shot := 0; shot < 4; shot++ {
			*clock++
			call("industry_shoot", M{})
		}
		if obj(obj(state()["industry"])["defense"])["status"] != "won" {
			t.Fatal("raid not won")
		}
		*clock += 10
	}
	if n(obj(state()["industry"])["defense_rewards"]) != 4 {
		t.Fatal("reward repeated or missing")
	}
	for shot := 0; shot < 12; shot++ {
		*clock++
		call("industry_attack_base", M{"actor": "bob", "target": "alice"})
	}
	if j.CampaignProfile("alice")["ship_status"] != "escaping" {
		t.Fatal("ship did not escape")
	}
	second := "grid-v1/6031/2424"
	j.Create(second, M{"scrap": 100})
	j.EnableCampaign(second)
	reject(t, "choose_new_ship_block", func() {
		j.Command(b, "bad-redeploy", M{"type": "deploy_ship", "actor": "alice"}, "alice", nil, nil, false)
	})
	j.Command(second, "redeploy", M{"type": "deploy_ship", "actor": "alice"}, "alice", nil, nil, false)
	if j.CampaignProfile("alice")["ship_block"] != second {
		t.Fatal("global ship lost")
	}
	// Leaving the block cannot heal a downed/dead character.
	for i := 0; i < 4; i++ {
		*clock++
		call("industry_attack_player", M{"actor": "bob", "target": "alice"})
	}
	call("industry_die", M{})
	j.CampaignArrive(second, "alice", "0123456789abcdef0123456789abcdef")
	if j.CampaignProfile("alice")["life"] != "dead" {
		t.Fatal("transfer healed player")
	}
	a := obj(clone(acquire))
	a["world"] = clone(acquire["world"])
	j.FieldCommand(second, "wake-new", a)
	sf := obj(obj(j.Read(second)["state"])["field"])
	j.FieldCommand(second, "respawn", M{"type": "field_industry_respawn", "generation": sf["generation"], "writer": sf["writer"], "actor": "alice", "industry_revision": 0})
	if n(j.CampaignProfile("alice")["health"]) != 100 || n(j.CampaignProfile("alice")["respawns"]) != 1 {
		t.Fatal("respawn failed")
	}
	// An unrelated old-block save must not overwrite the newer global life/ship.
	call("save", M{"revision": obj(state()["field"])["revision"], "snapshot": obj(state()["field"])["snapshot"]})
	if j.CampaignProfile("alice")["ship_block"] != second || j.CampaignProfile("alice")["life"] != "alive" {
		t.Fatal("stale block overwrote global profile")
	}
	j.Replay(b, false)
	j.Replay(second, false)
	path := testDatabase(t)
	cloneTestDatabase(t, j.DB, path)
	reopened := NewJournal(path)
	defer reopened.Close()
	if !equal(j.CampaignProfile("alice"), reopened.CampaignProfile("alice")) {
		t.Fatal("global profile not persisted")
	}
	reopened.Replay(b, false)
	reopened.Replay(second, false)
}
