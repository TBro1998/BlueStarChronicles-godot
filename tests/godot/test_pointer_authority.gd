extends GutTest
## The pointer policy: one holder at a time, and never outside a focused window.
##
## These tests drive the authority directly rather than through a camera, because the point
## of the type is that capture is a shared OS resource with an owner — the scene-level
## behaviour is covered by `test_top_down_modes.gd`.

const Pointer = preload("res://scripts/player/pointer_authority.gd")

func before_each() -> void:
	Pointer.resolve(get_tree()).release_all()

func after_each() -> void:
	Pointer.resolve(get_tree()).release_all()

func _authority() -> Node:
	return Pointer.resolve(get_tree())

func test_only_one_holder_at_a_time() -> void:
	var authority := _authority()
	var first := Node.new()
	var second := Node.new()
	add_child_autofree(first)
	add_child_autofree(second)
	assert_true(authority.acquire(first), "the first claimant takes the pointer")
	assert_same(authority.holder(), first)
	assert_true(authority.held_by(first))
	assert_false(authority.acquire(second), "a second claimant is refused, not appeased")
	assert_same(authority.holder(), first, "the refusal leaves the original claim intact")
	assert_false(authority.held_by(second))

func test_release_ignores_a_non_holder() -> void:
	var authority := _authority()
	var owner := Node.new()
	var intruder := Node.new()
	add_child_autofree(owner)
	add_child_autofree(intruder)
	authority.acquire(owner)
	authority.release(intruder)
	assert_true(authority.held_by(owner), "a scene that never held the pointer cannot free it")
	authority.release(owner)
	assert_false(authority.captured(), "the holder's own release drops the claim")

func test_a_freed_holder_stops_counting() -> void:
	var authority := _authority()
	var owner := Node.new()
	add_child(owner)
	authority.acquire(owner)
	remove_child(owner)
	owner.free()
	assert_false(authority.captured(), "a freed holder no longer counts as holding")
	var next := Node.new()
	add_child_autofree(next)
	assert_true(authority.acquire(next), "the slot is free again once the old holder is gone")

func test_focus_loss_releases_without_a_holder_notice() -> void:
	var authority := _authority()
	var owner := Node.new()
	add_child_autofree(owner)
	authority.acquire(owner)
	# The OS boundary, not the holder: the scene may never learn that it lost the window.
	authority.notification(NOTIFICATION_APPLICATION_FOCUS_OUT)
	assert_false(authority.captured(), "losing focus drops the claim")
	assert_null(authority.holder())
	assert_false(authority.held_by(owner))

## Resolution order, not behaviour: a missing autoload registration would otherwise fail
## silently, with every scene quietly sharing the unparented fallback instance.
func test_project_registers_the_autoload() -> void:
	assert_true(ProjectSettings.has_setting("autoload/PointerAuthority"), "PointerAuthority must be autoloaded")
	assert_eq(str(ProjectSettings.get_setting("autoload/PointerAuthority")), "*res://scripts/player/pointer_authority.gd")
