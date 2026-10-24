class_name VoxelWater
extends RefCounted
## Flowing water, the way a blocky world has it: sources stay, and the water they spill moves
## one metre per tick until it settles.
##
## ## Only disturbed water moves
##
## The generator fills every sea, river and lake with `WATER` sources at rest, and nothing here
## looks at them until something changes next to them. A dig, a placed block or another water
## change calls `disturb()`, which puts that metre and its six neighbours in the queue. Each
## `step()` evaluates the queued metres, and every metre that changed queues its own neighbours
## for the next step. So a still sea costs nothing, and a breach costs as much as the water it
## actually moves.
##
## ## The rule, per metre that is air or flowing water
##
## - Water directly above: the metre is a falling column (`WATER_FALLING`).
## - Otherwise it takes the strongest level a horizontal neighbour gives it, one less than the
##   neighbour's own: a source or a falling column gives 7, a level-7 metre gives 6, and so on
##   down to nothing. A neighbour only spreads sideways when it cannot fall, i.e. when the metre
##   under it is neither air nor flowing water; water over a drop goes down first.
## - Sources never change by themselves. Only an edit removes one.
##
## Every level is one less than what fed it, so flowing water cannot keep itself alive: cut the
## source and the levels decay a step per tick until the channel is dry.
##
## What is deliberately not here: the "two sources make a third" rule. Shanghai's ground sits
## within a few metres of sea level, so with that rule one breach in a sea wall would turn a
## district of low land into new sea, metre by metre, through the edit log. Without it a breach
## floods seven metres from the bank and every drop it finds, which is a stream, not a disaster.
##
## ## Reads and writes
##
## `step()` reads through `read` and returns the edits; it never writes. The server applies them
## through the same path every other edit takes (archive journal, sync log, broadcast), so water
## needs no second way into the world. Every metre in one step is decided against the world as it
## was when the step began, which is what makes the result independent of queue order.

## Seconds between steps. A quarter second spreads a stream at four metres a second, close to
## what water looks like in a blocky world, and keeps the edit log to a few batches per second.
const TICK_SECONDS := 0.25
## Metres evaluated per step. A breach into a large pit can queue thousands; the rest wait for
## the next step instead of costing the server one long frame.
const MAX_UPDATES := 512
## How often parked metres are tried again, in seconds. See `_parked`.
const PARKED_RETRY_SECONDS := 2.0
## Parked metres kept at most. Water far from every player can wait a long time for its ground to
## stream in; past this the oldest are forgotten rather than growing without bound.
const MAX_PARKED := 65536

const HORIZONTAL: Array[Vector3i] = [Vector3i(1, 0, 0), Vector3i(-1, 0, 0), Vector3i(0, 0, 1), Vector3i(0, 0, -1)]
const NEIGHBOURS: Array[Vector3i] = [Vector3i(1, 0, 0), Vector3i(-1, 0, 0), Vector3i(0, 0, 1),
	Vector3i(0, 0, -1), Vector3i(0, 1, 0), Vector3i(0, -1, 0)]

## `(Vector3i) -> int`: the block at one metre.
var read: Callable
## `(Vector3i) -> bool`: whether a metre and the metres around it are loaded and may be written.
## Optional. Asked *before* a metre is decided, not after: outside the streamed world every read is
## air, so a metre whose neighbours are not loaded would be decided against water that is not
## there — a source beside it read as air would dry it out.
var editable: Callable
## Metres to evaluate on the next step, as a set.
var _due: Dictionary = {}
## Metres that came due where the world was not loaded: kept, and tried again every
## `PARKED_RETRY_SECONDS`, so water at the edge of the streamed area — or water restored after a
## restart before anyone stands near it — resumes once its ground streams in instead of freezing.
var _parked: Dictionary = {}
var _parked_clock := 0.0
## Metres changed by this simulation since construction, for a report.
var moved := 0
var _clock := 0.0

func _init(reader: Callable = Callable(), can_write: Callable = Callable()) -> void:
	read = reader
	editable = can_write

## Something changed at `at`: evaluate it and everything touching it on the next step.
func disturb(at: Vector3i) -> void:
	_due[at] = true
	for offset: Vector3i in NEIGHBOURS:
		_due[at + offset] = true

## Metres queued for the next step.
func pending() -> int:
	return _due.size()

## Metres waiting for their ground to stream in.
func parked() -> int:
	return _parked.size()

## Nothing queued and nothing parked: the water is at rest.
func idle() -> bool:
	return _due.is_empty() and _parked.is_empty()

## Everything still to do, as `x, y, z` triples, for a server that is about to stop. The water is
## otherwise held only in memory, and a stream cut off mid-flow would stay a frozen stub.
func export_queue() -> PackedInt32Array:
	var out := PackedInt32Array()
	for source: Dictionary in [_due, _parked]:
		for at: Vector3i in source:
			out.append_array([at.x, at.y, at.z])
	return out

## Take back what `export_queue` saved. Everything goes in as due: a metre whose ground is not
## loaded yet parks itself on the first step.
func import_queue(packed: PackedInt32Array) -> int:
	var count := 0
	var index := 0
	while index + 2 < packed.size():
		_due[Vector3i(packed[index], packed[index + 1], packed[index + 2])] = true
		index += 3
		count += 1
	return count

## Advance by `delta` seconds and return the edits of the step that fell due, if one did, as
## `[{"position": Vector3i, "block": int}]`. The caller writes them; see the class comment.
##
## At most one step per call, even after a long frame: a step reads the world, and the caller
## only writes the previous step's edits after this returns, so a second step in the same call
## would decide against water that is not there yet. A slow server makes water slower, not wrong.
func advance(delta: float) -> Array[Dictionary]:
	if not _parked.is_empty():
		_parked_clock += delta
		if _parked_clock >= PARKED_RETRY_SECONDS:
			_parked_clock = 0.0
			_unpark()
	if _due.is_empty():
		_clock = 0.0
		return []
	_clock = minf(_clock + delta, TICK_SECONDS * 2.0)
	if _clock < TICK_SECONDS:
		return []
	_clock -= TICK_SECONDS
	return step()

## One tick: decide every due metre against the world as it stands, return what changed, and
## queue the neighbours of each change for the next tick.
func step() -> Array[Dictionary]:
	var edits: Array[Dictionary] = []
	if _due.is_empty() or not read.is_valid():
		return edits
	var batch: Array = _due.keys()
	if batch.size() > MAX_UPDATES:
		batch = batch.slice(0, MAX_UPDATES)
	for at: Vector3i in batch:
		_due.erase(at)
	var changed: Array[Vector3i] = []
	for at: Vector3i in batch:
		if at.y < VoxelBlockCatalog.MIN_Y or at.y >= VoxelBlockCatalog.SCAN_CEILING:
			continue
		if editable.is_valid() and not editable.call(at):
			_park(at)
			continue
		var current: int = read.call(at)
		if current != VoxelBlockCatalog.AIR and not VoxelBlockCatalog.is_flowing_water(current):
			continue
		var wanted := settle(at)
		if wanted == current:
			continue
		edits.append({"position": at, "block": wanted})
		changed.append(at)
	for at: Vector3i in changed:
		disturb(at)
	moved += changed.size()
	return edits

func _park(at: Vector3i) -> void:
	if _parked.size() >= MAX_PARKED:
		# Dictionaries keep insertion order, so the first key is the longest-parked metre.
		_parked.erase(_parked.keys()[0])
	_parked[at] = true

## Move parked metres back to due, at most one step's worth at a time; a step parks again any
## whose ground is still missing.
func _unpark() -> void:
	var taken := 0
	for at: Vector3i in _parked.keys():
		_parked.erase(at)
		_due[at] = true
		taken += 1
		if taken >= MAX_UPDATES:
			break

## What one air or flowing-water metre should hold, from its neighbours alone.
func settle(at: Vector3i) -> int:
	if VoxelBlockCatalog.is_water(read.call(at + Vector3i.UP)):
		return VoxelBlockCatalog.WATER_FALLING
	var best := 0
	for offset: Vector3i in HORIZONTAL:
		var beside: int = read.call(at + offset)
		var level := VoxelBlockCatalog.water_level(beside)
		if level <= best + 1:
			continue
		if _open(read.call(at + offset + Vector3i.DOWN)):
			continue
		best = level - 1
	return VoxelBlockCatalog.flow_block(best)

## A metre water falls into rather than spreads over: air, or water that is itself only passing.
## A source underneath is a full metre, so water on top of a lake spreads across it.
static func _open(id: int) -> bool:
	return id == VoxelBlockCatalog.AIR or VoxelBlockCatalog.is_flowing_water(id)
