extends Node3D
## GPU petal layers (faithful port of src/world/petals.js + petals/shaders.js).
##
## The Three.js original draws each layer as an InstancedBufferGeometry whose per-instance
## attributes (aA/aB/aC(/aD)) drive a fully procedural vertex shader. Godot's built-in instancing
## can only carry a transform plus 4 custom floats, so the per-petal attributes are uploaded as
## four RGBA32F data textures (u_data_a..d) and the shader fetches its own row with texelFetch,
## addressed by INSTANCE_CUSTOM.r (the instance index). Geometry is a plain unit quad.
##
## SAKURA_PETAL_MODE=array switches back to the baked-ArrayMesh experiment.

const LAYERS := {
	"petals-fall": "fall",
	"petals-soft": "fall",
	"petals-glint": "fall",
	"petals-rafts": "float",
	"petals-floating": "float",
}

var bundle = null
var _mats: Array = []
var _tex := {}
var _ptex := {}
var _dens: Texture2D = null
var _dens_rect := Vector4(-150.0, -130.0, 0.0033333, 0.0036231)
var _dens_size := Vector2(600, 552)
var _time := 0.0
var _quad: ArrayMesh = null
var _quad_flat: ArrayMesh = null

func build(world: Node3D, bundle_ref) -> void:
	bundle = bundle_ref
	_load_dens()
	var pet := _load_petal_meta()
	var nodes: Array = bundle.json.get("nodes", [])
	var geoms: Array = bundle.json.get("geometries", [])
	var built := 0
	for n in nodes:
		var nm := String(n.get("name", ""))
		if not LAYERS.has(nm):
			continue
		if OS.has_environment("SAKURA_PETAL_ONLY") and OS.get_environment("SAKURA_PETAL_ONLY") != nm:
			continue
		var kind: String = LAYERS[nm]
		# rafts/floating need the flat-sheet quad + the raft/colour atlas (see _quad_flat_mesh)
		if kind == "float" and OS.has_environment("SAKURA_NOFLOATGPU") and not OS.has_environment("SAKURA_PETAL_FLOATGPU"):
			continue
		var gid := int(n.get("geo", -1))
		var count := int(n.get("instCount", 0))
		if OS.has_environment("SAKURA_PETAL_N"):
			count = mini(count, int(OS.get_environment("SAKURA_PETAL_N")))
		if gid < 0 or count <= 0:
			continue
		var rec: Dictionary = geoms[gid]
		if not rec.has("ia"):
			continue
		var src := _read_ias(rec, count)
		if src.is_empty():
			continue
		var mesh := _build_mesh(gid, src, kind, count)
		if mesh == null:
			continue
		var mat := _make_material(nm, kind, int(n.get("mat", -1)), pet)
		if mat == null:
			continue
		var mi
		if OS.has_environment("SAKURA_PETAL_MODE") and OS.get_environment("SAKURA_PETAL_MODE") == "array":
			var mii := MeshInstance3D.new()
			mii.mesh = mesh
			mi = mii
		else:
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_custom_data = true
			mm.mesh = _quad_flat_mesh() if kind == "float" else _quad_mesh()
			mm.instance_count = count
			for i in count:
				mm.set_instance_transform(i, Transform3D(Basis(), Vector3.ZERO))
				mm.set_instance_custom_data(i, Color(float(i), 0.0, 0.0, 1.0))
			var mmi := MultiMeshInstance3D.new()
			mmi.multimesh = mm
			mi = mmi
		mi.name = nm + "-gpu"
		if OS.has_environment("SAKURA_PETAL_PROBE"):
			if OS.get_environment("SAKURA_PETAL_PROBE") == "2":
				var sm := StandardMaterial3D.new()
				sm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
				sm.albedo_color = Color(0.0, 1.0, 0.2)
				sm.cull_mode = BaseMaterial3D.CULL_DISABLED
				mi.material_override = sm
				mi.scale = Vector3(20.0, 20.0, 20.0)
			else:
				var pm := ShaderMaterial.new()
				pm.shader = load("res://shaders/petal_probe.gdshader")
				pm.set_shader_parameter("u_data_a", _tex.get("a"))
				pm.render_priority = 110
				mi.material_override = pm
		else:
			mi.material_override = mat
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.layers = 2
		mi.extra_cull_margin = 8.0
		mi.custom_aabb = AABB(Vector3(-420.0, -60.0, -420.0), Vector3(840.0, 240.0, 840.0))
		add_child(mi)
		_mats.append({"mat": mat, "kind": kind})
		if OS.has_environment("SAKURA_DBG"):
			print("[petal-mm] ", nm, " verts=", mesh.surface_get_array_len(0), " inst=", count, " path=", mi.get_path(), " vis=", mi.visible, " aabb=", mi.get_aabb())
		var old := world.find_child(nm, true, false)
		if old != null and old != mi:
			(old as Node3D).visible = false
		built += 1
	if OS.has_environment("SAKURA_DBG"):
		print("[petals-gpu] layers=", built, " dens=", _dens != null)
	# the GPU fall layers replace the CPU airborne approximation
	if built > 0 and not OS.has_environment("SAKURA_PETAL_ONLY"):
		var air := world.find_child("petals-air", true, false)
		if air != null:
			(air as Node3D).visible = false

func _flat_tex() -> ImageTexture:
	var img := Image.create(1, 1, false, Image.FORMAT_RGBAF)
	img.set_pixel(0, 0, Color(0.0, 0.0, 0.0, 0.0))
	return ImageTexture.create_from_image(img)

# The petal masks live in the alpha/red channels, which the scene export dropped (every tex_*.png came
# out opaque). tools/export_petal_tex.mjs re-runs petals/textures.js and writes proper RGBA PNGs; they are
# loaded raw here so the mask channels are not sRGB-converted.
func _petal_tex(name: String) -> Texture2D:
	if _ptex.has(name):
		return _ptex[name]
	var p := "res://data/petaltex/%s.png" % name
	var img := Image.load_from_file(ProjectSettings.globalize_path(p))
	if img == null:
		print("[petal-tex] missing ", p)
		return _flat_tex()
	var t := ImageTexture.create_from_image(img)
	_ptex[name] = t
	return t

func _quad_mesh() -> ArrayMesh:
	if _quad != null:
		return _quad
	var verts := PackedVector3Array([
		Vector3(-0.5, -0.5, 0.0), Vector3(0.5, -0.5, 0.0), Vector3(0.5, 0.5, 0.0),
		Vector3(-0.5, -0.5, 0.0), Vector3(0.5, 0.5, 0.0), Vector3(-0.5, 0.5, 0.0),
	])
	var uvs := PackedVector2Array([
		Vector2(0, 0), Vector2(1, 0), Vector2(1, 1),
		Vector2(0, 0), Vector2(1, 1), Vector2(0, 1),
	])
	var normals := PackedVector3Array()
	normals.resize(6)
	for i in 6:
		normals[i] = Vector3(0, 0, 1)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	_quad = am
	return am

# flat unit sheet in XZ (rafts / floating petals lie on the water, FLOAT_VERT scales x/z)
func _quad_flat_mesh() -> ArrayMesh:
	if _quad_flat != null:
		return _quad_flat
	var verts := PackedVector3Array([
		Vector3(-0.5, 0.0, -0.5), Vector3(0.5, 0.0, -0.5), Vector3(0.5, 0.0, 0.5),
		Vector3(-0.5, 0.0, -0.5), Vector3(0.5, 0.0, 0.5), Vector3(-0.5, 0.0, 0.5),
	])
	var uvs := PackedVector2Array([
		Vector2(0, 1), Vector2(1, 1), Vector2(1, 0),
		Vector2(0, 1), Vector2(1, 0), Vector2(0, 0),
	])
	var normals := PackedVector3Array()
	normals.resize(6)
	for i in 6:
		normals[i] = Vector3(0, 1, 0)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	_quad_flat = am
	return am

func _read_ias(rec: Dictionary, count: int) -> Dictionary:
	var out := {}
	for e in rec.ia:
		var nm := String(e.n)
		var s := int(e.s)
		var o := int(e.o)
		var arr: PackedFloat32Array = bundle.bin.slice(o, o + count * s * 4).to_float32_array()
		if arr.size() < count * s:
			return {}
		out[nm] = {"data": arr, "s": s}
	return out

func _build_mesh(gid: int, src: Dictionary, kind: String, count: int) -> ArrayMesh:
	var base: ArrayMesh = bundle.mesh(gid)
	if base == null or base.get_surface_count() < 1:
		return null
	var arr := base.surface_get_arrays(0)
	var vb: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var per := vb.size()
	if per <= 0:
		return null
	if OS.has_environment("SAKURA_DBG"):
		var lo := Vector3(1e9, 1e9, 1e9)
		var hi := Vector3(-1e9, -1e9, -1e9)
		for k in per:
			lo = lo.min(vb[k])
			hi = hi.max(vb[k])
		print("[petal-vb] gid=", gid, " per=", per, " lo=", lo, " hi=", hi)
	var uvb := PackedVector2Array()
	if arr[Mesh.ARRAY_TEX_UV] != null:
		uvb = arr[Mesh.ARRAY_TEX_UV]
	var idx := PackedInt32Array()
	if arr[Mesh.ARRAY_INDEX] != null:
		idx = arr[Mesh.ARRAY_INDEX]

	var A: PackedFloat32Array = src.aA.data
	var B: PackedFloat32Array = src.aB.data
	var C: PackedFloat32Array = src.aC.data
	if OS.has_environment("SAKURA_PETAL_DBG"):
		var d4 := PackedFloat32Array()
		if src.has("aD"):
			d4 = src.aD.data
		var lo := Vector4(1e9, 1e9, 1e9, 1e9)
		var hi := Vector4(-1e9, -1e9, -1e9, -1e9)
		for i in count:
			for k in 4:
				if C[i * 4 + k] < lo[k]:
					lo[k] = C[i * 4 + k]
				if C[i * 4 + k] > hi[k]:
					hi[k] = C[i * 4 + k]
		var dlo := Vector4(1e9, 1e9, 1e9, 1e9)
		var dhi := Vector4(-1e9, -1e9, -1e9, -1e9)
		for i in mini(d4.size(), count * 4):
			if d4[i] < dlo[i % 4]:
				dlo[i % 4] = d4[i]
			if d4[i] > dhi[i % 4]:
				dhi[i % 4] = d4[i]
		print("[petal-dbg] count=", count, " hasD=", src.has("aD"), " C=", lo, hi, " D=", dlo, dhi, " A0=", A.slice(0, 4), " B0=", B.slice(0, 4))
	if OS.has_environment("SAKURA_DBG"):
		var mnx := 1e9
		var mxx := -1e9
		var mny := 1e9
		var mxy := -1e9
		var mnz := 1e9
		var mxz := -1e9
		for i in count:
			mnx = minf(mnx, C[i * 4])
			mxx = maxf(mxx, C[i * 4])
			mny = minf(mny, A[i * 4 + 1])
			mxy = maxf(mxy, A[i * 4 + 1])
			mnz = minf(mnz, A[i * 4 + 2])
			mxz = maxf(mxz, A[i * 4 + 2])
		print("[petal-range] C.x=", mnx, "..", mxx, " A.y=", mny, "..", mxy, " A.z=", mnz, "..", mxz)
		var mnw := 1e9
		var mxw := -1e9
		for i in count:
			mnw = minf(mnw, C[i * 4 + 1])
			mxw = maxf(mxw, C[i * 4 + 1])
		print("[petal-range] C.y(vFall)=", mnw, "..", mxw, " C0=", C[0], C[1], C[2], C[3], " A0=", A[0], A[1], A[2], A[3], " B0=", B[0], B[1], B[2], B[3])
	var D := PackedFloat32Array()
	if src.has("aD"):
		D = src.aD.data

	var total := count * per
	var verts := PackedVector3Array()
	verts.resize(total)
	var uvs := PackedVector2Array()
	uvs.resize(total)
	var uv2s := PackedVector2Array()
	uv2s.resize(total)
	var cols := PackedColorArray()
	cols.resize(total)
	# ARRAY_COLOR/UV may be squeezed to 8/16 bit, so the petal index rides in CUSTOM0.x (float32)
	var c0 := PackedFloat32Array()
	c0.resize(total * 4)
	var o := 0
	for i in count:
		for k in per:
			verts[o] = vb[k]
			uvs[o] = uvb[k] if k < uvb.size() else Vector2.ZERO
			cols[o] = Color(1.0, 1.0, 1.0, 1.0)
			uv2s[o] = Vector2(float(i), 0.0)
			c0[o * 4] = float(i)
			c0[o * 4 + 1] = 0.0
			c0[o * 4 + 2] = 0.0
			c0[o * 4 + 3] = 1.0
			o += 1
	# per-petal data goes into RGBA32F textures: 4096 petals per row, one texel per petal per stream
	var tw := 4096
	var th := int(ceil(float(count) / float(tw)))
	_texture_streams(src, count, tw, th, kind)

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_CUSTOM0] = c0
	if idx.size() > 0:
		var idx2 := PackedInt32Array()
		idx2.resize(idx.size() * count)
		for i in count:
			for j in idx.size():
				idx2[i * idx.size() + j] = idx[j] + i * per
		arrays[Mesh.ARRAY_INDEX] = idx2
	var flags := Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, flags)
	return am

func _texture_streams(src: Dictionary, count: int, tw: int, th: int, kind: String) -> void:
	var A: PackedFloat32Array = src.aA.data
	var B: PackedFloat32Array = src.aB.data
	var C: PackedFloat32Array = src.aC.data
	var D := PackedFloat32Array()
	if src.has("aD"):
		D = src.aD.data
	var names := ["a", "b", "c", "d"]
	for si in 4:
		var buf := PackedFloat32Array()
		buf.resize(tw * th * 4)
		var s: PackedFloat32Array = A
		match si:
			1:
				s = B
			2:
				s = C
			3:
				s = D
		if s.size() >= count * 4:
			for i in count * 4:
				buf[i] = s[i]
		var img := Image.create_from_data(tw, th, false, Image.FORMAT_RGBAF, buf.to_byte_array())
		var tex := ImageTexture.create_from_image(img)
		_tex[names[si]] = tex

func _make_material(node_name: String, kind: String, mat_idx: int, pet: Array) -> ShaderMaterial:
	if mat_idx < 0 or mat_idx >= bundle.json.materials.size():
		return null
	var m := ShaderMaterial.new()
	# The full-screen composite quad re-samples the screen texture, so anything alpha-blended with a
	# lower priority is erased. LATE_PRIORITY (110) puts petals after it.
	m.render_priority = 110
	if not _tex.has("dens"):
		_load_dens()
	_tex["dens"] = _dens if _dens != null else _flat_tex()
	m.set_shader_parameter("u_dens", _tex["dens"])
	m.set_shader_parameter("u_dens_rect", _dens_rect)
	m.set_shader_parameter("u_dens_size", _dens_size)
	var u: Dictionary = bundle.json.materials[mat_idx].get("uniforms", {})
	for key in ["a", "b", "c", "d"]:
		if _tex.has(key):
			m.set_shader_parameter("u_data_" + key, _tex[key])
	if kind == "float":
		m.shader = load("res://shaders/petal_float.gdshader")
		_set_col(m, "u_col_a", u, "uColA")
		_set_col(m, "u_col_b", u, "uColB")
		m.set_shader_parameter("u_far", float(u.get("uFar", 260.0)))
		m.set_shader_parameter("u_sheet", 1.0 if node_name == "petals-rafts" else 0.0)
		if u.has("uTex") and u.uTex is Dictionary:
			# FLOAT_FRAG samples alpha < 0.08: colour.png carries the painted petal with its coverage
			m.set_shader_parameter("u_tex", _petal_tex("raft" if node_name == "petals-rafts" else "color"))
		return m
	m.shader = load("res://shaders/petal_fall.gdshader")
	if OS.has_environment("SAKURA_PETAL_FADE_DBG"):
		m.set_shader_parameter("u_dbg_fade", 1.0)
		m.set_shader_parameter("u_dbg_solid", 1.0)
	var idx := 0
	match node_name:
		"petals-soft":
			idx = 1
		"petals-glint":
			idx = 2
	var p: Dictionary = {}
	if pet.size() > idx:
		p = pet[idx]
	var wind: Array = p.get("uWind", [1.0, 0.0])
	m.set_shader_parameter("u_wind", Vector2(wind[0], wind[1]))
	m.set_shader_parameter("u_min_px", float(p.get("uMinPx", 1.5)))
	m.set_shader_parameter("u_far", float(p.get("uFar", 230.0)))
	m.set_shader_parameter("u_soft", 1.0 if node_name == "petals-soft" else 0.0)
	m.set_shader_parameter("u_opacity", float(p.get("uOpacity", 1.0)))
	m.set_shader_parameter("u_res_y", float(p.get("uResY", 720.0)))
	for pair in [["u_col_a", "uColA"], ["u_col_b", "uColB"], ["u_col_base", "uColBase"], ["u_glow_col", "uGlowCol"], ["u_sun_col", "uSunCol"], ["u_sky_col", "uSkyCol"], ["u_gnd_col", "uGndCol"]]:
		var v = p.get(pair[1])
		if v != null:
			m.set_shader_parameter(pair[0], Color(v[0], v[1], v[2]))
	# FALL_FRAG reads mask = shapeTex.r, rim = .g, vein = .b, soft = .a
	m.set_shader_parameter("u_tex", _petal_tex("shape"))
	if OS.has_environment("SAKURA_DBG"):
		print("[petal-tex] ", node_name, " shape.png")
	return m

func _set_col(m: ShaderMaterial, param: String, u: Dictionary, key: String) -> void:
	if u.has(key):
		var v: Array = u[key]
		m.set_shader_parameter(param, Color(v[0], v[1], v[2]))
		return
	m.set_shader_parameter(param, Color(1, 1, 1))

func _load_dens() -> void:
	var path := "res://data/dens.bin"
	if not FileAccess.file_exists(path):
		return
	var bytes := FileAccess.get_file_as_bytes(path)
	if bytes.size() < 16:
		return
	var w := int(_dens_size.x)
	var h := int(_dens_size.y)
	var img := Image.create_from_data(w, h, false, Image.FORMAT_RGBAF, bytes)
	if img == null or img.is_empty():
		return
	if OS.has_environment("SAKURA_DBG"):
		var gmin := 1e9
		var gmax := -1e9
		for y in range(0, h, 40):
			for x in range(0, w, 40):
				var c := img.get_pixel(x, y)
				gmin = minf(gmin, c.g)
				gmax = maxf(gmax, c.g)
		print("[petal-dens] g=", gmin, "..", gmax)
	_dens = ImageTexture.create_from_image(img)
	_dens_rect = Vector4(-150.0, -130.0, 0.0033333333333333335, 0.0036231884057971015)
	var pet := _load_petal_meta()
	if pet.size() > 0 and pet[0].has("uDensRect"):
		var r: Array = pet[0].uDensRect
		_dens_rect = Vector4(r[0], r[1], r[2], r[3])

func _load_petal_meta() -> Array:
	var path := "res://data/petals.json"
	if not FileAccess.file_exists(path):
		return []
	var txt := FileAccess.get_file_as_string(path)
	var parsed = JSON.parse_string(txt)
	return parsed if parsed is Array else []

func update(t: float) -> void:
	_time = t
	# screen-size floor needs the real viewport height and the camera's vertical half-fov
	var vy := 720.0
	var tanh := 0.5543
	var vp := get_viewport()
	if vp != null:
		vy = float(vp.get_visible_rect().size.y)
		var cam := vp.get_camera_3d()
		if cam != null:
			tanh = tan(deg_to_rad(cam.fov) * 0.5)
	for e in _mats:
		var m := e.mat as ShaderMaterial
		m.set_shader_parameter("u_time", t)
		m.set_shader_parameter("u_res_y", vy)
		m.set_shader_parameter("u_tan_half_fov", tanh)

func set_trains(slots: Array) -> void:
	var tr := PackedVector4Array()
	tr.resize(4)
	var tr2 := PackedVector4Array()
	tr2.resize(4)
	for i in 4:
		if i < slots.size():
			var s: Dictionary = slots[i]
			tr[i] = Vector4(s.x, s.z, s.v, s.half)
			tr2[i] = Vector4(s.doors, s.side, 1.0, 0.0)
		else:
			tr[i] = Vector4(0.0, -1000.0, 0.0, 1.0)
			tr2[i] = Vector4(0.0, 0.0, 0.0, 0.0)
	for e in _mats:
		var m: ShaderMaterial = e.mat
		if e.kind == "fall":
			m.set_shader_parameter("u_tr", tr)
			m.set_shader_parameter("u_tr2", tr2)
