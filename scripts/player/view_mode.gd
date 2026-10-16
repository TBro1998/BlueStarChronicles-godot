extends RefCounted
## Pure camera-mode state and geometry. No nodes, no input, no authority.
## Both the player controller and the dedicated server import the same numbers,
## so a first-person client cannot widen its own reach or clearance.
signal changed(view: int, perspective: int)

enum View { FIRST, THIRD }
enum Perspective { LEVEL, CROUCH, AERIAL }

## Eye height above the character origin, measured from the feet pivot.
const EYE_HEIGHT := 1.62
const EYE_HEIGHT_CROUCH := 1.05
## Third-person shoulder camera: offset right and up from the head, then pulled back.
const SHOULDER_RIGHT := 0.55
const SHOULDER_UP := 0.32
const THIRD_MIN_DISTANCE := 3.0
const THIRD_MAX_DISTANCE := 9.0
const THIRD_DEFAULT_DISTANCE := 5.0
## The near plane must stay inside the head or the tool model clips through it.
const FIRST_NEAR := 0.05
## A first-person lens is wider than a top-down one: the eye has no other way to
## read peripheral danger, and the shoulder camera needs room for the avatar.
const FIRST_FOV := 90.0
const THIRD_FOV := 70.0
const THIRD_NEAR := 0.15
## Rejected when a wall leaves less room than this in front of the eye.
const MIN_CAMERA_ROOM := 0.35
## Pitch stays upright: the character never rolls or flips over.
const PITCH_MIN := -85.0
const PITCH_MAX := 85.0

var view: int = View.THIRD
var perspective: int = Perspective.LEVEL
var pitch := -12.0
var distance := THIRD_DEFAULT_DISTANCE
## Last eye position the camera actually occupied, for smoothing after a toggle.
var last_eye := Vector3.ZERO
var has_eye := false

func set_view(value: int) -> void:
	if value not in [View.FIRST, View.THIRD] or value == view: return
	view = value
	has_eye = false
	changed.emit(view, perspective)

func toggle() -> void:
	set_view(View.THIRD if view == View.FIRST else View.FIRST)

func first_person() -> bool:
	return view == View.FIRST

func fov() -> float:
	return FIRST_FOV if view == View.FIRST else THIRD_FOV

func near_plane() -> float:
	return FIRST_NEAR if view == View.FIRST else THIRD_NEAR

func eye_height() -> float:
	if perspective == Perspective.CROUCH: return EYE_HEIGHT_CROUCH
	return EYE_HEIGHT

func set_crouch(value: bool) -> void:
	var target := Perspective.CROUCH if value else Perspective.LEVEL
	if target == perspective: return
	# Crouching lifts the third-person camera too; it is a body pose, not a lens.
	perspective = target
	changed.emit(view, perspective)

## Mouse delta in pixels -> pitch. Positive delta.y looks down, as the OS reports it.
func look(delta: Vector2, sensitivity: float = 0.0025, invert_y: bool = false) -> void:
	var vertical := delta.y * (-1.0 if invert_y else 1.0)
	pitch = clampf(pitch - vertical * sensitivity * 100.0, PITCH_MIN, PITCH_MAX)

func set_pitch(value: float) -> void:
	pitch = clampf(value, PITCH_MIN, PITCH_MAX)

func pitch_radians() -> float:
	return deg_to_rad(pitch)

func yaw_basis(yaw: float) -> Basis:
	return Basis.from_euler(Vector3(pitch_radians(), yaw, 0.0))

## Camera forward in world space. The ground movement basis is the same vector
## flattened, so walking always follows where the crosshair points.
func forward(yaw: float) -> Vector3:
	return -yaw_basis(yaw).z

func flat_forward(yaw: float) -> Vector3:
	var direction := forward(yaw)
	direction.y = 0.0
	return direction.normalized() if direction.length_squared() > 0.0001 else Vector3.FORWARD

func eye_position(feet: Vector3, yaw: float) -> Vector3:
	return feet + Vector3.UP * eye_height()

## Third-person placement before clearance: orbit the eye back along the look
## axis, then shift to the shooting shoulder.
func orbit_position(feet: Vector3, yaw: float, distance_used: float) -> Vector3:
	var basis := yaw_basis(yaw)
	var head := feet + Vector3.UP * eye_height()
	var back := basis.z.normalized() * distance_used
	var right := basis.x.normalized() * SHOULDER_RIGHT
	return head + back + right + Vector3.UP * SHOULDER_UP

func effective_distance() -> float:
	return clampf(distance, THIRD_MIN_DISTANCE, THIRD_MAX_DISTANCE)

func zoom(amount: float) -> void:
	distance = clampf(distance + amount, THIRD_MIN_DISTANCE, THIRD_MAX_DISTANCE)

## A wall between target and camera shortens the boom instead of clipping through
## it. `room` is the free distance the physics query measured along the boom.
static func shorten(desired: float, room: float) -> float:
	if not is_finite(room) or room < 0.0: return desired
	return clampf(room, 0.0, desired)

func snapshot() -> Dictionary:
	return {"view": view, "perspective": perspective, "pitch": pitch, "distance": distance}

func restore(value: Dictionary) -> void:
	if value.is_empty(): return
	view = int(value.get("view", view))
	perspective = int(value.get("perspective", perspective))
	set_pitch(float(value.get("pitch", pitch)))
	distance = clampf(float(value.get("distance", distance)), THIRD_MIN_DISTANCE, THIRD_MAX_DISTANCE)
