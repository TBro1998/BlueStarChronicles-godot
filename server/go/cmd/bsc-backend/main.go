package main

import (
	"bluestar/server/internal/backend"
	"flag"
	"fmt"
	"os"
)

func main() {
	defer func() {
		if p := recover(); p != nil {
			fmt.Fprintln(os.Stderr, "backend startup failed:", p)
			os.Exit(1)
		}
	}()
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: bsc-backend admission|scheduler|health|inspect|replay|active|copy-database|seed-field-fixture|seed-vehicle-fixture")
		os.Exit(2)
	}
	var err error
	switch os.Args[1] {
	case "seed-field-fixture":
		f := flag.NewFlagSet("seed-field-fixture", flag.ExitOnError)
		database := f.String("database", "", "new isolated fixture database")
		block := f.String("block", "grid-v1/3014/1212", "fixture block ID")
		owner := f.String("owner", "test-owner", "fixture owner identity")
		scrap := f.Int64("scrap", 100, "finite scrap in new isolated fixture (0-100)")
		idle := f.Bool("idle", false, "create idle residents for online task assignment")
		f.Parse(os.Args[2:])
		if *database == "" {
			err = fmt.Errorf("--database is required")
		} else {
			err = backend.SeedResidentFixtureWithScrap(backend.ResolveDatabase(*database), *block, *owner, *idle, *scrap)
		}
	case "seed-vehicle-fixture":
		f := flag.NewFlagSet("seed-vehicle-fixture", flag.ExitOnError)
		database := f.String("database", "domain", "PostgreSQL URL or configured scope")
		block := f.String("block", "", "sleeping campaign block ID")
		assets := f.Int("assets", 4, "expected number of active campaign assets")
		scrap := f.Int64("scrap", 200, "scrap added to each active asset (0-1000)")
		alloy := f.Int64("alloy", 60, "alloy added to each active asset (0-1000)")
		f.Parse(os.Args[2:])
		if *block == "" {
			err = fmt.Errorf("--block is required")
		} else {
			err = backend.SeedVehicleFixture(backend.ResolveDatabase(*database), *block, *assets, *scrap, *alloy)
		}
	case "active":
		f := flag.NewFlagSet("active", flag.ExitOnError)
		database := f.String("database", "admission", "PostgreSQL URL or configured scope")
		directory := f.String("directory", "", "scan per-block namespaces under a PostgreSQL URL or configured scope")
		f.Parse(os.Args[2:])
		path := *database
		if *directory != "" {
			path = *directory
		}
		var count int64
		count, err = backend.ActiveCount(backend.ResolveDatabase(path), *directory != "")
		if err == nil {
			fmt.Println(count)
		}
	case "copy-database":
		f := flag.NewFlagSet("copy-database", flag.ExitOnError)
		source := f.String("source", "", "source database (writers stopped)")
		target := f.String("target", "", "new destination database")
		f.Parse(os.Args[2:])
		err = backend.CopyDatabase(backend.ResolveDatabase(*source), *target)
	case "health":
		if len(os.Args) != 3 {
			os.Exit(2)
		}
		err = backend.Health(os.Args[2])
	case "inspect":
		f := flag.NewFlagSet("inspect", flag.ExitOnError)
		db := f.String("database", "admission", "PostgreSQL URL or configured scope")
		q := f.String("query", "", "read-only SQL query")
		f.Parse(os.Args[2:])
		err = backend.Inspect(backend.ResolveDatabase(*db), *q)
	case "replay":
		f := flag.NewFlagSet("replay", flag.ExitOnError)
		db := f.String("database", "domain", "PostgreSQL URL or configured scope")
		block := f.String("block", "", "block ID")
		f.Parse(os.Args[2:])
		err = backend.ReplayReadOnly(backend.ResolveDatabase(*db), *block)
	case "admission", "scheduler":
		kind := os.Args[1]
		f := flag.NewFlagSet(kind, flag.ExitOnError)
		path := f.String("config", "/run/secrets/"+kind+"_config", "configuration path")
		f.Parse(os.Args[2:])
		err = backend.Run(kind, *path)
	default:
		err = fmt.Errorf("unknown command")
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
