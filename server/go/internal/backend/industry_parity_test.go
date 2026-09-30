package backend

import (
	"fmt"
	"os"
	"testing"
)

func TestExportIndustryParity(t *testing.T) {
	vectors := []any{}
	actions := []string{"configure", "pickup", "process", "deliver", "heal", "revive", "start", "tick", "shoot", "crop", "produce", "take_medicine", "die", "respawn", "repair", "attack_player", "attack_base", "execute", "invalid"}
	record := func(s, cmd M) {
		v := M{"state": clone(s), "command": clone(cmd)}
		defer func() {
			if p := recover(); p != nil {
				f, ok := p.(Fault)
				if !ok {
					panic(p)
				}
				v["error"] = f.Code
			}
			vectors = append(vectors, v)
		}()
		v["result"] = Apply(s, cmd)
	}
	for _, modern := range []bool{false, true} {
		for variant := 0; variant < 32; variant++ {
			s := initial(1000, M{"scrap": 100})
			s["owner"] = "alice"
			s["residents"] = M{"worker": M{"owner": "alice"}}
			s["inventory"] = M{"scrap": 10, "alloy": 4, "herbs": 4, "medicine": 2, "wheat": 0, "food": 0, "grain": 0, "parts": 0}
			units := M{"worker": M{"health": 100, "cargo": 0, "reserved": false}}
			s["field"] = M{"online": true, "generation": "gen", "writer": "writer", "lease_until": 2000, "world": M{}, "layout": M{}, "snapshot": M{"units": units}}
			buildings := M{}
			for _, kind := range []string{"scrap_store", "farm", "hospital"} {
				buildings[kind] = M{"type": kind, "owner": "alice", "status": "completed", "crop": "wheat", "last_production": 900}
			}
			s["construction"] = M{"buildings": buildings}
			s["industry"] = M{"schema": 1, "revision": 0, "order": M{"building": "scrap_store", "resident": "worker", "enabled": true, "phase": "idle", "progress": 0, "last_step": 900}, "defense": M{"status": "ready", "health": 100, "cell": []any{10, 10}, "steps": 0, "last_step": 900}, "players": M{"alice": M{"health": 50, "last_shot": 900}, "bob": M{"health": 0, "last_shot": 900}}}
			if modern {
				migrateCampaign(s, "grid-v1/3014/1212")
				p := campaignPlayer(s, "alice")
				p["items"] = M{"medicine": 2}
				p["ship_status"] = "active"
				campaignPlayer(s, "bob")["life"] = "downed"
				obj(obj(s["industry"])["order"])["owner"] = "alice"
				obj(obj(s["industry"])["defense"])["base"] = "alice"
				obj(obj(s["campaign"])["assets"])["bob"] = M{"kind": "outpost", "status": "active", "health": 200, "shield": 100, "inventory": M{}}
			}
			m := obj(s["industry"])
			// Historical damage oracle assumes a usable firearm. New equipment
			// permissions have their own tests; seed a carried gun on both sides.
			obj(obj(m["players"])["alice"])["backpack"] = M{"schema": 1, "items": M{"gun": 1}, "slots": []any{"gun", "", "", "", "", "", "", "", "", ""}, "selected": 0}
			order := obj(m["order"])
			defense := obj(m["defense"])
			inv := obj(s["inventory"])
			if modern {
				inv = campaignInventory(s, "alice")
			}
			switch variant {
			case 1:
				order["phase"] = "input"
			case 2:
				order["phase"] = "input"
				order["progress"] = 2
			case 3:
				order["phase"] = "output"
			case 4:
				defense["status"] = "active"
			case 5:
				defense["status"] = "active"
				defense["health"] = 25
			case 6:
				defense["status"] = "active"
				defense["steps"] = 89
			case 7:
				inv["scrap"] = 0
			case 8:
				inv["alloy"] = 20
			case 9:
				inv["alloy"] = 0
			case 10:
				obj(units["worker"])["health"] = 0
			case 11:
				obj(units["worker"])["cargo"] = 1
			case 12:
				obj(units["worker"])["reserved"] = true
			case 13:
				order["enabled"] = false
			case 14:
				order["last_step"] = 1000
				defense["last_step"] = 1000
				order["phase"] = "input"
			case 15:
				m["order"] = M{}
			case 16:
				for _, b := range buildings {
					obj(b)["status"] = "constructing"
				}
			case 17:
				inv["herbs"] = 0
			case 18:
				inv["medicine"] = 20
			case 19:
				inv["wheat"] = 100
			case 20:
				obj(obj(m["players"])["alice"])["health"] = 0
				if modern {
					campaignPlayer(s, "alice")["life"] = "downed"
				}
			case 21:
				if modern {
					campaignPlayer(s, "alice")["life"] = "dead"
				}
			case 22:
				obj(obj(m["players"])["bob"])["health"] = 100
				if modern {
					campaignPlayer(s, "bob")["life"] = "alive"
				}
			case 23:
				if modern {
					campaignPlayer(s, "bob")["life"] = "dead"
				}
			case 24:
				obj(obj(m["players"])["alice"])["last_shot"] = 1000
			case 25:
				if modern {
					obj(obj(obj(s["campaign"])["assets"])["alice"])["shield"] = 0
				}
			case 26:
				if modern {
					obj(obj(obj(s["campaign"])["assets"])["alice"])["status"] = "destroyed"
				}
			case 27:
				if modern {
					campaignPlayer(s, "alice")["items"] = M{}
				}
			case 28:
				if modern {
					order["owner"] = "bob"
				}
			case 29:
				obj(s["field"])["online"] = false
			case 30:
				obj(s["field"])["lease_until"] = 1000
			case 31:
				obj(s["field"])["writer"] = "old"
			}
			for _, action := range actions {
				command := M{"type": "field_industry_" + action, "actor": "alice", "target": "bob", "building": "scrap_store", "resident": "worker", "enabled": true, "generation": "gen", "writer": "writer", "now": 1000, "industry_revision": 0, "cell": []any{10, 10}, "hit_base": true}
				if action == "crop" {
					command["building"] = "farm"
					command["target"] = "herbs"
				}
				if action == "produce" {
					command["building"] = "hospital"
				}
				record(s, command)
				if action == "configure" {
					command["enabled"] = false
					record(s, command)
				}
				if action == "produce" {
					command["building"] = "farm"
					record(s, command)
				}
				if action == "tick" {
					command["cell"] = []any{14, 14}
					record(s, command)
				}
			}
		}
	}
	if path := os.Getenv("BSC_INDUSTRY_VECTORS"); path != "" {
		must(os.WriteFile(path, []byte(canonical(vectors)), 0600))
	}
	fmt.Printf("INDUSTRY_PARITY_VECTORS %d\n", len(vectors))
}
