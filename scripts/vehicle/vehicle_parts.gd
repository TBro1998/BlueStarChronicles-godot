extends RefCounted
## Vehicle part catalogue and the 24 axis-aligned orientations shared by the
## designer, the authority and presentation. Grid cell = 0.5m; +X right, +Y up,
## -Z forward (Godot forward). A part's local origin is the centre of cell (0,0,0).
const CELL := 0.5
const BOUNDS := Vector3i(16, 8, 16)
const MAX_PARTS := 48
# faces: "all" = every outer face of every cell may connect; otherwise
# [cell x, y, z, direction x, y, z] in part-local space.
# orient: any = 24 orientations; upright = 4 yaws; axle = 0°/180° yaw (left/right mirror).
const PARTS := {
	"frame": {"name": "结构块", "category": "structure", "cells": [[0, 0, 0]], "faces": "all", "orient": "any",
		"mass": 40, "health": 60, "cost": {"scrap": 1}, "effect": "1 格通用结构"},
	"beam": {"name": "结构梁", "category": "structure", "cells": [[0, 0, 0], [0, 0, 1], [0, 0, 2]], "faces": "all", "orient": "any",
		"mass": 110, "health": 160, "cost": {"scrap": 2}, "effect": "1×1×3 长梁，适合悬臂和车身延长"},
	"deck": {"name": "底盘板", "category": "structure", "cells": [[0, 0, 0], [1, 0, 0], [0, 0, 1], [1, 0, 1]], "faces": "all", "orient": "any",
		"mass": 120, "health": 180, "cost": {"scrap": 3}, "effect": "2×1×2 底盘"},
	"slope": {"name": "斜面装甲", "category": "armor", "cells": [[0, 0, 0]], "faces": [[0, 0, 0, 0, -1, 0], [0, 0, 0, 0, 0, 1]], "orient": "any",
		"mass": 30, "health": 80, "armor": 1, "cost": {"scrap": 1}, "effect": "装甲 +1；仅底面和背面可连接"},
	"armor": {"name": "装甲块", "category": "armor", "cells": [[0, 0, 0]], "faces": "all", "orient": "any",
		"mass": 50, "health": 150, "armor": 2, "cost": {"scrap": 1, "alloy": 1}, "effect": "装甲 +2"},
	"core": {"name": "控制核心", "category": "core", "cells": [[0, 0, 0]], "faces": "all", "orient": "upright", "core": true,
		"mass": 60, "health": 120, "power_use": 5, "cost": {"scrap": 4, "alloy": 2}, "effect": "每台载具必须且只能有一个；所有部件须连回核心"},
	"engine": {"name": "小型发动机", "category": "power", "cells": [[0, 0, 0], [0, 0, 1]], "faces": "all", "orient": "any",
		"mass": 120, "health": 100, "power": 60, "cost": {"scrap": 4, "alloy": 2}, "effect": "供电 +60"},
	"battery": {"name": "电池组", "category": "power", "cells": [[0, 0, 0]], "faces": "all", "orient": "any",
		"mass": 50, "health": 60, "power": 25, "cost": {"scrap": 2, "alloy": 1}, "effect": "供电 +25"},
	"wheel": {"name": "轮子", "category": "locomotion", "cells": [[0, 0, 0], [0, 1, 0], [0, 0, 1], [0, 1, 1]],
		"faces": [[0, 0, 0, 1, 0, 0], [0, 1, 0, 1, 0, 0], [0, 0, 1, 1, 0, 0], [0, 1, 1, 1, 0, 0]], "orient": "axle",
		"locomotion": "wheel", "force": 1800, "mass": 45, "health": 70, "power_use": 8, "cost": {"scrap": 2}, "effect": "驱动力 1800N；内侧连接"},
	"wheel_steer": {"name": "转向轮", "category": "locomotion", "cells": [[0, 0, 0], [0, 1, 0], [0, 0, 1], [0, 1, 1]],
		"faces": [[0, 0, 0, 1, 0, 0], [0, 1, 0, 1, 0, 0], [0, 0, 1, 1, 0, 0], [0, 1, 1, 1, 0, 0]], "orient": "axle",
		"locomotion": "wheel", "force": 1800, "steer": true, "mass": 55, "health": 70, "power_use": 8, "cost": {"scrap": 3}, "effect": "驱动力 1800N；轮式载具至少一个"},
	"track": {"name": "履带段", "category": "locomotion", "cells": [[0, 0, 0], [0, 0, 1], [0, 0, 2], [0, 0, 3]],
		"faces": [[0, 0, 0, 1, 0, 0], [0, 0, 1, 1, 0, 0], [0, 0, 2, 1, 0, 0], [0, 0, 3, 1, 0, 0],
			[0, 0, 0, 0, 1, 0], [0, 0, 1, 0, 1, 0], [0, 0, 2, 0, 1, 0], [0, 0, 3, 0, 1, 0]], "orient": "axle",
		"locomotion": "track", "force": 4500, "mass": 150, "health": 200, "power_use": 20, "cost": {"scrap": 4, "alloy": 1}, "effect": "驱动力 4500N；左右两侧差速转向"},
	"leg": {"name": "机械腿", "category": "locomotion", "cells": [[0, 0, 0], [0, 1, 0], [0, 2, 0]],
		"faces": [[0, 2, 0, 0, 1, 0], [0, 2, 0, 1, 0, 0], [0, 2, 0, -1, 0, 0], [0, 2, 0, 0, 0, 1], [0, 2, 0, 0, 0, -1]], "orient": "axle",
		"locomotion": "leg", "force": 2500, "mass": 90, "health": 110, "power_use": 15, "cost": {"scrap": 4, "alloy": 2}, "effect": "驱动力 2500N；顶部连接，可原地转向"},
	"hover": {"name": "悬浮垫", "category": "locomotion", "cells": [[0, 0, 0], [1, 0, 0], [0, 0, 1], [1, 0, 1]],
		"faces": [[0, 0, 0, 0, 1, 0], [1, 0, 0, 0, 1, 0], [0, 0, 1, 0, 1, 0], [1, 0, 1, 0, 1, 0]], "orient": "upright",
		"locomotion": "hover", "force": 2200, "mass": 60, "health": 80, "power_use": 18, "cost": {"scrap": 3, "alloy": 2}, "effect": "推力 2200N；可越过水面，顶面连接"},
	"rotor": {"name": "旋翼", "category": "locomotion", "cells": [[0, 0, 0]], "faces": [[0, 0, 0, 0, -1, 0]], "orient": "upright",
		"locomotion": "rotor", "force": 3500, "mass": 40, "health": 60, "power_use": 25, "cost": {"scrap": 3, "alloy": 3}, "effect": "升力 3500N；只能底面连接，正上方须留空"},
	"cargo": {"name": "货箱", "category": "utility", "cells": [[0, 0, 0], [1, 0, 0], [0, 1, 0], [1, 1, 0], [0, 0, 1], [1, 0, 1], [0, 1, 1], [1, 1, 1]],
		"faces": "all", "orient": "upright", "cargo": 20, "mass": 80, "health": 100, "cost": {"scrap": 3}, "effect": "载货 +20"},
	"harvester": {"name": "采集臂", "category": "utility", "cells": [[0, 0, 0], [0, 0, -1]], "faces": [[0, 0, 0, 0, 0, 1], [0, 0, 0, 0, -1, 0]], "orient": "upright",
		"harvest": 1, "mass": 70, "health": 80, "power_use": 15, "cost": {"scrap": 3, "alloy": 1}, "effect": "采集 +1；向前伸出，背面或底面连接"},
	"turret": {"name": "机枪塔", "category": "weapon", "cells": [[0, 0, 0]], "faces": [[0, 0, 0, 0, -1, 0]], "orient": "upright",
		"damage": 10, "range": 20.0, "mass": 60, "health": 90, "power_use": 10, "cost": {"scrap": 4, "alloy": 2}, "effect": "火力 +10；只能装在其他部件上方"},
	"cockpit": {"name": "座舱", "category": "utility", "cells": [[0, 0, 0], [0, 0, 1]], "faces": "all", "orient": "upright",
		"seats": 1, "mass": 70, "health": 90, "cost": {"scrap": 3, "alloy": 1}, "effect": "乘员 +1；居民登车驾驶时提速"}}
const DIRECTIONS: Array[Vector3i] = [Vector3i.RIGHT, Vector3i.LEFT, Vector3i.UP, Vector3i.DOWN, Vector3i.BACK, Vector3i.FORWARD]

static var _rotations: Array = []

## Each orientation is the images of local X, Y and Z: the 24 signed
## permutations with determinant +1, in a fixed order. Index 0 is identity.
static func rotations() -> Array:
	if _rotations.is_empty():
		for perm in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]:
			for signs in 8:
				var axes: Array[Vector3i] = []
				for i in 3:
					var axis := Vector3i.ZERO
					axis[perm[i]] = -1 if signs & (1 << i) else 1
					axes.append(axis)
				if _det(axes) == 1: _rotations.append(axes)
	return _rotations

static func _det(a: Array[Vector3i]) -> int:
	return a[0].x * (a[1].y * a[2].z - a[1].z * a[2].y) - a[1].x * (a[0].y * a[2].z - a[0].z * a[2].y) + a[2].x * (a[0].y * a[1].z - a[0].z * a[1].y)

static func rotate(rot: int, v: Vector3i) -> Vector3i:
	var axes: Array = rotations()[rot]
	return axes[0] * v.x + axes[1] * v.y + axes[2] * v.z

## Quarter turns about +Y, positive = counter-clockwise seen from above.
static func yaw(quarters: int) -> int:
	var x_axis: Vector3i = [Vector3i.RIGHT, Vector3i.FORWARD, Vector3i.LEFT, Vector3i.BACK][posmod(quarters, 4)]
	for i in rotations().size():
		if rotations()[i][0] == x_axis and rotations()[i][1] == Vector3i.UP: return i
	return 0

static func allowed(def: String) -> Array[int]:
	var result: Array[int] = []
	var orient: String = PARTS[def].orient
	for i in rotations().size():
		var axes: Array = rotations()[i]
		if orient == "any" or (axes[1] == Vector3i.UP and (orient == "upright" or axes[0].x != 0)): result.append(i)
	return result

static func basis(rot: int) -> Basis:
	var axes: Array = rotations()[rot]
	return Basis(Vector3(axes[0]), Vector3(axes[1]), Vector3(axes[2]))

static func local_cells(def: String) -> Array[Vector3i]:
	var result: Array[Vector3i] = []
	for c in PARTS[def].cells: result.append(Vector3i(c[0], c[1], c[2]))
	return result

static func cells(def: String, pos: Vector3i, rot: int) -> Array[Vector3i]:
	var result: Array[Vector3i] = []
	for c in local_cells(def): result.append(pos + rotate(rot, c))
	return result

## Grid-space connection faces as [cell, outward direction] pairs.
static func faces(def: String, pos: Vector3i, rot: int) -> Array:
	var result := []
	var spec = PARTS[def].faces
	if spec is String:
		for c in local_cells(def):
			for d in DIRECTIONS: result.append([pos + rotate(rot, c), rotate(rot, d)])
	else:
		for f in spec: result.append([pos + rotate(rot, Vector3i(f[0], f[1], f[2])), rotate(rot, Vector3i(f[3], f[4], f[5]))])
	return result
