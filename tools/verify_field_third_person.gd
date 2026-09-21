extends SceneTree

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var scene: Node3D = load("res://scenes/simulation/field_simulation.tscn").instantiate()
	root.add_child(scene)
	current_scene = scene
	await create_timer(1.5).timeout
	await RenderingServer.frame_post_draw
	DirAccess.make_dir_recursive_absolute("res://.cache")
	var image := root.get_texture().get_image()
	var error := image.save_png("res://.cache/field-third-person.png")
	print("Third-person screenshot: ", error_string(error))
	quit(0 if error == OK else 1)
