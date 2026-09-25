package backend

import "database/sql"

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
		if domain == "industry" {
			allowed["industry"] = true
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
				if key != "assets" {
					require(equal(newCampaign[key], value), "snapshot_scope_conflict")
				}
			}
			require(len(oldCampaign) == len(newCampaign), "snapshot_scope_conflict")
			oldAssets, newAssets := obj(oldCampaign["assets"]), obj(newCampaign["assets"])
			require(len(oldAssets) == len(newAssets), "snapshot_scope_conflict")
			for id, value := range oldAssets {
				oldAsset, newAsset := obj(value), obj(newAssets[id])
				require(len(oldAsset) == len(newAsset), "snapshot_scope_conflict")
				for key, v := range oldAsset {
					if domain == "construction" && key != "inventory" {
						require(equal(newAsset[key], v), "snapshot_scope_conflict")
					}
				}
			}
		}
		if domain == "industry" && has(before, "campaign") {
			versions := obj(d["profile_versions"])
			players := obj(obj(state["industry"])["players"])
			require(len(versions) == len(players), "profile_version_required")
			for id, profile := range players {
				require(versions[id] == digest(campaignStoredProfile(db, id)), "profile_version_conflict")
				exec(db, "INSERT INTO campaign_players VALUES(?,?) ON CONFLICT(player) DO UPDATE SET payload=excluded.payload", id, canonical(profile))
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
