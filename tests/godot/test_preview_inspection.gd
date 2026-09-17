class_name TestPreviewInspection
extends GutTest

func test_unready_preview_cannot_start() -> void:
	var host := ShanghaiPreview.new()
	var inspection := PreviewInspection.new()
	assert_false(inspection.start(host))
	assert_false(inspection.running)
	assert_eq(inspection.output_dir, "")
	inspection.free()
	host.free()

func test_running_inspection_cannot_restart() -> void:
	var host := ShanghaiPreview.new()
	var inspection := PreviewInspection.new()
	inspection.running = true
	assert_false(inspection.start(host))
	assert_true(inspection.running)
	inspection.free()
	host.free()

func test_headless_cannot_claim_visual_evidence() -> void:
	if DisplayServer.get_name() != "headless":
		pending("Headless-only guard")
		return
	var host := ShanghaiPreview.new()
	host.ready_for_preview = true
	var inspection := PreviewInspection.new()
	assert_false(inspection.start(host))
	assert_false(inspection.running)
	assert_eq(inspection.failure, "Inspection requires a rendered viewport")
	assert_eq(inspection.output_dir, "")
	inspection.free()
	host.free()
