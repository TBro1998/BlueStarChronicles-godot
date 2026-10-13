package backend

import "database/sql"

// Only completion of a persisted outpost core may create a campaign asset.
// Terrain and player proximity are checked by the authoritative Godot server.
func completedOutpostOwner(before, after, intent M) string {
	if intent["action"] != "field_build_step" {
		return ""
	}
	id := str(intent["building"])
	old := obj(obj(obj(before["construction"])["buildings"])[id])
	next := obj(obj(obj(after["construction"])["buildings"])[id])
	if old["type"] != "outpost_core" || old["status"] != "constructing" || next["status"] != "completed" {
		return ""
	}
	owner := str(old["owner"])
	require(owner != "" && next["owner"] == owner && next["type"] == old["type"] && equal(next["cell"], old["cell"]) && n(old["progress"]) == 4 && n(next["progress"]) == 5, "snapshot_scope_conflict")
	oldAsset := obj(obj(obj(before["campaign"])["assets"])[owner])
	asset := obj(obj(obj(after["campaign"])["assets"])[owner])
	require(oldAsset["status"] != "active" && asset["kind"] == "outpost" && asset["building"] == id && asset["status"] == "active" && equal(asset["cell"], old["cell"]), "snapshot_scope_conflict")
	for _, quantity := range obj(asset["inventory"]) {
		require(numeric(quantity) && num(quantity) == 0, "snapshot_scope_conflict")
	}
	inv := obj(oldAsset["inventory"])
	expectedLoss := n(obj(before["campaign"])["lost_scrap_equivalent"]) + n(inv["scrap"]) + 2*n(inv["alloy"])
	require(n(obj(after["campaign"])["lost_scrap_equivalent"]) == expectedLoss, "snapshot_scope_conflict")
	return owner
}

// Godot executes against the global profiles served by industry_inputs, not
// the block's last stored copy; validate the transition from that same input.
// The profile version fence below rejects any profile that has since changed.
func profileInputs(db DB, before, state M) M {
	if !has(before, "campaign") {
		return before
	}
	input := obj(clone(before))
	industry := obj(input["industry"])
	players := obj(industry["players"])
	for id := range obj(obj(state["industry"])["players"]) {
		players[id] = campaignStoredProfile(db, id)
	}
	industry["players"] = players
	input["industry"] = industry
	return input
}

// Gameplay snapshots are executed by the dedicated Godot server. This
// transitional endpoint changes one domain at a time, keeping infrastructure
// fencing and the existing journal hash chain without re-running gameplay in Go.
func (j *Journal) domainSnapshot(block string, d M, domain string) M {
	require(domain == "construction" || domain == "industry", "snapshot_domain_invalid")
	identifier(d["command_id"])
	var result M
	transaction(j.DB, func(db DB) {
		row := journalRow(db, block)
		before := obj(row["state"])
		field := obj(before["field"])
		require(field["generation"] == d["generation"] && field["writer"] == d["writer"] && num(field["lease_until"]) > j.Clock(), "field_writer_fenced")
		var seq int64
		var command, resultHash, chain string
		err := db.QueryRow("SELECT seq,command,result,chain FROM events WHERE block=? AND command_id=?", block, d["command_id"]).Scan(&seq, &command, &resultHash, &chain)
		event := M{"type": "godot_" + domain + "_snapshot", "request": d}
		if err == nil {
			require(equal(decode([]byte(command)), event), "command_id_conflict")
			result = M{"sequence": seq, "state_hash": resultHash, "chain": chain, "replayed": true}
			return
		}
		if err != sql.ErrNoRows {
			must(err)
		}
		require(integer(d["expected_sequence"]) && n(d["expected_sequence"]) == n(row["sequence"]), "sequence_conflict")
		state, ok := d["state"].(map[string]any)
		require(ok, "snapshot_required")
		// Infrastructure metadata cannot be changed by a gameplay snapshot. Other
		// domain state is left byte-for-byte intact, isolating staged migration.
		allowed := map[string]bool{"construction": true, "inventory": true, "campaign": true}
		portableConstruction := domain == "construction" && has(d, "profile_versions")
		outpostOwner := ""
		if portableConstruction {
			allowed["industry"] = true
			oldIndustry, newIndustry := obj(before["industry"]), obj(state["industry"])
			require(len(oldIndustry) == len(newIndustry), "snapshot_scope_conflict")
			for key, value := range oldIndustry {
				if key != "players" {
					require(equal(newIndustry[key], value), "snapshot_scope_conflict")
				}
			}
			outpostOwner = completedOutpostOwner(before, state, obj(d["intent"]))
		}
		if domain == "industry" {
			allowed["industry"] = true
			allowed["resources"] = true
			if obj(d["intent"])["action"] == "spawn_resident" {
				// Only a new resident joins; validateResidentSpawnSnapshot pins the rest.
				allowed["residents"] = true
				allowed["field"] = true
			}
			validateRuinSnapshot(profileInputs(db, before, state), state, obj(d["intent"]))
		}
		for key, value := range before {
			require(has(state, key), "snapshot_scope_conflict")
			if !allowed[key] {
				require(equal(state[key], value), "snapshot_scope_conflict")
			}
		}
		for key := range state {
			require(has(before, key) || key == "construction" || domain == "industry" && key == "industry", "snapshot_scope_conflict")
		}
		if has(before, "campaign") {
			oldCampaign, newCampaign := obj(before["campaign"]), obj(state["campaign"])
			for key, value := range oldCampaign {
				if key != "assets" && !(outpostOwner != "" && key == "lost_scrap_equivalent") {
					require(equal(newCampaign[key], value), "snapshot_scope_conflict")
				}
			}
			for key := range newCampaign {
				require(has(oldCampaign, key) || outpostOwner != "" && key == "lost_scrap_equivalent", "snapshot_scope_conflict")
			}
			oldAssets, newAssets := obj(oldCampaign["assets"]), obj(newCampaign["assets"])
			for id := range newAssets {
				require(has(oldAssets, id) || id == outpostOwner, "snapshot_scope_conflict")
			}
			for id, value := range oldAssets {
				if id == outpostOwner {
					continue
				}
				oldAsset, newAsset := obj(value), obj(newAssets[id])
				require(len(oldAsset) == len(newAsset), "snapshot_scope_conflict")
				for key, v := range oldAsset {
					if domain == "construction" && key != "inventory" {
						require(equal(newAsset[key], v), "snapshot_scope_conflict")
					}
				}
			}
		}
		if (domain == "industry" || portableConstruction) && has(before, "campaign") {
			versions := obj(d["profile_versions"])
			players := obj(obj(state["industry"])["players"])
			require(len(versions) == len(players), "profile_version_required")
			for id, profile := range players {
				require(versions[id] == digest(campaignStoredProfile(db, id)), "profile_version_conflict")
				putCampaignProfile(db, id, profile)
			}
		}
		// Persist the executor choice independently; old rule entrypoints are fenced.
		exec(db, "INSERT INTO domain_executors VALUES(?, ?, 'godot-v1') ON CONFLICT(block,domain) DO NOTHING", block, domain)
		encoded := canonical(state)
		h := hash(encoded)
		next := digest(M{"prior": row["chain"], "command": event, "result": h})
		exec(db, "INSERT INTO events VALUES(?,?,?,?,?,?,?)", block, n(row["sequence"])+1, d["command_id"], canonical(event), row["chain"], h, next)
		exec(db, "UPDATE colonies SET state=?,seq=?,chain=? WHERE block=?", encoded, n(row["sequence"])+1, next, block)
		result = M{"sequence": n(row["sequence"]) + 1, "state_hash": h, "chain": next, "replayed": false}
	})
	return result
}
