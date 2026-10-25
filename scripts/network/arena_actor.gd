extends CharacterBody3D
class_name ArenaActor
## Static-world rollback prototype. No player/player or dynamic rigid-body collision;
## vehicles (kinematic, no bodies) stop players through movement_guard on the server.
const SPEED := preload("res://scripts/player/equipment.gd").BASE_MOVE_SPEED
const GRAVITY := 20.0
const JUMP_SPEED := 7.0
## Capsule the physics moves, and the height its centre sits above the feet. Declared next to
## the shape so a spawn, a re-seat and the collider can never disagree about it.
const CAPSULE_RADIUS := 0.35
const CAPSULE_HEIGHT := 1.8
const CAPSULE_HALF := CAPSULE_HEIGHT * 0.5
var combat_dead := false
const Equipment = preload("res://scripts/player/equipment.gd")
const ChibiPlayer = preload("res://scripts/art/chibi_player.gd")
var boots_equipped := 0 # 0/1/2 feet; rollback state, promoted only by the server.
var committed_boots := 0
var loadout_profile: Dictionary = {}
var controls: ArenaInput
var sync: RollbackSynchronizer
var visual: Node3D
var interpolator: TickInterpolator
var jump_held: bool = false
var last_command_tick: int = -1
var rollback_calls: int = 0
var wall_contacts: int = 0
var rejected: Dictionary = {}
var slot: int = 0
var remote_position := Vector3.ZERO
var remote_tick: int = -1
var hide_local_visual := true # Legacy arena view only; normal entry is top-down.
var art_model: Node3D
var _art_previous_position := Vector3.ZERO
const Art = preload("res://scripts/art/batch_01.gd")
const EquipmentVisual = preload("res://scripts/player/equipment_visual.gd")
const Swimming = preload("res://scripts/player/swimming.gd")
var held_equipment: Node3D
var equipment_id := ""
## Server only: (from feet, to feet) -> bool, false when the planar step would
## walk into a vehicle. Set by the field authority; clients predict without it
## and are corrected by rollback.
var movement_guard: Callable
## Local-only lens state. Never synchronised: remotes always see a full body.
var local_view := 0

## First person hides the whole local avatar, including the holding hand and the
## tool that hangs off it, so nothing intersects the eye. Remotes are untouched:
## their avatars are built without this flag ever being set.
func set_local_view(value: int) -> void:
	local_view = value
	if visual == null or not controls.is_multiplayer_authority(): return
	visual.visible = value != preload("res://scripts/player/view_mode.gd").View.FIRST

func setup(owner_peer: int, index: int, automated: bool) -> void:
	slot = index
	name = "Player%d" % index
	position = Vector3(-4.0, 0.92, -2.0 if index == 0 else 2.0)
	collision_layer = 2
	collision_mask = 1
	var shape := CollisionShape3D.new()
	var capsule := CapsuleShape3D.new()
	capsule.radius = CAPSULE_RADIUS
	capsule.height = CAPSULE_HEIGHT
	shape.shape = capsule
	add_child(shape)
	controls = ArenaInput.new()
	controls.name = "Input"
	controls.automated = automated
	controls.set_multiplayer_authority(owner_peer)
	add_child(controls)

## Properties every replayed tick starts from. A subclass appends what its own tick reads back,
## so nothing it decides on survives a rollback that restored everything else.
func _rollback_state() -> Array[String]:
	return [":position", ":velocity", ":jump_held", ":last_command_tick", ":boots_equipped"]

func activate(start: int) -> void:
	controls.start_tick = start
	sync = RollbackSynchronizer.new()
	sync.name = "Rollback"
	sync.root = self
	sync.enable_prediction = multiplayer.is_server() or controls.is_multiplayer_authority()
	sync.enable_input_broadcast = false
	sync.state_properties = _rollback_state()
	sync.input_properties = ["Input:direction", "Input:jump", "Input:sprint", "Input:command_tick"]
	sync.visibility_filter.default_visibility = false
	sync.visibility_filter.set_visibility_for(controls.get_multiplayer_authority(), true)
	if not multiplayer.is_server() and not controls.is_multiplayer_authority():
		sync.state_properties = []
		sync.input_properties = []
	add_child(sync)
	remote_position = position
	var state_sync := StateSynchronizer.new()
	state_sync.name = "RemoteState"
	state_sync.root = self
	state_sync.properties = [":remote_position", ":remote_tick"]
	state_sync.visibility_filter.set_visibility_for(controls.get_multiplayer_authority(), false)
	add_child(state_sync)
	NetworkTime.after_tick_loop.connect(_publish_pose)
	if not multiplayer.is_server():
		_create_visual()

func _create_visual() -> void:
	visual = Node3D.new()
	visual.name = "Visual"
	visual.top_level = true
	visual.position = position
	add_child(visual)
	art_model = ChibiPlayer.new()
	art_model.position = Vector3(0, -0.9, 0)
	visual.add_child(art_model)
	art_model.set_loadout(loadout_profile)
	_art_previous_position = visual.position
	var label := Label3D.new()
	label.text = "YOU" if controls.is_multiplayer_authority() else "REMOTE"
	label.position.y = 1.4
	label.font_size = 48
	label.pixel_size = 0.008
	visual.add_child(label)
	# Hide the local avatar from the first-person camera; remote players stay visible.
	if controls.is_multiplayer_authority() and hide_local_visual:
		visual.visible = false
	# Publish the physics pose before TickInterpolator records it. It only writes Visual.
	NetworkTime.after_tick_loop.connect(_publish_visual)
	interpolator = TickInterpolator.new()
	interpolator.name = "Interpolation"
	interpolator.root = visual
	interpolator.properties = [":position"]
	visual.add_child(interpolator)

func _process(delta: float) -> void:
	if art_model == null or visual == null: return
	var movement := visual.position - _art_previous_position
	_art_previous_position = visual.position
	# Read from the drawn position, so a remote body that only receives poses still swims.
	var feet := visual.position + Vector3.DOWN * CAPSULE_HALF
	var activity := "swim" if Swimming.mode(_water_surface(feet), feet.y) == "swimming" else "idle"
	art_model.present(delta, movement, activity, false, combat_dead)

func set_loadout(profile: Dictionary) -> void:
	loadout_profile = profile.duplicate(true)
	committed_boots = Equipment.feet_count(profile)
	if sync == null: boots_equipped = committed_boots
	if art_model != null: art_model.set_loadout(profile)

func set_equipment(item: String) -> void:
	if art_model == null or item == equipment_id and held_equipment != null: return
	equipment_id = item
	if is_instance_valid(held_equipment):
		held_equipment.get_parent().remove_child(held_equipment)
		held_equipment.queue_free()
	held_equipment = EquipmentVisual.held(item)
	art_model.tool_mount.add_child(held_equipment)
	held_equipment.position = Vector3(0, -0.35, -0.18)

func present_melee(target: Vector3, item: String) -> void:
	if combat_dead: return
	if art_model != null:
		var direction := target - global_position
		art_model.rotation.y = atan2(-direction.x, -direction.z)
		# Tools swing independently: walking/jumping never waits for a combat clip.
		if is_instance_valid(held_equipment):
			var tween := held_equipment.create_tween()
			tween.tween_property(held_equipment, "rotation:z", -1.3, 0.10)
			tween.tween_property(held_equipment, "rotation:z", 0.0, 0.16)
	EquipmentVisual.swing(get_parent(), global_position + Vector3.UP * 0.1, target, item)

func present_shot(target: Vector3) -> void:
	if art_model != null and not combat_dead: art_model.face_and_shoot(target)

func _exit_tree() -> void:
	if NetworkTime.after_tick_loop.is_connected(_publish_visual):
		NetworkTime.after_tick_loop.disconnect(_publish_visual)
	if NetworkTime.after_tick_loop.is_connected(_publish_pose):
		NetworkTime.after_tick_loop.disconnect(_publish_pose)

func _publish_pose() -> void:
	if multiplayer.is_server():
		remote_position = position
		remote_tick = NetworkTime.tick
	elif not controls.is_multiplayer_authority():
		position = remote_position

func latest_state_tick() -> int:
	return sync.get_last_known_state() if controls.is_multiplayer_authority() else remote_tick

func _publish_visual() -> void:
	visual.position = position

func invalid_reason(tick: int) -> String:
	if not controls.direction.is_finite():
		return "non_finite"
	if controls.direction.length_squared() > 1.001:
		return "magnitude"
	if controls.command_tick > tick + 2:
		return "future"
	if controls.command_tick < tick - 12 or controls.command_tick < last_command_tick:
		return "stale"
	return ""

## Keeps the planar step out of vehicles, sliding along whichever axis is
## still free.
func _guard_vehicles(delta: float) -> void:
	var feet := position + Vector3.DOWN * 0.9
	var step := Vector3(velocity.x, 0.0, velocity.z) * delta
	if movement_guard.call(feet, feet + step): return
	if velocity.x != 0.0 and movement_guard.call(feet, feet + Vector3(step.x, 0.0, 0.0)):
		velocity.z = 0.0
	elif velocity.z != 0.0 and movement_guard.call(feet, feet + Vector3(0.0, 0.0, step.z)):
		velocity.x = 0.0
	else:
		velocity.x = 0.0
		velocity.z = 0.0

## Keeps the planar step inside the world before it is taken. The arena prototype has no edge;
## `BlockActor` stops only the axis that would leave its block, so a body slides along it.
func _guard_bounds(_delta: float) -> void:
	pass

## Height of the water surface over `feet`, or `-INF` when there is no water there. The arena
## prototype has no voxel world and never swims; `BlockActor` answers from the voxel surface.
func _water_surface(_feet: Vector3) -> float:
	return -INF

func _rollback_tick(delta: float, tick: int, _fresh: bool) -> void:
	rollback_calls += 1
	# Remote bodies consume authoritative states only; they never integrate input.
	if not multiplayer.is_server() and not controls.is_multiplayer_authority():
		return
	if multiplayer.is_server() and _fresh: boots_equipped = committed_boots
	var direction := Vector2.ZERO
	var wants_jump := false
	var wants_sprint := false
	var reason := invalid_reason(tick)
	if reason.is_empty():
		direction = controls.direction
		wants_jump = controls.jump
		wants_sprint = controls.sprint
		last_command_tick = controls.command_tick
	elif multiplayer.is_server() and controls.command_tick >= 0:
		# Diagnostic set, not gameplay state; repeated rollback never multiplies events.
		rejected["%s:%d" % [reason, controls.command_tick]] = reason
	if tick < controls.start_tick or combat_dead:
		direction = Vector2.ZERO
		wants_jump = false
	# Water is read every tick, replay included: the world, not a stored flag, says whether this
	# position is in it, so a replayed tick swims exactly where the first pass did.
	var feet := position + Vector3.DOWN * CAPSULE_HALF
	var water := _water_surface(feet)
	var water_mode := Swimming.mode(water, feet.y)
	var speed := Equipment.move_speed(boots_equipped, wants_sprint) * Swimming.speed_scale(water_mode)
	velocity.x = direction.x * speed
	velocity.z = direction.y * speed
	if multiplayer.is_server() and movement_guard.is_valid() and (velocity.x != 0.0 or velocity.z != 0.0):
		_guard_vehicles(delta)
	_guard_bounds(delta)
	if water_mode == "swimming":
		# Buoyancy replaces gravity; see `swimming.gd`. A fresh press at the surface leaps out.
		velocity.y = Swimming.vertical(velocity.y, water, feet.y, wants_jump, wants_jump and not jump_held, delta)
		jump_held = wants_jump
	else:
		# Do not use CharacterBody's cached is_on_floor() during replay.
		var grounded := test_move(global_transform, Vector3.DOWN * 0.04)
		if grounded and velocity.y <= 0.0:
			velocity.y = JUMP_SPEED if wants_jump and not jump_held else 0.0
		jump_held = wants_jump
		velocity.y -= GRAVITY * delta
	# Explicit delta avoids move_and_slide's process/physics delta mismatch during replay.
	var remaining := velocity * delta
	for _i in range(3):
		var hit := move_and_collide(remaining)
		if hit == null:
			break
		var normal := hit.get_normal()
		if absf(normal.x) > 0.9:
			wall_contacts += 1
		remaining = hit.get_remainder().slide(normal)
		velocity = velocity.slide(normal)
		if remaining.length_squared() < 0.000001:
			break
