extends SceneTree
const HTTP = preload("res://scripts/network/block_http.gd")
const Industry = preload("res://scripts/simulation/industry_authority.gd")
const Reducer = preload("res://scripts/simulation/construction_authority.gd")
var config: Dictionary
var row: Dictionary
var world: Dictionary
var generation := ""
var failures := 0
func _initialize() -> void:
	config = JSON.parse_string(FileAccess.get_file_as_string(OS.get_cmdline_user_args()[0]))
	world = config.world
	_run.call_deferred()
func check(ok: bool, message: String) -> void:
	if not ok:
		push_error(message)
		failures += 1
func post(action: String, payload: Dictionary) -> Dictionary:
	payload.merge({"world": world, "generation": generation, "writer": "godot-builder", "command_id": Crypto.new().generate_random_bytes(16).hex_encode()}, false)
	return await HTTP.post(root, config.url + "/v1/internal/field/" + action, config.secret, payload)
func industry_step(action: String, payload: Dictionary) -> void:
	var inputs := await post("industry_inputs", {})
	var command := payload.duplicate(true)
	command.merge({"type":"field_industry_"+action,"actor":"test-owner","generation":generation,"writer":"godot-builder","industry_revision":int(inputs.state.get("industry",{}).get("revision",0))},false)
	var reduced: Dictionary = Industry.apply(inputs.state,command)
	check(not reduced.has("error"), "industry rule failed: "+str(reduced))
	if reduced.has("error"): return
	row = await post("industry_snapshot",{"expected_sequence":int(inputs.sequence),"state":reduced.state,"profile_versions":inputs.profile_versions})
	check(not row.has("error"), "industry save failed: "+str(row))

func _run() -> void:
	var route: Dictionary = await HTTP.post(root, config.url + "/v1/internal/register", config.secret, {"world":world,"ready":true})
	generation = route.get("generation", "")
	row = await post("acquire", {"online":true,"layout":{"origin":[0,0],"source":[4,4],"depot":[16,16],"terrain":world.heightfield}})
	check(not row.has("error"), "acquire failed: " + str(row))
	if row.has("error"): quit(1); return
	var snapshot: Dictionary = row.state.field.snapshot.duplicate(true)
	snapshot.stock = int(snapshot.stock) - 8
	snapshot.delivered = 8
	# Snapshot numeric fields must match the existing finite-field protocol.
	snapshot.dropped = int(snapshot.dropped)
	snapshot.schema = int(snapshot.schema)
	for unit: Dictionary in snapshot.units.values():
		unit.health = int(unit.health)
		unit.cargo = int(unit.cargo)
	row = await post("save", {"revision":int(row.state.field.revision),"snapshot":snapshot})
	check(not row.has("error"), "material save failed: " + str(row))
	if row.has("error"): quit(1); return
	var command := {"type":"field_build_plan","actor":"test-owner","generation":generation,"writer":"godot-builder","now":int(Time.get_unix_time_from_system()),"building":"warehouse","cell":[12,12],"rotation":0,"height":0,"build_revision":0}
	var planned: Dictionary = Reducer.apply(row.state, command)
	check(not planned.has("error"), "Godot plan failed: " + str(planned))
	var commit := {"expected_sequence":int(row.sequence),"state":planned.get("state",{}),"command_id":"godot-plan"}
	row = await post("construction_snapshot", commit)
	check(not row.has("error"), "commit failed: " + str(row))
	if row.has("error"): quit(1); return
	var retry: Dictionary = await post("construction_snapshot", commit)
	check(retry.get("receipt",{}).get("replayed",false), "same request must replay")
	check(row.state.inventory.scrap == 4, "plan charge mismatch")
	command.type = "field_build_cancel"
	command.build_revision = 1
	var cancelled: Dictionary = Reducer.apply(row.state,command)
	row = await post("construction_snapshot", {"expected_sequence":int(row.sequence),"state":cancelled.get("state",{})})
	check(not row.has("error") and row.get("state",{}).get("inventory",{}).get("scrap") == 8, "cancel must refund exactly once")
	var legacy: Dictionary = await post("build_step", {"building":"warehouse","build_revision":2})
	check(legacy.get("error") == "construction_executor_moved", "old Go executor must be fenced")
	command.type = "field_build_plan"
	command.building = "workshop"
	command.build_revision = 2
	var next: Dictionary = Reducer.apply(row.state,command)
	row = await post("construction_snapshot",{"expected_sequence":int(row.sequence),"state":next.state})
	for i in 5:
		command.type = "field_build_step"
		command.now += 2
		command.build_revision = int(row.state.construction.revision)
		next = Reducer.apply(row.state,command)
		row = await post("construction_snapshot",{"expected_sequence":int(row.sequence),"state":next.state})
	check(row.state.construction.buildings.workshop.status == "completed", "Godot construction did not finish")
	var at := int(Time.get_unix_time_from_system())
	await industry_step("configure", {"now":at,"building":"workshop","resident":"resident-0","enabled":true})
	await industry_step("pickup", {"now":at})
	for i in 3: await industry_step("process", {"now":at+i+1})
	await industry_step("deliver", {"now":at+3})
	check(row.state.inventory.alloy == 1 and row.state.inventory.scrap == 2, "Godot production consumed or credited twice")
	var old_industry := await post("industry_pickup",{"industry_revision":int(row.state.industry.revision)})
	check(old_industry.get("error") == "industry_executor_moved", "Go industry executor not fenced")
	print("CONSTRUCTION_HTTP failures=",failures)
	quit(0 if failures == 0 else 1)
