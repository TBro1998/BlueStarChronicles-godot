package backend

import (
	"path/filepath"
	"testing"
)

func TestOperatorCopyAndDrainGuard(t *testing.T) {
	a, w, r, _ := admissionFixture(t)
	secret := str(a.Config["server_secret"])
	member := a.Redeem(redeemData(issue(a, w, "alice"), r, w, 42), secret)
	count, e := ActiveCount(str(a.Config["database"]), false)
	if e != nil || count != 1 {
		t.Fatal(count, e)
	}
	a.Release(member, secret)
	target := filepath.Join(t.TempDir(), "blocks", "copy.sqlite3")
	if e = CopyDatabase(str(a.Config["database"]), target); e != nil {
		t.Fatal(e)
	}
	if e = CopyDatabase(str(a.Config["database"]), target); e == nil {
		t.Fatal("overwrote existing backup")
	}
	count, e = ActiveCount(filepath.Dir(target), true)
	if e != nil || count != 0 {
		t.Fatal(count, e)
	}
	restored := NewAdmission(M{"database": target})
	defer restored.Close()
	if !equal(a.route(), restored.route()) {
		t.Fatal("backup lost route")
	}
	var consumed int
	must(restored.DB.QueryRow("SELECT consumed FROM tickets").Scan(&consumed))
	if consumed != 1 {
		t.Fatal("WAL state lost")
	}
}
