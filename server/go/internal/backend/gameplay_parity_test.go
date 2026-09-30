package backend

import (
	"fmt"
	"os"
	"strings"
	"testing"
)

func TestExportGameplayParity(t *testing.T) {
	vectors := []any{}
	record := func(state, cmd M) (out M) {
		vector := M{"state": clone(state), "command": clone(cmd)}
		defer func() {
			if v := recover(); v != nil {
				f, ok := v.(Fault)
				if !ok {
					panic(v)
				}
				vector["error"] = f.Code
			}
			vectors = append(vectors, vector)
		}()
		out = Apply(state, cmd)
		vector["result"] = out
		return
	}
	variations := func(state, base M, changes []M) {
		record(state, base)
		for _, change := range changes {
			cmd := obj(clone(base))
			for k, v := range change {
				cmd[k] = v
			}
			record(state, cmd)
		}
	}
	block := "grid-v1/3014/1212"
	for _, modern := range []bool{false, true} {
		s := initial(1000, M{"scrap": 100, "grain": 100})
		s = record(s, M{"type": "claim", "owner": "alice"})
		for _, owner := range []any{"alice", "bob", "bad/id", nil} {
			record(s, M{"type": "claim", "owner": owner})
		}
		s = record(s, M{"type": "register", "resident": "r1"})
		s = record(s, M{"type": "assign", "resident": "r1", "work": "gather_scrap"})
		if modern {
			s = record(s, M{"type": "campaign_migrate", "block": block})
			s = record(s, M{"type": "expedition_migrate"})
			s = record(s, M{"type": "campaign_arrive", "actor": "alice"})
		}
		for _, actor := range []string{"alice", "bob"} {
			for _, kind := range []string{"register", "assign", "unregister", "consume", "deploy_ship", "establish_outpost", "load_scrap", "unload_scrap", "unknown"} {
				variations(s, M{"type": kind, "actor": actor, "resident": "r2", "work": nil, "item": "food", "quantity": 1}, []M{{"resident": "r1"}, {"resident": "bad/id"}, {"work": "gather_scrap"}, {"work": "craft_parts"}, {"quantity": 0}, {"quantity": 1.5}, {"item": "missing"}})
			}
		}
		for _, steps := range []int{0, 1, 2, 10, 100, 240, 241} {
			for _, work := range []any{nil, "gather_scrap", "gather_grain", "make_parts", "cook_food"} {
				state := obj(clone(s))
				// Use the recipe names from the frozen rules instead of assumed aliases.
				if work == "make_parts" || work == "cook_food" {
					continue
				}
				obj(obj(state["residents"])["r1"])["work"] = work
				record(state, M{"type": "advance", "through": 1000 + steps*int(n(Rules["step_seconds"]))})
			}
			for work := range obj(Rules["recipes"]) {
				state := obj(clone(s))
				obj(obj(state["residents"])["r1"])["work"] = work
				obj(state["inventory"])["scrap"] = 20
				obj(state["inventory"])["grain"] = 20
				record(state, M{"type": "advance", "through": 1000 + steps*int(n(Rules["step_seconds"]))})
			}
		}
		world := M{"heightfield": strings.Repeat("a", 64)}
		layout := M{"origin": []any{0, 0}, "source": []any{4, 4}, "depot": []any{16, 16}, "terrain": world["heightfield"]}
		acquire := M{"type": "field_acquire", "generation": "g", "writer": "w", "now": 1000, "world": world, "layout": layout, "online": true}
		variations(s, acquire, []M{{"generation": "bad/id"}, {"writer": ""}, {"now": -1}, {"world": M{}}, {"layout": M{}}, {"online": false}})
		active := record(s, acquire)
		if active == nil {
			t.Fatal("acquire fixture")
		}
		for _, change := range []M{{}, {"writer": "other"}, {"generation": "g2"}, {"now": 1015}, {"world": M{"heightfield": strings.Repeat("b", 64)}}} {
			cmd := obj(clone(acquire))
			for k, v := range change {
				cmd[k] = v
			}
			record(active, cmd)
		}
		task := M{"type": "field_task", "generation": "g", "writer": "w", "now": 1001, "actor": "alice", "task_revision": 0, "resident": "r1", "work": nil}
		variations(active, task, []M{{"actor": "bob"}, {"writer": "old"}, {"now": 1015}, {"task_revision": 1}, {"resident": "missing"}, {"work": "gather_grain"}, {"work": "gather_scrap"}})
		for _, progress := range []string{"stock", "carry", "reserved", "delivered", "dropped", "dead"} {
			snapshot := obj(clone(obj(active["field"])["snapshot"]))
			unit := obj(obj(snapshot["units"])["r1"])
			switch progress {
			case "carry":
				snapshot["stock"] = 11
				unit["cargo"] = 1
			case "reserved":
				snapshot["stock"] = 11
				unit["reserved"] = true
			case "delivered":
				snapshot["stock"] = 0
				snapshot["delivered"] = 12
				if modern {
					snapshot["delivered_by"] = M{"r1": 12}
				}
			case "dropped":
				snapshot["stock"] = 0
				snapshot["dropped"] = 12
			case "dead":
				unit["health"] = 0
			}
			for _, kind := range []string{"field_save", "field_refill", "field_sleep", "field_release"} {
				cmd := M{"type": kind, "generation": "g", "writer": "w", "now": 1001, "revision": 0, "snapshot": snapshot}
				variations(active, cmd, []M{{"writer": "old"}, {"revision": 1}, {"now": 1015}, {"snapshot": M{}}})
				next := record(active, cmd)
				if next != nil && kind == "field_sleep" {
					record(next, M{"type": "unregister", "resident": "r1", "actor": "alice"})
					record(next, M{"type": "advance", "through": 1061})
					wake := obj(clone(acquire))
					wake["now"] = 1002
					record(next, wake)
					advanced := record(next, M{"type": "advance", "through": 1121})
					if advanced != nil {
						wake["now"] = 1121
						record(advanced, wake)
					}
				}
			}
		}
		variations(active, M{"type": "field_fallback", "now": 1015}, []M{{"now": 1014}})
		// Shape, conservation, monotonicity and escrow validation.
		for _, bad := range []M{{"schema": 2}, {"stock": -1}, {"stock": 13}, {"stock": 11}, {"delivered": 1}, {"units": M{}}, {"extra": 1}} {
			snap := obj(clone(obj(active["field"])["snapshot"]))
			for k, v := range bad {
				snap[k] = v
			}
			record(active, M{"type": "field_save", "now": 1001, "generation": "g", "writer": "w", "revision": 0, "snapshot": snap})
		}
		for _, bad := range []M{{"health": 101}, {"health": -1}, {"cargo": 2}, {"reserved": 1}, {"position": []any{33, 0}}, {"cooldown": 2}, {"cargo": 1, "reserved": true}, {"health": 0, "cargo": 1}, {"extra": 1}} {
			snap := obj(clone(obj(active["field"])["snapshot"]))
			u := obj(obj(snap["units"])["r1"])
			for k, v := range bad {
				u[k] = v
			}
			record(active, M{"type": "field_save", "now": 1001, "generation": "g", "writer": "w", "revision": 0, "snapshot": snap})
		}
	}
	// Expedition supply, respawn eligibility and base replacement.
	s := initial(1000, M{"scrap": 100})
	migrateCampaign(s, block)
	obj(s["campaign"])["schema"] = 2
	for _, life := range []string{"alive", "downed", "dead"} {
		for _, status := range []string{"unplaced", "active", "escaping"} {
			for _, cargo := range []int{0, 3, 4, 16, 20, 21} {
				state := obj(clone(s))
				p := campaignPlayer(state, "alice")
				p["life"] = life
				p["ship_status"] = status
				p["items"] = M{"scrap": cargo}
				p["current_block"] = block
				for _, kind := range []string{"deploy_ship", "establish_outpost"} {
					deployed := record(state, M{"type": kind, "actor": "alice"})
					if deployed != nil {
						for _, action := range []string{"load_scrap", "unload_scrap", kind} {
							record(deployed, M{"type": action, "actor": "alice"})
						}
					}
				}
			}
		}
	}
	if path := os.Getenv("BSC_GAMEPLAY_VECTORS"); path != "" {
		must(os.WriteFile(path, []byte(canonical(M{"rules": Rules, "vectors": vectors})), 0600))
	}
	fmt.Printf("GAMEPLAY_PARITY_VECTORS %d\n", len(vectors))
}
