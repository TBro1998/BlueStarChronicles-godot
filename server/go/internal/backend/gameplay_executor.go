package backend

import (
	"bufio"
	"encoding/json"
	"io"
	"os"
	osexec "os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// GameplayExecutor executes pure rules outside Go. Live services always install
// one. A nil executor is reserved for historical reducers and oracle tests.
// A failed/ambiguous execution NEVER falls back to the Go reducer.
type GameplayExecutor interface {
	Apply(M, M) M
	Close()
}

type GodotGameplay struct {
	mu                  sync.Mutex
	executable, project string
	cmd                 *osexec.Cmd
	input               io.WriteCloser
	output              chan M
}

func NewGodotGameplay(c M) *GodotGameplay {
	executable := str(fallback(c, "gameplay_godot", os.Getenv("BSC_GAMEPLAY_GODOT")))
	if executable == "" {
		executable = "godot"
	}
	project := str(fallback(c, "gameplay_project", os.Getenv("BSC_GAMEPLAY_PROJECT")))
	if project == "" {
		project = "/app/gameplay"
	}
	absolute, err := filepath.Abs(project)
	must(err)
	return &GodotGameplay{executable: executable, project: absolute}
}

func (g *GodotGameplay) stop() {
	if g.cmd != nil {
		g.input.Close()
		_ = g.cmd.Process.Kill()
		_ = g.cmd.Wait()
	}
	g.cmd, g.input, g.output = nil, nil, nil
}
func (g *GodotGameplay) Close() { g.mu.Lock(); defer g.mu.Unlock(); g.stop() }

func (g *GodotGameplay) start() bool {
	cmd := osexec.Command(g.executable, "--headless", "--path", g.project, "--script", "res://scripts/simulation/gameplay_worker.gd")
	input, err := cmd.StdinPipe()
	if err != nil {
		return false
	}
	output, err := cmd.StdoutPipe()
	if err != nil {
		input.Close()
		return false
	}
	cmd.Stderr = os.Stderr
	if err = cmd.Start(); err != nil {
		input.Close()
		output.Close()
		return false
	}
	responses := make(chan M, 1)
	g.cmd, g.input, g.output = cmd, input, responses
	go func() {
		defer close(responses)
		scanner := bufio.NewScanner(output)
		scanner.Buffer(make([]byte, 65536), 16*1024*1024)
		for scanner.Scan() {
			line := scanner.Text()
			if !strings.HasPrefix(line, "BSC_GAMEPLAY ") {
				continue
			}
			var response M
			if json.Unmarshal([]byte(strings.TrimPrefix(line, "BSC_GAMEPLAY ")), &response) != nil {
				return
			}
			responses <- response
		}
	}()
	return true
}

func (g *GodotGameplay) Apply(state, command M) M {
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.cmd == nil && !g.start() {
		fail(503, "gameplay_executor_unavailable")
	}
	request := canonical(M{"state": state, "command": command, "rules": Rules}) + "\n"
	if len(request) >= 16*1024*1024 { fail(413, "gameplay_snapshot_too_large") }
	// Include pipe writes in the timeout; a stalled worker must not hold the
	// journal or an admission lock indefinitely.
	written := make(chan error, 1)
	input := g.input
	go func() { _, err := io.WriteString(input, request); written <- err }()
	timer := time.NewTimer(8 * time.Second)
	defer timer.Stop()
	select {
	case err := <-written:
		if err != nil {
			g.stop()
			fail(503, "gameplay_executor_unavailable")
		}
	case <-timer.C:
		g.stop()
		fail(503, "gameplay_executor_timeout")
	}
	select {
	case response, ok := <-g.output:
		if !ok {
			g.stop()
			fail(503, "gameplay_executor_unavailable")
		}
		if code := str(response["error"]); code != "" {
			fail(409, code)
		}
		result, ok := response["state"].(map[string]any)
		if !ok {
			g.stop()
			fail(503, "gameplay_executor_invalid_response")
		}
		return result
	case <-timer.C:
		g.stop()
		fail(503, "gameplay_executor_timeout")
	}
	return nil
}

func (j *Journal) applyLive(block string, state, command M) M {
	if j.Gameplay != nil {
		return j.Gameplay.Apply(state, command)
	}
	var count int
	must(j.DB.QueryRow("SELECT COUNT(*) FROM domain_executors WHERE block=? AND domain='gameplay'", block).Scan(&count))
	require(count == 0, "gameplay_executor_required")
	return Apply(state, command)
}

// The intent, not the rule result or injected profile versions, identifies a
// repeated request. Saved snapshots are replayed without invoking any reducer.
func gameplayIntent(event M) M {
	if event["type"] == "godot_gameplay_snapshot" {
		return obj(event["intent"])
	}
	return event
}
