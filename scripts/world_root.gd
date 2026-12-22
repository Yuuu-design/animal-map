extends Node3D

# Sakuragaoka Station — Godot 4.7 port of the Three.js scene.
# Builds the converted geometry bundle, the three.js light rig (hemisphere baked into the toon shaders +
# one shadow-casting directional sun), the painted sky dome, the render-composite pass (colour-aware
# anime outlines, fog, grade, sun leak, vignette, dither) and the first-person walker.
# Debug flags (after the "--" separator):
#   --shot=<file.png>   render a frame, save it and quit
#   --dump=<file.txt>   print the materials around a probe point and quit
#   --pose=<x>,<z>,<yaw>,<pitch>

const PlayerScript := preload("res://scripts/player.gd")
const CompositeShader := preload("res://shaders/composite.gdshader")
const Composite2DShader := preload("res://shaders/composite2d.gdshader")

var bundle: SakuraBundle
var world: Node3D
var sun: DirectionalLight3D
var player: Node3D
var rail: Node
var chars: Node
var petals_gpu: Node3D
var wheels: Node
var audio: Node
var hud: CanvasLayer
var home: Node3D
var daynight: Node
var cam: Camera3D
var sky: MeshInstance3D
var quad: MeshInstance3D
var quad_mat: ShaderMaterial
var sim_time := 0.0
var _frame := 0
var _shot_path := ""
var _shot_frame := 8
var _built := false
var _quality := "high"
var _dump_path := ""
var _pose := Vector4.ZERO
var _pose_y := -1e9
var _has_pose := false
var _clock_mats: Array = []
var _no_post := false
var _hide: PackedStringArray = PackedStringArray()
var _paint: PackedStringArray = PackedStringArray()
var _bg := ""
var _hidemap := ""
var _listnomap := false
var _listbig := false
var _matid := false
var _id_tab: Array = []
var _hiderange := Vector2i(-1, -1)
var _onlyidx := -1
var _hideidx: Array = []
var _no_shadow := false
# post-processing pipeline: the camera quad (3D) is the default because canvas_item shaders cannot
# read the depth buffer in 4.7 ('hint_depth_texture' is not supported there), so the CanvasLayer
# variant would lose the outline pass. Transparency is solved instead by drawing blended materials
# after the composite quad (render_priority 200). --post2d switches to the canvas experiment.
var _post2d := false
var _bbtest := false
# --bench=<秒>：跑固定机位若干秒，把帧率、draw call、三角形与显存打成一行，用于性能回归对照。
var _bench_sec := 0.0
var _bench_t := 0.0
var _bench_frames := 0
var _bench_dc := 0.0
var _bench_prim := 0.0
var _bench_objs := 0.0
var _post_layer: CanvasLayer
var _post_rect: ColorRect

func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shot="):
			_shot_path = a.substr(7)
		elif a.begins_with("--shotframe="):
			_shot_frame = int(a.substr(12))
		elif a.begins_with("--dump="):
			_dump_path = a.substr(7)
		elif a.begins_with("--pose="):
			var parts := a.substr(7).split(",")
			if parts.size() >= 4:
				_pose = Vector4(float(parts[0]), float(parts[1]), float(parts[2]), float(parts[3]))
				_has_pose = true
				if parts.size() >= 5:
					_pose_y = float(parts[4])
	for a in OS.get_cmdline_user_args():
		if a == "--nopost":
			_no_post = true
		elif a.begins_with("--hide="):
			_hide = a.substr(7).split(",")
		elif a.begins_with("--paint="):
			_paint = a.substr(8).split(",")
		elif a.begins_with("--bg="):
			_bg = a.substr(5)
		elif a.begins_with("--hidemap="):
			_hidemap = a.substr(10)
		elif a == "--listnomap":
			_listnomap = true
		elif a == "--listbig":
			_listbig = true
		elif a == "--matid":
			_matid = true
		elif a.begins_with("--hiderange="):
			var p: PackedStringArray = a.substr(12).split(",")
			_hiderange = Vector2i(int(p[0]), int(p[1]))
		elif a.begins_with("--onlyidx="):
			_onlyidx = int(a.substr(10))
		elif a.begins_with("--hideidx="):
			for s in a.substr(10).split(","):
				_hideidx.append(int(s))
		elif a == "--noshadow":
			_no_shadow = true
		elif a == "--bbtest":
			_bbtest = true
		elif a == "--post2d":
			_post2d = true
		elif a.begins_with("--quality="):
			_quality = a.substr(10)
		elif a.begins_with("--bench="):
			_bench_sec = float(a.substr(8))
		elif a.begins_with("--t="):
			# start the timetable / crossing clock at this simulation time (three: ?t=)
			sim_time = float(a.substr(4))
	bundle = SakuraBundle.new()
	# Texture LOD must be chosen before load_bundle() requests the textures. mid/low use downscaled
	# copies of the five 4096 sheets; F5 can switch later through _apply_quality().
	bundle.set_texture_lod(2 if _quality == "mid" else 4 if _quality == "low" else 1)
	if not bundle.load_bundle():
		return
	var load_ui: Node = null
	if OS.get_environment("SAKURA_SYNCBUILD") == "":
		load_ui = _show_loading()
		await get_tree().process_frame
		await get_tree().process_frame
	world = Node3D.new()
	world.name = "World"
	add_child(world)
	bundle.build(world)
	_apply_debug_overrides()
	_setup_environment()
	_setup_lights()
	_setup_player()
	if not OS.has_environment("SAKURA_NOHOME"):
		_setup_home()
	_setup_composite()
	_setup_petals()
	_setup_rail()
	if player != null and rail != null:
		player.rail = rail   # rail is built after the player, so wire the moving train boxes here
	_setup_audio()
	_setup_hud()
	if home != null:
		home.set("hud", hud)
	_setup_pets()
	_collect_clock_materials()
	_setup_daynight()
	_apply_quality(_quality)
	if _bbtest:
		var t := Node3D.new()
		t.name = "BBTest"
		t.set_script(load("res://scripts/bbtest.gd"))
		add_child(t)
		t.call("build", cam.global_position + -cam.global_transform.basis.z * 6.0 + cam.global_transform.basis.y * 0.4)
	print("[world] ready")
	# 场景、花瓣、电车、车轮都建完了，196 MB 的 geo.bin 缓冲不再需要
	bundle.free_bin()
	if load_ui != null:
		load_ui.queue_free()
	_built = true
	if _matid:
		_apply_matid()
		_matid_probe()

func _id_color(i: int) -> Color:
	var r := float(i & 7) + 0.5
	var g := float((i >> 3) & 7) + 0.5
	var b := float((i >> 6) & 15) + 0.5
	return Color(r / 8.0, g / 8.0, b / 16.0)

func _apply_matid() -> void:
	var sh: Shader = load("res://shaders/matid.gdshader")
	var idx := 0
	for mi in _all_geometries(world):
		if mi is MeshInstance3D:
			var sm := ShaderMaterial.new()
			sm.shader = sh
			sm.set_shader_parameter("u_col", _id_color(idx))
			mi.material_override = sm
			var s := _id_color(idx).linear_to_srgb()
			_id_tab.append([s, mi.name, idx])
			print("[midx %d] %02x%02x%02x %s" % [idx, int(s.r * 255.0), int(s.g * 255.0), int(s.b * 255.0), mi.name])
		idx += 1

func _matid_probe() -> void:
	for i in 5:
		await RenderingServer.frame_post_draw
	var img: Image = get_viewport().get_texture().get_image()
	var w := img.get_width()
	var h := img.get_height()
	for p in [[0.5, 0.88], [0.5, 0.78], [0.32, 0.92], [0.68, 0.86], [0.5, 0.5], [0.656, 0.075], [0.66, 0.09]]:
		var c := img.get_pixel(int(w * p[0]), int(h * p[1]))
		var best := ""
		var bestd := 1e9
		for e in _id_tab:
			var e2: Color = e[0]
			var dd: float = pow(e2.r - c.r, 2) + pow(e2.g - c.g, 2) + pow(e2.b - c.b, 2)
			if dd < bestd:
				bestd = dd
				best = "%d:%s" % [e[2], e[1]]
		print("[pix %s] %02x%02x%02x -> %s d=%.5f" % [str(p), int(c.r * 255.0), int(c.g * 255.0), int(c.b * 255.0), best, bestd])

func _apply_debug_overrides() -> void:
	if _onlyidx >= 0:
		var oi := 0
		for mi in _all_geometries(world):
			if mi is MeshInstance3D:
				mi.visible = (oi == _onlyidx)
				if oi == _onlyidx:
					var mm := (mi as MeshInstance3D).mesh
					print("[dbg] only ", oi, " ", mi.name, " surfaces=", mm.get_surface_count() if mm else -1,
						" aabb=", str(mm.get_aabb()) if mm else "-", " vis=", mi.is_visible_in_tree(),
						" layers=", mi.layers)
				oi += 1
		print("[dbg] onlyidx ", _onlyidx)
	if _hide.is_empty() and _paint.is_empty() and _hidemap == "" and not _listnomap and not _listbig and _hideidx.is_empty() and _hiderange.x < 0 and _onlyidx < 0:
		return
	var hides: PackedStringArray = _hide
	for mi in _all_geometries(world):
		if hides.has("@@mesh") and mi is MeshInstance3D:
			mi.visible = false
			continue
		if hides.has("@@inst") and mi is MultiMeshInstance3D:
			mi.visible = false
			continue
		for h in hides:
			if h != "" and not h.begins_with("@@") and String(mi.name).contains(h):
				mi.visible = false
	if _hidemap != "":
		var n := 0
		for mi in _all_geometries(world):
			var mat = mi.material_override
			if mat is ShaderMaterial:
				var tx = (mat as ShaderMaterial).get_shader_parameter("u_map")
				if tx is Resource and String((tx as Resource).resource_path).contains(_hidemap):
					mi.visible = false
					n += 1
		print("[dbg] hidemap ", _hidemap, " -> ", n, " instances")
	if _listnomap or not _hideidx.is_empty() or _listbig or _hiderange.x >= 0:
		var idx := 0
		for mi in _all_geometries(world):
			if not (mi is MeshInstance3D):
				continue
			var mat = mi.material_override
			var nomap := true
			var txs := "-"
			if mat is ShaderMaterial:
				var sm := mat as ShaderMaterial
				var tx = sm.get_shader_parameter("u_map")
				nomap = not (sm.get_shader_parameter("u_has_map") == true)
				if tx is Resource:
					txs = String((tx as Resource).resource_path).get_file()
			var box: AABB = mi.global_transform * (mi as MeshInstance3D).get_aabb()
			if _listnomap and nomap:
				print("[nomap %d] %s box=%s tex=%s col=%s" % [idx, mi.name, str(box), txs,
					str((mat as ShaderMaterial).get_shader_parameter("u_color")) if mat is ShaderMaterial else "-"])
			if _listbig and box.position.x < -70.0 and box.end.x > 70.0 and box.end.z > 120.0 and box.position.y < 1.5:
				print("[big %d] %s box=%s tex=%s col=%s" % [idx, mi.name, str(box), txs,
					str((mat as ShaderMaterial).get_shader_parameter("u_color")) if mat is ShaderMaterial else "-"])
			if _hideidx.has(idx):
				mi.visible = false
				print("[dbg] hid idx ", idx, " ", mi.name)
			if _hiderange.x >= 0 and idx >= _hiderange.x and idx < _hiderange.y:
				mi.visible = false
			idx += 1
	if _hiderange.x >= 0:
		print("[dbg] hiderange ", _hiderange)
	if _paint.size() >= 4:
		var col := Color(float(_paint[1]), float(_paint[2]), float(_paint[3]))
		for mi in _all_geometries(world):
			if String(mi.name).contains(_paint[0]):
				var mat = mi.material_override
				if mat is ShaderMaterial:
					(mat as ShaderMaterial).set_shader_parameter("u_color", col)
					(mat as ShaderMaterial).set_shader_parameter("u_has_map", false)
	print("[dbg] hide=", _hide, " paint=", _paint)
	if _hiderange.x >= 0:
		_metric_probe()

func _metric_probe() -> void:
	for i in 4:
		await RenderingServer.frame_post_draw
	var img: Image = get_viewport().get_texture().get_image()
	var w := img.get_width()
	var h := img.get_height()
	var sx := 0.0
	var s2 := 0.0
	var n := 0
	for yy in range(int(h * 0.84), int(h * 0.94), 2):
		for xx in range(int(w * 0.38), int(w * 0.62), 4):
			var c := img.get_pixel(xx, yy)
			var l := 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
			sx += l
			s2 += l * l
			n += 1
	var mean: float = sx / float(n)
	var varr: float = maxf(0.0, s2 / float(n) - mean * mean)
	print("[metric] mean=%.4f std=%.4f n=%d" % [mean, sqrt(varr), n])

func _setup_environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = bundle.fog_color()
	if _bg != "":
		var bc: PackedStringArray = _bg.split(",")
		env.background_color = Color(float(bc[0]), float(bc[1]), float(bc[2]))
	env.ambient_light_source = Environment.AMBIENT_SOURCE_DISABLED
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	env.tonemap_white = 1.0
	# glow approximates the three.js bloom chain (quarter/eighth-res gaussian, strength 0.32 / 0.14)
	env.glow_enabled = true
	if _matid:
		env.glow_enabled = false
	env.glow_intensity = 0.30
	env.glow_strength = 1.0
	env.glow_bloom = 0.06
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_ADDITIVE
	env.glow_hdr_threshold = 1.05
	env.glow_hdr_scale = 1.5
	env.glow_normalized = false
	env.set_glow_level(1, 0.0)
	env.set_glow_level(2, 0.6)
	env.set_glow_level(3, 0.45)
	env.set_glow_level(4, 0.14)
	env.set_glow_level(5, 0.0)
	env.ssao_enabled = false
	env.sdfgi_enabled = false
	env.fog_enabled = false  # fog is applied in the composite so the sky keeps its gradient
	var we := WorldEnvironment.new()
	we.name = "Env"
	we.environment = env
	add_child(we)

func _setup_lights() -> void:
	sun = DirectionalLight3D.new()
	sun.name = "Sun"
	sun.light_color = SakuraBundle.SUN_COLOR
	sun.light_energy = SakuraBundle.SUN_I
	sun.shadow_enabled = not _no_shadow
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	sun.directional_shadow_max_distance = 210.0
	sun.shadow_bias = 0.028
	sun.shadow_normal_bias = 1.1
	sun.shadow_blur = 1.6
	sun.light_specular = 0.0
	sun.light_angular_distance = 0.0
	add_child(sun)
	var d := bundle.sun_dir()
	sun.look_at_from_position(d * 260.0, Vector3.ZERO, Vector3.UP)

# ---------------------------------------------------------------- quality tiers
# P0 画质档位：同一份场景数据，靠开关 MSAA/TAA/阴影/花瓣细层/后处理描边 来换帧率。
# high 就是原场景的 1:1 观感（默认），mid/low 只减开销，不动几何与 UV。
const QUALITY_ORDER := ["high", "mid", "low"]

func _apply_quality(lv: String) -> void:
	_quality = lv
	var vp := get_viewport()
	match lv:
		"low":
			vp.msaa_3d = Viewport.MSAA_DISABLED
			vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
			vp.use_taa = false
			if sun != null:
				sun.shadow_enabled = false
		"mid":
			vp.msaa_3d = Viewport.MSAA_2X
			vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
			vp.use_taa = false
			if sun != null:
				sun.shadow_enabled = not _no_shadow
				sun.directional_shadow_max_distance = 120.0
		_:
			vp.msaa_3d = Viewport.MSAA_2X
			vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
			vp.use_taa = false
			if sun != null:
				sun.shadow_enabled = not _no_shadow
				sun.directional_shadow_max_distance = 210.0
	# 花瓣细层只在 high 里画（glint 4210 个、soft 44 个，视觉上是高光点缀）
	var hide_fine := lv != "high"
	for nm in ["petals-glint", "petals-soft"]:
		for mi in _all_geometries(world):
			if String(mi.name) == nm:
				mi.visible = not hide_fine
	# 后处理：low 关掉描边（省一遍边缘检测），mid/high 保留
	if quad_mat != null:
		quad_mat.set_shader_parameter("u_outline", 0.0 if lv == "low" else 1.0)
	if bundle != null:
		bundle.set_texture_lod(2 if lv == "mid" else 4 if lv == "low" else 1)
	print("[quality] ", lv, " msaa=", vp.msaa_3d, " shadow=", sun.shadow_enabled if sun != null else false)

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and (event as InputEventKey).keycode == KEY_F5:
		var i := QUALITY_ORDER.find(_quality)
		_apply_quality(QUALITY_ORDER[(i + 1) % QUALITY_ORDER.size()])
		if hud != null and hud.has_method("toast"):
			hud.call("toast", "画质：" + _quality)

func _setup_player() -> void:
	player = PlayerScript.new()
	player.name = "Player"
	add_child(player)
	player.setup(self, bundle)
	var h: Dictionary = bundle.json.meta.hero
	if _has_pose:
		if _pose_y > -1e8:
			player.set_pose(_pose.x, _pose.y, _pose.z, _pose.w, _pose_y)
		else:
			player.set_pose(_pose.x, _pose.y, _pose.z, _pose.w)
	else:
		player.set_pose(float(h.x), float(h.z), float(h.yaw), float(h.pitch))
	cam = player.cam

func _setup_home() -> void:
	home = Node3D.new()
	home.set_script(load("res://scripts/home_w3.gd"))
	add_child(home)
	home.call("setup", self, player, null)

func _setup_daynight() -> void:
	daynight = Node.new()
	daynight.name = "DayNight"
	daynight.set_script(load("res://scripts/daynight.gd"))
	add_child(daynight)
	daynight.call("setup", self)

func _setup_petals() -> void:
	var p := Node3D.new()
	p.name = "PetalsAir"
	p.set_script(load("res://scripts/petal_air.gd"))
	add_child(p)
	if home != null:
		# 房子的室内体积（W3 那栋双层民宅）：花瓣不往屋里飘
		p.set("blockers", [AABB(Vector3(-17.30, 0.0, 23.00), Vector3(7.30, 9.00, 8.10))])
	p.call("build", world, bundle, Callable())
	var g := Node3D.new()
	g.name = "PetalsGround"
	g.set_script(load("res://scripts/petals_ground.gd"))
	add_child(g)
	g.call("build", world, bundle)
	var c := Node.new()
	c.name = "Characters"
	c.set_script(load("res://scripts/characters_anim.gd"))
	add_child(c)
	chars = c
	c.call("build", world)
	# GPU petal layers (fall/soft/glint): per-petal data lives in RGBA32F textures, one MultiMesh
	# drives them. rafts/floating still use the older path (SAKURA_PETAL_FLOATGPU=1 to try them).
	if not OS.has_environment("SAKURA_NOPETALGPU"):
		var pg := Node3D.new()
		pg.name = "PetalsGPU"
		pg.set_script(load("res://scripts/petals_gpu.gd"))
		add_child(pg)
		petals_gpu = pg
		pg.call("build", world, bundle)

func _setup_rail() -> void:
	rail = Node.new()
	rail.name = "Rail"
	rail.set_script(load("res://scripts/rail.gd"))
	add_child(rail)
	rail.call("build", world)
	# wheel spin needs the train nodes in their exported pose, so it runs right after the rail setup
	wheels = Node.new()
	wheels.name = "Wheels"
	wheels.set_script(load("res://scripts/wheels.gd"))
	add_child(wheels)
	wheels.call("build", world, rail)

func _setup_audio() -> void:
	audio = Node.new()
	audio.name = "Audio"
	audio.set_script(load("res://scripts/audio.gd"))
	add_child(audio)
	audio.call("setup", rail, cam)

# 开场盖一层纯色 + 一行字：建场 2 秒多的时间里有东西可看，不会出现黑屏或残帧。
func _show_loading() -> CanvasLayer:
	var cl := CanvasLayer.new()
	cl.name = "Loading"
	cl.layer = 200
	var bg := ColorRect.new()
	bg.color = Color(0.07, 0.062, 0.08, 1.0)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	cl.add_child(bg)
	var l := Label.new()
	l.text = "正在搭建 桜ヶ丘駅前 …"
	var f := SystemFont.new()
	f.font_names = PackedStringArray(["Microsoft YaHei UI", "Yu Gothic UI", "sans-serif"])
	l.add_theme_font_override("font", f)
	l.add_theme_font_size_override("font_size", 22)
	l.add_theme_color_override("font_color", Color(0.90, 0.86, 0.90))
	l.set_anchors_preset(Control.PRESET_CENTER)
	l.position = Vector2(-150, -16)
	cl.add_child(l)
	add_child(cl)
	return cl

func _setup_hud() -> void:
	hud = CanvasLayer.new()
	hud.name = "HUD"
	hud.set_script(load("res://scripts/hud.gd"))
	add_child(hud)
	hud.call("setup", player, audio)

func _setup_pets() -> void:
	# 宠物交互调度：--nopets 可整体关掉，方便对比纯场景画面
	for a in OS.get_cmdline_user_args():
		if a == "--nopets":
			return
	var p := Node.new()
	p.name = "Pets"
	p.set_script(load("res://scripts/pets.gd"))
	add_child(p)
	if home != null:
		p.set("home", home)

func _setup_composite() -> void:
	if _post2d:
		_setup_composite2d()
	else:
		_setup_composite3d()

func _setup_composite2d() -> void:
	_post_layer = CanvasLayer.new()
	_post_layer.name = "Post"
	_post_layer.layer = 120
	add_child(_post_layer)
	_post_rect = ColorRect.new()
	_post_rect.name = "Composite2D"
	_post_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	_post_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	quad_mat = ShaderMaterial.new()
	quad_mat.shader = Composite2DShader
	_post_rect.material = quad_mat
	_post_rect.visible = not _no_post
	_post_layer.add_child(_post_rect)
	_set_composite_params()

func _setup_composite3d() -> void:
	# legacy path: full-screen quad parented to the camera; drawn last in the transparent queue
	quad = MeshInstance3D.new()
	quad.name = "Composite"
	var qm := QuadMesh.new()
	qm.size = Vector2(1.0, 1.0)
	quad.mesh = qm
	quad_mat = ShaderMaterial.new()
	quad_mat.shader = CompositeShader
	quad_mat.render_priority = 100
	quad.material_override = quad_mat
	quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	quad.layers = 2  # excluded from the outline source by convention (it is drawn last regardless)
	cam.add_child(quad)
	quad.position = Vector3(0.0, 0.0, -0.32)
	quad.visible = not _no_post
	_set_composite_params()
	_update_quad_size()

func _set_composite_params() -> void:
	quad_mat.set_shader_parameter("u_fog_color", Vector3(bundle.fog_color().r, bundle.fog_color().g, bundle.fog_color().b))
	quad_mat.set_shader_parameter("u_fog_density", bundle.fog_density())
	var c: Dictionary = bundle.json.meta.camera
	quad_mat.set_shader_parameter("u_near", float(c.near))
	quad_mat.set_shader_parameter("u_far", float(c.far))

func _update_quad_size() -> void:
	if quad == null or cam == null:
		return
	var vs := get_viewport().get_visible_rect().size
	if vs.y <= 0.0:
		return
	var dist := 0.32
	var h := 2.0 * dist * tan(deg_to_rad(cam.fov) * 0.5) * 1.12
	var w := h * (vs.x / vs.y) * 1.02
	(quad.mesh as QuadMesh).size = Vector2(w, h)

func _update_sun() -> void:
	# three's shadow camera follows the player and snaps to shadow texels
	var d: Vector3 = bundle.sun_dir()
	var texel: float = (2.0 * sun.directional_shadow_max_distance) / 4096.0
	var target: Vector3 = cam.global_position
	var right: Vector3 = d.cross(Vector3.UP).normalized()
	var up: Vector3 = right.cross(d).normalized()
	var sx: float = round(target.dot(right) / texel) * texel
	var sy: float = round(target.dot(up) / texel) * texel
	var snapped: Vector3 = right * sx + up * sy + d * target.dot(d)
	sun.global_transform.origin = snapped + d * 260.0

func _sun_screen() -> Vector3:
	# mirror of renderer.js: sun direction to screen space + how centred/visible it is
	var d: Vector3 = bundle.sun_dir()
	var p: Vector3 = cam.global_position + d * 500.0
	if cam.is_position_behind(p):
		return Vector3(0.2, 0.9, 0.0)
	var sp := cam.unproject_position(p)
	var vs := get_viewport().get_visible_rect().size
	var uv := Vector2(sp.x / vs.x, sp.y / vs.y)
	return Vector3(uv.x, uv.y, 1.0)

func _process(delta: float) -> void:
	if not _built:
		return   # 建场是异步的（先画一帧 loading），搭好之前不跑每帧逻辑
	sim_time += delta
	_update_sun()
	if not _post2d:
		_update_quad_size()
	var sp := _sun_screen()
	quad_mat.set_shader_parameter("u_sun_screen", sp)
	quad_mat.set_shader_parameter("u_time", sim_time)
	if sky == null:
		sky = world.find_child("Sky", true, false) as MeshInstance3D
	if sky != null and sky.material_override is ShaderMaterial:
		(sky.material_override as ShaderMaterial).set_shader_parameter("u_time", sim_time)
		sky.global_position = cam.global_position
	_tick_clock_materials()
	if rail != null:
		rail.call("update", sim_time, cam.global_position)
	if wheels != null:
		wheels.call("update", sim_time)
	if audio != null:
		audio.call("update", sim_time, delta)
	if chars != null:
		chars.call("update", sim_time)
	if petals_gpu != null:
		petals_gpu.call("update", sim_time)
		petals_gpu.call("set_trains", rail.call("petal_slots"))
	_frame += 1
	if _dump_path != "" and _frame == 2:
		_dump()
	if _shot_path != "" and _frame == _shot_frame:
		_capture()
	if _bench_sec > 0.0 and _frame > 90:
		_bench_t += delta
		_bench_frames += 1
		_bench_dc += Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)
		_bench_prim += Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)
		_bench_objs += Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME)
		if _bench_t >= _bench_sec and _bench_frames > 0:
			print("[bench] %.1f s: avg %.1f fps | draw calls %.0f | primitives %.2f M | objects %.0f | video mem %.0f MB | static mem %.0f MB" % [
				_bench_t, _bench_frames / _bench_t,
				_bench_dc / _bench_frames, _bench_prim / _bench_frames / 1e6,
				_bench_objs / _bench_frames,
				Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0,
				Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0])
			_bench_sec = 0.0
			get_tree().quit()

func _tick_clock_materials() -> void:
	for sm in _clock_mats:
		sm.set_shader_parameter("u_time", sim_time)

func _collect_clock_materials() -> void:
	var seen := {}
	for mi in _all_geometries(world):
		var mat = mi.material_override
		if mat is ShaderMaterial:
			var sm := mat as ShaderMaterial
			if sm.shader != null and sm.shader.code.contains("uniform float u_time") and not seen.has(sm):
				seen[sm] = true
				_clock_mats.append(sm)
	print("[world] clock materials: %d" % _clock_mats.size())

func _all_geometries(n: Node) -> Array:
	var out: Array = []
	for c in n.get_children():
		if c is GeometryInstance3D:
			out.append(c)
		out.append_array(_all_geometries(c))
	return out

func _dump() -> void:
	var p := Vector3(0.0, 0.0, 25.0)
	var lines := 0
	var out: PackedStringArray = []
	for mi in _all_geometries(world):
		if not (mi is MeshInstance3D):
			continue
		var m := mi as MeshInstance3D
		var aabb: AABB = m.get_aabb()
		var box: AABB = m.global_transform * aabb
		if not (box.has_point(p) or box.grow(0.6).has_point(p)):
			continue
		var mat = m.material_override
		var desc := "-"
		if mat is ShaderMaterial:
			var sm := mat as ShaderMaterial
			var tex = sm.get_shader_parameter("u_map")
			var uvb := Vector2.ZERO
			if m.mesh != null and m.mesh.get_surface_count() > 0:
				var arr := m.mesh.surface_get_arrays(0)
				var uv: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV]
				var lo := Vector2(9e9, 9e9)
				var hi := Vector2(-9e9, -9e9)
				for u in uv:
					lo = Vector2(minf(lo.x, u.x), minf(lo.y, u.y))
					hi = Vector2(maxf(hi.x, u.x), maxf(hi.y, u.y))
				uvb = Vector2(hi.x - lo.x, hi.y - lo.y)
			desc = "%s has_map=%s tex=%s rep=%s off=%s uvspan=%.2f,%.2f col=%s" % [
				sm.shader.resource_path.get_file(), str(sm.get_shader_parameter("u_has_map")),
				str(tex), str(sm.get_shader_parameter("u_uv_repeat")), str(sm.get_shader_parameter("u_uv_offset")),
				uvb.x, uvb.y, str(sm.get_shader_parameter("u_color"))]
		out.append("%s layers=%d box=%s | %s" % [m.name, m.layers, str(box), desc])
		lines += 1
	out.append("total hits %d" % lines)
	for l in out:
		print("[dump] ", l)
	var f := FileAccess.open(_dump_path, FileAccess.WRITE)
	if f != null:
		for l in out:
			f.store_line(l)
		f.close()
	get_tree().quit()

func _capture() -> void:
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	img.save_png(_shot_path)
	print("[shot] saved ", _shot_path)
	get_tree().quit()
