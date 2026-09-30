package backend

import (
	"fmt"
	"os"
	"testing"
)

// Includes JSON serialization and private IPC, with a warm worker. These are
// measured baselines, not claims about unbounded simultaneous block capacity.
func benchmarkGodot(b *testing.B) *GodotGameplay {
	b.Helper()
	if os.Getenv("BSC_GAMEPLAY_GODOT") == "" || os.Getenv("BSC_GAMEPLAY_PROJECT") == "" {
		b.Fatal("Godot worker configuration required")
	}
	g := NewGodotGameplay(M{})
	b.Cleanup(g.Close)
	return g
}
func BenchmarkGodotGameplay(b *testing.B) {
	for _, name := range []string{"field_save", "menu_deploy", "sleep_240_steps"} {
		b.Run(name, func(b *testing.B) {
			g := benchmarkGodot(b)
			s, cmd := benchmarkState()
			if name == "menu_deploy" {
				s = initial(1000, M{"scrap": 10000})
				migrateCampaign(s, "grid-v1/3014/1212")
				cmd = M{"type": "deploy_ship", "actor": "alice"}
			}
			if name == "sleep_240_steps" {
				s = initial(1000, M{"scrap": 10000})
				s["owner"] = "alice"
				for i := 0; i < 3; i++ {
					s = Apply(s, M{"type": "register", "resident": fmt.Sprint("r", i)})
					s = Apply(s, M{"type": "assign", "resident": fmt.Sprint("r", i), "work": "gather_scrap"})
				}
				cmd = M{"type": "advance", "through": 1000 + 240*n(Rules["step_seconds"])}
			}
			expected := Apply(s, cmd)
			if !equal(g.Apply(s, cmd), expected) {
				b.Fatal("rule mismatch")
			}
			b.ReportAllocs()
			b.ResetTimer()
			for i := 0; i < b.N; i++ {
				g.Apply(s, cmd)
			}
		})
	}
}
func BenchmarkGodotJournalFieldSave(b *testing.B) {
	g := benchmarkGodot(b)
	s, cmd := benchmarkState()
	j := NewJournal(testDatabase(b))
	defer j.Close()
	j.Gameplay = g
	j.Clock = func() float64 { return 1000 }
	block := "grid-v1/3014/1212"
	seedBenchmarkJournal(j, block, s)
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		cmd["revision"] = i
		j.Command(block, fmt.Sprint("godot-save-", i), cmd, nil, nil, nil, true)
	}
	b.StopTimer()
	j.Replay(block, false)
}
