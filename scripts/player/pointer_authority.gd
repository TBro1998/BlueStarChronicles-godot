extends Node
## The only writer of `Input.mouse_mode` in the project.
##
## `Input.mouse_mode` is process-global, but nothing in Godot ties it to a window or a
## scene: several scripts used to set it directly, so the last one to run won, and a
## script that captured on any left click could re-lock the pointer the moment the player
## clicked back into the game from another window. Choosing one owner is a policy the
## engine does not give us, so it lives here.
##
## Two rules, both about the OS boundary rather than about gameplay:
##   * A window without focus may never capture, and losing focus releases. The OS
##     behaviour is not a guarantee — the Win32 path does not always deliver the release
##     for a capture that ended elsewhere — so the pointer is restored here.
##   * One holder at a time. A second claimant is refused instead of silently taking
##     over, which is what produced "a preview scene locked my cursor after I switched
##     back to the game".
##
## Holders pass themselves, so releasing is idempotent and a scene that exits can drop
## only its own claim, never someone else's.
##
## Scripts reach this through `resolve()`: the autoload when registered, a local instance
## in isolation tests and tool fixtures that never run `project.godot`'s autoloads.

const SELF := preload("res://scripts/player/pointer_authority.gd")

static var _local: Node

var _holder: Object

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS

func _notification(what: int) -> void:
	# The application-level notification is the one a Node receives; the window-level pair
	# only reaches the root Window. Losing focus is the single boundary that matters here.
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_holder = null
		_set_visible()
	elif what == NOTIFICATION_EXIT_TREE:
		_holder = null
		_set_visible()

## The authority to talk to. Autoload first, local fallback second.
static func resolve(tree: SceneTree) -> Node:
	if tree != null:
		var autoload := tree.root.get_node_or_null("PointerAuthority")
		if autoload != null: return autoload
	if _local == null or not is_instance_valid(_local):
		# Never parented: a test or fixture that exits must not leave a claim behind for
		# the next one, and there is no tree to walk up to when the window does not exist.
		_local = SELF.new()
	return _local

## Take the pointer. Refused while the window is unfocused or another live holder owns it.
##
## The claim is tracked even where there is no OS pointer (headless tests), so the policy
## stays testable; only the `mouse_mode` write is skipped there.
func acquire(holder: Object) -> bool:
	if holder == null: return false
	if not window_focused(): return false
	if _holder != null and _holder != holder and is_instance_valid(_holder): return false
	_holder = holder
	if DisplayServer.get_name() != "headless": Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	return true

## Drop the claim. Only the holder can release it, so a background script tearing down its
## scene cannot unlock a pointer that a foreground script is still aiming with.
func release(holder: Object) -> void:
	if _holder != null and _holder != holder: return
	_holder = null
	_set_visible()

func release_all() -> void:
	_holder = null
	_set_visible()

## Whether the OS pointer is locked right now. Read from the claim, not from `mouse_mode`:
## the mode is shared global state, and a stale scene that writes it directly would make
## this answer wrong for everyone.
func captured() -> bool:
	return _holder != null and is_instance_valid(_holder)

## True only when `holder` owns the capture. A non-holder gets `false`, which is what stops
## a stale scene from reading another scene's pointer state as its own.
func held_by(holder: Object) -> bool:
	return _holder != null and _holder == holder and is_instance_valid(_holder)

func holder() -> Object:
	return _holder

func window_focused() -> bool:
	# Outside the tree (isolation tests, tool fixtures) there is no window to ask, and no
	# OS pointer to lock either, so the claim is granted and nothing visible happens.
	if not is_inside_tree(): return true
	var window := get_window()
	return window == null or window.has_focus()

## Show the pointer without claiming ownership for gameplay. Scenes that only want the OS
## cursor back on the way out use this instead of writing `mouse_mode` themselves.
func show_pointer() -> void:
	_holder = null
	_set_visible()

func _set_visible() -> void:
	if DisplayServer.get_name() == "headless": return
	if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED: Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
