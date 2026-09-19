extends ArenaActor
class_name BlockActor
var ground: GeographicTerrain

func _rollback_tick(delta: float, tick: int, fresh: bool) -> void:
	var before := position
	super._rollback_tick(delta, tick, fresh)
	# Full immutable heightfield is ready before activation. Never step outside it.
	if ground != null and not ground.contains(position):
		position = before
		velocity.x = 0.0
		velocity.z = 0.0
