class_name FieldUnit
extends Component
## Authoritative local-simulation data. Never written by presentation or blackboards.
var unit_id := ""
var cell_position := Vector2.ZERO
var block := 0
var faction := 0
var health := 100
var cargo := 0
var reserved := false
var cooldown := 0.0
var target_id := ""
var destination := Vector2i(-1, -1)
var path: Array[Vector2i] = []
