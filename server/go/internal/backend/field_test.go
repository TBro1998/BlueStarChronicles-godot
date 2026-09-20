package backend

import (
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
)

func fieldFixture(t *testing.T) (*Journal, string, M, *float64) {
	j := NewJournal(filepath.Join(t.TempDir(), "domain.sqlite"))
	t.Cleanup(j.Close)
	clock := 1000.0
	j.Clock = func() float64 { return clock }
	b := "grid-v1/6029/2424"
	j.Create(b, M{"scrap": 100})
	j.Command(b, "claim", M{"type": "claim", "owner": "alice"}, "alice", nil, nil, false)
	j.Command(b, "worker", M{"type": "register", "resident": "worker"}, "alice", nil, nil, false)
	j.Command(b, "work", M{"type": "assign", "resident": "worker", "work": "gather_scrap"}, "alice", nil, nil, false)
	w := worldFixture()
	acquire := M{"type": "field_acquire", "generation": "gen", "writer": "writer", "world": w, "layout": M{"origin": []any{0.0, 0.0}, "source": []any{1, 2}, "depot": []any{20, 20}, "terrain": w["heightfield"]}}
	j.FieldCommand(b, "acquire", acquire)
	return j, b, acquire, &clock
}
func TestFieldConcurrentIdempotencyAndFences(t *testing.T) {
	j, b, acquire, clock := fieldFixture(t)
	current := j.Read(b)
	field := obj(obj(current["state"])["field"])
	snapshot := obj(clone(field["snapshot"]))
	snapshot["stock"] = n(snapshot["stock"]) - 1
	snapshot["delivered"] = 1
	save := M{"type": "field_save", "generation": "gen", "writer": "writer", "revision": 0, "snapshot": snapshot}
	var wg sync.WaitGroup
	var committed atomic.Int32
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if !truth(j.FieldCommand(b, "save", save)["replayed"]) {
				committed.Add(1)
			}
		}()
	}
	wg.Wait()
	if committed.Load() != 1 || n(obj(obj(j.Read(b)["state"])["inventory"])["scrap"]) != 1 {
		t.Fatal("duplicate delivery")
	}
	before := j.Read(b)
	if !equal(j.CatchUp(b, int64(10000)), before) {
		t.Fatal("abstract executor advanced field")
	}
	reject(t, "field_executor_active", func() {
		j.Command(b, "consume", M{"type": "consume", "item": "food", "quantity": 1}, "alice", nil, nil, false)
	})
	reject(t, "field_revision_conflict", func() { j.FieldCommand(b, "stale", save) })
	other := obj(clone(acquire))
	other["writer"] = "other"
	reject(t, "field_writer_busy", func() { j.FieldCommand(b, "other", other) })
	other["generation"] = "next"
	j.FieldCommand(b, "takeover", other)
	save["revision"] = 1
	reject(t, "field_writer_fenced", func() { j.FieldCommand(b, "old-writer", save) })
	reject(t, "field_writer_busy", func() { j.FieldCommand(b, "fallback", M{"type": "field_fallback"}) })
	*clock += 16
	j.FieldCommand(b, "fallback", M{"type": "field_fallback"})
	state := obj(j.Read(b)["state"])
	if has(state, "field") || n(obj(state["resources"])["scrap"])+n(obj(state["inventory"])["scrap"]) != 100 {
		t.Fatal("fallback conservation")
	}
	j.Replay(b, false)
}
func TestFieldInvalidSnapshotsRollback(t *testing.T) {
	j, b, _, _ := fieldFixture(t)
	before := j.Read(b)
	original := obj(obj(obj(before["state"])["field"])["snapshot"])
	cases := []struct {
		name, code string
		mutate     func(M)
	}{{"conservation", "field_stock_not_conserved", func(s M) { s["delivered"] = 1 }}, {"dead-cargo", "field_dead_cargo", func(s M) { u := obj(obj(s["units"])["worker"]); u["health"] = 0; u["cargo"] = 1 }}, {"double-carry", "field_double_carry", func(s M) { u := obj(obj(s["units"])["worker"]); u["cargo"] = 1; u["reserved"] = true }}, {"health", "invalid_field_integer", func(s M) { obj(obj(s["units"])["worker"])["health"] = 101 }}, {"roster", "field_roster_mismatch", func(s M) { s["units"] = M{} }}}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			s := obj(clone(original))
			c.mutate(s)
			reject(t, c.code, func() {
				j.FieldCommand(b, c.name, M{"type": "field_save", "generation": "gen", "writer": "writer", "revision": 0, "snapshot": s})
			})
			if !equal(before, j.Replay(b, false)) {
				t.Fatal("invalid snapshot committed")
			}
		})
	}
}
