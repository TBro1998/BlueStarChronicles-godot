@tool
extends SceneTree

## 环境自检：确认引擎版本、Voxel Tools GDExtension、Nakama SDK 与关键项目设置是否就绪。
##
## 用法（无渲染，不会打开窗口）：
##   godot --headless --path . --script res://tools/verify_setup.gd
##
## 退出码：0 = 全部通过；1 = 有关键项缺失。

const REQUIRED_VOXEL_CLASSES := [
	"VoxelTerrain",
	"VoxelLodTerrain",
	"VoxelTool",
	"VoxelStreamSQLite",
	"VoxelStreamRegionFiles",
	"VoxelAStarGrid3D",
	"VoxelInstancer",
	"VoxelGeneratorGraph",
	"VoxelTerrainMultiplayerSynchronizer",
	"VoxelViewer",
	"ZN_FastNoiseLite",
]

const REQUIRED_NAKAMA_FILES := [
	"res://addons/com.heroiclabs.nakama/Nakama.gd",
	"res://addons/com.heroiclabs.nakama/client/NakamaClient.gd",
	"res://addons/com.heroiclabs.nakama/socket/NakamaSocket.gd",
	"res://addons/com.heroiclabs.nakama/utils/NakamaMultiplayerPeer.gd",
	"res://addons/com.heroiclabs.nakama/utils/NakamaMultiplayerBridge.gd",
]

var _failed := false


func _initialize() -> void:
	print("=== 《蓝星纪》环境自检 ===")
	print("引擎版本: ", Engine.get_version_info().string)
	_check_renderer()
	_check_physics()
	_check_voxel()
	_check_nakama()
	_check_autoload()
	print("")
	if _failed:
		print("结果: 有项目未通过，请看上面的 [FAIL]")
		quit(1)
	else:
		print("结果: 全部通过")
		quit(0)


func _ok(label: String, detail: String = "") -> void:
	print("[ OK ] ", label, "" if detail.is_empty() else "  -> " + detail)


func _fail(label: String, detail: String) -> void:
	_failed = true
	print("[FAIL] ", label, "  -> ", detail)


func _check_renderer() -> void:
	var driver := str(ProjectSettings.get_setting("rendering/rendering_device/driver.windows", ""))
	if driver.is_empty():
		_ok("渲染驱动设置", "使用默认")
	else:
		_ok("渲染驱动设置", driver)
	# Voxel Tools 的 GPU 特性（compute shader）需要 Forward+ 渲染器
	var features: PackedStringArray = ProjectSettings.get_setting("application/config/features", PackedStringArray())
	if features.has("Forward Plus"):
		_ok("渲染器", "Forward Plus（支持 compute shader，体素 GPU 特性可用）")
	else:
		_fail("渲染器", "需要 Forward Plus，当前 features = %s" % str(features))


func _check_physics() -> void:
	var engine_name := str(ProjectSettings.get_setting("physics/3d/physics_engine", ""))
	_ok("3D 物理引擎", engine_name if not engine_name.is_empty() else "默认")


func _check_voxel() -> void:
	print("")
	print("--- Voxel Tools GDExtension ---")
	var missing: Array[String] = []
	for cls in REQUIRED_VOXEL_CLASSES:
		if not ClassDB.class_exists(cls):
			missing.append(cls)
	if missing.is_empty():
		_ok("体素类已注册", "%d 个类" % REQUIRED_VOXEL_CLASSES.size())
		_report_voxel_capabilities()
	else:
		_fail("体素类缺失", ", ".join(missing))
		print("       检查 addons/zylann.voxel/voxel.gdextension 与 bin/ 下的原生库是否完整")


func _report_voxel_capabilities() -> void:
	# 确认这些类不是空壳（能实例化），并列出对联网 PvP 最关键的几个能力
	var probes := {
		"VoxelTerrain": "区块地形节点",
		"VoxelLodTerrain": "LOD 地形节点",
		"VoxelStreamSQLite": "区块差异 SQLite 持久化",
		"VoxelAStarGrid3D": "体素世界寻路",
	}
	for cls in probes.keys():
		var obj: Object = ClassDB.instantiate(cls)
		if obj == null:
			_fail(cls, "无法实例化")
		else:
			var kind := "Node" if obj is Node else "Resource" if obj is Resource else "RefCounted"
			_ok("%s (%s)" % [cls, kind], probes[cls])
			if obj is Node:
				(obj as Node).free()
	var has_fastnoise2 := ClassDB.class_exists("FastNoise2") or ClassDB.class_exists("ZN_FastNoise2")
	print("       提示: GDExtension 版不含 FastNoise2 -> ", "存在" if has_fastnoise2 else "不存在（用 FastNoiseLite / ZN_FastNoiseLite 代替）")


func _check_nakama() -> void:
	print("")
	print("--- Nakama Godot SDK ---")
	var missing: Array[String] = []
	for path in REQUIRED_NAKAMA_FILES:
		if not ResourceLoader.exists(path):
			missing.append(path)
	if missing.is_empty():
		_ok("SDK 文件在位", "%d 个入口" % REQUIRED_NAKAMA_FILES.size())
	else:
		_fail("SDK 文件缺失", ", ".join(missing))
	var script: Script = load("res://addons/com.heroiclabs.nakama/Nakama.gd")
	if script == null:
		_fail("Nakama.gd 加载", "无法加载脚本")
	elif not script.can_instantiate():
		_fail("Nakama.gd 实例化", "脚本不可实例化")
	else:
		var node: Node = script.new()
		_ok("Nakama 单例可实例化", "默认 %s:%s" % [node.DEFAULT_HOST, node.DEFAULT_PORT])
		node.free()


func _check_autoload() -> void:
	print("")
	print("--- 自动加载 ---")
	if ProjectSettings.has_setting("autoload/Nakama"):
		_ok("Nakama autoload", str(ProjectSettings.get_setting("autoload/Nakama")))
	else:
		_fail("Nakama autoload", "未在 project.godot 的 [autoload] 中注册")
	if ProjectSettings.has_setting("autoload/SimpleGrass"):
		_ok("SimpleGrass autoload", str(ProjectSettings.get_setting("autoload/SimpleGrass")))
	print("       说明: Godot MCP Toolkit 是编辑器插件，无需 autoload，在 项目设置 → 插件 中启用即可")
