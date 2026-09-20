package backend

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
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
		s := NewSchedulerService(c, nil)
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

// Inspect is a local, read-only diagnostic replacement for Python sqlite snippets.
// It never creates a database and enforces SQLite read-only/query-only access.
func openReadOnly(path string) (*sql.DB, error) {
	absolute, e := filepath.Abs(path)
	if e != nil {
		return nil, e
	}
	uriPath := filepath.ToSlash(absolute)
	if !strings.HasPrefix(uriPath, "/") {
		uriPath = "/" + uriPath
	}
	u := url.URL{Scheme: "file", Path: uriPath, RawQuery: "mode=ro"}
	db, e := sql.Open("sqlite", u.String())
	if e != nil {
		return nil, e
	}
	db.SetMaxOpenConns(1)
	if _, e = db.Exec("PRAGMA query_only=ON"); e != nil {
		db.Close()
		return nil, e
	}
	return db, nil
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
