extends RefCounted
## Swimming and buoyancy for a body in voxel water, as pure rules: where the water surface is
## over a body, and what vertical speed the water gives it.
##
## Kept out of the actor so the same answer comes out of the server's simulation, the client's
## prediction and a test. Both ends read the same voxel world, so a prediction only misses when a
## water edit has not reached the client yet, and rollback corrects that like any other miss.
##
## ## The model
##
## - **Wading**: water over the feet but shallower than `SWIM_DEPTH`. The body walks, slower, with
##   ordinary gravity and jumps.
## - **Swimming**: deeper than that. Gravity is replaced by buoyancy, which steers the body towards
##   floating with its feet `FLOAT_DEPTH` under the surface — head and shoulders clear, the way a
##   swimmer treads water. Holding jump swims upwards; at the surface a fresh jump press leaps
##   high enough to clear a bank, which is how a swimmer climbs out of a channel.
## - Horizontal speed in water is a fraction of walking speed.
##
## There is no dive input, so a body that falls in sinks a little and comes back up; nothing here
## lets a player stay under. Breath and drowning are therefore not modelled either.

const Catalog = preload("res://scripts/world/voxel/voxel_block_catalog.gd")

## Water deeper than this over the feet is swum, not waded, in metres. Half a metre is where a
## stride stops working.
const SWIM_DEPTH := 0.5
## Feet below the surface while floating. The capsule is 1.8 m, so this leaves the head clear.
const FLOAT_DEPTH := 1.35
## Horizontal speed in water, as a fraction of what the boots would give on land.
const SWIM_SPEED_SCALE := 0.55
const WADE_SPEED_SCALE := 0.75
## Vertical speeds the water allows, m/s. Rising is a swimmer kicking up; sinking is how fast a
## body that dropped in slows to a stop and turns back.
const RISE_SPEED := 2.5
const SINK_SPEED := 2.0
## m/s gained per metre the body sits below its floating depth: the buoyancy spring.
const BUOYANCY := 3.0
## How quickly vertical speed follows the water's wish, m/s². Low enough that a body dropping in
## still plunges a little before it turns around.
const RESPONSE := 14.0
## Leap out at the surface. 8 m/s against a gravity of 20 clears 1.6 m: a bank stands a metre
## above the floating feet plus the 0.06 m lip a source leaves under its metre.
const LEAP_SPEED := 8.0
## How close to floating depth a body has to be for a jump to be a leap rather than a kick.
const LEAP_WINDOW := 0.2
## Metres scanned upwards from the feet for the surface. Deeper water is still swum; the body is
## just told the surface is at least this far up, which is enough to push it there.
const SCAN := 6

## Height of the water surface over the metre the feet are in, or `-INF` when the feet are dry.
##
## `read` is `(Vector3i) -> int`. The feet metre is the one a standing body's feet are inside:
## water is passable, so a body standing on a lake bed has its feet in the bottom water metre.
static func surface_over(read: Callable, feet: Vector3) -> float:
	var x := floori(feet.x)
	var z := floori(feet.z)
	var y := floori(feet.y)
	if not Catalog.is_water(read.call(Vector3i(x, y, z))):
		return -INF
	var top := y
	for _step in SCAN:
		if not Catalog.is_water(read.call(Vector3i(x, top + 1, z))):
			break
		top += 1
	return float(top) + water_height(read.call(Vector3i(x, top, z)))

## How much of its metre one water block fills, matching what the fluid mesher draws: a source or
## a falling column stops at 15/16 of the metre, a flowing level at its share of that.
static func water_height(id: int) -> float:
	return float(Catalog.water_level(id)) / float(Catalog.WATER_SOURCE_LEVEL) * 0.9375

## `"dry"`, `"wading"` or `"swimming"` for a body whose feet are at `feet_y` under a surface.
static func mode(surface: float, feet_y: float) -> String:
	if not is_finite(surface):
		return "dry"
	return "swimming" if surface - feet_y >= SWIM_DEPTH else "wading"

## Horizontal speed scale for one mode.
static func speed_scale(current_mode: String) -> float:
	match current_mode:
		"swimming": return SWIM_SPEED_SCALE
		"wading": return WADE_SPEED_SCALE
	return 1.0

## Vertical speed after one tick of swimming. `jump_pressed` is a fresh press (held this tick, not
## the last), `jump_held` whether jump is down at all.
static func vertical(velocity_y: float, surface: float, feet_y: float, jump_held: bool,
		jump_pressed: bool, delta: float) -> float:
	var below_float := (surface - feet_y) - FLOAT_DEPTH
	if jump_pressed and absf(below_float) <= LEAP_WINDOW:
		return LEAP_SPEED
	var wish := clampf(below_float * BUOYANCY, -SINK_SPEED, RISE_SPEED)
	if jump_held:
		wish = RISE_SPEED
	return move_toward(velocity_y, wish, RESPONSE * delta)
