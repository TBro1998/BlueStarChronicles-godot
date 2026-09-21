package backend

import (
	"context"
	"errors"
	"os"
	osExec "os/exec"
	"path/filepath"
	"testing"
	"time"
)

// The helper exits without Journal.Close or deferred cleanup, leaving SQLite/WAL
// recovery to the next process. No crash switches are added to the runtime server.
func TestRefillAbruptProcessExit(t *testing.T) {
	if phase := os.Getenv("BSC_TEST_REFILL_EXIT"); phase != "" {
		j := NewJournal(os.Getenv("BSC_TEST_REFILL_DB"))
		j.Clock = func() float64 { return 1000 }
		if phase == "after" {
			command := obj(decode([]byte(os.Getenv("BSC_TEST_REFILL_COMMAND"))))
			j.FieldCommand("grid-v1/6029/2424", "refill-crash", command)
		}
		os.Exit(73)
	}
	for _, phase := range []string{"before", "after"} {
		t.Run(phase, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "domain.sqlite")
			block := "grid-v1/6029/2424"
			j := NewJournal(path)
			j.Clock = func() float64 { return 1000 }
			j.Create(block, M{"scrap": 30})
			j.Command(block, "claim", M{"type": "claim", "owner": "owner"}, "owner", nil, nil, false)
			j.Command(block, "worker", M{"type": "register", "resident": "worker"}, "owner", nil, nil, false)
			world := worldFixture()
			j.FieldCommand(block, "acquire", M{"type": "field_acquire", "online": true, "generation": "gen", "writer": "writer", "world": world,
				"layout": M{"origin": []any{0, 0}, "source": []any{1, 2}, "depot": []any{20, 20}, "terrain": world["heightfield"]}})
			snapshot := obj(clone(obj(obj(j.Read(block)["state"])["field"])["snapshot"]))
			snapshot["stock"], snapshot["delivered"] = 7, 5
			j.FieldCommand(block, "confirmed-deliveries", M{"type": "field_save", "generation": "gen", "writer": "writer", "revision": 0, "snapshot": snapshot})
			before := j.Read(block)
			snapshot["stock"], snapshot["delivered"] = 0, 12
			command := M{"type": "field_refill", "generation": "gen", "writer": "writer", "revision": 1, "snapshot": snapshot}
			j.Close()

			ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
			defer cancel()
			child := osExec.CommandContext(ctx, os.Args[0], "-test.run=^TestRefillAbruptProcessExit$")
			child.Env = append(os.Environ(), "BSC_TEST_REFILL_EXIT="+phase, "BSC_TEST_REFILL_DB="+path, "BSC_TEST_REFILL_COMMAND="+canonical(command))
			output, err := child.CombinedOutput()
			var exit *osExec.ExitError
			if !errors.As(err, &exit) || exit.ExitCode() != 73 {
				t.Fatalf("helper did not reach abrupt exit: %v\n%s", err, output)
			}
			reopened := NewJournal(path)
			defer reopened.Close()
			reopened.Clock = func() float64 { return 1001 }
			if phase == "before" && !equal(before, reopened.Read(block)) {
				t.Fatal("pre-submit crash changed confirmed deliveries")
			}
			receipt := reopened.FieldCommand(block, "refill-crash", command)
			if truth(receipt["replayed"]) != (phase == "after") {
				t.Fatal("wrong receipt recovery at crash boundary")
			}
			committed := reopened.Read(block)
			state := obj(committed["state"])
			if n(obj(state["resources"])["scrap"]) != 6 || n(obj(state["inventory"])["scrap"]) != 12 || n(obj(state["field"])["budget"]) != 24 {
				t.Fatal("refill debit or confirmed delivery lost/duplicated")
			}
			if !truth(reopened.FieldCommand(block, "refill-crash", command)["replayed"]) || !equal(committed, reopened.Read(block)) {
				t.Fatal("retry mutated committed refill")
			}
			reopened.Replay(block, false)
		})
	}
}
