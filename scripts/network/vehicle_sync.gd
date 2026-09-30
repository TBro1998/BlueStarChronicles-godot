extends RefCounted
## Vehicle rows on the 5Hz unreliable field view. A full vehicle_view() row is
## ~450 B and a block may hold 12 vehicles, so the view carries each vehicle as
## four groups and a group goes out only during the RESEND publishes after it
## changed. Every KEYFRAME publishes, and for a peer's first RESEND publishes,
## the whole fleet goes out instead ("full"), which also repairs a group whose
## RESEND copies were all lost. The client rebuilds full rows, so presentation
## code never sees the wire form.
##
## Groups: "static" (owner, hash, name, factory), "state" (everything else that
## is not pose or shot), "pose" (PackedFloat32Array [x, y, z, yaw, moving] in
## the field, [progress] while building, [] while arriving) and "shot".
const RESEND := 3
const KEYFRAME := 25 # 5 s at the 5Hz field view
const GROUPS := ["static", "state", "pose", "shot"]
const STATIC := ["owner", "hash", "name", "factory"]
const POSE := ["pos", "yaw", "moving", "progress"]

static func split(row: Dictionary) -> Dictionary:
	var groups := {"static": {}, "state": {}, "pose": PackedFloat32Array(), "shot": row.get("shot", {})}
	for key in row:
		if key in STATIC: groups.static[key] = row[key]
		elif key not in POSE and key != "shot": groups.state[key] = row[key]
	if row.has("pos"):
		groups.pose = PackedFloat32Array([row.pos.x, row.pos.y, row.pos.z, row.yaw, 1.0 if row.moving else 0.0])
	elif row.has("progress"): groups.pose = PackedFloat32Array([row.progress])
	return groups

static func join(groups: Dictionary) -> Dictionary:
	var row: Dictionary = groups.static.duplicate()
	row.merge(groups.get("state", {}))
	var pose: PackedFloat32Array = groups.get("pose", PackedFloat32Array())
	if pose.size() == 5:
		row.pos = Vector3(pose[0], pose[1], pose[2])
		row.yaw = pose[3]
		row.moving = pose[4] > 0.5
	elif pose.size() == 1: row.progress = pose[0]
	if not groups.get("shot", {}).is_empty(): row.shot = groups.shot
	return row

## Server side, once per publish: {"delta": wire, "full": wire} for `rows` at
## publish `sequence`. `memory` is the server's own record of what changed when.
static func encode(rows: Dictionary, memory: Dictionary, sequence: int) -> Dictionary:
	var seen: Dictionary = memory.get_or_add("groups", {})
	var gone: Dictionary = memory.get_or_add("gone", {})
	var delta := {}
	var full := {"full": true}
	for id: String in rows:
		gone.erase(id)
		var last: Dictionary = seen.get_or_add(id, {})
		var groups := split(rows[id])
		for group: String in groups:
			var value: Variant = groups[group]
			if not last.has(group) or last[group][0] != value: last[group] = [value, sequence]
			full.get_or_add(group, {})[id] = value
			if sequence - int(last[group][1]) < RESEND: delta.get_or_add(group, {})[id] = value
	for id: String in seen.keys():
		if not rows.has(id):
			seen.erase(id)
			gone[id] = sequence
	for id: String in gone.keys():
		if sequence - int(gone[id]) < RESEND: delta.get_or_add("gone", []).append(id)
		else: gone.erase(id)
	return {"delta": delta, "full": full}

## Whether publish `sequence` sends the whole fleet to every peer.
static func keyframe(sequence: int) -> bool:
	return sequence % KEYFRAME == 0

## Client side: folds one wire form into `memory` and returns the full rows.
## A vehicle first seen through a lost "static" group stays hidden until a
## later copy or the next keyframe.
static func decode(wire: Dictionary, memory: Dictionary) -> Dictionary:
	if wire.get("full", false): memory.clear()
	for id in wire.get("gone", []): memory.erase(id)
	for group: String in GROUPS:
		var values: Dictionary = wire.get(group, {})
		for id: String in values: memory.get_or_add(id, {})[group] = values[id]
	var rows := {}
	for id: String in memory:
		if memory[id].has("static") and memory[id].has("state"): rows[id] = join(memory[id])
	return rows
