extends GutTest
## V0 rule kernel: orientation algebra, blueprint validation order, derived
## stats and hashing. Everything here is a pure function of the blueprint, so
## these tests also pin the numbers the authority and the client UI agree on.
const Parts = preload("res://scripts/vehicle/vehicle_parts.gd")
const Rules = preload("res://scripts/vehicle/vehicle_rules.gd")
const Templates = preload("res://scripts/vehicle/vehicle_templates.gd")
const Builder = preload("res://scripts/vehicle/vehicle_builder.gd")

## Smallest valid wheeled chassis: two steering wheels, one deck, core, engine.
## Negative tests below mutate a copy of it so each failure is the only change.
func chassis() -> Dictionary:
	return {"schema": Rules.SCHEMA, "parts": [
		Rules.part(0, "wheel_steer", Vector3i(0, 0, 0), 0),
		Rules.part(1, "wheel_steer", Vector3i(3, 0, 1), Parts.yaw(2)),
		Rules.part(2, "deck", Vector3i(1, 1, 0), 0),
		Rules.part(3, "core", Vector3i(1, 2, 0), 0),
		Rules.part(4, "engine", Vector3i(2, 2, 0), 0)]}

func errors(blueprint: Dictionary) -> Array:
	return Rules.validate(blueprint).errors

func test_rotation_set_is_the_24_proper_orientations() -> void:
	assert_eq(Parts.rotations().size(), 24, "24 axis-aligned orientations with determinant +1")
	var seen := {}
	for i in Parts.rotations().size():
		var axes: Array = Parts.rotations()[i]
		assert_eq(axes[0].length_squared() + axes[1].length_squared() + axes[2].length_squared(), 3, "每轴为单位向量")
		var key := "%s|%s|%s" % [axes[0], axes[1], axes[2]]
		assert_false(seen.has(key), "朝向不重复")
		seen[key] = true

func test_rotation_index_zero_is_identity() -> void:
	assert_eq(Parts.rotate(0, Vector3i(1, 0, 1)), Vector3i(1, 0, 1))
	assert_eq(Parts.basis(0), Basis.IDENTITY)

func test_yaw_turns_counter_clockwise_about_up() -> void:
	var quarter := Parts.yaw(1)
	assert_eq(Parts.rotate(quarter, Vector3i.RIGHT), Vector3i.FORWARD, "局部 +X 转向世界前方")
	assert_eq(Parts.rotate(quarter, Vector3i.UP), Vector3i.UP, "偏航不改变上下")
	assert_eq(Parts.rotate(Parts.yaw(2), Vector3i.RIGHT), Vector3i.LEFT, "半圈翻转左右")

func test_orientation_restriction_per_part() -> void:
	assert_eq(Parts.allowed("core").size(), 4, "控制核心只能水平旋转")
	assert_eq(Parts.allowed("wheel").size(), 2, "轮子只有左右两种朝向")
	assert_eq(Parts.allowed("frame").size(), 24, "通用结构块可以任意朝向")

func test_rotation_outside_part_allowance_is_rejected() -> void:
	var blueprint := chassis()
	blueprint.parts[3].rot = 3
	assert_eq(Rules.error(blueprint), "invalid_rotation", "核心不接受倾斜朝向")

func test_malformed_blueprints_are_rejected_without_throwing() -> void:
	assert_eq(Rules.error({}), "invalid_blueprint")
	assert_eq(Rules.error({"schema": 0, "parts": []}), "invalid_blueprint")
	assert_eq(Rules.error({"schema": Rules.SCHEMA, "parts": []}), "no_parts")
	assert_eq(Rules.error({"schema": Rules.SCHEMA, "parts": [{"uid": 0, "def": "nope", "pos": [0, 0, 0], "rot": 0}]}), "invalid_part")
	assert_eq(Rules.error({"schema": Rules.SCHEMA, "parts": [{"uid": 0, "def": "frame", "pos": [0, 0], "rot": 0}]}), "invalid_part")
	assert_eq(Rules.error({"schema": Rules.SCHEMA, "parts": [{"uid": 0, "def": "frame", "pos": [0.5, 0, 0], "rot": 0}]}), "invalid_part")
	var dup := chassis()
	dup.parts[4].uid = 3
	assert_eq(Rules.error(dup), "duplicate_uid")

func test_part_and_cell_counts_are_bounded() -> void:
	var many := {"schema": Rules.SCHEMA, "parts": []}
	for i in Parts.MAX_PARTS + 1: many.parts.append(Rules.part(i, "frame", Vector3i(i % 16, i / 16, 0)))
	assert_eq(Rules.error(many), "too_many_parts")

func test_chassis_blueprint_is_valid() -> void:
	var report := Rules.validate(chassis())
	assert_eq(report.errors, [], "最小轮式底盘应通过全部规则")
	assert_gt(float(report.stats.accel), Rules.MIN_ACCEL, "驱动力足够")
	assert_eq(report.stats.steering, true)

func test_overlap_and_bounds_stop_early() -> void:
	var overlap := chassis()
	overlap.parts[2].pos = [0, 1, 0]
	var report := Rules.validate(overlap)
	assert_eq(report.errors, ["overlap"])
	assert_ne(report.flagged, [], "重叠部件应被标记高亮")
	assert_eq(report.stats, {}, "无法解析的布局不派生属性")
	var outside := chassis()
	outside.parts[2].pos = [15, 1, 15]
	assert_eq(Rules.error(outside), "out_of_bounds")

func test_core_is_required_and_unique() -> void:
	var no_core := chassis()
	no_core.parts.remove_at(3)
	assert_eq(Rules.error(no_core), "core_required")
	var two_cores := chassis()
	two_cores.parts.append(Rules.part(5, "core", Vector3i(1, 2, 1), 0))
	assert_eq(Rules.error(two_cores), "multiple_cores")

func test_parts_must_connect_back_to_the_core() -> void:
	var stray := chassis()
	stray.parts[4].pos = [0, 3, 0]
	var report := Rules.validate(stray)
	assert_true("disconnected" in report.errors)
	assert_eq(report.flagged, [4], "只标记孤立部件")

func test_power_and_locomotion_are_required() -> void:
	var unpowered := chassis()
	unpowered.parts.remove_at(4)
	assert_true("power_required" in errors(unpowered))
	var immobile := chassis()
	immobile.parts.remove_at(0)
	immobile.parts.remove_at(0)
	assert_true("locomotion_required" in errors(immobile))

func test_locomotion_methods_cannot_be_mixed_in_v1() -> void:
	var mixed := chassis()
	mixed.parts.append(Rules.part(5, "leg", Vector3i(6, 0, 0), 0))
	assert_true("mixed_locomotion" in errors(mixed))

func test_wheels_need_steering_and_tracks_need_both_sides() -> void:
	var fixed := chassis()
	fixed.parts[0] = Rules.part(0, "wheel", Vector3i(0, 0, 0), 0)
	fixed.parts[1] = Rules.part(1, "wheel", Vector3i(3, 0, 1), Parts.yaw(2))
	assert_true("steering_required" in errors(fixed))
	var left_only := Templates.blueprint("harvester")
	left_only.parts = left_only.parts.filter(func(p): return p.rot == 0 or p.def != "track")
	var report := Rules.validate(left_only)
	assert_true("track_pair_required" in report.errors, "同一侧的多条履带不算左右成对")

func test_ground_rules_separate_body_from_locomotion() -> void:
	var dragging := chassis()
	dragging.parts.append(Rules.part(5, "frame", Vector3i(2, 0, 0), 0))
	assert_true("ground_clearance" in errors(dragging), "车身部件不得贴地")
	var lifted := chassis()
	lifted.parts[1].pos = [3, 2, 1]
	assert_true("locomotion_not_grounded" in errors(lifted), "轮子必须落在最低层")

func test_tipping_is_rejected() -> void:
	var one_wheel := chassis()
	one_wheel.parts.remove_at(1)
	assert_true("unstable" in errors(one_wheel), "重心落在支撑多边形之外")

func test_stats_are_deterministic_and_order_independent() -> void:
	var a := chassis()
	var shuffled := chassis()
	shuffled.parts.reverse()
	assert_eq(Rules.validate(a).stats, Rules.validate(shuffled).stats, "部件顺序不影响派生属性")
	assert_eq(Rules.blueprint_hash(a), Rules.blueprint_hash(shuffled))

func test_hash_tracks_content_not_identity() -> void:
	var a := chassis()
	var stored: Dictionary = JSON.parse_string(JSON.stringify(a))
	assert_eq(Rules.blueprint_hash(a), Rules.blueprint_hash(stored), "经 JSON 存取后哈希不变")
	assert_eq(Rules.validate(a).stats, Rules.validate(stored).stats, "经 JSON 存取后派生属性不变")
	var moved := chassis()
	moved.parts[2].pos = [1, 1, 1]
	assert_ne(Rules.blueprint_hash(a), Rules.blueprint_hash(moved), "任一部件移动都应改变哈希")

func test_derived_stats_describe_the_chassis() -> void:
	var stats: Dictionary = Rules.validate(chassis()).stats
	assert_eq(stats.mass, 55 + 55 + 120 + 60 + 120, "质量等于部件质量之和")
	assert_eq(stats.power, 60)
	assert_eq(stats.power_use, 8 + 8 + 5)
	assert_eq(stats.force, 3600.0, "两只转向轮合计驱动力")
	assert_eq(stats.efficiency, 1.0, "供电充足时效率封顶为 1")
	assert_eq(stats.locomotion_kinds, ["wheel"])
	assert_eq(stats.nav_class, "small")
	# Footprint spans cells x 0..3 and z 0..1; the ground cell's bottom face is y = -0.25.
	assert_eq(Vector3(stats.origin[0], stats.origin[1], stats.origin[2]), Vector3(0.75, -0.25, 0.25), "原点在足印中心的地面处")
	var height := float(stats.com[1]) - float(stats.origin[1])
	assert_almost_eq(float(stats.tip_degrees), rad_to_deg(atan2(float(stats.margin), height)), 0.001, "倾覆角由稳定裕度与重心高度决定")
	assert_eq(stats.slope, minf(Rules.LOCOMOTION.wheel.slope, stats.tip_degrees), "爬坡能力不超过倾覆角")

func test_built_in_templates_are_valid_and_distinct() -> void:
	var hashes := {}
	for id in Templates.ORDER:
		var report := Rules.validate(Templates.blueprint(id))
		assert_eq(report.errors, [], "内置模板 %s 必须合法" % id)
		assert_gt(int(report.stats.cargo) + int(report.stats.damage) + int(report.stats.harvest), 0, "%s 应有明确用途" % id)
		hashes[Rules.blueprint_hash(Templates.blueprint(id))] = true
	assert_eq(hashes.size(), Templates.ORDER.size(), "模板之间不能重复")
	assert_eq(Rules.validate(Templates.blueprint("harvester")).stats.locomotion_kinds, ["track"])
	assert_eq(Rules.validate(Templates.blueprint("walker")).stats.locomotion_kinds, ["leg"])

func test_builder_mirrors_the_blueprint() -> void:
	var blueprint := chassis()
	var root := Builder.build(blueprint, false)
	assert_eq(root.get_child_count(), blueprint.parts.size(), "每个部件一个节点")
	for p in blueprint.parts:
		var node := Builder.piece(root, p.uid)
		assert_not_null(node, "部件 %d 应有对应节点" % p.uid)
		assert_eq(node.get_meta("vehicle_def"), p.def)
		assert_eq(node.get_child_count(), Parts.local_cells(p.def).size(), "格数等于占位盒数")
	assert_eq(Builder.piece(root, 99), null, "不存在的部件编号返回 null")
	Builder.apply_damage(root, [3])
	assert_true(Builder.piece(root, 3).visible)
	assert_false(Builder.piece(root, 0).visible, "未存活部件应隐藏而不是删除")
	root.free()

func test_origin_puts_the_footprint_on_the_ground() -> void:
	var root := Builder.build(chassis(), false)
	var lowest := INF
	for part in root.get_children():
		for box in part.get_children(): lowest = minf(lowest, (part.position + box.position).y - Parts.CELL * 0.5)
	assert_almost_eq(lowest, 0.0, 0.001, "触地部件的最低面应落在原点平面")
	root.free()
