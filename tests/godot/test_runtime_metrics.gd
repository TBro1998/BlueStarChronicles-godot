extends GutTest

func test_metrics_are_bounded_and_count_only_observations() -> void:
	var probe = load("res://scripts/network/runtime_metrics.gd").new()
	# No tree/process: deterministic accumulator test.
	for i in range(10020): probe.record("step", float(i))
	assert_eq(probe.samples.step.size(), 10000)
	probe.increment("payload", 800)
	probe.increment("payload", 800)
	assert_eq(probe.counters.payload, 1600)
	probe.free()
