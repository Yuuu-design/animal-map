extends SceneTree

# Verifies the mid/low texture LOD:
#   mid  -> the five 4096 sheets resolve to 2048
#   low  -> they resolve to 1024
#   a small texture still resolves to its full-size tex/ file (tex/ fallback)
#   switching LOD at runtime (after load) also works.
# Run: godot --headless --path . --script res://tools/tests/test_texture_lod.gd

var _fail := 0

func _check(cond: bool, label: String) -> void:
	if cond:
		print("[test:texture_lod] PASS ", label)
	else:
		_fail += 1
		print("[test:texture_lod] FAIL ", label)

func _find(bundle: SakuraBundle, name: String) -> int:
	for i in bundle.json.textures.size():
		if String(bundle.json.textures[i].name) == name:
			return i
	return -1

func _initialize() -> void:
	_run()

func _run() -> void:
	var bundle := SakuraBundle.new()
	bundle.set_texture_lod(1)
	var ok: bool = bundle.load_bundle()
	_check(ok, "bundle loaded")
	if not ok:
		quit(1)
		return
	var i45 := _find(bundle, "tex_045.png")
	var i0 := _find(bundle, "tex_000.png")
	_check(i45 >= 0 and i0 >= 0, "texture indices found")
	if i45 < 0 or i0 < 0:
		quit(1)
		return
	# First load at high, then switch at runtime: this exercises _textures.clear() + _rebind.
	var high := bundle.texture(i45)
	_check(high != null and high.get_width() == 4096, "high 4096")
	bundle.set_texture_lod(2)
	var mid := bundle.texture(i45)
	_check(mid != null and mid.get_width() == 2048, "mid 2048")
	var mid_small := bundle.texture(i0)
	_check(mid_small != null and mid_small.get_width() == 256, "small texture stays full size (mid)")
	bundle.set_texture_lod(4)
	var low := bundle.texture(i45)
	_check(low != null and low.get_width() == 1024, "low 1024")
	var low_small := bundle.texture(i0)
	_check(low_small != null and low_small.get_width() == 256, "small texture stays full size (low)")
	bundle.set_texture_lod(1)
	var high2 := bundle.texture(i45)
	_check(high2 != null and high2.get_width() == 4096, "switch back to high 4096")
	print("[test:texture_lod] ", "PASS" if _fail == 0 else "FAIL", " failures=", _fail)
	quit(0 if _fail == 0 else 1)
