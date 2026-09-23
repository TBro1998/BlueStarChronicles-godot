package backend

// Construction is settled only in the domain journal. Terrain/path clearance is
// attested by the fenced dedicated executor; clients cannot call internal APIs.
func constructionTransition(s, cmd M) M {
	f := obj(s["field"])
	at := fieldInteger(cmd["now"], 0, 1<<53)
	require(truth(f["online"]), "online_field_required")
	require(f["generation"] == cmd["generation"] && f["writer"] == cmd["writer"] && n(f["lease_until"]) > at, "field_writer_fenced")
	c := obj(s["construction"])
	if len(c) == 0 {
		c = M{"schema": 1, "revision": 0, "collision_revision": 0, "buildings": M{}, "world": clone(f["world"]), "layout": clone(f["layout"])}
		s["construction"] = c
	}
	require(integer(cmd["build_revision"]) && n(cmd["build_revision"]) == n(c["revision"]), "build_revision_conflict")
	buildings := obj(c["buildings"])
	id := identifier(cmd["building"])
	kind := str(cmd["type"])
	if kind != "field_build_step" {
		require(s["owner"] == cmd["actor"], "owner_required")
	}
	switch kind {
	case "field_build_plan":
		require(!has(buildings, id), "building_exists")
		// Bound live objects and retained tombstones independently of transport.
		require(len(buildings) < 128, "building_capacity")
		cell := arr(cmd["cell"])
		require(len(cell) == 2, "invalid_build_cell")
		x, z := fieldInteger(cell[0], 2, 30), fieldInteger(cell[1], 2, 30)
		rotation := fieldInteger(cmd["rotation"], 0, 3)
		fieldNumber(cmd["height"], -10000, 10000)
		hx, hz := int64(2), int64(1)
		if rotation%2 == 1 {
			hx, hz = hz, hx
		}
		for _, value := range buildings {
			b := obj(value)
			if b["status"] == "cancelled" {
				continue
			}
			p := arr(b["cell"])
			bx, bz := int64(2), int64(1)
			if n(b["rotation"])%2 == 1 {
				bx, bz = bz, bx
			}
			dx, dz := (x-n(p[0]))*2, (z-n(p[1]))*2
			require(dx <= -hx-bx-1 || dx >= hx+bx+1 || dz <= -hz-bz-1 || dz >= hz+bz+1, "build_occupied")
		}
		for _, key := range []string{"source", "depot"} {
			p := arr(obj(f["layout"])[key])
			dx, dz := (x-n(p[0]))*2, (z-n(p[1]))*2
			require(dx < -hx-2 || dx > hx+2 || dz < -hz-2 || dz > hz+2, "build_work_site")
		}
		inv := obj(s["inventory"])
		require(n(inv["scrap"]) >= 4, "insufficient_inventory")
		inv["scrap"] = n(inv["scrap"]) - 4
		buildings[id] = M{"type": "scrap_store", "cell": clone(cell), "rotation": rotation, "height": cmd["height"], "status": "constructing", "progress": 0, "last_step": at, "cost": 4}
		c["collision_revision"] = n(c["collision_revision"]) + 1
	case "field_build_cancel":
		b := obj(buildings[id])
		require(b["status"] == "constructing", "building_not_constructing")
		b["status"] = "cancelled"
		inv := obj(s["inventory"])
		inv["scrap"] = n(inv["scrap"]) + n(b["cost"])
		c["collision_revision"] = n(c["collision_revision"]) + 1
	case "field_build_step":
		b := obj(buildings[id])
		require(b["status"] == "constructing", "building_not_constructing")
		require(at >= n(b["last_step"])+2, "construction_not_due")
		b["progress"] = n(b["progress"]) + 1
		b["last_step"] = at
		if n(b["progress"]) == 5 {
			b["status"] = "completed"
		}
	default:
		fail(409, "unknown_construction_command")
	}
	c["revision"] = n(c["revision"]) + 1
	return s
}
