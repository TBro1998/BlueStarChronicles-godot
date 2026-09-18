extends SceneTree
## godot --headless --path . --script res://tools/verify_setup.gd
var failed := false

func _initialize() -> void:
	print("Engine: ", Engine.get_version_info().string)
	for type in ["Terrain3D", "Terrain3DRegion", "Terrain3DData", "Terrain3DMaterial", "Terrain3DAssets", "Terrain3DUtil", "HeightMapShape3D"]:
		check(ClassDB.class_exists(type), "Registered " + type)
	var config := ConfigFile.new()
	check(config.load("res://addons/terrain_3d/plugin.cfg") == OK, "Terrain3D plugin manifest")
	check(config.get_value("plugin", "version", "") == "1.0.2", "Terrain3D pinned 1.0.2")
	check(ProjectSettings.get_setting("application/config/features", PackedStringArray()).has("Forward Plus"), "Forward+ configured")
	check(ProjectSettings.get_setting("physics/3d/physics_engine", "") == "Jolt Physics", "Jolt configured")
	check(ProjectSettings.has_setting("autoload/Nakama"), "Nakama autoload")
	var sdk: Script = load("res://addons/com.heroiclabs.nakama/Nakama.gd")
	check(sdk != null and sdk.can_instantiate(), "Nakama SDK loads")
	print("Setup check: ", "FAIL" if failed else "PASS", "; rendering/collision require integration tests")
	quit(1 if failed else 0)

func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	failed = failed or not ok
