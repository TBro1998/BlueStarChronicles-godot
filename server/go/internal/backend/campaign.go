package backend

import (
	"database/sql"
	"strings"
)

// M7 is an explicit event migration. Old events keep their original reducer,
// including M6's alloy medicine, so historical hashes remain reproducible.
func campaignProfile() M {
	return M{"health": 100, "life": "alive", "ship_block": "", "ship_status": "unplaced", "respawns": 0}
}
func campaignPlayer(s M, id string) M {
	players := obj(obj(s["industry"])["players"])
	if !has(players, id) {
		players[id] = campaignProfile()
	}
	return obj(players[id])
}
func campaignInventory(s M, actor string) M {
	a := obj(obj(obj(s["campaign"])["assets"])[actor])
	require(len(a) > 0 && a["status"] == "active", "asset_required")
	return obj(a["inventory"])
}
func campaignOwns(s M, actor any, asset M) bool { return asset["owner"] == actor }

// Arriving at a block deploys the player's ship when they own none.
// This grants access, never extra assets: a player already flying a ship keeps
// exactly that one, and a player with an active base here receives nothing.
func campaignAutoDeploy(s, c M, actor string) {
	assets := obj(c["assets"])
	if !validIdentifier(actor) {
		return
	}
	p := campaignPlayer(s, actor)
	// Only an able player takes delivery of a ship: staying dead or downed across
	// a transfer must never be silently undone by arriving somewhere.
	if p["ship_status"] == "active" || p["life"] != "alive" {
		return
	}
	if existing := obj(assets[actor]); len(existing) > 0 && existing["status"] == "active" {
		return
	}
	positions := []int64{10, 22, 4, 28}
	cell := []any{positions[len(assets)%4], positions[len(assets)/4%4]}
	if existing := obj(assets[actor]); len(existing) > 0 {
		cell = arr(clone(existing["cell"]))
	}
	if len(assets) >= 16 && !has(assets, actor) {
		return
	}
	oldInv := obj(obj(assets[actor])["inventory"])
	c["lost_scrap_equivalent"] = n(c["lost_scrap_equivalent"]) + n(oldInv["scrap"]) + 2*n(oldInv["alloy"])
	scrap, food := int64(12), int64(100)
	if n(c["schema"]) >= 2 {
		p["ship_supply_grants"] = n(p["ship_supply_grants"]) + 1
	}
	c["issued_scrap"] = n(c["issued_scrap"]) + scrap
	p["ship_block"] = c["block"]
	p["ship_status"] = "active"
	assets[actor] = M{"kind": "ship", "status": "active", "health": 200, "shield": 100, "cell": cell, "inventory": M{"scrap": scrap, "parts": 0, "grain": 0, "food": food, "alloy": 0, "wheat": 0, "herbs": 0, "fruit": 0, "medicine": 0}}
}
func campaignAlive(s M, actor string) {
	require(campaignPlayer(s, actor)["life"] == "alive", "player_incapacitated")
}
func migrateCampaign(s M, block string) {
	if has(s, "campaign") {
		return
	}
	s["campaign"] = M{"schema": 1, "block": block, "assets": M{}, "production_revision": 0}
	if !has(s, "industry") {
		s["industry"] = M{"schema": 1, "revision": 0, "order": M{}, "defense": M{"status": "ready"}, "players": M{}}
	}
	for _, v := range obj(obj(s["industry"])["players"]) {
		p := obj(v)
		p["life"] = "alive"
		if n(p["health"]) <= 0 {
			p["life"] = "downed"
		}
		p["ship_block"] = ""
		p["ship_status"] = "unplaced"
		p["respawns"] = 0
	}
	if owner := str(s["owner"]); owner != "" {
		obj(obj(s["campaign"])["assets"])[owner] = M{"kind": "ship", "status": "active", "health": 200, "shield": 100, "inventory": clone(s["inventory"]), "cell": []any{16, 16}}
		p := campaignPlayer(s, owner)
		p["ship_block"] = block
		p["ship_status"] = "active"
		for _, v := range obj(s["residents"]) {
			obj(v)["owner"] = owner
		}
		for _, v := range obj(obj(s["construction"])["buildings"]) {
			obj(v)["owner"] = owner
		}
		order := obj(obj(s["industry"])["order"])
		if len(order) > 0 {
			order["owner"] = owner
		}
	}
	if f := obj(s["field"]); len(f) > 0 {
		f["campaign"] = true
		obj(f["snapshot"])["delivered_by"] = M{}
	}
	delete(s, "owner")
	s["inventory"] = M{"scrap": 0, "parts": 0, "grain": 0, "food": 0}
}
func campaignTransition(s, cmd M) M {
	kind, actor := str(cmd["type"]), str(cmd["actor"])
	if kind == "campaign_migrate" {
		migrateCampaign(s, str(cmd["block"]))
		for id, p := range obj(cmd["profiles"]) {
			obj(obj(s["industry"])["players"])[id] = clone(p)
			a := obj(obj(obj(s["campaign"])["assets"])[id])
			if len(a) > 0 && (obj(p)["ship_block"] != cmd["block"] || obj(p)["ship_status"] != "active") {
				a["kind"] = "outpost"
			}
		}
		return s
	}
	c, m := obj(s["campaign"]), obj(s["industry"])
	for id, p := range obj(cmd["profiles"]) {
		obj(m["players"])[id] = clone(p)
	}
	assets := obj(c["assets"])
	at := n(cmd["now"])
	switch kind {
	case "expedition_migrate":
		c["schema"] = 2
		return s
	// Frozen replay/oracle logic, not an accepted live menu command.
	case "load_scrap", "unload_scrap":
		require(n(c["schema"]) >= 2, "expedition_required")
		campaignAlive(s, actor)
		inv := campaignInventory(s, actor)
		p := campaignPlayer(s, actor)
		require(p["current_block"] == c["block"], "cargo_at_current_block")
		if !has(p, "items") {
			p["items"] = M{}
		}
		items := obj(p["items"])
		if kind == "load_scrap" {
			require(n(inv["scrap"]) >= 4, "scrap_required")
			require(n(items["scrap"]) <= 16, "cargo_capacity")
			inv["scrap"] = n(inv["scrap"]) - 4
			items["scrap"] = n(items["scrap"]) + 4
			c["exported_scrap"] = n(c["exported_scrap"]) + 4
		} else {
			require(n(items["scrap"]) >= 4, "cargo_required")
			items["scrap"] = n(items["scrap"]) - 4
			inv["scrap"] = n(inv["scrap"]) + 4
			c["imported_scrap"] = n(c["imported_scrap"]) + 4
		}
		return s
	case "campaign_arrive":
		campaignPlayer(s, actor)["current_block"] = c["block"]
		// Arriving is all that entering a block requires. A player who owns no
		// active ship is given one here; the one-active-ship rule itself is
		// unchanged, so travelling to a second block never grants a second ship.
		campaignAutoDeploy(s, c, actor)
		return s
	case "deploy_ship", "establish_outpost":
		identifier(actor)
		p := campaignPlayer(s, actor)
		require(p["life"] != "downed", "player_incapacitated")
		if kind == "deploy_ship" {
			require(p["ship_status"] != "active", "ship_already_deployed")
			require(p["ship_block"] != c["block"] || p["ship_status"] != "escaping", "choose_new_ship_block")
		} else {
			campaignAlive(s, actor)
			require(p["ship_status"] == "active", "ship_required")
		}
		require(!has(assets, actor) || obj(assets[actor])["status"] != "active", "asset_exists")
		assetKind := "outpost"
		if kind == "deploy_ship" {
			assetKind = "ship"
			p["ship_block"] = c["block"]
			p["ship_status"] = "active"
		}
		// Supply belongs to a concrete base, never to ownership of the map block.
		positions := []int64{10, 22, 4, 28}
		cell := []any{positions[len(assets)%4], positions[len(assets)/4%4]}
		if existing := obj(assets[actor]); len(existing) > 0 {
			cell = arr(clone(existing["cell"]))
		}
		require(len(assets) < 16 || has(assets, actor), "asset_capacity")
		oldInv := obj(obj(assets[actor])["inventory"])
		c["lost_scrap_equivalent"] = n(c["lost_scrap_equivalent"]) + n(oldInv["scrap"]) + 2*n(oldInv["alloy"])
		scrap, food := int64(12), int64(100)
		if n(c["schema"]) >= 2 {
			if kind == "establish_outpost" {
				items := obj(p["items"])
				require(n(items["scrap"]) >= 4, "cargo_required")
				items["scrap"] = n(items["scrap"]) - 4
				c["outpost_scrap_spent"] = n(c["outpost_scrap_spent"]) + 4
				c["imported_scrap"] = n(c["imported_scrap"]) + 4
				scrap, food = 0, 0
			} else {
				p["ship_supply_grants"] = n(p["ship_supply_grants"]) + 1
			}
		}
		c["issued_scrap"] = n(c["issued_scrap"]) + scrap
		assets[actor] = M{"kind": assetKind, "status": "active", "health": 200, "shield": 100, "cell": cell, "inventory": M{"scrap": scrap, "parts": 0, "grain": 0, "food": food, "alloy": 0, "wheat": 0, "herbs": 0, "fruit": 0, "medicine": 0}}
		return s
	case "assign", "unregister", "consume":
		campaignAlive(s, actor)
		inv := campaignInventory(s, actor)
		if kind != "consume" {
			require(campaignOwns(s, actor, obj(obj(s["residents"])[str(cmd["resident"])])), "asset_owner_required")
		}
		s["inventory"] = inv
		delete(s, "campaign")
		s = Apply(s, cmd)
		s["campaign"] = c
		delete(s, "owner")
		obj(assets[actor])["inventory"] = s["inventory"]
		s["inventory"] = M{"scrap": 0, "parts": 0, "grain": 0, "food": 0}
		return s
	}
	if strings.HasPrefix(kind, "field_build_") {
		if kind != "field_build_step" {
			campaignAlive(s, actor)
			if kind == "field_build_cancel" {
				require(campaignOwns(s, actor, obj(obj(obj(s["construction"])["buildings"])[str(cmd["building"])])), "asset_owner_required")
			}
			s["inventory"] = campaignInventory(s, actor)
		}
		buildingType := str(fallback(cmd, "building_type", "scrap_store"))
		require(buildingType == "scrap_store" || buildingType == "farm" || buildingType == "hospital", "invalid_building_type")
		s["owner"] = actor
		s = constructionTransition(s, cmd)
		delete(s, "owner")
		if kind != "field_build_step" {
			obj(assets[actor])["inventory"] = s["inventory"]
		}
		s["inventory"] = M{"scrap": 0, "parts": 0, "grain": 0, "food": 0}
		if kind == "field_build_plan" {
			b := obj(obj(obj(s["construction"])["buildings"])[str(cmd["building"])])
			b["type"] = buildingType
			b["owner"] = actor
			b["crop"] = "wheat"
			b["last_production"] = at
		}
		return s
	}
	if strings.HasPrefix(kind, "field_industry_") {
		return campaignIndustry(s, cmd)
	}
	if kind == "field_task" {
		campaignAlive(s, actor)
		campaignInventory(s, actor)
		require(campaignOwns(s, actor, obj(obj(s["residents"])[str(cmd["resident"])])), "asset_owner_required")
		s["owner"] = actor
	}
	if kind == "field_acquire" {
		s["owner"] = "field-executor"
	}
	if strings.HasPrefix(kind, "field_") {
		previous := obj(obj(obj(s["field"])["snapshot"])["delivered_by"])
		totals := obj(obj(cmd["snapshot"])["delivered_by"])
		if kind == "field_save" || kind == "field_refill" || kind == "field_sleep" || kind == "field_release" {
			delta := n(obj(cmd["snapshot"])["delivered"]) - n(obj(obj(s["field"])["snapshot"])["delivered"])
			credited := int64(0)
			for id, value := range previous {
				require(has(totals, id) && n(totals[id]) >= n(value), "delivery_reversal")
			}
			for id, v := range totals {
				q := fieldInteger(v, 0, 1<<53) - n(previous[id])
				require(q >= 0, "delivery_reversal")
				credited += q
				owner := str(obj(obj(s["residents"])[id])["owner"])
				require(owner != "" && has(assets, owner), "resident_missing")
				inv := obj(obj(assets[owner])["inventory"])
				inv["scrap"] = n(inv["scrap"]) + q
			}
			require(credited == delta, "delivery_not_conserved")
		}
		s = fieldTransition(s, cmd)
		delete(s, "owner")
		s["inventory"] = M{"scrap": 0, "parts": 0, "grain": 0, "food": 0}
		return s
	}
	if kind == "advance" {
		// Complete already reserved cargo once, but do not create offline crops,
		// raids or healing. Goods retain their resident owner's inventory.
		for id, value := range obj(obj(s["dormant_field"])["units"]) {
			u := obj(value)
			if n(u["cargo"]) > 0 || truth(u["reserved"]) {
				owner := str(obj(obj(s["residents"])[id])["owner"])
				inv := obj(obj(assets[owner])["inventory"])
				inv["scrap"] = n(inv["scrap"]) + n(u["cargo"])
				if truth(u["reserved"]) {
					inv["scrap"] = n(inv["scrap"]) + 1
				}
				u["cargo"] = 0
				u["reserved"] = false
			}
		}
		s["cursor"] = cmd["through"]
		return s
	}
	fail(409, "unknown_campaign_command")
	return nil
}
func campaignDamage(p M, damage int64) {
	if p["life"] != "alive" {
		return
	}
	p["health"] = max(0, n(p["health"])-damage)
	if n(p["health"]) == 0 {
		p["life"] = "downed"
	}
}
func campaignAttackAsset(s M, target string, damage int64) {
	a := obj(obj(obj(s["campaign"])["assets"])[target])
	require(a["status"] == "active", "asset_inactive")
	shield := n(a["shield"])
	a["shield"] = max(0, shield-damage)
	a["health"] = max(0, n(a["health"])-max(0, damage-shield))
	if n(a["health"]) == 0 {
		a["status"] = "destroyed"
		if a["kind"] == "ship" {
			p := campaignPlayer(s, target)
			p["ship_status"] = "escaping"
		}
	}
}
func campaignIndustry(s, cmd M) M {
	f, m, c := obj(s["field"]), obj(s["industry"]), obj(s["campaign"])
	at := fieldInteger(cmd["now"], 0, 1<<53)
	require(truth(f["online"]), "online_field_required")
	require(f["generation"] == cmd["generation"] && f["writer"] == cmd["writer"] && n(f["lease_until"]) > at, "field_writer_fenced")
	require(integer(cmd["industry_revision"]) && n(cmd["industry_revision"]) == n(m["revision"]), "industry_revision_conflict")
	kind, actor := strings.TrimPrefix(str(cmd["type"]), "field_industry_"), str(cmd["actor"])
	defense := obj(m["defense"])
	assets := obj(c["assets"])
	switch kind {
	case "configure", "pickup", "process", "deliver":
		order := obj(m["order"])
		if kind == "configure" {
			campaignAlive(s, actor)
			require(len(order) == 0 || order["owner"] == actor || order["phase"] == "idle" && !truth(order["enabled"]), "workstation_busy")
			if truth(cmd["enabled"]) {
				b := obj(obj(obj(s["construction"])["buildings"])[str(cmd["building"])])
				require(b["owner"] == actor && b["type"] == "scrap_store", "asset_owner_required")
				require(obj(obj(s["residents"])[str(cmd["resident"])])["owner"] == actor, "asset_owner_required")
			}
		} else {
			actor = str(order["owner"])
		}
		s["owner"] = actor
		s["inventory"] = campaignInventory(s, actor)
		result := industryTransition(s, cmd)
		obj(obj(result["industry"])["order"])["owner"] = actor
		obj(assets[actor])["inventory"] = result["inventory"]
		result["inventory"] = M{"scrap": 0, "parts": 0, "grain": 0, "food": 0}
		delete(result, "owner")
		return result
	case "crop":
		campaignAlive(s, actor)
		b := obj(obj(obj(s["construction"])["buildings"])[str(cmd["building"])])
		require(b["owner"] == actor && b["type"] == "farm" && b["status"] == "completed", "farm_required")
		crop := str(cmd["target"])
		require(crop == "wheat" || crop == "herbs" || crop == "fruit", "invalid_crop")
		b["crop"] = crop
		b["last_production"] = at
	case "produce":
		b := obj(obj(obj(s["construction"])["buildings"])[str(cmd["building"])])
		require(b["status"] == "completed", "building_not_completed")
		require(defense["status"] != "active", "danger_paused")
		require(at >= n(b["last_production"])+10, "production_not_due")
		inv := campaignInventory(s, str(b["owner"]))
		if b["type"] == "farm" {
			crop := str(b["crop"])
			require(n(inv[crop]) < 100, "crop_capacity")
			inv[crop] = n(inv[crop]) + 1
		} else {
			require(b["type"] == "hospital", "hospital_required")
			require(n(inv["herbs"]) >= 2, "herbs_required")
			require(n(inv["medicine"]) < 20, "medicine_capacity")
			inv["herbs"] = n(inv["herbs"]) - 2
			inv["medicine"] = n(inv["medicine"]) + 1
		}
		b["last_production"] = at
	case "take_medicine":
		campaignAlive(s, actor)
		inv := campaignInventory(s, actor)
		require(n(inv["medicine"]) > 0, "medicine_required")
		p := campaignPlayer(s, actor)
		if !has(p, "items") {
			p["items"] = M{}
		}
		items := obj(p["items"])
		require(n(items["medicine"]) < 20, "medicine_capacity")
		inv["medicine"] = n(inv["medicine"]) - 1
		items["medicine"] = n(items["medicine"]) + 1
	case "heal", "revive":
		campaignAlive(s, actor)
		p := campaignPlayer(s, identifier(cmd["target"]))
		require(p["life"] != "dead", "target_dead")
		require(n(p["health"]) < 100, "medical_full_health")
		items := obj(campaignPlayer(s, actor)["items"])
		require(n(items["medicine"]) > 0, "medicine_required")
		items["medicine"] = n(items["medicine"]) - 1
		p["health"] = min(100, n(p["health"])+50)
		p["life"] = "alive"
		m["medicine_spent"] = n(m["medicine_spent"]) + 1
	case "die":
		p := campaignPlayer(s, actor)
		require(p["life"] == "downed", "downed_required")
		p["life"] = "dead"
	case "respawn":
		p := campaignPlayer(s, actor)
		require(p["life"] == "dead", "dead_required")
		require(p["ship_status"] == "active", "ship_required")
		require(p["ship_block"] == c["block"], "respawn_at_ship")
		p["health"] = 100
		p["life"] = "alive"
		p["respawns"] = n(p["respawns"]) + 1
	case "repair":
		campaignAlive(s, actor)
		a := obj(assets[actor])
		inv := campaignInventory(s, actor)
		require(defense["status"] != "active", "danger_paused")
		require(n(a["shield"]) < 100 || n(a["health"]) < 200, "asset_full_health")
		require(n(inv["alloy"]) >= 2, "alloy_required")
		inv["alloy"] = n(inv["alloy"]) - 2
		m["repair_alloy_spent"] = n(m["repair_alloy_spent"]) + 2
		a["shield"] = 100
		a["health"] = 200
	case "start":
		campaignAlive(s, actor)
		campaignInventory(s, actor)
		require(defense["status"] != "active", "defense_already_started")
		require(at >= n(defense["ended_at"])+10, "defense_cooldown")
		require(n(obj(assets[actor])["shield"]) > 0, "repair_required")
		m["defense"] = M{"status": "active", "health": 100, "cell": industryCell(cmd["cell"]), "steps": 0, "last_step": at, "round": n(defense["round"]) + 1, "base": actor}
	case "tick":
		require(defense["status"] == "active", "defense_inactive")
		require(at >= n(defense["last_step"])+1, "industry_not_due")
		cell := industryCell(cmd["cell"])
		old := arr(defense["cell"])
		dx, dz := num(cell[0])-num(old[0]), num(cell[1])-num(old[1])
		require(dx*dx+dz*dz <= 1.0001, "enemy_speed_invalid")
		defense["cell"] = cell
		defense["last_step"] = at
		defense["steps"] = n(defense["steps"]) + 1
		if target := str(cmd["target"]); target != "" {
			campaignDamage(campaignPlayer(s, target), 10)
		}
		if truth(cmd["hit_base"]) {
			campaignAttackAsset(s, str(defense["base"]), 10)
		}
		if obj(assets[str(defense["base"])])["status"] != "active" {
			defense["status"] = "lost"
			defense["ended_at"] = at
		} else if n(defense["steps"]) >= 90 {
			defense["status"] = "retreated"
			defense["ended_at"] = at
		}
	case "shoot", "attack_player", "attack_base", "execute":
		campaignAlive(s, actor)
		p := campaignPlayer(s, actor)
		require(at >= n(p["last_shot"])+1, "weapon_cooldown")
		target := str(cmd["target"])
		if kind == "shoot" {
			require(defense["status"] == "active", "defense_inactive")
			defense["health"] = max(0, n(defense["health"])-25)
			if n(defense["health"]) == 0 {
				defense["status"] = "won"
				defense["ended_at"] = at
				inv := campaignInventory(s, str(defense["base"]))
				inv["alloy"] = n(inv["alloy"]) + 2
				m["defense_rewards"] = n(m["defense_rewards"]) + 2
			}
		} else {
			require(target != actor, "friendly_target")
			if kind == "attack_base" {
				campaignAttackAsset(s, target, 25)
			} else {
				victim := campaignPlayer(s, identifier(target))
				if kind == "execute" {
					require(victim["life"] == "downed", "downed_required")
					victim["life"] = "dead"
				} else {
					require(victim["life"] == "alive", "target_incapacitated")
					campaignDamage(victim, 25)
				}
			}
		}
		p["last_shot"] = at
	default:
		fail(409, "unknown_industry_command")
	}
	m["revision"] = n(m["revision"]) + 1
	return s
}

// Campaign profiles are a global projection in the SAME transaction as the
// block event. Reducers consume recorded inputs, never query mutable world data.
func campaignStoredProfile(db DB, id string) M {
	var raw string
	e := db.QueryRow("SELECT payload FROM campaign_players WHERE player=?", id).Scan(&raw)
	if e == sql.ErrNoRows {
		return campaignProfile()
	}
	must(e)
	return obj(decode([]byte(raw)))
}
func (j *Journal) EnableCampaign(block string) {
	j.Mu.Lock()
	defer j.Mu.Unlock()
	if has(obj(j.read(block)["state"]), "campaign") {
		return
	}
	j.command(block, "m7-migrate", M{"type": "campaign_migrate", "block": block}, nil, nil, nil, true)
}
func (j *Journal) CampaignProfile(actor string) M {
	j.Mu.Lock()
	defer j.Mu.Unlock()
	return campaignStoredProfile(j.DB, actor)
}
func (j *Journal) CampaignArrive(block, actor, ticket string) {
	j.Mu.Lock()
	defer j.Mu.Unlock()
	if !has(obj(j.read(block)["state"]), "campaign") {
		return
	}
	j.command(block, "arrive-"+ticket[:32], M{"type": "campaign_arrive", "actor": actor}, nil, nil, nil, true)
}
