package backend

import (
	"path/filepath"
	"testing"
)

func TestFiniteResidentFixtureDoesNotOverwriteExistingState(t *testing.T) {
	path := filepath.Join(t.TempDir(), "fixture.sqlite")
	block := "grid-v1/6029/2424"
	if err := SeedResidentFixtureWithScrap(path, block, "owner", true, 13); err != nil {
		t.Fatal(err)
	}
	j := NewJournal(path)
	before := j.Read(block)
	j.Close()
	if n(obj(obj(before["state"])["resources"])["scrap"]) != 13 {
		t.Fatal("fixture resource amount ignored")
	}
	if err := SeedResidentFixtureWithScrap(path, block, "owner", true, 100); err == nil {
		t.Fatal("fixture overwrote existing database")
	}
	reopened := NewJournal(path)
	defer reopened.Close()
	if !equal(before, reopened.Read(block)) {
		t.Fatal("failed fixture creation changed existing state")
	}
	reopened.Replay(block, false)
	for _, amount := range []int64{-1, 101} {
		if err := SeedResidentFixtureWithScrap(filepath.Join(t.TempDir(), "bad.sqlite"), block, "owner", true, amount); err == nil {
			t.Fatal("invalid fixture amount accepted")
		}
	}
}
