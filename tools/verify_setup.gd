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
	for addon in ["netfox", "netfox.internals", "netfox.extras", "netfox.noray"]:
		var manifest := ConfigFile.new()
		check(manifest.load("res://addons/%s/plugin.cfg" % addon) == OK, addon + " manifest")
		check(manifest.get_value("plugin", "version", "") == "1.35.3", addon + " pinned 1.35.3")
	for singleton in ["NetworkTime", "NetworkTimeSynchronizer", "NetworkRollback", "NetworkEvents", "NetworkPerformance"]:
		check(ProjectSettings.has_setting("autoload/" + singleton), singleton + " autoload configured")
	for script_path in ["res://addons/netfox/rollback/rollback-synchronizer.gd", "res://addons/netfox/tick-interpolator.gd"]:
		var net_script: Script = load(script_path)
		check(net_script != null and net_script.can_instantiate(), script_path + " loads")
	print("Setup check: ", "FAIL" if failed else "PASS", "; rendering/collision require integration tests")
	quit(1 if failed else 0)

func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	failed = failed or not ok
