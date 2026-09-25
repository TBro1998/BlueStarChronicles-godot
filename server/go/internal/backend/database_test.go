package backend

import (
	"os"
	"strings"
	"testing"
)

// Every test runs against real PostgreSQL in a disposable namespace. Missing
// infrastructure is a failure, not a skipped persistence test.
func testDatabase(t testing.TB) string {
	t.Helper()
	raw := os.Getenv("BSC_TEST_DATABASE_URL")
	if raw == "" {
		t.Fatal("BSC_TEST_DATABASE_URL is required (see server/go/README.md)")
	}
	dsn := scopedDatabase(raw, "t"+randomHex(6))
	db := OpenDB(dsn)
	db.Close()
	t.Cleanup(func() {
		admin := OpenDB(raw)
		defer admin.Close()
		prefix := databaseURL(dsn).Query().Get("search_path")
		rows, err := admin.Query("SELECT schema_name FROM information_schema.schemata WHERE schema_name=? OR left(schema_name,length(?))=?", prefix, prefix+"_", prefix+"_")
		if err != nil {
			t.Error(err)
			return
		}
		names := []string{}
		for rows.Next() {
			var name string
			must(rows.Scan(&name))
			names = append(names, name)
		}
		err = rows.Err()
		rows.Close()
		if err != nil {
			t.Error(err)
			return
		}
		for _, name := range names {
			if schemaName.MatchString(name) {
				if _, err = admin.Exec(`DROP SCHEMA "` + name + `" CASCADE`); err != nil {
					t.Error(err)
				}
			}
		}
	})
	return dsn
}

func injectFailure(db *Database, name, operation, table string) {
	exec(db, `CREATE FUNCTION `+name+`() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'injected'; END $$`)
	exec(db, `CREATE TRIGGER `+name+` BEFORE `+operation+` ON `+table+` FOR EACH ROW EXECUTE FUNCTION `+name+`()`)
}
func removeFailure(db *Database, name string) { exec(db, `DROP FUNCTION `+name+`() CASCADE`) }
func cloneTestDatabase(t testing.TB, source *Database, target string) {
	t.Helper()
	db := OpenDB(target)
	defer db.Close()
	from := databaseURL(source.DSN).Query().Get("search_path")
	rows, err := source.Query("SELECT tablename FROM pg_tables WHERE schemaname=current_schema()")
	if err != nil {
		t.Fatal(err)
	}
	tables := []string{}
	for rows.Next() {
		var table string
		must(rows.Scan(&table))
		tables = append(tables, table)
	}
	must(rows.Err())
	rows.Close()
	transaction(db, func(tx DB) {
		for _, table := range tables {
			if !schemaName.MatchString(table) {
				t.Fatal("invalid table")
			}
			qualified := `"` + from + `"."` + table + `"`
			exec(tx, `CREATE TABLE "`+table+`" (LIKE `+qualified+` INCLUDING ALL)`)
			exec(tx, `INSERT INTO "`+table+`" SELECT * FROM `+qualified)
		}
	})
}
func TestPostgresConfigurationAndBinding(t *testing.T) {
	for _, raw := range []string{"", ":memory:", "save.db", "file:save.db", "postgres://localhost/bsc?search_path=bad,public"} {
		func() {
			defer func() {
				if recover() == nil {
					t.Errorf("accepted invalid database configuration")
				}
			}()
			db := OpenDB(raw)
			db.Close()
		}()
	}
	if got := bindSQL(`SELECT '?', "?", ?, 'it''s ?' WHERE x=?`); got != `SELECT '?', "?", $1, 'it''s ?' WHERE x=$2` {
		t.Fatal(got)
	}
	dsn := testDatabase(t)
	if !strings.HasPrefix(dsn, "postgres") {
		t.Fatal("not PostgreSQL")
	}
}
