package backend

import (
	"context"
	"fmt"
	"os"
	osexec "os/exec"
)

func SeedFieldFixture(path, block string) error {
	return SeedResidentFixture(path, block, "test-owner", false)
}
func SeedResidentFixture(path, block, owner string, idle bool) error {
	return SeedResidentFixtureWithScrap(path, block, owner, idle, 100)
}

// Fixtures require an empty namespace. Hold a database lock for the whole build.
func SeedResidentFixtureWithScrap(path, block, owner string, idle bool, scrap int64) error {
	if scrap < 0 || scrap > 100 {
		return fmt.Errorf("fixture scrap must be between 0 and 100")
	}
	identifier(owner)
	BlockKey(block)
	j := NewJournal(path)
	defer j.Close()
	// A separate session lock protects creation without interfering with journal transactions.
	conn, err := j.DB.Conn(context.Background())
	if err != nil {
		return err
	}
	defer conn.Close()
	if _, err = conn.ExecContext(context.Background(), "SELECT pg_advisory_lock(hashtextextended(current_schema(), 1))"); err != nil {
		return err
	}
	defer conn.ExecContext(context.Background(), "SELECT pg_advisory_unlock(hashtextextended(current_schema(), 1))")
	if len(j.Blocks()) != 0 {
		return fmt.Errorf("fixture namespace must be empty")
	}
	j.Create(block, M{"scrap": scrap})
	j.Command(block, "claim", M{"type": "claim", "owner": owner}, owner, nil, nil, false)
	for i := 0; i < 3; i++ {
		rid := fmt.Sprintf("resident-%d", i)
		j.Command(block, "register-"+rid, M{"type": "register", "resident": rid}, owner, nil, nil, false)
		if !idle {
			j.Command(block, "assign-"+rid, M{"type": "assign", "resident": rid, "work": "gather_scrap"}, owner, nil, nil, false)
		}
	}
	return nil
}

// SeedVehicleFixture tops up the inventory of every active campaign asset in a
// sleeping block, the setup a vehicle-fleet soak needs before its players build
// and queue through the real commands. It only adds materials; buildings and
// vehicles still come from gameplay. The write is a construction-domain snapshot
// event, so Replay reproduces it, and issued_scrap records the grant so scrap
// conservation still balances.
func SeedVehicleFixture(path, block string, assets int, scrap, alloy int64) error {
	if scrap < 0 || scrap > 1000 || alloy < 0 || alloy > 1000 {
		return fmt.Errorf("fixture scrap and alloy must be between 0 and 1000")
	}
	if assets < 1 || assets > 16 {
		return fmt.Errorf("fixture assets must be between 1 and 16")
	}
	BlockKey(block)
	j := NewJournal(path)
	defer j.Close()
	var failure error
	func() {
		defer func() {
			if p := recover(); p != nil {
				failure = fmt.Errorf("%v", p)
			}
		}()
		transaction(j.DB, func(db DB) {
			exec(db, "SELECT 1 FROM colonies WHERE block=? FOR UPDATE", block)
			row := journalRow(db, block)
			state := obj(clone(row["state"]))
			// Admission writes into a running block through the field writer; the
			// fixture must land before anyone enters, never beside a live writer.
			require(!has(state, "field") && (row["mode"] != "active" || num(row["lease"]) <= j.Clock()), "fixture_block_active")
			campaign := obj(state["campaign"])
			active := 0
			for _, value := range obj(campaign["assets"]) {
				asset := obj(value)
				if asset["status"] != "active" {
					continue
				}
				active++
				inv := obj(asset["inventory"])
				inv["scrap"] = n(inv["scrap"]) + scrap
				inv["alloy"] = n(inv["alloy"]) + alloy
				campaign["issued_scrap"] = n(campaign["issued_scrap"]) + scrap + 2*alloy
			}
			require(active == assets, "fixture_assets_mismatch")
			id := fmt.Sprintf("fixture-vehicle-%d", n(row["sequence"])+1)
			event := M{"type": "godot_construction_snapshot", "request": M{"command_id": id, "fixture": "seed-vehicle-fixture", "state": state}}
			exec(db, "INSERT INTO domain_executors VALUES(?, 'construction', 'godot-v1') ON CONFLICT(block,domain) DO NOTHING", block)
			encoded := canonical(state)
			h := hash(encoded)
			next := digest(M{"prior": row["chain"], "command": event, "result": h})
			exec(db, "INSERT INTO events VALUES(?,?,?,?,?,?,?)", block, n(row["sequence"])+1, id, canonical(event), row["chain"], h, next)
			exec(db, "UPDATE colonies SET state=?,seq=?,chain=? WHERE block=?", encoded, n(row["sequence"])+1, next, block)
		})
	}()
	return failure
}

// ActiveCount scans either one admission namespace or its per-block namespaces.
func ActiveCount(path string, multiple bool) (int64, error) {
	db, err := openReadOnly(path)
	if err != nil {
		return 0, err
	}
	defer db.Close()
	schemas := []string{databaseURL(db.DSN).Query().Get("search_path")}
	if multiple {
		rows, e := db.Query("SELECT schema_name FROM information_schema.schemata WHERE left(schema_name, length(?))=? ORDER BY schema_name", schemas[0]+"_block_", schemas[0]+"_block_")
		if e != nil {
			return 0, e
		}
		schemas = nil
		for rows.Next() {
			var s string
			if e = rows.Scan(&s); e != nil {
				rows.Close()
				return 0, e
			}
			schemas = append(schemas, s)
		}
		err = rows.Err()
		rows.Close()
		if err != nil {
			return 0, err
		}
	}
	var total int64
	for _, s := range schemas {
		if !schemaName.MatchString(s) {
			return 0, fmt.Errorf("invalid namespace")
		}
		var count int64
		err = db.QueryRow(`SELECT COUNT(*) FROM "` + s + `".admitted WHERE active=1 AND generation IN (SELECT payload::jsonb->>'generation' FROM "` + s + `".deployment WHERE singleton=1)`).Scan(&count)
		if err != nil {
			return 0, err
		}
		total += count
	}
	return total, nil
}

// CopyDatabase writes a pg_dump custom archive. Restore with pg_restore into an
// empty database. The entire business database is backed up, including all scopes.
func CopyDatabase(source, target string) error {
	u := databaseURL(source)
	q := u.Query()
	q.Del("search_path")
	u.RawQuery = q.Encode()
	file, err := os.OpenFile(target, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	cmd := osexec.Command("pg_dump", "--format=custom", "--no-owner", "--no-privileges")
	cmd.Env = append(os.Environ(), "PGDATABASE="+u.String())
	cmd.Stdout = file
	err = cmd.Run()
	closeErr := file.Close()
	if err != nil {
		os.Remove(target)
		return fmt.Errorf("pg_dump failed: %w", err)
	}
	return closeErr
}
