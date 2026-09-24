package backend

// EnableExpedition records a reducer boundary; M7 events replay unchanged.
func (j *Journal) EnableExpedition(block string) {
	j.EnableCampaign(block)
	j.Mu.Lock()
	defer j.Mu.Unlock()
	if n(obj(obj(j.read(block)["state"])["campaign"])["schema"]) >= 2 {
		return
	}
	j.command(block, "m8-migrate", M{"type": "expedition_migrate"}, nil, nil, nil, true)
}

// Read only, under one lock: never expose another player's inventory.
func (j *Journal) ExpeditionOverview(actor string) M {
	j.Mu.Lock()
	defer j.Mu.Unlock()
	profile := campaignStoredProfile(j.DB, actor)
	assets := []any{}
	rows, err := j.DB.Query("SELECT block,state FROM colonies ORDER BY block")
	must(err)
	defer rows.Close()
	for rows.Next() {
		var block, raw string
		must(rows.Scan(&block, &raw))
		state := obj(decode([]byte(raw)))
		asset := obj(obj(obj(state["campaign"])["assets"])[actor])
		if len(asset) > 0 {
			assets = append(assets, M{"block": block, "kind": asset["kind"], "status": asset["status"]})
		}
	}
	must(rows.Err())
	return M{"profile": profile, "assets": assets}
}
