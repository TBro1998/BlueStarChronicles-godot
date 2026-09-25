package backend

import (
	"context"
	"database/sql"
	"fmt"
	"net/url"
	"os"
	"regexp"
	"strings"
	"time"

	_ "github.com/jackc/pgx/v5/stdlib"
)

// Database is a PostgreSQL pool with a fixed, validated namespace.
// Separate namespaces replace the former per-service/per-block files.
type Database struct {
	*sql.DB
	DSN string
}

var schemaName = regexp.MustCompile(`^[a-z][a-z0-9_]{0,62}$`)

// ResolveDatabase selects container scopes without exposing credentials in argv.
func ResolveDatabase(value string) string {
	if strings.HasPrefix(value, "postgres://") || strings.HasPrefix(value, "postgresql://") {
		databaseURL(value)
		return value
	}
	configPath := os.Getenv("BSC_ADMISSION_CONFIG")
	if configPath == "" {
		configPath = "/run/secrets/admission_config"
	}
	c := LoadConfig(configPath)
	base := str(c["database"])
	switch value {
	case "", "admission":
		return base
	case "players":
		return str(fallback(c, "player_database", scopedDatabase(base, "players")))
	case "domain":
		return str(fallback(c, "journal_database", scopedDatabase(base, "domain")))
	}
	if strings.HasPrefix(value, "block:") {
		return scopedDatabase(base, "block_"+BlockKey(strings.TrimPrefix(value, "block:")))
	}
	panic(fmt.Errorf("database must be a PostgreSQL URL or admission/players/domain/block:<block-id>"))
}

func databaseURL(raw string) *url.URL {
	u, err := url.Parse(raw)
	if err != nil || (u.Scheme != "postgres" && u.Scheme != "postgresql") || u.Host == "" || u.Path == "" {
		panic(fmt.Errorf("database must be a PostgreSQL URL"))
	}
	return u
}
func scopedDatabase(raw, scope string) string {
	u := databaseURL(raw)
	q := u.Query()
	base := q.Get("search_path")
	if base == "" {
		base = "bsc"
	}
	name := base + "_" + scope
	if !schemaName.MatchString(name) {
		panic(fmt.Errorf("invalid database namespace"))
	}
	q.Set("search_path", name)
	u.RawQuery = q.Encode()
	return u.String()
}
func OpenDB(raw string) *Database {
	u := databaseURL(raw)
	q := u.Query()
	namespace := q.Get("search_path")
	if namespace == "" {
		namespace = "bsc"
		q.Set("search_path", namespace)
	}
	if !schemaName.MatchString(namespace) {
		panic(fmt.Errorf("invalid database namespace"))
	}
	q.Set("connect_timeout", "5")
	u.RawQuery = q.Encode()
	pool, err := sql.Open("pgx", u.String())
	must(err)
	pool.SetMaxOpenConns(4)
	pool.SetMaxIdleConns(4)
	pool.SetConnMaxIdleTime(5 * time.Minute)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if _, err = pool.ExecContext(ctx, `CREATE SCHEMA IF NOT EXISTS "`+namespace+`"`); err != nil {
		pool.Close()
		panic(err)
	}
	return &Database{DB: pool, DSN: u.String()}
}

// Queries use positional markers internally; only PostgreSQL is supported.
// Quoted SQL text is preserved, including escaped quotes and identifiers.
func bindSQL(query string) string {
	var b strings.Builder
	index := 1
	var quote byte
	for i := 0; i < len(query); i++ {
		c := query[i]
		if quote != 0 {
			b.WriteByte(c)
			if c == quote {
				if i+1 < len(query) && query[i+1] == quote {
					i++
					b.WriteByte(query[i])
				} else {
					quote = 0
				}
			}
		} else if c == '\'' || c == '"' {
			quote = c
			b.WriteByte(c)
		} else if c == '?' {
			fmt.Fprintf(&b, "$%d", index)
			index++
		} else {
			b.WriteByte(c)
		}
	}
	return b.String()
}
func (d *Database) Exec(q string, a ...any) (sql.Result, error) { return d.DB.Exec(bindSQL(q), a...) }
func (d *Database) Query(q string, a ...any) (*sql.Rows, error) { return d.DB.Query(bindSQL(q), a...) }
func (d *Database) QueryRow(q string, a ...any) *sql.Row        { return d.DB.QueryRow(bindSQL(q), a...) }

type databaseTx struct{ *sql.Tx }

func (d databaseTx) Exec(q string, a ...any) (sql.Result, error) { return d.Tx.Exec(bindSQL(q), a...) }
func (d databaseTx) Query(q string, a ...any) (*sql.Rows, error) { return d.Tx.Query(bindSQL(q), a...) }
func (d databaseTx) QueryRow(q string, a ...any) *sql.Row        { return d.Tx.QueryRow(bindSQL(q), a...) }
