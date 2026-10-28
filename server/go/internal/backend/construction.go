package backend

// Buildings are placed as single 2x2m cells (2026-10-17 placement decision),
// matching construction_authority.gd. A plan names exactly one grid cell and
// rotation only picks the art's facing: there are no connection faces, no
// stacked floors and no part-level snapping to validate.
// The live building-type whitelist lives in the Godot reducer; the Go campaign
// branch keeps its frozen three-type list for historical event replay only.
//
// separated reports whether two cells keep at least `gap` empty grid cells
// between them, in cell units rather than the old 4x2m metre extents.
// constructionCellLimit matches ConstructionAuthority.CELL_LIMIT: 16 km either
// way of the field origin, past the edge of any block.
const constructionCellLimit = 8192

func separated(one, other [2]int64, gap int64) bool {
	dx, dz := one[0]-other[0], one[1]-other[1]
	if dx < 0 {
		dx = -dx
	}
	if dz < 0 {
		dz = -dz
	}
	return dx > gap || dz > gap
}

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
		// Any cell in the block (2026-10-28), counted from the field origin; the
		// dedicated server checks the footprint really lies inside the block. The
		// three types this branch knows are none of the field-bound ones.
		x, z := fieldInteger(cell[0], -constructionCellLimit, constructionCellLimit), fieldInteger(cell[1], -constructionCellLimit, constructionCellLimit)
		rotation := fieldInteger(cmd["rotation"], 0, 3)
		fieldNumber(cmd["height"], -10000, 10000)
		plan := [2]int64{x, z}
		for _, value := range buildings {
			b := obj(value)
			if b["status"] == "cancelled" {
				continue
			}
			p := arr(b["cell"])
			require(separated(plan, [2]int64{n(p[0]), n(p[1])}, 1), "build_occupied")
		}
		for _, key := range []string{"source", "depot"} {
			p := arr(obj(f["layout"])[key])
			require(separated(plan, [2]int64{n(p[0]), n(p[1])}, 2), "build_work_site")
		}
		// Defence batch prices (2026-10-18) match ConstructionAuthority.BUILDING_COSTS.
		cost := int64(4)
		if price, ok := map[string]int64{"barricade": 2, "bunker": 6, "sentry": 4}[str(cmd["building_type"])]; ok {
			cost = price
		}
		inv := obj(s["inventory"])
		require(n(inv["scrap"]) >= cost, "insufficient_inventory")
		inv["scrap"] = n(inv["scrap"]) - cost
		buildings[id] = M{"type": "scrap_store", "cell": clone(cell), "rotation": rotation, "height": cmd["height"], "status": "constructing", "progress": 0, "last_step": at, "cost": cost}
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
