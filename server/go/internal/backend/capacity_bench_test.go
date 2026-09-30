package backend

import (
	"fmt"
	"net/http/httptest"
	"sort"
	"sync"
	"testing"
	"time"
)

// The authority's three-resident cap is deliberately unchanged by these benchmarks.
func benchmarkState() (M, M) {
	s := initial(1000, M{"scrap": 100000})
	s = Apply(s, M{"type": "claim", "owner": "owner"})
	for i := 0; i < 3; i++ {
		s = Apply(s, M{"type": "register", "resident": fmt.Sprint("r", i)})
	}
	w := worldFixture()
	s = Apply(s, M{"type": "field_acquire", "generation": "generation", "writer": "writer", "world": w, "layout": M{"origin": []any{0, 0}, "source": []any{1, 2}, "depot": []any{20, 20}, "terrain": w["heightfield"]}, "online": true, "now": 1000})
	return s, M{"type": "field_save", "generation": "generation", "writer": "writer", "revision": 0, "snapshot": clone(obj(s["field"])["snapshot"]), "now": 1000}
}

func BenchmarkFieldRuleSave(b *testing.B) {
	s, cmd := benchmarkState()
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		Apply(s, cmd)
	}
}

func BenchmarkSleepingAdvance(b *testing.B) {
	for _, count := range []int{3, 32, 128, 500} {
		b.Run(fmt.Sprint(count), func(b *testing.B) {
			s := initial(1000, M{"scrap": 100000})
			s = Apply(s, M{"type": "claim", "owner": "owner"})
			for i := 0; i < count; i++ {
				rid := fmt.Sprint("r", i)
				s = Apply(s, M{"type": "register", "resident": rid})
				s = Apply(s, M{"type": "assign", "resident": rid, "work": "gather_scrap"})
			}
			cmd := M{"type": "advance", "through": 1060}
			b.ReportAllocs()
			b.ResetTimer()
			for i := 0; i < b.N; i++ {
				Apply(s, cmd)
			}
		})
	}
}

func BenchmarkPostgresCommit(b *testing.B) {
	db := OpenDB(testDatabase(b))
	defer db.Close()
	exec(db, "CREATE TABLE events(id INTEGER PRIMARY KEY,payload TEXT); CREATE TABLE projection(id INTEGER PRIMARY KEY,payload TEXT)")
	s, _ := benchmarkState()
	payload := canonical(s)
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		transaction(db, func(tx DB) {
			exec(tx, "INSERT INTO events VALUES(?,?)", i, payload)
			exec(tx, "INSERT INTO projection VALUES(1,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload", payload)
		})
	}
}

func BenchmarkJournalFieldSave(b *testing.B) {
	s, cmd := benchmarkState()
	j := NewJournal(testDatabase(b))
	defer j.Close()
	j.Clock = func() float64 { return 1000 }
	block := "grid-v1/3014/1212"
	// Seed through real events, not a projection-only database.
	seedBenchmarkJournal(j, block, s)
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		cmd["revision"] = i
		j.Command(block, fmt.Sprint("save", i), cmd, nil, nil, nil, true)
	}
	b.StopTimer()
	j.Replay(block, false)
}

func seedBenchmarkJournal(j *Journal, block string, s M) {
	j.Create(block, M{"scrap": 100000})
	j.Command(block, "claim", M{"type": "claim", "owner": "owner"}, "owner", nil, nil, false)
	for i := 0; i < 3; i++ {
		j.Command(block, fmt.Sprint("register", i), M{"type": "register", "resident": fmt.Sprint("r", i)}, "owner", nil, nil, false)
	}
	f := obj(s["field"])
	w := obj(clone(f["world"]))
	w["block_id"] = block
	j.FieldCommand(block, "acquire", M{"type": "field_acquire", "generation": "generation", "writer": "writer", "world": w, "layout": f["layout"], "online": true})
}

// Loopback HTTP -> authentication/fencing -> shared journal mutex -> PostgreSQL commit.
// Concurrent blocks, one in-flight writer per block, as in the real field executor.
func BenchmarkFieldHTTPBlocks(b *testing.B) { benchmarkFieldHTTPBlocks(b, false) }

func BenchmarkGodotFieldHTTPBlocks(b *testing.B) { benchmarkFieldHTTPBlocks(b, true) }

func benchmarkFieldHTTPBlocks(b *testing.B, godot bool) {
	for _, blocks := range []int{1, 2, 4, 8, 16, 32} {
		b.Run(fmt.Sprint(blocks), func(b *testing.B) {
			j := NewJournal(testDatabase(b))
			defer j.Close()
			if godot {
				j.Gameplay = benchmarkGodot(b)
			}
			j.Clock = func() float64 { return 1000 }
			s, save := benchmarkState()
			services := map[string]*Admission{}
			for i := 0; i < blocks; i++ {
				block := fmt.Sprintf("grid-v1/%d/1212", 3014+i)
				seedBenchmarkJournal(j, block, s)
				a := NewAdmission(M{"database": testDatabase(b), "block_id": block, "server_secret": "benchmark-secret"})
				defer a.Close()
				a.Clock = func() float64 { return 1000 }
				a.Journal = j
				w := obj(clone(obj(s["field"])["world"]))
				w["block_id"] = block
				saveRoute(a.DB, M{"generation": "generation", "world": w, "ready": true, "lease_until": 1020})
				services[block] = a
			}
			server := httptest.NewServer(&AdmissionService{Config: M{"multi_block": true}, Journal: j, Services: services})
			defer server.Close()
			b.ReportAllocs()
			b.ResetTimer()
			var wg sync.WaitGroup
			var latencyMu sync.Mutex
			latencies := []int64{}
			for block, a := range services {
				wg.Add(1)
				go func(block string, a *Admission) {
					defer wg.Done()
					local := make([]int64, 0, b.N)
					defer func() { latencyMu.Lock(); latencies = append(latencies, local...); latencyMu.Unlock() }()
					for i := 0; i < b.N; i++ {
						d := M{"generation": "generation", "world": a.route()["world"], "writer": "writer", "revision": i, "snapshot": save["snapshot"], "command_id": fmt.Sprint("save", i)}
						started := time.Now()
						result, status, err := request(server.Client(), "POST", server.URL+"/b/"+block+"/v1/internal/field/save", "benchmark-secret", d)
						local = append(local, time.Since(started).Nanoseconds())
						if err != nil || status != 200 {
							b.Errorf("save failed: %v %d %v", err, status, result)
							return
						}
					}
				}(block, a)
			}
			wg.Wait()
			b.StopTimer()
			sort.Slice(latencies, func(i, j int) bool { return latencies[i] < latencies[j] })
			if len(latencies) > 0 {
				b.ReportMetric(float64(latencies[(len(latencies)-1)/2])/1e6, "p50-ms")
				b.ReportMetric(float64(latencies[(len(latencies)-1)*95/100])/1e6, "p95-ms")
			}
			b.ReportMetric(float64(b.Elapsed().Nanoseconds())/float64(b.N*blocks), "ns/request")
			for block := range services {
				j.Replay(block, false)
			}
		})
	}
}
