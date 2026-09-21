package backend

import (
	"database/sql"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// SeedFieldFixture creates an isolated development colony before admission starts.
// Exclusive creation prevents this helper from modifying an existing world or save.
func SeedFieldFixture(path, block string) error {
	return SeedResidentFixture(path, block, "test-owner", false)
}

// SeedResidentFixture is restricted to a new database, including for interactive online demos.
func SeedResidentFixture(path, block, owner string, idle bool) error {
	return SeedResidentFixtureWithScrap(path, block, owner, idle, 100)
}

// Only creates a new isolated fixture, never edits an existing colony.
func SeedResidentFixtureWithScrap(path, block, owner string, idle bool, scrap int64) error {
	if scrap < 0 || scrap > 100 {
		return fmt.Errorf("fixture scrap must be between 0 and 100")
	}
	identifier(owner)
	BlockKey(block)
	if err := os.MkdirAll(filepath.Dir(path), 0750); err != nil {
		return err
	}
	file, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	if err = file.Close(); err != nil {
		return err
	}
	j := NewJournal(path)
	defer j.Close()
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

// ActiveCount is an operator-side read-only drain guard, not a public endpoint.
func ActiveCount(path string, directory bool) (int64, error) {
	paths := []string{path}
	if directory {
		paths = nil
		entries, e := os.ReadDir(path)
		if e != nil {
			return 0, e
		}
		for _, entry := range entries {
			if !entry.IsDir() && strings.HasSuffix(entry.Name(), ".sqlite3") && entry.Name() != "domain.sqlite3" {
				paths = append(paths, filepath.Join(path, entry.Name()))
			}
		}
	}
	var total int64
	for _, p := range paths {
		db, e := openReadOnly(p)
		if e != nil {
			return 0, e
		}
		var count int64
		e = db.QueryRow(`SELECT COUNT(*) FROM admitted WHERE active=1 AND generation IN (SELECT json_extract(payload,'$.generation') FROM deployment WHERE singleton=1)`).Scan(&count)
		db.Close()
		if e != nil {
			return 0, e
		}
		total += count
	}
	return total, nil
}

// CopyDatabase must be called after draining and stopping service writers.
// VACUUM INTO copies a consistent committed SQLite image, including WAL contents.
func CopyDatabase(source, target string) error {
	if _, e := os.Stat(source); e != nil {
		return e
	}
	if _, e := os.Stat(target); e == nil {
		return fmt.Errorf("refusing to overwrite %s", target)
	} else if !os.IsNotExist(e) {
		return e
	}
	if e := os.MkdirAll(filepath.Dir(target), 0750); e != nil {
		return e
	}
	db, e := sql.Open("sqlite", source)
	if e != nil {
		return e
	}
	defer db.Close()
	_, e = db.Exec("VACUUM INTO ?", target)
	return e
}
