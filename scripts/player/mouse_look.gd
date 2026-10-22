extends RefCounted
## Mouse motion -> look deltas. Pure arithmetic: no nodes, no input state, no window.
##
## Both axes share one scale. The previous controller turned yaw by 0.143 deg/px but pitch
## by 0.25 deg/px, so the view tilted almost twice as fast as it panned.
##
## Callers must feed `InputEventMouseMotion.screen_relative`. `relative` is divided by the
## canvas-items stretch factor, so the same hand movement turned the camera by a different
## amount in every window size.

## Minecraft's default sensitivity (50%) is 0.15 degrees per pixel.
const DEGREES_PER_PIXEL := 0.15
## Sanity bound for one event; a real flick never comes close.
const MAX_PIXELS_PER_EVENT := 2000.0

var sensitivity := 1.0
var invert_y := false

## Returns Vector2(yaw in radians, pitch in degrees). Positive yaw turns left and positive
## pitch looks up, so moving the mouse right or down gives a negative delta.
func step(screen_relative: Vector2) -> Vector2:
	if not screen_relative.is_finite(): return Vector2.ZERO
	var pixels := screen_relative.limit_length(MAX_PIXELS_PER_EVENT)
	var degrees := DEGREES_PER_PIXEL * sensitivity
	var pitch := -pixels.y * degrees
	return Vector2(deg_to_rad(-pixels.x * degrees), -pitch if invert_y else pitch)
