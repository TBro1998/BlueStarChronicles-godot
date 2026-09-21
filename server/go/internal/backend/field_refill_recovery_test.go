package backend

import (
	"path/filepath"
	"testing"
)

func TestRefillReceiptSurvivesDatabaseReopen(t *testing.T) {
	path := filepath.Join(t.TempDir(), "domain.sqlite")
	j := NewJournal(path)
	j.Clock = func() float64 { return 1000 }
	block := "grid-v1/6029/2424"
	j.Create(block, M{"scrap": 30})
	j.Command(block, "claim", M{"type": "claim", "owner": "owner"}, "owner", nil, nil, false)
	j.Command(block, "worker", M{"type": "register", "resident": "worker"}, "owner", nil, nil, false)
	world := worldFixture()
	acquire := M{"type": "field_acquire", "online": true, "generation": "gen", "writer": "writer", "world": world, "layout": M{"origin": []any{0, 0}, "source": []any{1, 2}, "depot": []any{20, 20}, "terrain": world["heightfield"]}}
	j.FieldCommand(block, "acquire", acquire)
	snapshot := obj(clone(obj(obj(j.Read(block)["state"])["field"])["snapshot"]))
	snapshot["stock"] = 0
	snapshot["delivered"] = 11
	obj(obj(snapshot["units"])["worker"])["cargo"] = 1
	refill := M{"type": "field_refill", "generation": "gen", "writer": "writer", "revision": 0, "snapshot": snapshot}
	before := j.Read(block)
	reject(t, "field_batch_not_exhausted", func() { j.FieldCommand(block, "carrying", refill) })
	if !equal(before, j.Read(block)) {
		t.Fatal("failed refill changed state")
	}
	snapshot["delivered"] = 12
	obj(obj(snapshot["units"])["worker"])["cargo"] = 0
	j.FieldCommand(block, "refill", refill)
	before = j.Read(block)
	j.Close() // Response lost and process restarts against the same durable files.
	reopened := NewJournal(path)
	defer reopened.Close()
	reopened.Clock = func() float64 { return 1001 }
	if !truth(reopened.FieldCommand(block, "refill", refill)["replayed"]) {
		t.Fatal("receipt lost")
	}
	if !equal(before, reopened.Read(block)) {
		t.Fatal("replay debited resources twice")
	}
	reject(t, "field_revision_conflict", func() { reopened.FieldCommand(block, "new-id-old-cas", refill) })
	reopened.Replay(block, false)
}
