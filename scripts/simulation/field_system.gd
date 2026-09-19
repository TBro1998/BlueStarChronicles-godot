class_name FieldSystem
extends System

var simulation: FieldSimulation

func query() -> QueryBuilder:
	return q.with_all([FieldUnit])

func process(entities: Array[Entity], _components: Array, delta: float) -> void:
	for entity in entities:
		var unit: FieldUnit = entity.get_component(FieldUnit)
		simulation.tick_unit(unit, delta)
