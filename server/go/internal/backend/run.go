package backend

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"sync"
	"syscall"
	"time"
)

func LoadConfig(path string) M { b, e := os.ReadFile(path); must(e); return obj(decode(b)) }

// Run owns shutdown ordering: drain HTTP, stop reconciliation, then close databases.
func Run(kind, path string) error {
	c := LoadConfig(path)
	var handler http.Handler
	var reconcile, closeService func()
	address := ""
	if kind == "admission" {
		s := NewAdmissionService(c)
		handler = s
		reconcile = s.Reconcile
		closeService = s.Close
		address = ValidateDeployment(c) + ":" + strconv.FormatInt(n(c["port"]), 10)
	} else if kind == "scheduler" {
		// Retry database connection: depends_on only governs initial startup order;
		// if game-postgres restarts while the stack is running, Docker will restart
		// the scheduler without re-checking depends_on, so we must not panic on the
		// first failed dial.
		const dbRetries = 10
		var s *SchedulerService
		for i := range dbRetries {
			var caught any
			func() {
				defer func() { caught = recover() }()
				s = NewSchedulerService(c, nil)
			}()
			if s != nil {
				break
			}
			if i == dbRetries-1 {
				panic(caught)
			}
			fmt.Fprintf(os.Stderr, "scheduler: startup attempt %d/%d failed: %v; retrying in 3s\n", i+1, dbRetries, caught)
			time.Sleep(3 * time.Second)
		}
		handler = s
		reconcile = s.Reconcile
		closeService = s.Close
		address = str(fallback(c, "host", "0.0.0.0")) + ":" + strconv.FormatInt(n(fallback(c, "port", 8770)), 10)
	} else {
		return fmt.Errorf("unknown service %q", kind)
	}
	defer closeService()
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	monitorCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		ticker := time.NewTicker(3 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-monitorCtx.Done():
				return
			case <-ticker.C:
				quiet(reconcile)
			}
		}
	}()
	server := &http.Server{Addr: address, Handler: handler, ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 8 * time.Second, WriteTimeout: 30 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16384}
	done := make(chan error, 1)
	go func() { done <- server.ListenAndServe() }()
	var err error
	select {
	case err = <-done:
	case <-ctx.Done():
		shutdownCtx, c := context.WithTimeout(context.Background(), 35*time.Second)
		err = server.Shutdown(shutdownCtx)
		c()
		if err != nil {
			server.Close()
		}
	}
	cancel()
	wg.Wait()
	if err == http.ErrServerClosed {
		return nil
	}
	return err
}
func Health(url string) error {
	client := &http.Client{Timeout: 2 * time.Second}
	r, e := client.Get(url)
	if e != nil {
		return e
	}
	defer r.Body.Close()
	if r.StatusCode != 200 {
		return fmt.Errorf("health status %d", r.StatusCode)
	}
	return nil
}

// Diagnostics use a read-only PostgreSQL session and never create a namespace.
func openReadOnly(path string) (*Database, error) {
	u := databaseURL(path)
	q := u.Query()
	if q.Get("search_path") == "" {
		q.Set("search_path", "bsc")
	}
	if !schemaName.MatchString(q.Get("search_path")) {
		return nil, fmt.Errorf("invalid database namespace")
	}
	q.Set("default_transaction_read_only", "on")
	q.Set("connect_timeout", "5")
	u.RawQuery = q.Encode()
	db, e := sql.Open("pgx", u.String())
	if e != nil {
		return nil, e
	}
	if e = db.Ping(); e != nil {
		db.Close()
		return nil, e
	}
	return &Database{DB: db, DSN: u.String()}, nil
}

func ReplayReadOnly(path, block string) error {
	db, e := openReadOnly(path)
	if e != nil {
		return e
	}
	defer db.Close()
	j := &Journal{DB: db, Clock: now}
	result := j.Replay(block, false)
	return json.NewEncoder(os.Stdout).Encode(result)
}

func Inspect(path, query string) error {
	db, e := openReadOnly(path)
	if e != nil {
		return e
	}
	defer db.Close()
	rows, e := db.Query(query)
	if e != nil {
		return e
	}
	defer rows.Close()
	cols, e := rows.Columns()
	if e != nil {
		return e
	}
	result := []any{}
	for rows.Next() {
		v := make([]any, len(cols))
		ptr := make([]any, len(cols))
		for i := range v {
			ptr[i] = &v[i]
		}
		if e = rows.Scan(ptr...); e != nil {
			return e
		}
		for i, x := range v {
			if b, ok := x.([]byte); ok {
				v[i] = string(b)
			}
		}
		result = append(result, v)
	}
	if e = rows.Err(); e != nil {
		return e
	}
	return json.NewEncoder(os.Stdout).Encode(result)
}
