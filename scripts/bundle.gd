extends RefCounted
class_name SakuraBundle

# Loads the neutral scene bundle exported from the Three.js project and rebuilds it as Godot nodes.
# Data: res://data/scene.json, res://data/geo.bin, res://data/tex/*.png
#
# Channel mapping for the exporter's "extra" vertex attributes (Godot has no free attribute slots,
# so they ride on standard channels the target shader does not otherwise use):
#   pb        -> NORMAL   (wire: the segment's other endpoint)
#   wcolor    -> COLOR    (wire: per-segment colour)
#   side+wwidth / aTan -> TANGENT (xyz packed)
#   aSize     -> UV2
# Per-instance attributes (aCell / aUV) -> MultiMesh custom data (INSTANCE_CUSTOM).

const DIR := "res://data/"

# three.js lights (core/sky.js), converted from sRGB hex to linear
const HEMI_SKY := Color(0.397, 0.451, 0.854)
const HEMI_GROUND := Color(0.694, 0.564, 0.577)
const HEMI_I := 1.62
const SUN_COLOR := Color(1.0, 0.871, 0.723)
const SUN_I := 2.75

# Blended materials are queued after the composite quad (priority 100) so the grade/outline pass can
# never paint over them. See _render_mode_for().
const LATE_PRIORITY := 110

var json: Dictionary = {}
var bin: PackedByteArray = PackedByteArray()

var _meshes: Dictionary = {}
var _materials: Dictionary = {}
var _textures: Dictionary = {}
var _texture_lod := 1          # 1 high, 2 mid (2048 copies of the 4096 sheets), 4 low (1024 copies)
var _petal_tex: Dictionary = {}
var _variants: Dictionary = {}
var _shader_src: Dictionary = {}
var _sway_cells: Dictionary = {}
var _prof_mesh_usec := 0
var _prof_mat_usec := 0
var _prof_tex_usec := 0
# 建场最贵的部分是 1118 个 ArrayMesh 从 float 数组现场拼装（约 1.3–1.8 s）。第一次建场后把
# 这批 ArrayMesh 整体存成一个二进制 .res，下次直接反序列化，省掉解析与组装。
var _mesh_cache_path := ""
var _mesh_cache: Array = []
var _mesh_cache_hit := false

const SHADER_FILES := ["toon", "basic", "sky", "glass", "water", "distant", "petals", "wire", "lamp_cone",
	"sway", "goods", "sakura_blob", "sakura_cards", "crossing", "lamp", "lamp_streak", "toon_decal"]

func load_bundle() -> bool:
	var t0 := Time.get_ticks_msec()
	var f := FileAccess.open(DIR + "scene.json", FileAccess.READ)
	if f == null:
		push_error("SakuraBundle: cannot open scene.json")
		return false
	json = JSON.parse_string(f.get_as_text())
	f.close()
	var g := FileAccess.open(DIR + "geo.bin", FileAccess.READ)
	if g == null:
		push_error("SakuraBundle: cannot open geo.bin")
		return false
	bin = g.get_buffer(g.get_length())
	g.close()
	for s in SHADER_FILES:
		var p := "res://shaders/%s.gdshader" % s
		if ResourceLoader.exists(p):
			_shader_src[s] = (load(p) as Shader).code
	if OS.get_environment("SAKURA_NOTEXTHREAD") == "":
		_request_textures()
	_mesh_cache_path = "user://meshcache/meshes_%d_%d.res" % [json.geometries.size(), bin.size()]
	if OS.get_environment("SAKURA_NOMESHCACHE") == "" and FileAccess.file_exists(_mesh_cache_path):
		var mt := Time.get_ticks_msec()
		var cf := FileAccess.open_compressed(_mesh_cache_path, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
		if cf != null:
			var ver := cf.get_32()
			var res = cf.get_var(true)
			cf.close()
			if ver == 2 and res is Array and (res as Array).size() == json.geometries.size():
				_mesh_cache = res
				_mesh_cache_hit = true
				print("[bundle] mesh cache hit in %d ms (%d meshes)" % [Time.get_ticks_msec() - mt, _mesh_cache.size()])
	print("[bundle] loaded in %d ms, bin %.1f MB" % [Time.get_ticks_msec() - t0, bin.size() / 1048576.0])
	return true

# 192 张贴图串行 load 要 1.3 s，占了建场时间的一半。这里在建场之前先把它们全部丢进
# ResourceLoader 的线程池（磁盘读 + 解码并行），真正取用时 load_threaded_get 通常已经完成。
var _tex_pending: Dictionary = {}

func _tex_dir() -> String:
	return "tex/" if _texture_lod <= 1 else "tex_lod%d/" % _texture_lod

func set_texture_lod(divisor: int) -> void:
	# 1 = full-size tex/, 2 = tex_lod2/ (2048 copies), 4 = tex_lod4/ (1024 copies). Only the five
	# 4096x4096 sheets have LOD copies; texture() falls back to tex/ for everything else.
	if divisor != 1 and divisor != 2 and divisor != 4:
		return
	if divisor == _texture_lod:
		return
	_texture_lod = divisor
	_textures.clear()
	_tex_pending.clear()
	if json.has("textures"):
		_request_textures()
		_rebind_textures()

func _rebind_textures() -> void:
	# Existing materials keep their old Texture2D references until we overwrite u_map / u_alpha_map.
	for idx in _materials:
		var m: Material = _materials[idx]
		if not (m is ShaderMaterial):
			continue
		var d: Dictionary = json.materials[idx]
		var midx: int = int(d.get("map", -1))
		if midx >= 0:
			_apply_texture(m as ShaderMaterial, midx)
		var aidx: int = int(d.get("alphaMap", -1))
		if aidx >= 0:
			(m as ShaderMaterial).set_shader_parameter("u_alpha_map", texture(aidx))

func _request_textures() -> void:
	var texs: Array = json.get("textures", [])
	var dir := _tex_dir()
	for i in texs.size():
		var p := DIR + dir + String(texs[i].name)
		if ResourceLoader.exists(p):
			if ResourceLoader.load_threaded_request(p) == OK:
				_tex_pending[i] = p

# ---------------------------------------------------------------- textures
# The scene export lost the alpha channel of the four analytic petal textures (shape/color/raft/patch),
# which turns every petal card into an opaque rectangle. tools/export_petal_tex.mjs regenerates them
# straight from src/world/petals/textures.js with their coverage intact; those files are substituted here.
const PETAL_TEX := {187: "color", 188: "patch", 190: "shape", 191: "raft"}

func _petal_override(idx: int) -> Texture2D:
	if not PETAL_TEX.has(idx):
		return null
	if _petal_tex.is_empty():
		for k in PETAL_TEX:
			var p := "res://data/petaltex/%s.png" % String(PETAL_TEX[k])
			var img := Image.load_from_file(ProjectSettings.globalize_path(p))
			if img == null:
				push_warning("missing petal texture " + p)
				continue
			_petal_tex[k] = ImageTexture.create_from_image(img)
	return _petal_tex.get(idx)

func texture(idx: int) -> Texture2D:
	if idx < 0:
		return null
	if _textures.has(idx):
		return _textures[idx]
	var ov := _petal_override(idx)
	if ov != null:
		_textures[idx] = ov
		return ov
	var rec: Dictionary = json.textures[idx]
	var _tt := Time.get_ticks_usec()
	var name := String(rec.name)
	var path := DIR + _tex_dir() + name
	var tex: Texture2D = null
	if _tex_pending.has(idx):
		tex = ResourceLoader.load_threaded_get(_tex_pending[idx]) as Texture2D
		_tex_pending.erase(idx)
	if tex == null and ResourceLoader.exists(path):
		tex = load(path) as Texture2D
	if tex == null:
		var img := Image.new()
		if FileAccess.file_exists(path) and img.load(path) == OK:
			img.generate_mipmaps()
			tex = ImageTexture.create_from_image(img)
	if tex == null and _texture_lod > 1:
		# Only the 4096 sheets have LOD copies; all smaller textures use the full-size tex/ file.
		var high := DIR + "tex/" + name
		if ResourceLoader.exists(high):
			tex = load(high) as Texture2D
		if tex == null:
			var img2 := Image.new()
			if FileAccess.file_exists(high) and img2.load(high) == OK:
				img2.generate_mipmaps()
				tex = ImageTexture.create_from_image(img2)
	if tex == null:
		push_warning("missing texture " + path)
		return null
	_textures[idx] = tex
	_prof_tex_usec += Time.get_ticks_usec() - _tt
	return tex

# ---------------------------------------------------------------- shaders
func variant(shader_name: String, render_mode: String) -> Shader:
	var key := shader_name + "|" + render_mode
	if _variants.has(key):
		return _variants[key]
	var src: String = _shader_src.get(shader_name, _shader_src.get("toon", ""))
	if render_mode != "" and src.contains("//RENDER_MODE"):
		src = src.replace("//RENDER_MODE", "render_mode " + render_mode + ";")
	var sh := Shader.new()
	sh.code = src
	_variants[key] = sh
	return sh

# ---------------------------------------------------------------- materials
func material(idx: int) -> Material:
	if idx < 0:
		return null
	if _materials.has(idx):
		return _materials[idx]
	var _t := Time.get_ticks_usec()
	var d: Dictionary = json.materials[idx]
	var m: Material
	match String(d.get("kind", "basic")):
		"toon":
			m = _make_toon(d)
		"shader":
			m = _make_shader_mat(d)
		_:
			m = _make_basic(d)
	_materials[idx] = m
	_prof_mat_usec += Time.get_ticks_usec() - _t
	return m

# Decal overlays (toon/basic materials with transparent=true: road markings, posters, stains) were
# never visible in this port: they are blended, so the old 3D composite quad painted over them, and
# turning them on late exposes atlas-sampling artifacts that still need a dedicated pass. They stay
# below the composite (hidden, as before) unless SAKURA_DECALS=1 is set for that work.
func _decal_priority() -> int:
	# decals (road paint, stickers, shop posters) are blended, so they have to draw after the
	# composite quad or the screen-texture pass covers them. SAKURA_NODECALS=1 turns them off.
	return 1 if OS.has_environment("SAKURA_NODECALS") else LATE_PRIORITY + 1

func _render_mode_for(d: Dictionary) -> String:
	var side := int(d.get("side", 0))
	var cull := "cull_disabled" if OS.has_environment("SAKURA_NOCULL") else "cull_back"
	if side == 2:
		cull = "cull_disabled"
	elif side == 1:
		cull = "cull_front"
	var depth := "depth_draw_opaque"
	var transparent := bool(d.get("transparent", false))
	if transparent:
		depth = "depth_draw_always" if bool(d.get("depthWrite", true)) else "depth_draw_never"
	var parts := PackedStringArray([cull, depth])
	if transparent:
		# The composite pass samples hint_screen_texture, whose copy is taken before the transparent
		# queue. Blended materials therefore have to be drawn AFTER the composite quad: every blended
		# material gets render_priority above 100 (LATE_PRIORITY) while the quad itself sits at 100 (max is 127).
		parts.append("blend_mix")
	# three's alphaTest needs the alpha-scissor prepass in Godot, otherwise alpha is ignored
	if float(d.get("alphaTest", 0.0)) > 0.0:
		parts.append("depth_prepass_alpha")
	return ", ".join(parts)

func _apply_texture(m: ShaderMaterial, mi: int, prefix: String = "u_") -> void:
	m.set_shader_parameter(prefix + "has_map", mi >= 0)
	if mi >= 0:
		m.set_shader_parameter(prefix + "map", texture(mi))
		var trec: Dictionary = json.textures[mi]
		m.set_shader_parameter("u_uv_repeat", Vector2(trec.repeat[0], trec.repeat[1]))
		m.set_shader_parameter("u_uv_offset", Vector2(trec.offset[0], trec.offset[1]))

func _make_toon(d: Dictionary) -> ShaderMaterial:
	var name := String(d.get("name", ""))
	var m := ShaderMaterial.new()
	var rmode := _render_mode_for(d)
	# patched-toon materials get their dedicated port
	var sname := "toon"
	if name == "sakura:blob":
		sname = "sakura_blob"
	elif name == "sakura:cards":
		sname = "sakura_cards"
	elif name.begins_with("env-sway") or name.begins_with("plaza-sway") or name == "rw-weeds" or name.begins_with("foliage-clumps"):
		sname = "sway"
	elif name.begins_with("shopsA-goods"):
		sname = "goods"
	elif bool(d.get("transparent", false)) and float(d.get("polygonOffset", 0.0)) != 0.0:
		# road paint / posters: sampled without mipmaps so the thin markings do not erode away
		sname = "toon_decal"
	m.shader = variant(sname, rmode)
	if sname == "sakura_blob":
		_set_vis(m, d)
		_set_hemi(m)
		return m
	if bool(d.get("transparent", false)):
		m.render_priority = _decal_priority()
	var c: Array = d.get("color", [1, 1, 1])
	m.set_shader_parameter("u_color", Color(c[0], c[1], c[2], 1.0))
	_apply_texture(m, int(d.get("map", -1)))
	var ai := int(d.get("alphaMap", -1))
	m.set_shader_parameter("u_has_alpha_map", ai >= 0)
	if ai >= 0:
		m.set_shader_parameter("u_alpha_map", texture(ai))
	m.set_shader_parameter("u_opacity", float(d.get("opacity", 1.0)))
	# painted road markings are thin and seen at grazing angles: mip filtering averages their alpha
	# well below 0.5, so the source's alphaTest 0.5 erodes the stripes into dashes. A decal (the only
	# materials with polygonOffset) keeps a much lower cut so the paint stays solid.
	var at := float(d.get("alphaTest", 0.0))
	if at > 0.0 and float(d.get("polygonOffset", 0.0)) != 0.0:
		at = 0.02
	m.set_shader_parameter("u_alpha_test", at)
	m.set_shader_parameter("u_vertex_color", bool(d.get("vertexColors", false)))
	m.set_shader_parameter("u_paint", float(d.get("paint", 0.05)))
	m.set_shader_parameter("u_depth_bias", float(d.get("polygonOffset", 0.0)))
	var e: Array = d.get("emissive", [0, 0, 0])
	if e[0] > 0.0 or e[1] > 0.0 or e[2] > 0.0:
		m.set_shader_parameter("u_emissive", Color(e[0], e[1], e[2]))
		m.set_shader_parameter("u_emissive_intensity", float(d.get("emissiveIntensity", 1.0)))
	_set_hemi(m)
	return m

func _set_vis(m: ShaderMaterial, d: Dictionary) -> void:
	var c: Array = d.get("color", [1, 1, 1])
	m.set_shader_parameter("u_color", Color(c[0], c[1], c[2], 1.0))
	_apply_texture(m, int(d.get("map", -1)))
	m.set_shader_parameter("u_opacity", float(d.get("opacity", 1.0)))
	m.set_shader_parameter("u_alpha_test", float(d.get("alphaTest", 0.0)))
	m.set_shader_parameter("u_vertex_color", bool(d.get("vertexColors", false)))
	m.set_shader_parameter("u_paint", float(d.get("paint", 0.05)))
	m.set_shader_parameter("u_depth_bias", float(d.get("polygonOffset", 0.0)))

func _make_basic(d: Dictionary) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = variant("basic", _render_mode_for(d))
	if bool(d.get("transparent", false)):
		m.render_priority = _decal_priority() + 1
	var c: Array = d.get("color", [1, 1, 1])
	m.set_shader_parameter("u_color", Color(c[0], c[1], c[2], 1.0))
	_apply_texture(m, int(d.get("map", -1)))
	m.set_shader_parameter("u_opacity", float(d.get("opacity", 1.0)))
	m.set_shader_parameter("u_alpha_test", float(d.get("alphaTest", 0.0)))
	m.set_shader_parameter("u_vertex_color", bool(d.get("vertexColors", false)))
	return m

func _make_shader_mat(d: Dictionary) -> Material:
	var kind := String(d.get("shader", ""))
	var u: Dictionary = d.get("uniforms", {})
	match kind:
		"glass":
			return _make_glass(d, u)
		"water":
			return _make_water(d, u)
		"distant", "foliage":
			return _make_distant(d, u)
		"crossing":
			return _make_crossing(d, u)
		"lamp":
			return _make_lamp(d, u, false)
		"lampStreak":
			return _make_lamp(d, u, true)
		"wire":
			return _make_wire(d, u)
		"sky":
			return _make_sky_mat(d, u)
		_:
			var m := ShaderMaterial.new()
			m.shader = variant("basic", _render_mode_for(d))
			var col := Vector3(1, 1, 1)
			for k in ["uColor", "uTint", "uDeep", "uMid"]:
				if u.has(k) and u[k] is Array and (u[k] as Array).size() == 3:
					var arr: Array = u[k]
					col = Vector3(arr[0], arr[1], arr[2])
					break
			m.set_shader_parameter("u_color", Color(col[0], col[1], col[2]))
			m.set_shader_parameter("u_has_map", false)
			m.set_shader_parameter("u_opacity", float(u.get("uOpacity", 1.0)))
			return m

func _make_glass(d: Dictionary, u: Dictionary) -> Material:
	var m := ShaderMaterial.new()
	m.shader = variant("glass", "cull_disabled, depth_draw_never")
	m.render_priority = LATE_PRIORITY
	_set_vec3(m, "u_tint", u.get("uTint", [0.62, 0.71, 0.78]))
	_set_vec3(m, "u_sky_top", u.get("uSkyTop", [0.56, 0.74, 0.914]))
	_set_vec3(m, "u_sky_low", u.get("uSkyLow", [0.91, 0.93, 0.95]))
	m.set_shader_parameter("u_opacity", float(u.get("uOpacity", 0.42)))
	m.set_shader_parameter("u_streaks", float(u.get("uStreaks", 1.0)))
	m.set_shader_parameter("u_frost", float(u.get("uFrost", 0.0)))
	return m

func _make_water(d: Dictionary, u: Dictionary) -> Material:
	var m := ShaderMaterial.new()
	m.shader = variant("water", "cull_back, depth_draw_opaque")
	_set_vec3(m, "u_deep", u.get("uDeep", [0.31, 0.54, 0.64]))
	_set_vec3(m, "u_mid", u.get("uMid", [0.44, 0.65, 0.71]))
	_set_vec3(m, "u_shallow", u.get("uShallow", [0.59, 0.78, 0.75]))
	_set_vec3(m, "u_foam", u.get("uFoam", [0.95, 0.97, 0.96]))
	_set_vec3(m, "u_sky_low", u.get("uSkyLow", [0.89, 0.925, 0.957]))
	_set_vec3(m, "u_sky_high", u.get("uSkyHigh", [0.56, 0.74, 0.914]))
	_set_vec3(m, "u_bank", u.get("uBank", [0.5, 0.62, 0.46]))
	_set_vec3(m, "u_mud", u.get("uMud", [0.62, 0.66, 0.56]))
	m.set_shader_parameter("u_znear", float(u.get("uZNear", -99.95)))
	m.set_shader_parameter("u_zfar", float(u.get("uZFar", -117.33)))
	m.set_shader_parameter("u_flow", float(u.get("uFlow", 0.45)))
	m.set_shader_parameter("u_weirx", float(u.get("uWeirX", 1e5)))
	m.set_shader_parameter("u_stonesx", float(u.get("uStonesX", 1e5)))
	m.set_shader_parameter("u_mode", float(u.get("uMode", 0.0)))
	return m

func _make_distant(d: Dictionary, u: Dictionary) -> Material:
	var m := ShaderMaterial.new()
	m.shader = variant("distant", _render_mode_for(d))
	_set_vec3(m, "u_shade_tint", u.get("uShadeTint", [0.71, 0.72, 0.89]))
	_set_vec3(m, "u_haze", u.get("uHaze", [0.79, 0.84, 0.92]))
	_set_vec3(m, "u_mist", u.get("uMist", [0.89, 0.92, 0.95]))
	_set_vec3(m, "u_pink", u.get("uPink", [0.94, 0.76, 0.82]))
	_set_vec3(m, "u_young", u.get("uYoung", [0.71, 0.81, 0.53]))
	_set_vec3(m, "u_dark", u.get("uDark", [0.36, 0.48, 0.4]))
	m.set_shader_parameter("u_litk", float(u.get("uLitK", 1.0)))
	m.set_shader_parameter("u_midk", float(u.get("uMidK", 0.87)))
	m.set_shader_parameter("u_shadek", float(u.get("uShadeK", 0.74)))
	m.set_shader_parameter("u_hazemin", float(u.get("uHazeMin", 0.0)))
	m.set_shader_parameter("u_hazemax", float(u.get("uHazeMax", 0.92)))
	m.set_shader_parameter("u_hazek", float(u.get("uHazeK", 0.0012)))
	m.set_shader_parameter("u_misty0", float(u.get("uMistY0", 0.0)))
	m.set_shader_parameter("u_misty1", float(u.get("uMistY1", 30.0)))
	m.set_shader_parameter("u_mistamt", float(u.get("uMistAmt", 0.5)))
	m.set_shader_parameter("u_pinkamt", float(u.get("uPinkAmt", 0.0)))
	m.set_shader_parameter("u_youngamt", float(u.get("uYoungAmt", 0.0)))
	m.set_shader_parameter("u_darkamt", float(u.get("uDarkAmt", 0.0)))
	m.set_shader_parameter("u_crown", float(u.get("uCrown", 9.0)))
	m.set_shader_parameter("u_crownamt", float(u.get("uCrownAmt", 0.0)))
	m.set_shader_parameter("u_patch", float(u.get("uPatch", 1.0 / 70.0)))
	m.set_shader_parameter("u_fogmul", float(u.get("uFogMul", 0.35)))
	m.set_shader_parameter("u_rim", float(u.get("uRim", 0.0)))
	m.set_shader_parameter("u_use_arc", u.has("aTan") or false)
	return m

func _make_crossing(d: Dictionary, u: Dictionary) -> Material:
	var m := ShaderMaterial.new()
	m.shader = variant("crossing", "cull_back, depth_draw_opaque")
	_set_vec3(m, "u_sky_top", u.get("uSkyTop", [0.5, 0.7, 0.9]))
	_set_vec3(m, "u_sky_low", u.get("uSkyLow", [0.87, 0.91, 0.94]))
	_set_vec3(m, "u_road", u.get("uRoad", [0.4, 0.42, 0.45]))
	_set_vec3(m, "u_road_far", u.get("uRoadFar", [0.6, 0.61, 0.63]))
	_set_vec3(m, "u_b1", u.get("uB1", [0.93, 0.87, 0.77]))
	_set_vec3(m, "u_b2", u.get("uB2", [0.74, 0.8, 0.86]))
	_set_vec3(m, "u_b3", u.get("uB3", [0.94, 0.75, 0.81]))
	_set_vec3(m, "u_roof", u.get("uRoof", [0.32, 0.38, 0.46]))
	_set_vec3(m, "u_line", u.get("uLine", [0.92, 0.91, 0.88]))
	return m

func _make_lamp(d: Dictionary, u: Dictionary, streak: bool) -> Material:
	var m := ShaderMaterial.new()
	# The 'lamp' key covers both the halo billboards and the light cones (same uniform set); the cone
	# meshes are swapped to lamp_cone in build() because only they carry aAlong.
	m.shader = variant("lamp_streak" if streak else "lamp", "cull_disabled, depth_draw_never, blend_add")
	m.render_priority = LATE_PRIORITY + 4
	m.set_shader_parameter("u_fog_density", fog_density())
	_set_vec3(m, "u_color", u.get("uColor", [1.0, 0.15, 0.08]))
	m.set_shader_parameter("u_on", float(u.get("uOn", 1.0)))
	if streak:
		m.set_shader_parameter("u_streak", float(u.get("uStreak", 0.5)))
	return m

func _make_wire(d: Dictionary, u: Dictionary) -> Material:
	var m := ShaderMaterial.new()
	m.shader = variant("wire", "cull_disabled, depth_draw_never")
	m.render_priority = 6
	m.set_shader_parameter("u_min_px", float(u.get("uMinPx", 1.15)))
	return m

func _make_sky_mat(d: Dictionary, u: Dictionary) -> Material:
	var m := ShaderMaterial.new()
	m.shader = variant("sky", "")
	_set_vec3(m, "u_zenith", u.get("uZenith", [0.24, 0.47, 0.79]))
	_set_vec3(m, "u_mid", u.get("uMid", [0.55, 0.72, 0.9]))
	_set_vec3(m, "u_horizon", u.get("uHorizon", [0.87, 0.91, 0.94]))
	_set_vec3(m, "u_warm", u.get("uWarm", [1.0, 0.93, 0.86]))
	_set_vec3(m, "u_sun", u.get("uSun", [1.0, 0.96, 0.9]))
	return m

func _set_hemi(m: ShaderMaterial) -> void:
	m.set_shader_parameter("u_hemi_sky", Vector3(HEMI_SKY.r, HEMI_SKY.g, HEMI_SKY.b))
	m.set_shader_parameter("u_hemi_ground", Vector3(HEMI_GROUND.r, HEMI_GROUND.g, HEMI_GROUND.b))
	m.set_shader_parameter("u_hemi_intensity", HEMI_I)
	m.set_shader_parameter("u_sun_dir", sun_dir())

func _set_vec3(m: ShaderMaterial, name: String, v) -> void:
	if v is Array and (v as Array).size() >= 3:
		m.set_shader_parameter(name, Color(v[0], v[1], v[2]))
	elif v is Dictionary:
		pass

# ---------------------------------------------------------------- meshes
func mesh(gid: int) -> ArrayMesh:
	if gid < 0:
		return null
	if _meshes.has(gid):
		return _meshes[gid]
	if gid < _mesh_cache.size():
		var cached = _mesh_cache[gid]
		if cached is ArrayMesh:
			_meshes[gid] = cached
			return cached
	var _t := Time.get_ticks_usec()
	var rec: Dictionary = json.geometries[gid]
	var vc := int(rec.vcount)
	var ic := int(rec.icount)
	var verts := PackedVector3Array(); verts.resize(vc)
	var norms := PackedVector3Array(); norms.resize(vc)
	var uvs := PackedVector2Array(); uvs.resize(vc)
	var cols := PackedColorArray(); cols.resize(vc)
	var pf := bin.slice(int(rec.p), int(rec.p) + vc * 12).to_float32_array()
	var nf := bin.slice(int(rec.n), int(rec.n) + vc * 12).to_float32_array()
	var uf := bin.slice(int(rec.u), int(rec.u) + vc * 8).to_float32_array()
	for i in vc:
		var i3 := i * 3
		var i2 := i * 2
		verts[i] = Vector3(pf[i3], pf[i3 + 1], pf[i3 + 2])
		norms[i] = Vector3(nf[i3], nf[i3 + 1], nf[i3 + 2])
		uvs[i] = Vector2(uf[i2], uf[i2 + 1])
	var has_col := int(rec.c) >= 0
	if has_col:
		var c8 := bin.slice(int(rec.c), int(rec.c) + vc * 4)
		for i in vc:
			var i4 := i * 4
			cols[i] = Color(c8[i4] / 255.0, c8[i4 + 1] / 255.0, c8[i4 + 2] / 255.0, 1.0)

	# ---- extra vertex attributes -> standard channels
	var uv2 := PackedVector2Array(); uv2.resize(vc)
	var tang := PackedFloat32Array(); tang.resize(vc * 4)
	var has_uv2 := false
	var has_tang := false
	var is_wire := false
	var idx_custom := PackedInt32Array()
	var idx_custom_done := false
	if rec.has("va"):
		var extras: Dictionary = {}
		for e in rec.va:
			extras[String(e.n)] = bin.slice(int(e.o), int(e.o) + vc * int(e.s) * 4).to_float32_array()
		# Wire ribbons (src/core/geo.js) are degenerate quads: the second endpoint lives in "pb".
		# Godot normalises NORMAL and packs TANGENT to 16 bit, so the endpoint is stored as
		# direction (NORMAL) + length (UV2.x); side goes to TANGENT.xy, width to COLOR.a.
		if extras.has("pb"):
			# The exported wire quads are degenerate on purpose: three rebuilds each ribbon in the
			# vertex shader, which Godot cannot do here (writing POSITION produced empty draws and
			# degenerate triangles rasterise to nothing). Instead build a real crossed ribbon pair
			# on the CPU: two perpendicular quads per segment, so the wire stays visible from any
			# camera angle without depending on the view direction.
			is_wire = true
			var a: PackedFloat32Array = extras["pb"]
			var w := PackedFloat32Array()
			if extras.has("wwidth"):
				w = extras["wwidth"]
			var wc := PackedFloat32Array()
			if extras.has("wcolor"):
				wc = extras["wcolor"]
			var segs := vc / 4
			var nv := segs * 8
			var nv3 := PackedVector3Array(); nv3.resize(nv)
			var nn := PackedVector3Array(); nn.resize(nv)
			var nu := PackedVector2Array(); nu.resize(nv)
			var nc := PackedColorArray(); nc.resize(nv)
			var ni := PackedInt32Array(); ni.resize(segs * 12)
			var up := Vector3(0.0, 1.0, 0.0)
			var o := 0
			var oi := 0
			for s in segs:
				var vb := s * 4
				var A := verts[vb]
				var B := Vector3(a[vb * 3], a[vb * 3 + 1], a[vb * 3 + 2])
				var d := B - A
				var ln := d.length()
				var c := Color(wc[vb * 3] if vb * 3 < wc.size() else 0.1,
						wc[vb * 3 + 1] if vb * 3 + 1 < wc.size() else 0.1,
						wc[vb * 3 + 2] if vb * 3 + 2 < wc.size() else 0.1, 1.0)
				var hw := maxf(w[vb] if vb < w.size() else 0.02, 0.045) * 0.5
				var dir := Vector3(0.0, 0.0, 1.0)
				var p1 := Vector3(1.0, 0.0, 0.0)
				var p2 := Vector3(0.0, 1.0, 0.0)
				if ln > 1e-5:
					dir = d / ln
					var t1 := dir.cross(up)
					if t1.length() < 1e-3:
						t1 = dir.cross(Vector3(1.0, 0.0, 0.0))
					p1 = t1.normalized()
					p2 = dir.cross(p1).normalized()
				for r in 2:
					var p := p1 if r == 0 else p2
					var base := o
					nv3[o] = A - p * hw; nn[o] = -p; nu[o] = Vector2(0.0, 0.0); nc[o] = c; o += 1
					nv3[o] = A + p * hw; nn[o] = p; nu[o] = Vector2(0.0, 1.0); nc[o] = c; o += 1
					nv3[o] = B + p * hw; nn[o] = p; nu[o] = Vector2(1.0, 1.0); nc[o] = c; o += 1
					nv3[o] = B - p * hw; nn[o] = -p; nu[o] = Vector2(1.0, 0.0); nc[o] = c; o += 1
					ni[oi] = base; ni[oi + 1] = base + 1; ni[oi + 2] = base + 2; oi += 3
					ni[oi] = base; ni[oi + 1] = base + 2; ni[oi + 2] = base + 3; oi += 3
			verts = nv3
			norms = nn
			uvs = nu
			cols = nc
			vc = nv
			ic = ni.size()
			has_col = true
			has_uv2 = false
			has_tang = false
			# skip the three.js winding flip below: this index buffer is already Godot-CW
			var am2 := ArrayMesh.new()
			var arr2 := []
			arr2.resize(Mesh.ARRAY_MAX)
			arr2[Mesh.ARRAY_VERTEX] = verts
			arr2[Mesh.ARRAY_NORMAL] = norms
			arr2[Mesh.ARRAY_TEX_UV] = uvs
			arr2[Mesh.ARRAY_COLOR] = cols
			var ni_cw := PackedInt32Array(); ni_cw.resize(ni.size())
			for t in range(0, ni.size() - 2, 3):
				ni_cw[t] = ni[t + 2]
				ni_cw[t + 1] = ni[t + 1]
				ni_cw[t + 2] = ni[t]
			arr2[Mesh.ARRAY_INDEX] = ni_cw
			am2.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr2)
			_meshes[gid] = am2
			return am2
		if extras.has("aDir"):
			var adir: PackedFloat32Array = extras["aDir"]
			for i in vc:
				norms[i] = Vector3(adir[i * 3], adir[i * 3 + 1], adir[i * 3 + 2])
		if true:
			if extras.has("wcolor"):
				var a: PackedFloat32Array = extras["wcolor"]
				for i in vc:
					cols[i] = Color(a[i * 3], a[i * 3 + 1], a[i * 3 + 2], 1.0)
				has_col = true
			if extras.has("aCorner"):
				# lamp halos (crossing/glow.js). The exported quads are degenerate on purpose: three
				# expanded them in the vertex shader by writing POSITION, which paints nothing in 4.7.
				# Rebuild four distinct vertices per quad, keep the centre in VERTEX, the corner in UV
				# and the size in UV2, so lamp.gdshader can expand the billboard by writing VERTEX.
				var ac: PackedFloat32Array = extras["aCorner"]
				var sz := PackedFloat32Array()
				if extras.has("aSize"):
					sz = extras["aSize"]
				var quads := vc / 4
				var hv := PackedVector3Array(); hv.resize(vc)
				var hu := PackedVector2Array(); hu.resize(vc)
				var hn := PackedVector3Array(); hn.resize(vc)
				var h2 := PackedVector2Array(); h2.resize(vc)
				var hi := PackedInt32Array(); hi.resize(quads * 6)
				for q in quads:
					for k in 4:
						var vi := q * 4 + k
						hv[vi] = verts[vi]
						hu[vi] = Vector2(ac[vi * 2], ac[vi * 2 + 1])
						hn[vi] = norms[vi]
						h2[vi] = Vector2(sz[vi] if vi < sz.size() else 0.5, 0.0)
					var b := q * 4
					var o2 := q * 6
					hi[o2] = b; hi[o2 + 1] = b + 2; hi[o2 + 2] = b + 1
					hi[o2 + 3] = b; hi[o2 + 4] = b + 3; hi[o2 + 5] = b + 2
				verts = hv
				uvs = hu
				norms = hn
				uv2 = h2
				has_uv2 = true
				idx_custom = hi
				idx_custom_done = true
			if extras.has("aCenter"):
				var a: PackedFloat32Array = extras["aCenter"]
				tang.resize(vc * 4)
				for i in vc:
					tang[i * 4] = a[i * 3]; tang[i * 4 + 1] = a[i * 3 + 1]; tang[i * 4 + 2] = a[i * 3 + 2]; tang[i * 4 + 3] = 1.0
				has_tang = true
			if extras.has("side") or extras.has("aTan") or extras.has("wwidth"):
				var sx := PackedFloat32Array()
				var sy := PackedFloat32Array()
				var sz := PackedFloat32Array()
				if extras.has("side"):
					var a: PackedFloat32Array = extras["side"]
					sx.resize(vc); sy.resize(vc)
					for i in vc:
						sx[i] = a[i * 2]; sy[i] = a[i * 2 + 1]
				if extras.has("aTan"):
					var a: PackedFloat32Array = extras["aTan"]
					sx.resize(vc); sy.resize(vc); sz.resize(vc)
					for i in vc:
						sx[i] = a[i * 3]; sy[i] = a[i * 3 + 1]; sz[i] = a[i * 3 + 2]
				if extras.has("wwidth"):
					var a: PackedFloat32Array = extras["wwidth"]
					sz.resize(vc)
					for i in vc:
						sz[i] = a[i]
				for i in vc:
					tang[i * 4] = sx[i] if i < sx.size() else 0.0
					tang[i * 4 + 1] = sy[i] if i < sy.size() else 0.0
					tang[i * 4 + 2] = sz[i] if i < sz.size() else 0.0
					tang[i * 4 + 3] = 1.0
				has_tang = true
			if extras.has("aSize"):
				var a: PackedFloat32Array = extras["aSize"]
				var s: int = int(rec.va[0].s)
				for e in rec.va:
					if String(e.n) == "aSize":
						s = int(e.s)
				for i in vc:
					uv2[i] = Vector2(a[i * s], a[i * s + 1] if s > 1 else 0.0)
				has_uv2 = true
			if extras.has("aAlong"):
				var a3: PackedFloat32Array = extras["aAlong"]
				for i in vc:
					tang[i * 4] = a3[i]
				has_tang = true

	# ---- skinning (characters): 4 uint16 joints + 4 float32 weights per vertex
	var bones_arr := PackedInt32Array()
	var weights_arr := PackedFloat32Array()
	if int(rec.get("si", -1)) > 0 and int(rec.get("sw", -1)) > 0:
		var jb := bin.slice(int(rec.si), int(rec.si) + vc * 8)
		var wb := bin.slice(int(rec.sw), int(rec.sw) + vc * 16)
		bones_arr.resize(vc * 4)
		weights_arr.resize(vc * 4)
		var wf := wb.to_float32_array()
		for i in vc:
			for k in 4:
				bones_arr[i * 4 + k] = jb.decode_u16((i * 4 + k) * 2)
				weights_arr[i * 4 + k] = wf[i * 4 + k]

	var idx := PackedInt32Array()
	if idx_custom_done:
		idx = idx_custom
	else:
		var ib := bin.slice(int(rec.x), int(rec.x) + ic * 4).to_int32_array()
		idx.resize(ic)
		# three.js uses CCW front faces, Godot uses CW: flip the winding of every triangle
		for t in range(0, ic - 2, 3):
			idx[t] = ib[t]
			idx[t + 1] = ib[t + 2]
			idx[t + 2] = ib[t + 1]
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	if has_col:
		arrays[Mesh.ARRAY_COLOR] = cols
	if has_uv2:
		arrays[Mesh.ARRAY_TEX_UV2] = uv2
	if has_tang:
		arrays[Mesh.ARRAY_TANGENT] = tang
	if bones_arr.size() > 0:
		arrays[Mesh.ARRAY_BONES] = bones_arr
		arrays[Mesh.ARRAY_WEIGHTS] = weights_arr
	arrays[Mesh.ARRAY_INDEX] = idx
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	_meshes[gid] = am
	_prof_mesh_usec += Time.get_ticks_usec() - _t
	return am

# Characters were exported as skinned meshes with their skin data (joint indices, weights, inverse
# bind matrices, rest bone transforms) but no animation. Rebuild a Skeleton3D + Skin so the rig can
# be posed at runtime; without it the figures stay frozen in bind pose.
func _bind_skin(mi: MeshInstance3D, n: Dictionary) -> void:
	var sk: Dictionary = n.get("skin", {})
	var bones: Array = sk.get("boneNodes", [])
	var names: Array = sk.get("bones", [])
	if bones.size() < 2 or names.size() < 1:
		return
	var skel := Skeleton3D.new()
	skel.name = "Skeleton"
	mi.add_child(skel)
	# boneNodes[0] is the mesh node itself; the skeleton is described by names, and the
	# boneNodes tail can be longer than it when rigs are shared.
	var nb: int = mini(names.size(), bones.size() - 1)
	for bi in nb:
		var nm := String(bones[bi + 1].name)
		if skel.find_bone(nm) >= 0:
			nm = nm + '@' + str(bi)
		skel.add_bone(nm)
	for bi in nb:
		var rec: Dictionary = bones[bi + 1]
		skel.set_bone_parent(bi, int(rec.parent) - 1)
		var p: Array = rec.p
		var q: Array = rec.q
		var s: Array = rec.s
		var rest := Transform3D(
			Basis(Quaternion(q[0], q[1], q[2], q[3])).scaled(Vector3(s[0], s[1], s[2])),
			Vector3(p[0], p[1], p[2]))
		skel.set_bone_rest(bi, rest)
		skel.set_bone_pose_position(bi, rest.origin)
		skel.set_bone_pose_rotation(bi, rest.basis.get_rotation_quaternion())
		skel.set_bone_pose_scale(bi, rest.basis.get_scale())
	var skin := Skin.new()
	var inv: Array = sk.get("inverse", [])
	for bi in mini(nb, inv.size()):
		var m: Array = inv[bi]
		# three stores column-major; Godot's Basis(x,y,z) constructor takes the columns
		var b := Basis(Vector3(m[0], m[1], m[2]), Vector3(m[4], m[5], m[6]), Vector3(m[8], m[9], m[10]))
		skin.add_bind(bi, Transform3D(b, Vector3(m[12], m[13], m[14])))
	mi.skin = skin
	mi.skeleton = mi.get_path_to(skel)

# Shrinks every 4-vertex quad of a mesh towards its own centroid. Used by the static petal
# carpet: the exported quads are ~1 m wide (each one shows a whole atlas cell), which reads as a
# pink smear on the road instead of individual fallen petals.
func shrink_quads(am: ArrayMesh, factor: float) -> ArrayMesh:
	var vn := am.surface_get_array_len(0)
	var arr := am.surface_get_arrays(0)
	var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var nv := vs.duplicate()
	var quads := nv.size() / 4
	for q in quads:
		var c := Vector3.ZERO
		for k in 4:
			c += nv[q * 4 + k]
		c /= 4.0
		for k in 4:
			nv[q * 4 + k] = c + (nv[q * 4 + k] - c) * factor
	var out := []
	out.resize(Mesh.ARRAY_MAX)
	out[Mesh.ARRAY_VERTEX] = nv
	for k in [Mesh.ARRAY_NORMAL, Mesh.ARRAY_TEX_UV, Mesh.ARRAY_COLOR, Mesh.ARRAY_TEX_UV2, Mesh.ARRAY_TANGENT]:
		if arr[k] != null:
			out[k] = arr[k]
	out[Mesh.ARRAY_INDEX] = arr[Mesh.ARRAY_INDEX]
	var am2 := ArrayMesh.new()
	am2.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, out)
	return am2

# ---------------------------------------------------------------- instance data
# Returns [[per-instance custom data rows packed to 4 floats], instance colour array] or empty.
func _inst_arrays(rec: Dictionary, n: int) -> Dictionary:
	var out := {"custom": PackedFloat32Array(), "color": PackedFloat32Array(), "cell": -1.0}
	if not rec.has("ia"):
		return out
	var slots := {}
	for e in rec.ia:
		var s := int(e.s)
		var data := bin.slice(int(e.o), int(e.o) + n * s * 4).to_float32_array()
		var layout: Array = rec.ilo[String(e.n)]
		var slot := int(layout[0])
		var comp := int(layout[1])
		if not slots.has(slot):
			slots[slot] = PackedFloat32Array()
			slots[slot].resize(n * 4)
		var dst: PackedFloat32Array = slots[slot]
		if String(e.n) == "aCell" and n > 1:
			# infer the atlas cell size from the spacing of the per-instance cell origins
			var best := 1.0
			var x0 := data[0]
			for i in n:
				var dx: float = absf(data[i * s] - x0)
				if dx > 1e-4 and dx < best:
					best = dx
			out.cell = best
		for i in n:
			for c in s:
				if comp + c < 4:
					dst[i * 4 + comp + c] = data[i * s + c]
		slots[slot] = dst
	# 自定义数据槽 0 就是每实例 4 个浮点，和 rows 的布局完全一致，直接复用，不再逐个搬
	if slots.has(0):
		out.custom = slots[0]
	return out

func _skip_material(mi: int) -> bool:
	if mi < 0:
		return false
	return false

# ---------------------------------------------------------------- build
func build(root: Node3D) -> Node3D:
	var nodes: Array = json.nodes
	var created := {}
	var t0 := Time.get_ticks_msec()
	for i in nodes.size():
		var n: Dictionary = nodes[i]
		var parent_i := int(n.parent)
		var parent: Node3D = root if parent_i < 0 else created.get(parent_i, root)
		var obj: Node3D
		var kind := String(n.kind)
		match kind:
			"mesh", "skinned", "points", "lines":
				obj = MeshInstance3D.new()
			"inst":
				obj = MultiMeshInstance3D.new()
			"sky":
				obj = _make_sky(n)
			_:
				obj = Node3D.new()
		obj.name = String(n.name) if String(n.name) != "" else "n%d" % i
		obj.position = Vector3(n.t[0], n.t[1], n.t[2])
		obj.quaternion = Quaternion(n.r[0], n.r[1], n.r[2], n.r[3])
		obj.scale = Vector3(n.s[0], n.s[1], n.s[2])
		parent.add_child(obj)
		created[i] = obj
		if kind == "mesh" or kind == "skinned" or kind == "points" or kind == "lines":
			var mi := obj as MeshInstance3D
			mi.mesh = mesh(int(n.geo))
			# the exported quads are ~1 m wide; shrinking them made the alpha-tested edges read as
			# hard plates, so they keep their original size (soft pink drifts, closest to the ref)
			if String(n.name) == "petals-carpet":
				mi.mesh = shrink_quads(mi.mesh as ArrayMesh, 0.32)
			if kind == "skinned" and n.has("skin") and not OS.has_environment("SAKURA_NOSKIN"):
				_bind_skin(mi, n)
			mi.material_override = material(int(n.mat))
			if OS.has_environment("SAKURA_NOTRANS") and mi.material_override is ShaderMaterial:
				var mm2: Dictionary = json.materials[int(n.mat)]
				if mm2.has("transparent") and bool(mm2.transparent) and String(mm2.get("kind", "")) != "shader":
					mi.visible = false
			# lamp light cones share the halo material key; only they carry aAlong
			var grec: Dictionary = json.geometries[int(n.geo)]
			if grec.has("va"):
				for e in grec.va:
					if String(e.n) == "aAlong":
						var src := mi.material_override
						if src is ShaderMaterial:
							var cm := ShaderMaterial.new()
							cm.shader = variant("lamp_cone", "cull_disabled, depth_draw_never, blend_add")
							cm.render_priority = LATE_PRIORITY + 3
							cm.set_shader_parameter("u_color", (src as ShaderMaterial).get_shader_parameter("u_color"))
							cm.set_shader_parameter("u_on", (src as ShaderMaterial).get_shader_parameter("u_on"))
							cm.set_shader_parameter("u_fog_density", fog_density())
							mi.material_override = cm
						break
			if _skip_material(int(n.mat)):
				mi.visible = false
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if int(n.get("cast", 0)) == 1 else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mi.layers = 2 if int(n.get("noOutline", 0)) == 1 else 1
		elif kind == "inst":
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.mesh = mesh(int(n.geo))
			var count := int(n.get("instCount", 0))
			var has_col := int(n.get("ic", -1)) >= 0
			var geo_rec: Dictionary = json.geometries[int(n.geo)]
			var idata := _inst_arrays(geo_rec, count)
			var has_custom: bool = geo_rec.has("ia")
			# colours / custom data must be toggled while the multimesh has no instances
			mm.use_colors = has_col
			mm.use_custom_data = has_custom
			mm.instance_count = count
			var off := int(n.get("inst", -1))
			var ic_off := int(n.get("ic", -1))
			var mf := PackedFloat32Array()
			if off >= 0:
				mf = bin.slice(off, off + count * 64).to_float32_array()
			var cf := PackedFloat32Array()
			if ic_off >= 0:
				cf = bin.slice(ic_off, ic_off + count * 12).to_float32_array()
			var rows: PackedFloat32Array = idata.custom
			for k in count:
				var b := k * 16
				if off >= 0:
					mm.set_instance_transform(k, Transform3D(
						Vector3(mf[b], mf[b + 1], mf[b + 2]),
						Vector3(mf[b + 4], mf[b + 5], mf[b + 6]),
						Vector3(mf[b + 8], mf[b + 9], mf[b + 10]),
						Vector3(mf[b + 12], mf[b + 13], mf[b + 14])))
				if has_col and ic_off >= 0:
					mm.set_instance_color(k, Color(cf[k * 3], cf[k * 3 + 1], cf[k * 3 + 2], 1.0))
				if has_custom and rows.size() >= (k + 1) * 4:
					mm.set_instance_custom_data(k, Color(rows[k * 4], rows[k * 4 + 1], rows[k * 4 + 2], rows[k * 4 + 3]))
			var mmi := obj as MultiMeshInstance3D
			mmi.multimesh = mm
			var mat := material(int(n.mat))
			if mat is ShaderMaterial:
				(mat as ShaderMaterial).set_shader_parameter("u_cell_scale", float(idata.cell))
			mmi.material_override = mat
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if int(n.get("cast", 0)) == 1 else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mmi.layers = 2 if int(n.get("noOutline", 0)) == 1 else 1
			if _skip_material(int(n.mat)):
				mmi.visible = false
	print("[bundle] built %d nodes in %d ms  (mesh %.0f ms / material %.0f ms, of which texture %.0f ms; meshes %d, materials %d)" % [
		nodes.size(), Time.get_ticks_msec() - t0,
		_prof_mesh_usec / 1000.0, _prof_mat_usec / 1000.0, _prof_tex_usec / 1000.0,
		_meshes.size(), _materials.size()])
	_prof_mesh_usec = 0
	_prof_mat_usec = 0
	_prof_tex_usec = 0
	_save_mesh_cache()
	return root

# 把这次现场拼出来的 ArrayMesh 整体存成一个 .res，下次启动直接反序列化。
# 缓存文件名带几何数与 geo.bin 字节数做签名，换导出包会自动重建。
func _save_mesh_cache() -> void:
	if _mesh_cache_hit or OS.get_environment("SAKURA_NOMESHCACHE") != "":
		return
	var geo_n: int = json.geometries.size()
	if _meshes.size() < geo_n * 0.8:
		return   # 这次建场没把几何都拼出来（例如只跑了局部调试），不写缓存
	var out: Array = []
	out.resize(geo_n)
	for i in geo_n:
		out[i] = _meshes.get(i)
	var dir := ProjectSettings.globalize_path("user://meshcache")
	DirAccess.make_dir_recursive_absolute(dir)
	var t := Time.get_ticks_msec()
	var cf := FileAccess.open_compressed(_mesh_cache_path, FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
	if cf == null:
		push_warning("mesh cache open failed")
		return
	cf.store_32(2)
	cf.store_var(out, true)
	cf.close()
	print("[bundle] mesh cache written in %d ms -> %s" % [Time.get_ticks_msec() - t, _mesh_cache_path])
	_mesh_cache = out
	_mesh_cache_hit = true

# geo.bin 是 196 MB 的临时缓冲：网格与实例缓冲都建完后它就没有用了。
# 场景全部搭好（花瓣也要读一次）再调这里，能把峰值内存直接降下来。SAKURA_KEEPBIN=1 可保留。
func free_bin() -> void:
	if OS.has_environment("SAKURA_KEEPBIN"):
		return
	if bin.size() == 0:
		return
	var mb := bin.size() / 1048576.0
	bin = PackedByteArray()
	print("[bundle] freed geo.bin buffer, %.0f MB returned" % mb)

func _make_sky(n: Dictionary) -> Node3D:
	var m := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 1800.0
	sm.height = 3600.0
	sm.radial_segments = 48
	sm.rings = 24
	m.mesh = sm
	var mat := ShaderMaterial.new()
	mat.shader = variant("sky", "")
	var sun: Array = json.meta.sunDir
	mat.set_shader_parameter("u_sun", Vector3(sun[0], sun[1], sun[2]))
	m.material_override = mat
	m.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	m.layers = 2
	m.name = "Sky"
	return m

func sun_dir() -> Vector3:
	var s: Array = json.meta.sunDir
	return Vector3(s[0], s[1], s[2]).normalized()

func fog_color() -> Color:
	var c: Array = json.meta.fog.color
	return Color(c[0], c[1], c[2])

func fog_density() -> float:
	return float(json.meta.fog.density)
