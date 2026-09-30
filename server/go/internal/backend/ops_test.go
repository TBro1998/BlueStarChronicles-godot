package backend

import "testing"

func TestOperatorDrainGuard(t *testing.T) {
	a, w, r, _ := admissionFixture(t)
	secret := str(a.Config["server_secret"])
	member := a.Redeem(redeemData(issue(a, w, "alice"), r, w, 42), secret)
	count, err := ActiveCount(str(a.Config["database"]), false)
	if err != nil || count != 1 {
		t.Fatal(count, err)
	}
	a.Release(member, secret)
	count, err = ActiveCount(str(a.Config["database"]), false)
	if err != nil || count != 0 {
		t.Fatal(count, err)
	}
}

func TestVehicleFixtureTopsUpSleepingAssetsAndReplays(t *testing.T) {
	path := testDatabase(t)
	j := NewJournal(path)
	t.Cleanup(j.Close)
	b := "grid-v1/3017/1212"
	j.Create(b, M{"scrap": 100})
	j.EnableExpedition(b)
	for _, id := range []string{"alice", "bob"} {
		j.Command(b, "ship-"+id, M{"type": "deploy_ship", "actor": id}, id, nil, nil, false)
	}
	before := obj(j.Read(b)["state"])
	if err := SeedVehicleFixture(path, b, 3, 200, 60); err == nil || err.Error() != "fixture_assets_mismatch" {
		t.Fatal("seeded with the wrong asset count", err)
	}
	if !equal(before, obj(j.Read(b)["state"])) {
		t.Fatal("a refused fixture changed state")
	}
	if err := SeedVehicleFixture(path, b, 2, 200, 60); err != nil {
		t.Fatal(err)
	}
	after := obj(j.Read(b)["state"])
	campaign := obj(after["campaign"])
	for _, id := range []string{"alice", "bob"} {
		inv := obj(obj(obj(campaign["assets"])[id])["inventory"])
		if n(inv["scrap"]) != 212 || n(inv["alloy"]) != 60 {
			t.Fatal("inventory not topped up", id, inv)
		}
	}
	if n(campaign["issued_scrap"]) != n(obj(before["campaign"])["issued_scrap"])+2*(200+2*60) {
		t.Fatal("grant missing from issued_scrap", campaign["issued_scrap"])
	}
	// Buildings and vehicles still come from gameplay commands.
	if !equal(after["construction"], before["construction"]) || !equal(after["industry"], before["industry"]) {
		t.Fatal("fixture wrote gameplay state")
	}
	j.Replay(b, false)
}

func TestVehicleFixtureRefusesAnOccupiedBlock(t *testing.T) {
	j, b, _, _ := campaignFixture(t)
	j.Command(b, "ship-bob", M{"type": "deploy_ship", "actor": "bob"}, "bob", nil, nil, false)
	before := j.Read(b)
	if err := SeedVehicleFixture(j.DB.DSN, b, 1, 10, 0); err == nil || err.Error() != "fixture_block_active" {
		t.Fatal("seeded a block with a live field writer", err)
	}
	if !equal(before, j.Read(b)) {
		t.Fatal("a refused fixture changed state")
	}
}
