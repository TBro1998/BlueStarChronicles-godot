extends Node
## V3 autonomous chores: one LimboHSM per ready vehicle, stepped manually by
## the industry executor while the vehicle is parked. States only read the
## committed vehicle and propose at most one internal command (a "chore"); the
## reducer still validates every write. The machines are never persisted: a
## restarted server rebuilds them from committed state and each state
## re-derives where the vehicle was from its cargo, cell and anchor.
##
## Root: Idle | Harvest | Escort, switched by the committed task and anchor, so
## a manual order (which clears the task) interrupts any chore.
## Harvest: Gather -> Haul -> Unload -> Return -> Gather. Gather -> Exhausted
## when nothing within reach is left; a leg whose target cannot be reached
## goes to Stalled and retries after STALL_MS.
## Escort: Follow <-> Waiting (owner offline, dead or not in this block);
## Follow -> Stalled when the owner cannot be reached.
const VehicleDamage = preload("res://scripts/vehicle/vehicle_damage.gd")
const STALL_MS := 5000
const RECHECK_MS := 1000
const EXHAUSTED_MS := 5000
const HARVEST_WAIT_MS := 3000
const ROUTE_WAIT_MS := 5000
const ESCORT_WAIT_MS := 2000
const LABELS := {"Idle": "待命", "Gather": "采集", "Haul": "运回", "Unload": "卸货", "Return": "返回采集点",
	"Exhausted": "资源耗尽", "Stalled": "受阻", "Follow": "护卫", "Waiting": "等待主人"}
var executor: RefCounted # industry_executor.gd; owns and reuses this node
var brains: Dictionary = {} # vehicle id -> LimboHSM
## Facts about the vehicle being thought about, and the chore it proposes.
var facts: Dictionary = {}
var chore: Dictionary = {}

## The next chore for a parked, ready vehicle: {"action", "payload", "wait"} to
## write, or just {"wait": ms} when there is nothing to do yet.
func think(id: String, v: Dictionary, state: Dictionary, now_ms: int) -> Dictionary:
	var hsm: LimboHSM = brains.get(id)
	if hsm == null:
		hsm = _build()
		brains[id] = hsm
	var stats: Dictionary = state.get("stats", {})
	var cargo := VehicleDamage.cargo_total(v.get("cargo", {}))
	facts = {"id": id, "v": v, "stats": stats, "cargo": cargo, "room": int(stats.get("cargo", 0)) - cargo,
		"docked": executor.vehicle_docked(v), "mobile": state.get("mobile", false), "now": now_ms}
	var task := str(v.get("task", "idle"))
	var key := task + JSON.stringify(v.get("anchor", []))
	if hsm.blackboard.get_var(&"key", "", false) != key:
		# A new task or anchor restarts the chore from its first state.
		hsm.blackboard.set_var(&"key", key)
		hsm.dispatch(&"idle")
		if task != "idle": hsm.dispatch(StringName(task))
	chore = {}
	for i in 4:
		var before := mode(id)
		hsm.update(0.0)
		if not chore.is_empty() or mode(id) == before: break
	if chore.is_empty(): chore = {"wait": RECHECK_MS}
	return chore

## Name of the innermost active state, "" without a machine.
func mode(id: String) -> String:
	var hsm: LimboHSM = brains.get(id)
	if hsm == null: return ""
	var state := hsm.get_active_state()
	while state is LimboHSM: state = (state as LimboHSM).get_active_state()
	return str(state.name) if state != null else ""

## Drops the machines of vehicles that are gone or no longer ready.
func prune(vehicles: Dictionary) -> void:
	for id in brains.keys():
		if vehicles.get(id, {}).get("status") != "ready":
			remove_child(brains[id])
			brains[id].queue_free()
			brains.erase(id)

func reset() -> void:
	for id in brains.keys():
		remove_child(brains[id])
		brains[id].queue_free()
	brains.clear()

func _build() -> LimboHSM:
	var hsm := LimboHSM.new()
	add_child(hsm)
	hsm.update_mode = LimboHSM.MANUAL
	var idle := _state("Idle", _idle)
	var harvest := _machine("Harvest", [["Gather", _gather], ["Haul", _haul], ["Unload", _unload], ["Return", _return],
		["Exhausted", _exhausted], ["Stalled", _stalled]])
	var escort := _machine("Escort", [["Follow", _follow], ["Waiting", _waiting], ["Stalled", _stalled]])
	for state in [idle, harvest, escort]: hsm.add_child(state)
	hsm.add_transition(hsm.anystate(), idle, &"idle")
	hsm.add_transition(hsm.anystate(), harvest, &"harvest")
	hsm.add_transition(hsm.anystate(), escort, &"escort")
	hsm.initial_state = idle
	hsm.initialize(self)
	hsm.set_active(true)
	return hsm

func _state(name: String, update: Callable) -> LimboState:
	var state := LimboState.new().named(name)
	state.call_on_update(func(_delta: float): update.call(state))
	if name == "Stalled": state.call_on_enter(func(): state.blackboard.set_var(&"stalled_at", int(facts.get("now", 0))))
	return state

## A sub-machine whose states reach each other through events named after them
## in lower case; the first state is the entry state.
func _machine(name: String, states: Array) -> LimboHSM:
	var hsm := LimboHSM.new()
	hsm.name = name
	for entry in states:
		var state := _state(entry[0], entry[1])
		hsm.add_child(state)
		hsm.add_transition(hsm.anystate(), state, StringName(str(entry[0]).to_lower()))
		if hsm.initial_state == null: hsm.initial_state = state
	return hsm

func _wait(ms: int) -> void:
	chore = {"wait": ms}

func _route(state: LimboState, target: Vector2i, wait: int) -> void:
	var v: Dictionary = facts.v
	var goal: Vector2i = executor.vehicle_goal(facts.id, v, target) if target.x >= 0 and facts.mobile else Vector2i(-1, -1)
	if goal.x < 0 or executor.cell_gap(goal, v.cell) == 0:
		state.dispatch(&"stalled")
		return
	chore = {"action": "vehicle_route", "payload": {"vehicle": facts.id, "goal": [goal.x, goal.y]}, "wait": wait}

func _unload_chore() -> bool:
	if facts.cargo <= 0 or not facts.docked: return false
	chore = {"action": "vehicle_unload", "payload": {"vehicle": facts.id}, "wait": 0}
	return true

func _on_site() -> bool:
	var v: Dictionary = facts.v
	return executor.cell_gap(v.cell, v.get("anchor", v.cell)) <= executor.VEHICLE_ANCHOR

func _idle(_state: LimboState) -> void:
	if not _unload_chore(): _wait(RECHECK_MS)

func _gather(state: LimboState) -> void:
	if facts.cargo > 0 and facts.docked: state.dispatch(&"unload")
	elif not _on_site(): state.dispatch(&"return") # Return hauls first when the hold is full
	else:
		var bite: Dictionary = executor.vehicle_bite(facts.id, facts.v, facts.room) if int(facts.stats.get("harvest", 0)) > 0 else {}
		if not bite.is_empty():
			chore = {"action": "vehicle_harvest", "payload": {"vehicle": facts.id, "kind": bite.kind, "target": bite.id, "block": int(bite.get("block", 0))}, "wait": HARVEST_WAIT_MS}
		else: state.dispatch(&"haul" if facts.cargo > 0 else &"exhausted")

func _haul(state: LimboState) -> void:
	if facts.cargo <= 0: state.dispatch(&"return")
	elif facts.docked: state.dispatch(&"unload")
	else:
		var home := Vector2i(-1, -1)
		if executor.authority._construction().buildings.has(str(facts.v.get("factory", ""))): home = executor.vehicle_exit(facts.id, facts.v)
		_route(state, home, ROUTE_WAIT_MS)

func _unload(state: LimboState) -> void:
	if facts.cargo <= 0: state.dispatch(&"return")
	elif not _unload_chore(): state.dispatch(&"haul")

func _return(state: LimboState) -> void:
	if facts.cargo > 0 and facts.room <= 0: state.dispatch(&"haul")
	elif _on_site(): state.dispatch(&"gather")
	else: _route(state, Vector2i(int(facts.v.anchor[0]), int(facts.v.anchor[1])), ROUTE_WAIT_MS)

func _exhausted(state: LimboState) -> void:
	if not _on_site() or (int(facts.stats.get("harvest", 0)) > 0 and not executor.vehicle_bite(facts.id, facts.v, facts.room).is_empty()):
		state.dispatch(&"gather")
	else: _wait(EXHAUSTED_MS)

func _stalled(state: LimboState) -> void:
	var left := STALL_MS - (int(facts.now) - int(state.blackboard.get_var(&"stalled_at", 0, false)))
	if left > 0: _wait(left)
	else: state.dispatch(&"gather" if state.get_parent().name == "Harvest" else &"follow")

func _follow(state: LimboState) -> void:
	if _unload_chore(): return
	var owner: Vector2i = executor.vehicle_escort_target(facts.v)
	if owner.x < 0: state.dispatch(&"waiting")
	elif executor.cell_gap(owner, facts.v.cell) <= executor.VEHICLE_ESCORT: _wait(RECHECK_MS)
	else: _route(state, owner, ESCORT_WAIT_MS)

func _waiting(state: LimboState) -> void:
	if executor.vehicle_escort_target(facts.v).x >= 0: state.dispatch(&"follow")
	else: _wait(ESCORT_WAIT_MS)
