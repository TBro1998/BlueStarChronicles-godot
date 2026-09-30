extends RefCounted
## Built-in blueprints assembled from ordinary parts. Players may produce them
## as-is or copy and edit them in the designer; they get no special rules.
##
## Mounting facts every layout here depends on, all verified against the kernel:
## - `Parts.yaw(2)` is a half turn about the part's axle, so it flips the
##   footprint along Z. A mirrored wheel mounts one cell forward (`z + 1`) of its
##   twin; a mirrored track stretches backwards, so it starts at the far end.
## - Wheels are two cells tall and connect sideways, so the deck sits beside
##   them. A track is one cell tall with only side and top faces, so the deck
##   rides on top of it. A leg connects only from its top cell.
## - Body parts must sit strictly above the lowest locomotion cell.
## - Hover pads connect only from their top; rotors only from their bottom,
##   with every cell above them left empty.
const Rules = preload("res://scripts/vehicle/vehicle_rules.gd")
const Parts = preload("res://scripts/vehicle/vehicle_parts.gd")
const ORDER := ["transport", "harvester", "walker", "hovercraft", "rotorcraft"]
const NAMES := {"transport": "轻型运输车", "harvester": "履带采集车", "walker": "四足护卫", "hovercraft": "悬浮渡船", "rotorcraft": "旋翼运输机"}

static func blueprint(id: String) -> Dictionary:
	var list := []
	var add := func(def: String, pos: Vector3i, rot: int): list.append(Rules.part(list.size(), def, pos, rot))
	match id:
		"transport":
			# 2x2m wheeled chassis, both axles steer, cargo bay over the core.
			for z in [0, 2]:
				add.call("wheel_steer", Vector3i(0, 1, z), 0)
				add.call("wheel_steer", Vector3i(3, 1, z + 1), Parts.yaw(2))
				add.call("deck", Vector3i(1, 2, z), 0)
			add.call("cockpit", Vector3i(1, 3, 0), 0)
			add.call("core", Vector3i(1, 3, 2), 0)
			add.call("engine", Vector3i(2, 3, 2), 0)
			add.call("battery", Vector3i(1, 3, 3), 0)
			add.call("cargo", Vector3i(1, 4, 2), 0)
		"harvester":
			# 3m-wide deck riding on one track per side, tool bar at the front.
			add.call("track", Vector3i(0, 1, 2), 0)
			add.call("track", Vector3i(5, 1, 5), Parts.yaw(2))
			for z in [2, 4]:
				for x in [0, 2, 4]: add.call("deck", Vector3i(x, 2, z), 0)
			add.call("harvester", Vector3i(1, 2, 1), 0)
			add.call("harvester", Vector3i(3, 2, 1), 0)
			add.call("core", Vector3i(1, 3, 4), 0)
			add.call("engine", Vector3i(2, 3, 4), 0)
			add.call("battery", Vector3i(1, 3, 5), 0)
			add.call("cargo", Vector3i(3, 3, 4), 0)
		"walker":
			# 2x2m body slab on four corner legs, two turrets up top.
			for x in [1, 4]:
				for z in [2, 5]: add.call("leg", Vector3i(x, 0, z), 0)
			for x in [1, 3]:
				for z in [2, 4]: add.call("deck", Vector3i(x, 3, z), 0)
			add.call("core", Vector3i(1, 4, 2), 0)
			add.call("engine", Vector3i(2, 4, 2), 0)
			add.call("battery", Vector3i(1, 4, 3), 0)
			add.call("turret", Vector3i(3, 4, 3), 0)
			add.call("turret", Vector3i(4, 4, 3), 0)
		"hovercraft":
			# 2x2m deck on four pads; crosses rivers at the water surface.
			for x in [0, 2]:
				for z in [0, 2]:
					add.call("hover", Vector3i(x, 0, z), 0)
					add.call("deck", Vector3i(x, 1, z), 0)
			add.call("cockpit", Vector3i(0, 2, 1), 0)
			add.call("core", Vector3i(1, 2, 1), 0)
			add.call("engine", Vector3i(2, 2, 1), 0)
			add.call("battery", Vector3i(1, 2, 2), 0)
			add.call("cargo", Vector3i(1, 3, 1), 0)
		"rotorcraft":
			# Centre deck with a beam arm each side carrying two rotors; cargo
			# rides between the arms so the rotors stay open to the sky.
			add.call("deck", Vector3i(2, 0, 2), 0)
			add.call("beam", Vector3i(1, 0, 1), 0)
			add.call("beam", Vector3i(4, 0, 1), 0)
			for x in [1, 4]:
				for z in [1, 3]: add.call("rotor", Vector3i(x, 1, z), 0)
			add.call("core", Vector3i(2, 1, 2), 0)
			add.call("engine", Vector3i(3, 1, 2), 0)
			add.call("battery", Vector3i(2, 1, 3), 0)
			add.call("battery", Vector3i(2, 1, 1), 0)
			add.call("cargo", Vector3i(2, 2, 2), 0)
	return {"schema": Rules.SCHEMA, "name": NAMES.get(id, id), "parts": list}
