package backend

import (
	"fmt"
	"os"
	"testing"
)

// Go is the frozen oracle until the migrated Godot behavior has been accepted.
// No database is needed to export reducer inputs, outputs and rejection codes.
func TestExportConstructionParity(t *testing.T) {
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
	for _, modern := range []bool{false, true} {
		s := initial(1000, M{"scrap": 100})
		s["owner"] = "alice"
		obj(s["inventory"])["scrap"] = 40
		s["field"] = M{"online": true, "generation": "gen", "writer": "writer", "lease_until": 2000, "layout": M{"source": []any{4, 4}, "depot": []any{16, 16}, "origin": []any{0, 0}, "terrain": "test"}, "world": M{}, "snapshot": M{}}
		if modern {
			migrateCampaign(s, "grid-v1/3014/1212")
		}
		// The Go reducer is the frozen legacy oracle: its campaign branch only ever
		// accepted these three types, and the migrated Godot whitelist (which adds
		// the outpost core, workshops, factories, turrets and walls) is verified by
		// the gameplay vectors instead.
		for _, buildingType := range []string{"scrap_store", "farm", "hospital"} {
			state := obj(clone(s))
			base := M{"type": "field_build_plan", "generation": "gen", "writer": "writer", "actor": "alice", "building": "first", "cell": []any{12, 12}, "rotation": 0, "height": 0, "build_revision": 0, "now": 1000}
			if modern {
				base["building_type"] = buildingType
			}
			planned := record(state, base)
			if planned == nil {
				t.Fatal("fixture failed")
			}
			for _, bad := range []M{{"rotation": 4}, {"cell": []any{8193, 12}}, {"cell": []any{12, -8193}}, {"cell": []any{16, 16}}, {"cell": []any{1}}, {"height": 10001}, {"build_revision": 2}, {"writer": "old"}, {"now": 2000}, {"building": "bad/id"}, {"actor": "eve"}} {
				cmd := obj(clone(base))
				for k, v := range bad {
					cmd[k] = v
				}
				record(state, cmd)
			}
			// Any cell in the block, not only the field's 2..30 (2026-10-28):
			// a plan far out on the negative side of the field origin is accepted.
			far := obj(clone(base))
			far["cell"] = []any{-1500, 3200}
			record(state, far)
			overlap := obj(clone(base))
			overlap["build_revision"] = 1
			overlap["building"] = "overlap"
			record(planned, overlap)
			// The 2026-10-17 single-cell spacing rule: two cells apart is accepted
			// where the old 4x2m half extents rejected every neighbouring cell.
			nearby := obj(clone(base))
			nearby["build_revision"] = 1
			nearby["building"] = "nearby"
			nearby["cell"] = []any{14, 12}
			record(planned, nearby)
			tooClose := obj(clone(base))
			tooClose["build_revision"] = 1
			tooClose["building"] = "too-close"
			tooClose["cell"] = []any{13, 12}
			record(planned, tooClose)
			duplicate := obj(clone(base))
			duplicate["build_revision"] = 1
			record(planned, duplicate)
			cancel := obj(clone(base))
			cancel["type"] = "field_build_cancel"
			cancel["build_revision"] = 1
			cancelled := record(planned, cancel)
			cancel["build_revision"] = 2
			record(cancelled, cancel)
			current := planned
			for i := 0; i < 5; i++ {
				step := M{"type": "field_build_step", "generation": "gen", "writer": "writer", "building": "first", "build_revision": 1 + i, "now": 1002 + i*2}
				early := obj(clone(step))
				early["now"] = 1001 + i*2
				record(current, early)
				current = record(current, step)
			}
			cancel["build_revision"] = 6
			record(current, cancel)
			if modern {
				bad := obj(clone(base))
				bad["building_type"] = "invalid"
				record(state, bad)
			}
		}
	}
	if path := os.Getenv("BSC_CONSTRUCTION_VECTORS"); path != "" {
		must(os.WriteFile(path, []byte(canonical(vectors)), 0600))
	}
	fmt.Printf("CONSTRUCTION_PARITY_VECTORS %d\n", len(vectors))
}
