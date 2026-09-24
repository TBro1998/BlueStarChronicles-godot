extends GutTest
const Presentation = preload("res://scripts/network/industry_presentation.gd")
const Executor = preload("res://scripts/simulation/industry_executor.gd")

class LocalSession extends LifecycleSession:
	func _ready() -> void: pass
	func _process(_delta: float) -> void: pass

func test_campaign_medical_items_downed_death_and_respawn_ui():
	var session := LocalSession.new()
	add_child_autofree(session)
	session.own_id = "alice"
	session.actor_ids = ["alice", "bob"]
	session.running = true
	session.resident_view = {"can_assign": true, "inventory": {"scrap": 0, "alloy": 2, "medicine": 1}, "construction": {"buildings": {}}, "base_positions": {"alice": Vector3.ZERO},
		"campaign": {"block": "home", "assets": {"alice": {"kind": "ship", "status": "active", "health": 200, "shield": 100}}},
		"industry": {"players": {"alice": {"health": 100, "life": "alive", "ship_status": "active", "ship_block": "home", "items": {"medicine": 1}}, "bob": {"health": 0, "life": "downed"}}, "defense": {"status": "won", "round": 2, "ended_at": 0}, "order": {}}}
	var residents = load("res://scripts/network/online_residents.gd").new()
	session.add_child(residents)
	residents.received_at = Time.get_ticks_msec()
	var ui = residents.get_children().filter(func(child): return child.get_script() == Presentation)[0]
	ui._process(0.016)
	ui.medical_picker.select(ui.medical_ids.find("bob"))
	ui._process(0.016)
	assert_false(ui.revive.disabled, "Carried medicine can rescue a nearby downed player")
	assert_false(ui.defense.disabled, "A won raid can be started again after rest")
	assert_string_contains(ui.label.text, "第 2 轮")
	session.resident_view.industry.players.alice.life = "downed"
	session.resident_view.industry.players.alice.health = 0
	ui._process(0.016)
	assert_true(ui.revive.disabled, "Downed player cannot self-rescue or heal others")
	assert_false(ui.die.disabled)
	assert_true(ui.respawn.disabled)
	session.resident_view.industry.players.alice.life = "dead"
	ui._process(0.016)
	assert_false(ui.respawn.disabled)
	session.resident_view.industry.players.alice.ship_block = "elsewhere"
	ui._process(0.016)
	assert_true(ui.respawn.disabled)
	session.resident_view.industry.players.alice.ship_status = "escaping"
	ui._process(0.016)
	assert_string_contains(ui.hud.text, "选择新的星舰区块")

func test_campaign_inventory_and_management_are_per_asset():
	var authority := FieldAuthority.new()
	authority.committed = {"campaign": {"assets": {"alice": {"status": "active", "inventory": {"scrap": 8}}, "bob": {"status": "destroyed", "inventory": {"scrap": 3}}}}}
	assert_true(authority.can_manage("alice"))
	assert_false(authority.can_manage("bob"))
	assert_false(authority.can_manage("visitor"))
	assert_eq(authority.inventory("alice").scrap, 8)
	assert_eq(authority.inventory("visitor").scrap, 0)
	authority.free()

func test_campaign_snapshot_preserves_per_resident_delivery_counts():
	var authority := FieldAuthority.new()
	var sim := FieldSimulation.new()
	authority.simulation = sim
	authority.committed = {"campaign": {}}
	sim.stock = 0
	sim.delivered = 3
	sim.delivered_by = {"alice-worker": 2, "bob-worker": 1}
	var snapshot := authority.snapshot()
	assert_eq(snapshot.delivered_by, {"alice-worker": 2, "bob-worker": 1})
	snapshot.delivered_by["alice-worker"] = 9
	assert_eq(sim.delivered_by["alice-worker"], 2, "Request payload does not mutate live simulation")
	sim.free()
	authority.free()
