package backend

import (
	"path/filepath"
	"strings"
	"testing"
)

func TestDeploymentListenerPolicy(t *testing.T) {
	base := M{"server_secret": strings.Repeat("s", 48), "host": "127.0.0.1"}
	if ValidateDeployment(base) != "127.0.0.1" {
		t.Fatal("loopback listener changed")
	}
	private := M{"server_secret": base["server_secret"], "deployment": "docker-private", "host": "0.0.0.0", "nakama_url": "http://nakama:7350", "game_host": "127.0.0.1"}
	if ValidateDeployment(private) != "0.0.0.0" {
		t.Fatal("private listener changed")
	}
	cases := []M{{"host": "0.0.0.0"}, {"deployment": "docker-private", "host": "127.0.0.1"}, {"deployment": "docker-private", "host": "0.0.0.0", "nakama_url": "https://example.com"}, {"deployment": "docker-private", "host": "0.0.0.0", "nakama_url": "http://nakama:7350", "game_host": "0.0.0.0"}, {"server_secret": ""}}
	for _, extra := range cases {
		t.Run(canonical(extra), func(t *testing.T) {
			config := obj(clone(base))
			for k, v := range extra {
				config[k] = v
			}
			defer func() {
				if recover() == nil {
					t.Error("unsafe deployment accepted")
				}
			}()
			ValidateDeployment(config)
		})
	}
}

func TestSeedFieldFixtureRefusesExistingState(t *testing.T) {
	path := filepath.Join(t.TempDir(), "fixture", "domain.sqlite3")
	block := "grid-v1/6029/2424"
	if err := SeedFieldFixture(path, block); err != nil {
		t.Fatal(err)
	}
	j := NewJournal(path)
	before := j.Replay(block, false)
	state := obj(before["state"])
	if state["owner"] != "test-owner" || len(obj(state["residents"])) != 3 || n(obj(state["resources"])["scrap"]) != 100 {
		t.Fatal(state)
	}
	for _, resident := range obj(state["residents"]) {
		if obj(resident)["work"] != "gather_scrap" {
			t.Fatal(resident)
		}
	}
	j.Close()
	if err := SeedFieldFixture(path, block); err == nil {
		t.Fatal("fixture overwrote existing database")
	}
	j = NewJournal(path)
	defer j.Close()
	if !equal(before, j.Replay(block, false)) {
		t.Fatal("refused seed changed database")
	}
}
