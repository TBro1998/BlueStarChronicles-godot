extends GutTest
const Transfer = preload("res://scripts/network/player_transfer.gd")

func test_split_and_merge_preserve_warehouse_and_character() -> void:
	var profile := {"current_block": "source", "health": 73, "life": "alive", "items": {"scrap": 4, "medicine": 2}, "opaque": {"future": [1, 2]}}
	var source := {"campaign": {"block": "source", "assets": {"alice": {"inventory": {"scrap": 8}}}}, "industry": {"players": {"alice": profile, "bob": {"health": 100}}}}
	var before := source.duplicate(true)
	var split := Transfer.split(source, "alice", profile, {"position": [1, 2, 3]}, {"block_id": "source"})
	assert_false(split.has("error"))
	assert_false(split.source_state.industry.players.has("alice"))
	assert_eq(split.source_state.campaign.assets, source.campaign.assets)
	assert_eq(source, before, "unconfirmed split cannot publish to source")
	var destination := {"campaign": {"block": "target", "assets": {}}, "industry": {"players": {"bob": {"health": 90}}}}
	var target_before := destination.duplicate(true)
	var merged := Transfer.merge(destination, split.portable)
	assert_eq(merged.target_state.industry.players.alice.items, profile.items)
	assert_eq(merged.target_state.industry.players.alice.health, 73)
	assert_eq(merged.target_state.industry.players.alice.opaque, profile.opaque)
	assert_eq(merged.target_state.industry.players.alice.current_block, "target")
	assert_eq(destination, target_before, "unconfirmed merge cannot activate player")
	assert_eq(split.portable.profile.current_block, "source")

func test_reject_split_from_another_block() -> void:
	var result := Transfer.split({"campaign": {"block": "target"}}, "alice", {"current_block": "source"}, {}, {})
	assert_eq(result.error, "player_transfer_wrong_block")
