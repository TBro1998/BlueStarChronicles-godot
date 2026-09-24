package backend

// Industry shares the journal transaction and writer fence with construction.
// Geometry is attested only by the dedicated server, never by public clients.
func industryTransition(s, cmd M) M {
	f := obj(s["field"])
	at := fieldInteger(cmd["now"], 0, 1<<53)
	require(truth(f["online"]), "online_field_required")
	require(f["generation"] == cmd["generation"] && f["writer"] == cmd["writer"] && n(f["lease_until"]) > at, "field_writer_fenced")
	m := obj(s["industry"])
	if len(m) == 0 {
		m = M{"schema": 1, "revision": 0, "order": M{}, "defense": M{"status": "ready"}, "players": M{}}
		s["industry"] = m
	}
	require(integer(cmd["industry_revision"]) && n(cmd["industry_revision"]) == n(m["revision"]), "industry_revision_conflict")
	inv, order, defense := obj(s["inventory"]), obj(m["order"]), obj(m["defense"])
	kind := str(cmd["type"])
	if kind == "field_industry_configure" || kind == "field_industry_start" || kind == "field_industry_shoot" || kind == "field_industry_heal" || kind == "field_industry_revive" {
		require(s["owner"] == cmd["actor"], "owner_required")
	}
	switch kind {
	case "field_industry_configure":
		enabled, ok := cmd["enabled"].(bool)
		require(ok, "invalid_enabled")
		require(len(order) == 0 || order["phase"] == "idle" || !enabled, "industry_in_transit")
		if !enabled {
			require(len(order) > 0, "industry_unconfigured")
			order["enabled"] = false
			break
		}
		building, resident := identifier(cmd["building"]), identifier(cmd["resident"])
		require(obj(obj(obj(s["construction"])["buildings"])[building])["status"] == "completed", "building_not_completed")
		require(n(obj(obj(obj(f["snapshot"])["units"])[resident])["health"]) > 0, "resident_unavailable")
		m["order"] = M{"building": building, "resident": resident, "enabled": true, "phase": "idle", "progress": 0, "last_step": at}
	case "field_industry_pickup", "field_industry_process", "field_industry_deliver":
		require(len(order) > 0, "industry_unconfigured")
		require(defense["status"] != "active", "danger_paused")
		unit := obj(obj(obj(f["snapshot"])["units"])[str(order["resident"])])
		require(n(unit["health"]) > 0, "resident_unavailable")
		require(n(unit["cargo"]) == 0 && !truth(unit["reserved"]), "gather_cargo_pending")
		switch kind {
		case "field_industry_pickup":
			require(truth(order["enabled"]) && order["phase"] == "idle", "industry_stopped")
			require(n(inv["alloy"]) < 20, "alloy_capacity")
			require(n(inv["scrap"]) >= 2, "insufficient_inventory")
			inv["scrap"] = n(inv["scrap"]) - 2
			order["phase"] = "input"
			order["progress"] = 0
			order["last_step"] = at
		case "field_industry_process":
			require(order["phase"] == "input", "industry_wrong_phase")
			require(at >= n(order["last_step"])+1, "industry_not_due")
			order["progress"] = n(order["progress"]) + 1
			order["last_step"] = at
			if n(order["progress"]) == 3 {
				order["phase"] = "output"
			}
		case "field_industry_deliver":
			require(order["phase"] == "output", "industry_wrong_phase")
			require(n(inv["alloy"]) < 20, "alloy_capacity")
			inv["alloy"] = n(inv["alloy"]) + 1
			order["phase"] = "idle"
			order["progress"] = 0
		}
	case "field_industry_heal", "field_industry_revive":
		require(defense["status"] != "active", "medical_danger")
		building := identifier(cmd["building"])
		require(obj(obj(obj(s["construction"])["buildings"])[building])["status"] == "completed", "building_not_completed")
		target := identifier(cmd["target"])
		players := obj(m["players"])
		p := obj(players[target])
		health := int64(100)
		if len(p) > 0 {
			health = n(p["health"])
		}
		if kind == "field_industry_heal" {
			require(health > 0, "medical_requires_alive")
			require(health < 100, "medical_full_health")
		} else {
			require(health == 0, "medical_requires_dead")
		}
		require(n(inv["alloy"]) >= 1, "alloy_required")
		inv["alloy"] = n(inv["alloy"]) - 1
		m["medical_alloy_spent"] = n(m["medical_alloy_spent"]) + 1
		p["health"] = min(int64(100), health+50)
		players[target] = p
	case "field_industry_start":
		require(defense["status"] == "ready", "defense_already_started")
		require(n(inv["alloy"]) > 0, "alloy_required")
		cell := industryCell(cmd["cell"])
		m["defense"] = M{"status": "active", "health": 100, "cell": cell, "steps": 0, "last_step": at}
	case "field_industry_tick":
		require(defense["status"] == "active", "defense_inactive")
		require(at >= n(defense["last_step"])+1, "industry_not_due")
		cell := industryCell(cmd["cell"])
		old := arr(defense["cell"])
		dx, dz := num(cell[0])-num(old[0]), num(cell[1])-num(old[1])
		require(dx*dx+dz*dz <= 1.0001, "enemy_speed_invalid")
		defense["cell"] = cell
		defense["steps"] = n(defense["steps"]) + 1
		defense["last_step"] = at
		if cmd["target"] != "" {
			target := identifier(cmd["target"])
			players := obj(m["players"])
			p := obj(players[target])
			if len(p) == 0 {
				p = M{"health": 100, "last_shot": -1}
				players[target] = p
			}
			p["health"] = max(int64(0), n(p["health"])-10)
		}
		if n(defense["steps"]) >= 90 {
			defense["status"] = "retreated"
		}
	case "field_industry_shoot":
		require(defense["status"] == "active", "defense_inactive")
		players := obj(m["players"])
		id := str(cmd["actor"])
		p := obj(players[id])
		if len(p) == 0 {
			p = M{"health": 100, "last_shot": -1}
			players[id] = p
		}
		require(n(p["health"]) > 0, "player_dead")
		require(at >= n(p["last_shot"])+1, "weapon_cooldown")
		p["last_shot"] = at
		defense["health"] = max(int64(0), n(defense["health"])-25)
		if n(defense["health"]) == 0 {
			defense["status"] = "won"
		}
	default:
		fail(409, "unknown_industry_command")
	}
	m["revision"] = n(m["revision"]) + 1
	return s
}
func industryCell(value any) []any {
	cell := arr(value)
	require(len(cell) == 2, "invalid_enemy_cell")
	for _, v := range cell {
		fieldNumber(v, 0, 32)
	}
	return arr(clone(cell))
}
