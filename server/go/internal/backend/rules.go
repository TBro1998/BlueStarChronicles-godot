package backend

import (
	_ "embed"
	"strings"
	"unicode"
)

//go:embed rules.json
var rulesJSON []byte
var Rules = obj(decode(rulesJSON))
var RulesDigest = digest(Rules)

func identifier(v any) string {
	s, ok := v.(string)
	valid := ok && validIdentifier(s)
	require(valid, "invalid_identifier")
	return s
}

// Non-panicking form of the same rule, for automatic paths that must skip
// rather than reject when a stored actor id is unusable.
func validIdentifier(s string) bool {
	if len([]rune(s)) < 1 || len([]rune(s)) > 80 {
		return false
	}
	for _, r := range s {
		if !unicode.IsLetter(r) && !unicode.IsNumber(r) && r != '_' && r != '-' {
			return false
		}
	}
	return true
}
func initial(at int64, resources M) M {
	require(at >= 0, "invalid_time")
	for k, v := range resources {
		require((k == "scrap" || k == "grain") && integer(v) && n(v) >= 0, "invalid_resources")
	}
	return M{"schema": 1, "rules": Rules["version"], "rules_digest": RulesDigest, "cursor": at, "owner": nil, "residents": M{}, "inventory": M{"scrap": 0, "parts": 0, "grain": 0, "food": 0}, "resources": M{"scrap": fallback(resources, "scrap", 0), "grain": fallback(resources, "grain", 0)}, "reservations": M{}}
}
func cancel(s M, rid string) {
	inv := obj(s["inventory"])
	res := obj(s["reservations"])
	for item, count := range obj(res[rid]) {
		inv[item] = n(inv[item]) + n(count)
	}
	delete(res, rid)
	obj(obj(s["residents"])[rid])["progress"] = 0
}
func Apply(state, cmd M) M {
	s := obj(clone(state))
	kind := str(cmd["type"])
	if kind == "campaign_migrate" || has(s, "campaign") {
		return campaignTransition(s, cmd)
	}
	if strings.HasPrefix(kind, "field_industry_") {
		return industryTransition(s, cmd)
	}
	if strings.HasPrefix(kind, "field_build_") {
		return constructionTransition(s, cmd)
	}
	if kind == "field_acquire" || kind == "field_save" || kind == "field_release" || kind == "field_fallback" || kind == "field_task" || kind == "field_sleep" || kind == "field_refill" {
		return fieldTransition(s, cmd)
	}
	require(!has(s, "field"), "field_executor_active")
	residents := obj(s["residents"])
	inv := obj(s["inventory"])
	switch kind {
	case "claim":
		owner := identifier(cmd["owner"])
		require(s["owner"] == nil || s["owner"] == owner, "colony_owned")
		if s["owner"] == nil {
			inv["food"] = n(inv["food"]) + n(Rules["starter_food"])
		}
		s["owner"] = owner
	// Frozen legacy replay and trusted fixture seeding only. Registering is not a
	// player command: the HTTP and Journal paths reject anything outside their
	// allowed sets, and population will come from its own gameplay system.
	case "register":
		rid := identifier(cmd["resident"])
		require(!has(residents, rid) && len(residents) < 500, "resident_exists_or_capacity")
		residents[rid] = M{"hunger": 0, "fatigue": 0, "work": nil, "progress": 0, "status": "idle"}
	case "assign":
		rid := str(cmd["resident"])
		require(has(residents, rid), "resident_missing")
		work := cmd["work"]
		require(work == nil || work == "gather_scrap" || work == "gather_grain" || has(obj(Rules["recipes"]), str(work)), "invalid_work")
		cancel(s, rid)
		r := obj(residents[rid])
		r["work"] = work
		r["status"] = "idle"
	case "unregister":
		rid := str(cmd["resident"])
		require(has(residents, rid), "resident_missing")
		u := obj(obj(obj(s["dormant_field"])["units"])[rid])
		require(n(u["cargo"]) == 0 && !truth(u["reserved"]), "resident_has_pending_goods")
		delete(obj(obj(s["dormant_field"])["units"]), rid)
		cancel(s, rid)
		delete(residents, rid)
	case "consume":
		q := cmd["quantity"]
		require(integer(q) && n(q) > 0 && n(q) <= 1000000, "invalid_quantity")
		item := str(cmd["item"])
		require(has(inv, item) && n(inv[item]) >= n(q), "insufficient_inventory")
		inv[item] = n(inv[item]) - n(q)
	case "advance":
		target := cmd["through"]
		require(integer(target) && n(target) >= n(s["cursor"]), "time_reversal")
		steps := (n(target) - n(s["cursor"])) / n(Rules["step_seconds"])
		require(steps <= 240, "catchup_batch_limit")
		for i := int64(0); i < steps; i++ {
			for _, rid := range keys(residents) {
				stepResident(s, rid)
			}
			s["cursor"] = n(s["cursor"]) + n(Rules["step_seconds"])
		}
	default:
		fail(409, "unknown_command")
	}
	return s
}
func stepResident(s M, rid string) {
	r := obj(obj(s["residents"])[rid])
	inv := obj(s["inventory"])
	r["hunger"] = min(n(Rules["max_need"]), n(r["hunger"])+n(Rules["needs_per_step"]))
	if n(r["hunger"]) >= 60 && n(inv["food"]) > 0 {
		inv["food"] = n(inv["food"]) - 1
		r["hunger"] = max(0, n(r["hunger"])-n(Rules["food_relief"]))
	}
	if n(r["hunger"]) >= 100 {
		r["status"] = "hungry"
		return
	}
	if n(r["fatigue"]) >= 80 || (r["status"] == "resting" && n(r["fatigue"]) > 20) {
		r["fatigue"] = max(0, n(r["fatigue"])-n(Rules["rest_per_step"]))
		r["status"] = "resting"
		return
	}
	dormant := obj(s["dormant_field"])
	u := obj(obj(dormant["units"])[rid])
	if len(u) > 0 && n(u["health"]) <= 0 {
		r["status"] = "dead"
		return
	}
	// Carry/reservation was withheld from resources at handoff. Complete once,
	// even when the player stopped work before leaving; never spend it twice.
	if n(u["cargo"]) > 0 || truth(u["reserved"]) {
		inv["scrap"] = n(inv["scrap"]) + 1
		u["cargo"] = 0
		u["reserved"] = false
		u["position"] = clone(obj(dormant["layout"])["depot"])
		u["cooldown"] = 0.0
		r["fatigue"] = min(100, n(r["fatigue"])+n(Rules["fatigue_per_step"]))
		r["status"] = "working"
		return
	}
	if r["work"] == nil {
		r["fatigue"] = max(0, n(r["fatigue"])-n(Rules["rest_per_step"]))
		r["status"] = "idle"
		return
	}
	work := str(r["work"])
	if strings.HasPrefix(work, "gather_") {
		item := strings.TrimPrefix(work, "gather_")
		resources := obj(s["resources"])
		if n(resources[item]) <= 0 || item == "scrap" && looseScrap(resources) <= 0 {
			r["status"] = "resource_exhausted"
			return
		}
		resources[item] = n(resources[item]) - 1
		inv[item] = n(inv[item]) + 1
	} else {
		recipe := obj(obj(Rules["recipes"])[work])
		reservations := obj(s["reservations"])
		if !has(reservations, rid) {
			for k, v := range obj(recipe["inputs"]) {
				if n(inv[k]) < n(v) {
					r["status"] = "waiting_materials"
					return
				}
			}
			for k, v := range obj(recipe["inputs"]) {
				inv[k] = n(inv[k]) - n(v)
			}
			reservations[rid] = clone(recipe["inputs"])
		}
		r["progress"] = n(r["progress"]) + 1
		if n(r["progress"]) >= n(recipe["steps"]) {
			delete(reservations, rid)
			for k, v := range obj(recipe["outputs"]) {
				inv[k] = n(inv[k]) + n(v)
			}
			r["progress"] = 0
		}
	}
	r["fatigue"] = min(100, n(r["fatigue"])+n(Rules["fatigue_per_step"]))
	r["status"] = "working"
}
func fieldInteger(v any, lo, hi int64) int64 {
	require(integer(v) && n(v) >= lo && n(v) <= hi, "invalid_field_integer")
	return n(v)
}
func fieldNumber(v any, lo, hi float64) {
	require(numeric(v) && num(v) >= lo && num(v) <= hi, "invalid_field_number")
}
func validateLayout(v any) {
	m := obj(v)
	require(exact(m, "origin", "source", "depot", "terrain"), "invalid_field_layout")
	require(len(str(m["terrain"])) == 64, "invalid_field_terrain")
	for _, k := range []string{"origin", "source", "depot"} {
		pair := arr(m[k])
		require(len(pair) == 2, "invalid_field_vector")
		for _, v := range pair {
			if k == "origin" {
				fieldNumber(v, -100000, 100000)
			} else {
				fieldInteger(v, 0, 32)
			}
		}
	}
	require(!equal(m["source"], m["depot"]), "invalid_field_route")
}
func validateSnapshot(v any, f M) {
	s := obj(v)
	validShape := exact(s, "schema", "stock", "delivered", "dropped", "units")
	if has(f, "campaign") {
		validShape = exact(s, "schema", "stock", "delivered", "dropped", "units", "delivered_by")
	}
	require(validShape, "invalid_field_snapshot")
	require(integer(s["schema"]) && n(s["schema"]) == 1, "invalid_field_schema")
	total := int64(0)
	for _, k := range []string{"stock", "delivered", "dropped"} {
		total += fieldInteger(s[k], 0, n(f["budget"]))
	}
	units, ok := s["units"].(map[string]any)
	residents := arr(f["residents"])
	require(ok && len(units) == len(residents), "field_roster_mismatch")
	for _, rid := range residents {
		require(has(units, str(rid)), "field_roster_mismatch")
	}
	for _, v := range units {
		u := obj(v)
		require(exact(u, "position", "health", "cargo", "reserved", "cooldown"), "invalid_field_unit")
		p := arr(u["position"])
		require(len(p) == 2, "invalid_field_position")
		for _, x := range p {
			fieldNumber(x, 0, 32)
		}
		health := fieldInteger(u["health"], 0, 100)
		cargo := fieldInteger(u["cargo"], 0, 1)
		_, ok := u["reserved"].(bool)
		require(ok, "invalid_field_reservation")
		fieldNumber(u["cooldown"], 0, 1)
		require(!(cargo > 0 && truth(u["reserved"])), "field_double_carry")
		require(health > 0 || (cargo == 0 && !truth(u["reserved"])), "field_dead_cargo")
		total += cargo
		if truth(u["reserved"]) {
			total++
		}
	}
	require(total == n(f["budget"]), "field_stock_not_conserved")
	previous := obj(f["snapshot"])
	if len(previous) > 0 {
		for rid, v := range units {
			require(n(obj(v)["health"]) <= n(obj(obj(previous["units"])[rid])["health"]), "field_health_reversal")
		}
		require(n(s["delivered"]) >= n(previous["delivered"]) && n(s["dropped"]) >= n(previous["dropped"]), "field_counter_reversal")
	}
}
func fieldTransition(s, cmd M) M {
	at := fieldInteger(cmd["now"], 0, 1<<53)
	kind := cmd["type"]
	f := obj(s["field"])
	resources := obj(s["resources"])
	switch kind {
	case "field_acquire":
		generation := identifier(cmd["generation"])
		writer := identifier(cmd["writer"])
		world, ok := cmd["world"].(map[string]any)
		_, heightOK := world["heightfield"].(string)
		require(ok && heightOK, "invalid_field_world")
		if construction := obj(s["construction"]); len(construction) > 0 {
			require(equal(construction["world"], world) && equal(construction["layout"], cmd["layout"]), "construction_world_migration_required")
		}
		if len(f) == 0 {
			require(s["owner"] != nil, "owner_required")
			validateLayout(cmd["layout"])
			layout := obj(cmd["layout"])
			require(layout["terrain"] == world["heightfield"], "field_terrain_mismatch")
			residents := []any{}
			roster := obj(s["residents"])
			for _, rid := range keys(roster) {
				if (obj(roster[rid])["work"] == "gather_scrap" || (truth(cmd["online"]) && obj(roster[rid])["work"] == nil)) && len(residents) < 3 {
					residents = append(residents, rid)
				}
			}
			units := M{}
			dormant := obj(s["dormant_field"])
			pending := int64(0)
			if len(dormant) > 0 {
				require(truth(cmd["online"]), "online_field_required")
				require(equal(dormant["world"], world) && equal(dormant["layout"], layout), "field_world_migration_required")
				// Retain all previously present residents first, including unfinished cargo.
				candidates := residents
				residents = []any{}
				for _, rid := range keys(obj(dormant["units"])) {
					if has(roster, rid) {
						residents = append(residents, rid)
					}
				}
				for _, candidate := range candidates {
					if !has(obj(dormant["units"]), str(candidate)) && len(residents) < 3 {
						residents = append(residents, candidate)
					}
				}
			}
			for _, rid := range residents {
				u := obj(clone(obj(dormant["units"])[str(rid)]))
				if len(u) == 0 {
					u = M{"position": clone(layout["source"]), "health": 100, "cargo": 0, "reserved": false, "cooldown": 0.0}
				}
				pending += n(u["cargo"])
				if truth(u["reserved"]) {
					pending++
				}
				units[str(rid)] = u
			}
			require(len(residents) > 0 || has(s, "campaign"), "field_workers_required")
			stock := min(12-pending, looseScrap(resources))
			budget := stock + pending
			require(budget > 0 || truth(cmd["online"]), "field_resources_exhausted")
			resources["scrap"] = n(resources["scrap"]) - stock
			f = M{"schema": 1, "world": clone(world), "layout": clone(layout), "residents": residents, "budget": budget, "revision": 0, "snapshot": M{"schema": 1, "stock": stock, "delivered": 0, "dropped": 0, "units": units}}
			delete(s, "dormant_field")
			if truth(cmd["online"]) {
				f["online"] = true
				f["task_revision"] = 0
			}
			if has(s, "campaign") {
				f["campaign"] = true
				obj(f["snapshot"])["delivered_by"] = M{}
			}
			s["field"] = f
		} else {
			require(equal(f["world"], world), "field_world_migration_required")
			require(f["generation"] != generation || f["writer"] == writer || n(f["lease_until"]) <= at, "field_writer_busy")
			// Explicit opt-in adds task control without replacing the existing roster or escrow.
			if truth(cmd["online"]) && !truth(f["online"]) {
				f["online"] = true
				f["task_revision"] = 0
			}
		}
		f["generation"] = generation
		f["writer"] = writer
		f["lease_until"] = at + 15
	case "field_task":
		require(truth(f["online"]), "online_field_required")
		require(f["generation"] == cmd["generation"] && f["writer"] == cmd["writer"] && n(f["lease_until"]) > at, "field_writer_fenced")
		require(s["owner"] == cmd["actor"], "owner_required")
		require(integer(cmd["task_revision"]) && n(cmd["task_revision"]) == n(f["task_revision"]), "task_revision_conflict")
		rid := str(cmd["resident"])
		require(has(obj(obj(f["snapshot"])["units"]), rid), "resident_missing")
		require(cmd["work"] == nil || cmd["work"] == "gather_scrap", "invalid_work")
		r := obj(obj(s["residents"])[rid])
		r["work"] = cmd["work"]
		r["status"] = "idle"
		f["task_revision"] = n(f["task_revision"]) + 1
	case "field_save", "field_release", "field_sleep", "field_refill":
		require(len(f) > 0, "field_not_active")
		require(f["generation"] == cmd["generation"] && f["writer"] == cmd["writer"] && n(f["lease_until"]) > at, "field_writer_fenced")
		require(integer(cmd["revision"]) && n(cmd["revision"]) == n(f["revision"]), "field_revision_conflict")
		validateSnapshot(cmd["snapshot"], f)
		snapshot := obj(cmd["snapshot"])
		inv := obj(s["inventory"])
		inv["scrap"] = n(inv["scrap"]) + n(snapshot["delivered"]) - n(obj(f["snapshot"])["delivered"])
		f["snapshot"] = clone(snapshot)
		f["revision"] = n(f["revision"]) + 1
		f["lease_until"] = at + 15
		if kind == "field_refill" {
			require(truth(f["online"]), "online_field_required")
			// Validate and settle the old escrow before enlarging it in this same
			// event/SQL transaction. Carry and reservations must finish first.
			require(n(snapshot["stock"]) == 0 && n(f["budget"]) == n(snapshot["delivered"])+n(snapshot["dropped"]), "field_batch_not_exhausted")
			quantity := min(12-n(snapshot["dropped"]), looseScrap(resources))
			require(quantity > 0, "field_resources_exhausted")
			resources["scrap"] = n(resources["scrap"]) - quantity
			f["budget"] = n(f["budget"]) + quantity
			obj(f["snapshot"])["stock"] = quantity
		}
		if kind == "field_sleep" {
			require(truth(f["online"]), "online_field_required")
			// Only unclaimed stock/drops return to the pool; carried/reserved goods
			// remain attached to residents until abstract completion or wake-up.
			resources["scrap"] = n(resources["scrap"]) + n(snapshot["stock"]) + n(snapshot["dropped"])
			s["dormant_field"] = M{"world": clone(f["world"]), "layout": clone(f["layout"]), "units": clone(snapshot["units"])}
			delete(s, "field")
			s["cursor"] = max(n(s["cursor"]), at)
		}
		if kind == "field_release" {
			resources["scrap"] = n(resources["scrap"]) + n(f["budget"]) - n(snapshot["delivered"])
			delete(s, "field")
			s["cursor"] = max(n(s["cursor"]), at)
		}
	case "field_fallback":
		require(len(f) > 0, "field_not_active")
		require(n(f["lease_until"]) <= at, "field_writer_busy")
		resources["scrap"] = n(resources["scrap"]) + n(f["budget"]) - n(obj(f["snapshot"])["delivered"])
		delete(s, "field")
		s["cursor"] = max(n(s["cursor"]), at)
	default:
		fail(409, "unknown_field_command")
	}
	return s
}
