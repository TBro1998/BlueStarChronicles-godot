extends Node3D
## Pose playback only. No input, navigation, inventory, HP or network state writes.
var asset_id := ""
var animation_specs: Array = []
var player: AnimationPlayer
var skeleton: Skeleton3D
var current := ""
var transient_remaining := 0.0
var detail_end := 0.0
var movement_hold := 0.0

func _ready() -> void:
	var players := find_children("*", "AnimationPlayer", true, false)
	var skeletons := find_children("*", "Skeleton3D", true, false)
	if not players.is_empty(): player = players[0]
	if not skeletons.is_empty(): skeleton = skeletons[0]
	if player != null:
		# Imported resources are shared; loop metadata is identical for all actors.
		for spec: Dictionary in animation_specs:
			if player.has_animation(spec.name):
				player.get_animation(spec.name).loop_mode = Animation.LOOP_LINEAR if spec.loop else Animation.LOOP_NONE
	play_pose("idle")

func set_detail_distance(distance: float) -> void:
	detail_end = distance
	for node: MeshInstance3D in find_children("*", "MeshInstance3D", true, false):
		node.visibility_range_end = distance
		node.visibility_range_end_margin = 2.0

func play_pose(clip: String, force := false) -> void:
	if player == null or not player.has_animation(clip): return
	if not force and current == clip: return
	current = clip
	player.play(clip, 0.0 if force else 0.10)

func one_shot(clip: String) -> void:
	if player == null or not player.has_animation(clip): return
	transient_remaining = player.get_animation(clip).length
	play_pose(clip, true)

func present(delta: float, movement: Vector3, activity := "idle", carrying := false, dead := false) -> void:
	if dead:
		play_pose("destroy" if asset_id == "enemy_melee" else "death")
		return
	if transient_remaining > 0.0:
		transient_remaining -= delta
		return
	var planar := Vector3(movement.x, 0, movement.z)
	if planar.length_squared() > 0.0001:
		movement_hold = 0.22 # Bridge 5Hz replicated pose updates, not a simulation clock.
		rotation.y = lerp_angle(rotation.y, atan2(-planar.x, -planar.z), minf(delta * 14.0, 1.0))
	else: movement_hold = maxf(0.0, movement_hold - delta)
	var clip := "idle"
	if activity == "danger_paused": clip = "evade"
	elif movement_hold > 0.0:
		clip = "move" if asset_id == "enemy_melee" else ("carry_walk" if carrying else "walk")
	elif activity == "processing": clip = "process"
	elif activity == "constructing": clip = "build"
	play_pose(clip)
	if player != null and detail_end > 0.0:
		var camera := get_viewport().get_camera_3d()
		# No skeleton evaluation for distant resident impostors.
		player.active = camera == null or camera.global_position.distance_to(global_position) < detail_end + 2.0

func face_and_shoot(target: Vector3) -> void:
	var direction := target - global_position
	if Vector2(direction.x, direction.z).length_squared() < 0.0001: return
	rotation.y = atan2(-direction.x, -direction.z)
	one_shot("shoot")

func attach_to_bone(node: Node3D, bone_name: String) -> BoneAttachment3D:
	if skeleton == null or skeleton.find_bone(bone_name) < 0: return null
	var attachment := BoneAttachment3D.new()
	attachment.bone_name = bone_name
	skeleton.add_child(attachment)
	attachment.add_child(node)
	return attachment
