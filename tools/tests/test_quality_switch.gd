extends SceneTree

# Integration test for runtime quality switching in the full scene.
# It boots the main scene, waits for the world to finish building, then cycles mid/low/high.
# This exercises bundle.set_texture_lod() with live materials (rebind), not just the texture cache.
# Run: godot --headless --path . --script res://tools/tests/test_quality_switch.gd

var _fail := 0

func _check(cond: bool, label: String) -> void:
	if cond:
		print("[test:quality] PASS ", label)
	else:
		_fail += 1
		print("[test:quality] FAIL ", label)

func _initialize() -> void:
	_run()

func _run() -> void:
	var err := change_scene_to_file("res://scenes/main.tscn")
	if err != OK:
		print("[test:quality] FAIL change_scene err=", err)
		quit(1)
		return
	await process_frame
	await process_frame
	var scene := current_scene
	var frames := 0
	while scene != null and not bool(scene.get("_built")) and frames < 900:
		await process_frame
		frames += 1
	_check(scene != null and bool(scene.get("_built")), "main scene built (frames=%d)" % frames)
	if scene == null or not bool(scene.get("_built")):
		quit(1)
		return
	var bundle: Variant = scene.get("bundle")
	for spec in [["mid", 2], ["low", 4], ["high", 1]]:
		scene.call("_apply_quality", String(spec[0]))
		await process_frame
		var lod: int = int(bundle.get("_texture_lod"))
		_check(lod == int(spec[1]), "quality %s -> texture_lod=%d" % [String(spec[0]), lod])
	print("[test:quality] ", "PASS" if _fail == 0 else "FAIL", " failures=", _fail)
	quit(0 if _fail == 0 else 1)
