class_name VoxelSync
extends RefCounted
## The authoritative list of confirmed voxel edits, and the thing that carries them to the
## peers that did not make them.
##
## ## Why a log and not a message per edit
##
## Two clients each run the same deterministic generator, so the world agrees everywhere
## until somebody hits it. From that moment the two ends differ, and the difference is
## *state*, not an event: a peer that joins after a tunnel was dug must receive the tunnel,
## not the click that made it. So the server keeps one ordered log of absolute edits
## (`{position, block}` — never "remove one here"), and:
##
## - every confirmed edit is appended and broadcast reliably as it happens;
## - a peer that joins, or that notices a gap, asks for the log and receives it whole.
##
## Absolute coordinates are what make this safe to replay: applying the same edit twice is
## the same world, so a duplicate broadcast, a resend after a reconnect and a full-log
## catch-up all compose without a sequence check. The sequence is still carried, because a
## client that receives 7 after 9 knows it is missing something and can ask again instead of
## living with a hole in the ground.
##
## ## Why the server is the one that keeps it
##
## The client's own archive (`VoxelWorldStream`) holds its own edits, but nothing on the
## client's disk knows what another player did. Only the server sees every accepted edit, so
## only the server can answer "what has changed since this block was generated". The client
## still writes its archive, because that is what makes a reload fast; the log is what makes
## it *correct*.

## Edits sent in one RPC. A 256-entry batch is a few KB, well inside the reliable channel's
## budget, and keeps a long session's catch-up to a handful of packets instead of thousands.
const BATCH := 256
## Hard cap on retained edits. A block that has been played in for days should not grow an
## unbounded log in RAM: past this, the oldest entries are folded into a compact baseline
## rather than dropped. Dropping them would silently un-dig terrain on the next catch-up.
const LIMIT := 20000

## Server-side memory only. `log` is append-ordered; `seq` is the last sequence handed out.
var log: Array[Dictionary] = []
var seq := 0
## Edits compacted out of `log` by LIMIT, as "x,y,z" -> block. Server only.
var baseline: Dictionary = {}
var compacted := 0

## Apply one confirmed edit to a terrain, whatever side is applying it. The single place that
## turns a log entry into a world write, so the server, the client and a test all agree.
##
## `place` refuses an occupied metre and `dig` refuses air; both are correct for a player but
## wrong for a replay, where the whole point is to force the world into the recorded shape.
## So this writes through the tool directly and only falls back to the callers when there is
## no tool (a stub surface in a test).
static func apply(terrain: VoxelWorldNode, entry: Dictionary) -> bool:
	var at: Vector3i = entry.position
	if terrain == null:
		return false
	var block := int(entry.block)
	var editor := terrain.tool()
	if editor == null:
		return false
	if not editor.is_area_editable(AABB(Vector3(at), Vector3.ONE)):
		return false
	editor.set_voxel(at, block)
	# A replayed edit is still a real edit: the archive has to hold it or the next save would
	# write a world without it. `note_edit` only records, so this stays a force-write.
	terrain.note_edit(at, block)
	return true

## The client's form of `apply`: an edit for a block this end has not loaded is held by the
## terrain and written when the block arrives, instead of being lost. A player who walks to
## where someone else dug must find the hole there, and nothing re-sends it once the live
## broadcast has passed. Returns whether the edit was written now.
##
## Not for the server. Its writes are the authority — water broadcasts only what `apply`
## actually wrote — so a write that lands later there would never reach a peer.
static func apply_or_defer(terrain: VoxelWorldNode, entry: Dictionary) -> bool:
	if terrain == null:
		return false
	var at: Vector3i = entry.position
	if apply(terrain, entry):
		terrain.forget_deferred(at)
		return true
	terrain.defer_edit(at, int(entry.block))
	return false

## Append one edit and return the entry with its sequence attached, or `{}` when the edit is
## already the last thing the log says (a repeat of an identical write is not a new fact and
## must not advance the sequence every frame a flatten re-covers the same pad).
func record(at: Vector3i, block: int) -> Dictionary:
	for index in range(log.size() - 1, maxi(-1, log.size() - 4), -1):
		var last: Dictionary = log[index]
		var last_at: Vector3i = last.position
		if last_at == at:
			if int(last.block) == block: return {}
			break
	if log.size() >= LIMIT: _compact()
	seq += 1
	var entry := {"seq": seq, "position": at, "block": block}
	log.append(entry)
	return entry

## Fold the oldest third of the log into the baseline map. The baseline is what a full-log
## request replays first, so compaction never loses an edit; it only stops the per-edit list
## from growing without bound.
func _compact() -> void:
	var keep := int(float(LIMIT) * 0.66)
	var folded := log.slice(0, log.size() - keep)
	for entry: Dictionary in folded:
		baseline["%d,%d,%d" % [entry.position.x, entry.position.y, entry.position.z]] = int(entry.block)
	compacted += folded.size()
	log = log.slice(log.size() - keep)

## Every edit needed to bring a fresh peer up to date, in two halves because they have
## different shapes: the compacted baseline is a final value per metre, the live log is
## ordered writes. Applying them in that order reproduces the world exactly.
func catch_up() -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	var keys := baseline.keys()
	keys.sort()
	for key: String in keys:
		var parts := key.split(",")
		if parts.size() != 3: continue
		entries.append({"seq": 0, "position": Vector3i(int(parts[0]), int(parts[1]), int(parts[2])),
			"block": int(baseline[key])})
	for entry: Dictionary in log:
		entries.append(entry)
	return entries

## The log as a server about to stop would keep it: the final block per metre and the last
## sequence. Order inside the log does not survive, and does not need to: every entry is an
## absolute write, so replaying the folded result reproduces the same world.
##
## Without this a restarted server answered every joiner's catch-up with nothing, and a player
## who joined after a restart never saw a hole dug — or water let out — before it.
func export_state() -> Dictionary:
	var final := {}
	for entry: Dictionary in catch_up():
		final[entry.position] = int(entry.block)
	var folded: Array[Dictionary] = []
	for at: Vector3i in final:
		folded.append({"position": at, "block": final[at]})
	return {"seq": seq, "edits": encode(folded)}

## Take back what `export_state` kept, as the baseline a catch-up replays first. Sequences carry
## on from the saved one, so a client's gap check keeps working across the restart.
func import_state(state: Dictionary) -> int:
	var packed: Variant = state.get("edits")
	if not packed is PackedInt32Array:
		return 0
	var entries := decode(packed)
	for entry: Dictionary in entries:
		var at: Vector3i = entry.position
		baseline["%d,%d,%d" % [at.x, at.y, at.z]] = int(entry.block)
	seq = maxi(seq, int(state.get("seq", 0)))
	return entries.size()

## Whether the log currently holds nothing worth sending. A block that was never edited has
## no baseline and no log, so a joiner pays one empty RPC and nothing else.
func empty() -> bool:
	return log.is_empty() and baseline.is_empty()

## Pack entries into batches for the reliable channel. Vectors do not serialise compactly
## through RPC the way packed arrays do, so an edit travels as six integers in a flat array:
## `[x, y, z, block]` repeated. A catch-up of 3000 edits is then 6000 ints — the same order
## of magnitude as the resident view, and it is a one-off.
static func encode(entries: Array[Dictionary]) -> PackedInt32Array:
	var out := PackedInt32Array()
	out.resize(entries.size() * 4)
	var index := 0
	for entry: Dictionary in entries:
		var at: Vector3i = entry.position
		out[index] = at.x
		out[index + 1] = at.y
		out[index + 2] = at.z
		out[index + 3] = int(entry.block)
		index += 4
	return out

static func decode(packed: PackedInt32Array) -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	var index := 0
	while index + 3 < packed.size():
		entries.append({"position": Vector3i(packed[index], packed[index + 1], packed[index + 2]),
			"block": packed[index + 3]})
		index += 4
	return entries

## Apply a wire batch to a terrain and return how many metres were actually written. The
## client calls this for both the live broadcast and the catch-up; they are the same data in
## the same format, so there is one code path and no way for them to disagree.
static func apply_batch(terrain: VoxelWorldNode, packed: PackedInt32Array) -> int:
	var changed := 0
	for entry: Dictionary in decode(packed):
		if apply(terrain, entry): changed += 1
	return changed
