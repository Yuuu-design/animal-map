# 家（第三版选址）：不再自建房子，直接住进原工程主街西侧 W3 那栋「庭院之家」。
#
# 宿主建筑来自源工程的 houses.js → buildW3()（不是导出后的合并网格，是按源码常数复算出来的）：
#   地块 W3：z 22.5..31.5，临街线 x=-4.8，地块基准高 0.616
#   建筑实体：局部 x -4.0..3.9、z -12.4..-5.3（7.9 宽 × 7.1 深），两层，层高 2.85
#   一层地面 floorY = gmax + 0.55 = 1.278；二层地面 = 1.278 + 2.85 = 4.128
#   入户门：局部 x=-1.25（= 世界 z 28.25），在临街这面墙上（世界 x=-10.10）
# 换算到世界坐标（地块 rotY = +90°，局部 +x → 世界 -z，局部 +z → 世界 +x）：
#   x -17.20..-10.10，z 23.10..31.00，房屋中轴 (-13.65, 27.05)
#
# 做法：原建筑是合并网格，无法真的"凿墙"，所以
#   1) 把导出数据里"整栋一个实体盒"（cx -13.65 / cz 27.05 / hw 3.98 / hd 3.58）摘掉，
#      换成这里自己的四面墙 + 家具碰撞，玩家才能真的在屋里走；
#   2) 室内壳体全部新建（地板/四面墙/天花 + 障子窗），把原网格的背面剔除问题挡在外面；
#   3) 玄关那道障子门是"进出点"：门外按 E 快速淡入切到门内，屋内门边按 E 出去。
#      原墙仍在门后，靠 0.2 s 的遮幕过渡，不会看到穿墙。
extends Node3D

const TOON := "res://shaders/toon.gdshader"

# ---- 建筑外轮廓（世界坐标）
const X0 := -17.20
const X1 := -10.10
const Z0 := 23.10
const Z1 := 31.00

# ---- 室内净空
const IX0 := -17.05
const IX1 := -10.25
const IZ0 := 23.25
const IZ1 := 30.85

# ---- 标高
# 原建筑自己也铺了一层室内地面（导出网格里就在 floorY=1.278），会把我们的地板盖住，
# 所以室内一层统一抬 0.10 变成 1.378：既避开 z-fighting，也不影响门窗。
const F1 := 1.378          # 一层地面
const F2 := 4.228          # 二层地面
const C1 := 3.778          # 一层天花（原建筑一层层高下皮）
const C2 := 6.430          # 二层天花
const T := 0.16            # 墙厚

# ---- 玄关（原建筑 door_slide，1.72 宽）
const DOOR_Z0 := 27.39
const DOOR_Z1 := 29.11
const DOOR_H := 2.02

const GRADE := 0.651       # 门口院子地面（height_at(28.25)）
const EYE := 1.52

var player: Node = null
var hud: Node = null
var world: Node3D = null

var _root: Node3D = null
var _mats := {}
var _lamps: Array = []
var _mats_night: Array = []      # 夜里要压暗 hemi 的材质
var _fx: CanvasLayer = null
var _fade: ColorRect = null           # 旧的进出遮幕，已弃用（保留字段免得引用报错）
var _door_a: Node3D = null
var _door_b: Node3D = null
var _door_a_z := 0.0
var _door_b_z := 0.0
var _door_anim := 0.0                 # 0 关 / 1 开
var _door_target := 0.0
var _dc_a: Variant = null          # 左扇的可开关碰撞
var _dc_b: Variant = null
var _e_prev := false
var _hint_cd := 0.0
var _auto := false
var _prompt_state := 0                # 0 无 / 1 可开门 / 2 可关门
var _probed := false                  # SAKURA_PROBE 只打一次
var _doorinit := false                # SAKURA_DOORTEST 只推一次门

var anchors := {}

# ============================================================ 入口
func setup(p_world: Node3D, p_player: Node, p_hud: Node = null) -> void:
	world = p_world
	player = p_player
	hud = p_hud
	name = "HomeW3"
	# 先摘掉原建筑那一个实体盒（只摘中心落在这个矩形里的条目）
	var n: int = int(player.call("remove_colliders_in", X0 + 0.05, Z0 + 0.05, X1 - 0.05, Z1 - 0.05))
	_build()
	_build_lights()
	anchors = {
		"bed1": Vector3(-16.45, F1, 30.00),
		"bed2": Vector3(-15.15, F1, 30.00),
		"bowl1": Vector3(-16.86, F1, 28.60),
		"bowl2": Vector3(-16.36, F1, 28.60),
		"sofa": Vector3(-13.30, F1 + 0.45, 30.30),
		"door_out": Vector3(-8.55, GRADE, 28.25),
		"door_in": Vector3(-10.70, F1, 28.25),
		"yard": Vector3(-7.90, GRADE, 28.30),
		# 街上 → 院门 → 宅门（宠物按这段走，不会穿墙）
		"route_in": [
			Vector3(-5.40, GRADE, 28.30), Vector3(-6.90, GRADE, 28.30),
			Vector3(-8.55, GRADE, 28.25),
		],
		# 门内 → 客厅 → 各自的窝
		"route_inside": [
			Vector3(-10.70, F1, 28.25), Vector3(-12.10, F1, 28.25),
			Vector3(-12.55, F1, 29.15), Vector3(-13.70, F1, 29.35),
		],
	}
	print("[homew3] interior built in W3 house, removed %d shell collider(s)" % n)
	# 原工程的磨砂引違い戸是合并静态网格里的一片玻璃，节点摘不掉、材质是全场景共用的，
	# 所以这里在"门洞"这个盒子里把三角形直接剔掉，做出一个真的洞口；门洞由我们自己的滑门来填。
	_punch_front_door()


# ---- 在门洞盒内剔掉原建筑门扇的三角形（只动几何，不碰材质，外观其它地方一点不变）
func _punch_front_door() -> void:
	if OS.has_environment("SAKURA_NOPUNCH"):
		return
	if world == null:
		return
	# 门洞盒只允许覆盖"墙体本身"的厚度带：内墙面 -10.25、外墙面 -10.09。
	# 之前 hi.x 给到 -9.55（往外多吃 0.54 m），把宅前土间、石阶、院内栅栏/扶手一起算进了盒子，
	# 长条护栏三角（边长 > 3 m）一压盒就被规则 2 连带剔掉 —— 这就是"房子外面的护栏丢了"的原因。
	var lo := Vector3(-10.55, 1.20, DOOR_Z0 - 0.09)
	var hi := Vector3(-9.98, F1 + DOOR_H + 0.12, DOOR_Z1 + 0.09)
	var box := AABB(lo, hi - lo)
	# SAKURA_DOORDBG=1：把门洞附近所有网格的名字 / 包围盒 / 材质名打出来，定位那片挡视线的玻璃
	if OS.has_environment("SAKURA_DOORDBG"):
		var wide := AABB(Vector3(-10.95, 1.10, DOOR_Z0 - 0.35), Vector3(1.60, 1.55, DOOR_Z1 - DOOR_Z0 + 0.70))
		for cls in ["MultiMeshInstance3D", "Sprite3D", "Decal", "MeshInstance3D"]:
			for node in world.find_children("*", cls, true, false):
				var dm := node as Node3D
				if dm == null:
					continue
				var vb: AABB
				if dm is MeshInstance3D and (dm as MeshInstance3D).mesh != null:
					vb = (dm as MeshInstance3D).global_transform * (dm as MeshInstance3D).get_aabb()
				elif dm is MultiMeshInstance3D:
					vb = (dm as MultiMeshInstance3D).global_transform * (dm as MultiMeshInstance3D).get_aabb()
				else:
					vb = AABB(dm.global_position - Vector3.ONE, Vector3.ONE * 2.0)
				if cls != "MeshInstance3D" and wide.intersects(vb):
					print("[doordbg2] %s %s  aabb=%s" % [cls, dm.name, str(vb)])
		# 统计：每个网格里有多少三角形"压到"门洞盒上（含大面片），以及那些三角形多大
		var hit_box := AABB(Vector3(-10.60, 1.30, DOOR_Z0), Vector3(1.0, 1.9, DOOR_Z1 - DOOR_Z0))
		for node in world.find_children("*", "MeshInstance3D", true, false):
			var hm := node as MeshInstance3D
			if hm == null or hm.mesh == null:
				continue
			if _root != null and _root.is_ancestor_of(hm):
				continue
			var hg := hm.global_transform
			if not (hg * hm.get_aabb()).intersects(hit_box):
				continue
			var am := hm.mesh as ArrayMesh
			if am == null:
				continue
			for s in am.get_surface_count():
				var a2 := am.surface_get_arrays(s)
				var vs: PackedVector3Array = a2[Mesh.ARRAY_VERTEX]
				var ix: PackedInt32Array = a2[Mesh.ARRAY_INDEX] if a2[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
				var cc: int = ix.size() if ix.size() > 0 else vs.size()
				var hit := 0
				var biggest := 0.0
				for k in range(0, cc, 3):
					var ia: int = ix[k] if ix.size() > 0 else k
					var ib: int = ix[k + 1] if ix.size() > 0 else k + 1
					var ic: int = ix[k + 2] if ix.size() > 0 else k + 2
					var pa: Vector3 = hg * vs[ia]
					var pb: Vector3 = hg * vs[ib]
					var pc: Vector3 = hg * vs[ic]
					var tmin: Vector3 = pa.min(pb).min(pc)
					var tmax: Vector3 = pa.max(pb).max(pc)
					if AABB(tmin, tmax - tmin).intersects(hit_box):
						hit += 1
						biggest = maxf(biggest, maxf(pa.distance_to(pb), maxf(pb.distance_to(pc), pc.distance_to(pa))))
				if hit > 0:
					print("[doordbg3] %s  surf=%d  tris=%d  hit=%d  maxedge=%.2f" % [hm.name, s, cc / 3, hit, biggest])
		for node in world.find_children("*", "MeshInstance3D", true, false):
			var dm := node as MeshInstance3D
			if dm == null or dm.mesh == null:
				continue
			if wide.intersects(dm.global_transform * dm.get_aabb()):
				var mo := dm.material_override
				var info := "none"
				if mo != null:
					info = mo.get_class()
					if mo is ShaderMaterial and (mo as ShaderMaterial).shader != null:
						info += ":" + (mo as ShaderMaterial).shader.resource_path
				print("[doordbg] %s  aabb=%s  mat=%s  surfs=%d  ovr=%s" % [dm.name, str(dm.global_transform * dm.get_aabb()),
					"", dm.mesh.get_surface_count(), info])
	var meshes := 0
	var dropped := 0
	for node in world.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		if mi == null or mi.mesh == null:
			continue
		if _root != null and _root.is_ancestor_of(mi):
			continue
		var gt := mi.global_transform
		if not (gt * mi.get_aabb()).intersects(box):
			continue
		var src := mi.mesh as ArrayMesh
		if src == null:
			continue
		# 只处理纯三角形表面的网格：条带/扇形的顶点顺序不是"每 3 个一组"，
		# 按三角形重建会写出越界索引，渲染器直接崩（用户看到的那次 0xC0000005 / 该内存不能为 written）。
		var tri_only := true
		for s in src.get_surface_count():
			if src.surface_get_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
				tri_only = false
		if not tri_only:
			continue
		var out := ArrayMesh.new()
		var changed := false
		for s in src.get_surface_count():
			var arr := src.surface_get_arrays(s)
			var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var idx_in: PackedInt32Array = arr[Mesh.ARRAY_INDEX] if arr[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
			var cnt: int = idx_in.size() if idx_in.size() > 0 else verts.size()
			var keep := PackedInt32Array()
			keep.resize(cnt)
			var w := 0
			for k in range(0, cnt, 3):
				var a: int = idx_in[k] if idx_in.size() > 0 else k
				var b: int = idx_in[k + 1] if idx_in.size() > 0 else k + 1
				var c: int = idx_in[k + 2] if idx_in.size() > 0 else k + 2
				var pa: Vector3 = gt * verts[a]
				var pb: Vector3 = gt * verts[b]
				var pc: Vector3 = gt * verts[c]
				var p: Vector3 = (pa + pb + pc) / 3.0
				var drop := box.has_point(p)
				if not drop:
					# 原建筑立面上还有一张铺满整面墙的半透明"玻璃光泽"大面片（单块三角形边长近 10 m），
					# 质心离门洞很远，只按质心剔不掉；它正好横在洞口上，于是从街上看门洞是一层灰玻璃。
					# 规则：只要三角形很"大"（任一边 > 3 m）且包围盒压到门洞，就连它一起剔掉。
					var edge: float = maxf(pa.distance_to(pb), maxf(pb.distance_to(pc), pc.distance_to(pa)))
					if edge > 3.0:
						var tmin: Vector3 = pa.min(pb).min(pc)
						var tmax: Vector3 = pa.max(pb).max(pc)
						# 再确认这个"大三角"本身也贴在墙平面里（x 跨度不出墙厚带），
						# 否则会误伤沿街的长条护栏 / 围墙压顶 / 路边石这类同样"很长"的构件。
						if tmin.x >= -10.70 and tmax.x <= -9.90:
							drop = AABB(tmin, tmax - tmin).intersects(box)
				if drop:
					dropped += 1
					changed = true
					if OS.has_environment("SAKURA_DOORDBG") and dropped <= 60:
						print("[drop] %s  c=(%.2f, %.2f, %.2f)  edge=%.2f" % [mi.name, p.x, p.y, p.z,
							maxf(pa.distance_to(pb), maxf(pb.distance_to(pc), pc.distance_to(pa)))])
				else:
					keep[w] = a
					keep[w + 1] = b
					keep[w + 2] = c
					w += 3
			keep.resize(w)
			# 只搬标准通道。ARRAY_CUSTOM* / BONES / WEIGHTS 自带打包格式（RGBA8 之类），
			# 脱离原 surface format 直接 add_surface_from_arrays，渲染器会按错的步长读顶点，越界就崩。
			var na := []
			na.resize(Mesh.ARRAY_MAX)
			for cid in [Mesh.ARRAY_VERTEX, Mesh.ARRAY_NORMAL, Mesh.ARRAY_TANGENT, Mesh.ARRAY_COLOR, Mesh.ARRAY_TEX_UV, Mesh.ARRAY_TEX_UV2]:
				if cid < arr.size():
					na[cid] = arr[cid]
			na[Mesh.ARRAY_INDEX] = keep
			out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, na)
			out.surface_set_material(s, src.surface_get_material(s))
		# 自检：表面数、索引长度都要对得上才替换，否则保留原网格（宁可门洞没通，也不能丢房子）
		var ok := changed and out.get_surface_count() == src.get_surface_count()
		if ok:
			for s in out.get_surface_count():
				if out.surface_get_array_len(s) <= 0 or out.surface_get_array_index_len(s) % 3 != 0:
					ok = false
		if ok:
			mi.mesh = out
			meshes += 1
			if OS.has_environment("SAKURA_DOORDBG"):
				var info := ""
				for ss in out.get_surface_count():
					info += " [s%d v=%d i=%d]" % [ss, out.surface_get_array_len(ss), out.surface_get_array_index_len(ss)]
				print("[rewrite] %s  surfs=%d%s" % [mi.name, out.get_surface_count(), info])
	print("[homew3] front door hole: %d mesh(es) rewritten, %d tri removed" % [meshes, dropped])
	if OS.has_environment("SAKURA_DOORDBG"):
		# 检查宅前围墙 / 栅栏那一带还有没有几何（x≈-4.95, z≈27.2）
		var probe := Vector3(-4.95, 1.30, 27.20)
		for node in world.find_children("*", "MeshInstance3D", true, false):
			var pm := node as MeshInstance3D
			if pm == null or pm.mesh == null:
				continue
			if (pm.global_transform * pm.get_aabb()).has_point(probe):
				print("[wallchk] %s surfs=%d tris=%d aabb=%s" % [pm.name, pm.mesh.get_surface_count(),
					pm.mesh.get_faces().size() / 3, str(pm.global_transform * pm.get_aabb())])

# ============================================================ 材质
func _mat(c: Color, paint := 0.05, emissive := 0.0) -> ShaderMaterial:
	var key := "%s|%.2f|%.2f" % [c.to_html(), paint, emissive]
	if _mats.has(key):
		return _mats[key]
	var m := ShaderMaterial.new()
	m.shader = load(TOON)
	m.set_shader_parameter("u_color", c)
	m.set_shader_parameter("u_has_map", false)
	m.set_shader_parameter("u_vertex_color", false)
	m.set_shader_parameter("u_paint", paint)
	m.set_shader_parameter("u_opacity", 1.0)
	m.set_shader_parameter("u_hemi_sky", Vector3(0.663, 0.702, 0.933))
	m.set_shader_parameter("u_hemi_ground", Vector3(0.851, 0.776, 0.784))
	m.set_shader_parameter("u_hemi_intensity", 1.62)
	if emissive > 0.0:
		m.set_shader_parameter("u_emissive", Vector3(c.r, c.g, c.b))
		m.set_shader_parameter("u_emissive_intensity", emissive)
	_mats[key] = m
	_mats_night.append(m)
	return m

# ============================================================ 小工具
func _box(size: Vector3, pos: Vector3, mat: Material, collide := false,
		rot := Vector3.ZERO) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = mat
	mi.position = pos
	mi.rotation_degrees = rot
	_root.add_child(mi)
	if collide and rot == Vector3.ZERO:
		player.call("add_box", pos.x, pos.z, size.x * 0.5, size.z * 0.5,
			pos.y - size.y * 0.5, pos.y + size.y * 0.5, 0.0)
	return mi

func _cyl(r: float, h: float, pos: Vector3, mat: Material, seg := 12) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = r
	cm.bottom_radius = r
	cm.height = h
	cm.radial_segments = seg
	mi.mesh = cm
	mi.material_override = mat
	mi.position = pos
	_root.add_child(mi)
	return mi

func _walk(cx: float, cz: float, hw: float, hd: float, top: float) -> void:
	player.call("add_walk", cx, cz, hw, hd, top)

# 一面带洞的墙。is_x=true 表示墙面法线沿 x（plane 是 x 值，a 是 z），否则反之。
# holes: [[a0, a1, y0, y1], ...]
func _wall(is_x: bool, plane: float, a0: float, a1: float, y0: float, y1: float,
		mat: Material, holes: Array = []) -> void:
	var cuts: Array = [a0, a1]
	for h in holes:
		cuts.append(float(h[0]))
		cuts.append(float(h[1]))
	cuts.sort()
	for i in range(cuts.size() - 1):
		var ba := float(cuts[i])
		var bb := float(cuts[i + 1])
		if bb - ba < 0.004:
			continue
		var mid := (ba + bb) * 0.5
		var segs: Array = [[y0, y1]]
		for h in holes:
			if mid <= float(h[0]) or mid >= float(h[1]):
				continue
			var out: Array = []
			for s in segs:
				var sy0 := float(s[0])
				var sy1 := float(s[1])
				if float(h[3]) <= sy0 or float(h[2]) >= sy1:
					out.append([sy0, sy1])
				else:
					if float(h[2]) > sy0:
						out.append([sy0, float(h[2])])
					if float(h[3]) < sy1:
						out.append([float(h[3]), sy1])
			segs = out
		for s in segs:
			var sy0 := float(s[0])
			var sy1 := float(s[1])
			if sy1 - sy0 < 0.01:
				continue
			var cy := (sy0 + sy1) * 0.5
			if is_x:
				_box(Vector3(T, sy1 - sy0, bb - ba), Vector3(plane, cy, mid), mat, true)
			else:
				_box(Vector3(bb - ba, sy1 - sy0, T), Vector3(mid, cy, plane), mat, true)

# 障子窗：木框 + 纸面（自发光，白天暖白、夜里偏冷）+ 组子
func _shoji(is_x: bool, plane: float, a0: float, a1: float, y0: float, y1: float,
		glow := 0.55) -> void:
	var wood := _mat(Color(0.353, 0.251, 0.196), 0.04)
	var paper := _mat(Color(0.960, 0.925, 0.855), 0.02, glow)
	var t := T + 0.02
	var aw := a1 - a0
	var yh := y1 - y0
	var mid := (a0 + a1) * 0.5
	var cy := (y0 + y1) * 0.5
	if is_x:
		_box(Vector3(t, 0.06, aw), Vector3(plane, y0 + 0.03, mid), wood)
		_box(Vector3(t, 0.06, aw), Vector3(plane, y1 - 0.03, mid), wood)
		_box(Vector3(t, yh, 0.06), Vector3(plane, cy, a0 + 0.03), wood)
		_box(Vector3(t, yh, 0.06), Vector3(plane, cy, a1 - 0.03), wood)
		_box(Vector3(0.03, yh - 0.12, aw - 0.12), Vector3(plane, cy, mid), paper)
		for k in 3:
			_box(Vector3(0.05, yh - 0.12, 0.028), Vector3(plane, cy, a0 + aw * (k + 1) * 0.25), wood)
		for k in 2:
			_box(Vector3(0.05, 0.028, aw - 0.12), Vector3(plane, y0 + yh * (k + 1) / 3.0, mid), wood)
		# 窗台（往室内一侧挑出）
		var inward := 1.0 if plane < -13.65 else -1.0
		_box(Vector3(T + 0.14, 0.05, aw + 0.10), Vector3(plane + inward * 0.07, y0 - 0.03, mid), wood)
	else:
		_box(Vector3(aw, 0.06, t), Vector3(mid, y0 + 0.03, plane), wood)
		_box(Vector3(aw, 0.06, t), Vector3(mid, y1 - 0.03, plane), wood)
		_box(Vector3(0.06, yh, t), Vector3(a0 + 0.03, cy, plane), wood)
		_box(Vector3(0.06, yh, t), Vector3(a1 - 0.03, cy, plane), wood)
		_box(Vector3(aw - 0.12, yh - 0.12, 0.03), Vector3(mid, cy, plane), paper)
		for k in 3:
			_box(Vector3(0.028, yh - 0.12, 0.05), Vector3(a0 + aw * (k + 1) * 0.25, cy, plane), wood)
		for k in 2:
			_box(Vector3(aw - 0.12, 0.028, 0.05), Vector3(mid, y0 + yh * (k + 1) / 3.0, plane), wood)

# ============================================================ 建造
func _build() -> void:
	_root = Node3D.new()
	_root.name = "HomeW3Root"
	add_child(_root)

	var c_wall := _mat(Color(0.929, 0.890, 0.812), 0.06)      # #ede3cf 原建筑外墙色
	var c_wall2 := _mat(Color(0.898, 0.867, 0.808), 0.06)     # 二层稍暗
	var c_ceil := _mat(Color(0.945, 0.925, 0.878), 0.05)
	var c_wood := _mat(Color(0.545, 0.404, 0.286), 0.05)      # 地板
	var c_wood2 := _mat(Color(0.520, 0.392, 0.259), 0.05)     # 梁/柱
	var c_trim := _mat(Color(0.353, 0.251, 0.196), 0.04)
	var c_tatami := _mat(Color(0.736, 0.698, 0.552), 0.05)
	var c_tatami_b := _mat(Color(0.235, 0.231, 0.180), 0.03)

	# ---------------- 一层地面 + 二层楼板
	_box(Vector3(IX1 - IX0, 0.30, IZ1 - IZ0), Vector3((IX0 + IX1) * 0.5, F1 - 0.15, (IZ0 + IZ1) * 0.5), c_wood)
	_walk((IX0 + IX1) * 0.5, (IZ0 + IZ1) * 0.5, (IX1 - IX0) * 0.5, (IZ1 - IZ0) * 0.5, F1)
	# 宅门口的砖砌土间（原建筑自己就有一块抬高的平台，这里只补它的可行走面与一级踏步）
	_walk(-9.40, 28.20, 0.78, 1.35, F1)
	_walk(-8.42, 28.20, 0.22, 1.15, 1.02)
	# 地板拼缝（几道细线，远看是木地板而不是一块水泥）
	for k in 5:
		var zz := IZ0 + 1.2 + k * 1.2
		_box(Vector3(IX1 - IX0 - 0.1, 0.012, 0.025), Vector3((IX0 + IX1) * 0.5, F1 + 0.007, zz), c_wood2)

	# 二层楼板（左侧整片 + 东南角一条，楼梯井在东北角）
	var slab_a := Vector3(-14.325, F2 - 0.175, 27.05)
	var slab_b := Vector3(-10.925, F2 - 0.175, 28.70)
	_box(Vector3(5.45, 0.35, IZ1 - IZ0), slab_a, c_ceil)
	_box(Vector3(1.35, 0.35, 4.30), slab_b, c_ceil)
	_walk(slab_a.x, slab_a.z, 2.725, (IZ1 - IZ0) * 0.5, F2)
	_walk(slab_b.x, slab_b.z, 0.675, 2.15, F2)
	# 一层天花（楼板下皮）：同样必须留出楼梯井，否则人爬到二层会被天花板顶回来
	_box(Vector3(5.45, 0.04, IZ1 - IZ0), Vector3(-14.325, C1 - 0.02, (IZ0 + IZ1) * 0.5), c_ceil)
	_box(Vector3(1.35, 0.04, 4.30), Vector3(-10.925, C1 - 0.02, 28.70), c_ceil)

	# ---------------- 一层墙体
	var fx := IX0 - T * 0.5      # 西外墙
	var ex := IX1 + T * 0.5      # 东外墙（临街/玄关这面）
	var nz := IZ0 - T * 0.5      # 北墙
	var sz := IZ1 + T * 0.5      # 南墙
	_wall(true, fx, IZ0, IZ1, F1 - 0.1, C1, c_wall, [
		[25.30, 26.70, F1 + 1.15, F1 + 2.05],
		[28.00, 29.60, F1 + 0.95, F1 + 1.95],
	])
	_wall(true, ex, IZ0, IZ1, F1 - 0.1, C1, c_wall, [[DOOR_Z0, DOOR_Z1, F1, F1 + DOOR_H]])
	_wall(false, nz, IX0, IX1, F1 - 0.1, C1, c_wall)
	# 北墙内侧加厚一道：原建筑北面那道玻璃（縁側戸）会往室内凸出来一块，
	# 不挡住的话屋里会凭空立着一片带高光的玻璃。这层厚墙把它整个关在墙里。
	_box(Vector3(IX1 - IX0 + 0.40, C1 - F1 + 0.10, 0.50),
		Vector3((IX0 + IX1) * 0.5, (F1 + C1) * 0.5 - 0.05, IZ0 + 0.25), c_wall, true)
	_wall(false, sz, IX0, IX1, F1 - 0.1, C1, c_wall, [[-12.05, -10.75, F1 + 1.00, F1 + 1.90]])
	# 窗
	_shoji(true, fx, 25.30, 26.70, F1 + 1.15, F1 + 2.05, 0.60)
	_shoji(true, fx, 29.30, 30.70, F1 + 0.95, F1 + 1.95, 0.55)
	_shoji(false, sz, -12.05, -10.75, F1 + 1.00, F1 + 1.90, 0.50)

	# ---------------- 二层墙体 + 窗 + 天花
	_wall(true, fx, IZ0, IZ1, C1, C2, c_wall2, [
		[24.60, 26.10, F2 + 0.90, F2 + 1.90],
		[28.30, 29.90, F2 + 0.90, F2 + 1.90],
	])
	_wall(true, ex, IZ0, IZ1, C1, C2, c_wall2)
	_wall(false, nz, IX0, IX1, C1, C2, c_wall2, [[-15.60, -14.30, F2 + 0.95, F2 + 1.85]])
	_wall(false, sz, IX0, IX1, C1, C2, c_wall2, [[-12.70, -11.40, F2 + 0.95, F2 + 1.85]])
	_shoji(true, fx, 24.60, 26.10, F2 + 0.90, F2 + 1.90, 0.70)
	_shoji(true, fx, 28.30, 29.90, F2 + 0.90, F2 + 1.90, 0.70)
	_shoji(false, nz, -15.60, -14.30, F2 + 0.95, F2 + 1.85, 0.55)
	_shoji(false, sz, -12.70, -11.40, F2 + 0.95, F2 + 1.85, 0.60)
	_box(Vector3(IX1 - IX0 + T * 2, 0.05, IZ1 - IZ0 + T * 2),
		Vector3((IX0 + IX1) * 0.5, C2, (IZ0 + IZ1) * 0.5), _mat(Color(0.930, 0.910, 0.862), 0.05))

	# ---------------- 玄关障子门（进出点）
	_build_door(c_trim)

	# ---------------- 楼梯（东北角，从 z 26.40 走到 z 23.40 上二层）
	_build_stairs(c_wood, c_wood2, c_trim)

	_build_1f(c_wood2, c_trim, c_tatami, c_tatami_b)
	_build_2f(c_wood2, c_trim, c_tatami, c_tatami_b)

# ---- 玄关：两扇可以真的滑开的障子（滑开后退进墙里，人可以直接走过去）
func _build_door(_c_trim: Material) -> void:
	var wood := _mat(Color(0.353, 0.251, 0.196), 0.04)
	var paper := _mat(Color(0.965, 0.945, 0.906), 0.02, 0.0)
	var px := IX1 + 0.05               # 门扇平面：正好夹在墙厚里，滑开就是"收进户袋"，不会露出半截门板
	var wz := (DOOR_Z1 - DOOR_Z0) * 0.5
	var zc := (DOOR_Z0 + DOOR_Z1) * 0.5
	# 门框（上槛 / 两侧柱 / 下槛）
	_box(Vector3(0.14, 0.10, DOOR_Z1 - DOOR_Z0 + 0.22), Vector3(px, F1 + DOOR_H + 0.05, zc), wood)
	for s in [-1.0, 1.0]:
		_box(Vector3(0.14, DOOR_H + 0.10, 0.10), Vector3(px, F1 + (DOOR_H + 0.10) * 0.5, zc + s * (wz + 0.06)), wood)
	_box(Vector3(0.14, 0.02, DOOR_Z1 - DOOR_Z0 + 0.22), Vector3(px, F1 + 0.011, zc), wood)
	# 门槛：门外土间与室内地板等高，只补一条地缝，免得走到门口掉下去
	_walk(px, zc, 0.12, wz, F1)
	# 两扇（闭合时中间叠 4 cm，错开 3 cm 进深，避免透光缝与 z-fighting）
	for i in 2:
		var leaf := Node3D.new()
		if i == 0:
			leaf.position = Vector3(px - 0.018, F1, DOOR_Z0)
			_door_a = leaf
			_door_a_z = leaf.position.z
		else:
			leaf.position = Vector3(px + 0.018, F1, DOOR_Z1 - 0.88)
			_door_b = leaf
			_door_b_z = leaf.position.z
		_root.add_child(leaf)
		_add_leaf(leaf, 0.88, wood, paper)
	# 两扇门板各自的碰撞（可开合：不进格子表，走 player 的 extra 线性表）
	_dc_a = player.call("add_extra", {
		"kind": 0, "cx": px - 0.018, "cz": _door_a_z + 0.44, "hw": 0.04, "hd": 0.45,
		"y0": F1, "y1": F1 + DOOR_H, "c": 1.0, "s": 0.0, "r": 0.0,
		"top": F1 + DOOR_H, "ya": 0.0, "yb": 0.0})
	_dc_b = player.call("add_extra", {
		"kind": 0, "cx": px + 0.018, "cz": _door_b_z + 0.44, "hw": 0.04, "hd": 0.45,
		"y0": F1, "y1": F1 + DOOR_H, "c": 1.0, "s": 0.0, "r": 0.0,
		"top": F1 + DOOR_H, "ya": 0.0, "yb": 0.0})

func _add_leaf(parent: Node3D, w: float, wood: Material, paper: Material) -> void:
	if OS.has_environment("SAKURA_NOLEAF"):
		return
	var mk := func(size: Vector3, pos: Vector3, mat: Material) -> void:
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = size
		mi.mesh = bm
		mi.material_override = mat
		mi.position = pos
		parent.add_child(mi)
	# 障子芯（磨砂白，几乎不透光，从街上看着就是原来那两扇引違い戸的糊纸）
	mk.call(Vector3(0.05, DOOR_H - 0.10, w - 0.02), Vector3(0, DOOR_H * 0.5, w * 0.5), paper)
	# 外框：上下槛 + 两侧梃（加厚到 0.09，远看才有"门框"的分量）
	mk.call(Vector3(0.09, 0.10, w), Vector3(0, 0.05, w * 0.5), wood)
	mk.call(Vector3(0.09, 0.10, w), Vector3(0, DOOR_H - 0.05, w * 0.5), wood)
	mk.call(Vector3(0.09, DOOR_H, 0.06), Vector3(0, DOOR_H * 0.5, 0.03), wood)
	mk.call(Vector3(0.09, DOOR_H, 0.06), Vector3(0, DOOR_H * 0.5, w - 0.03), wood)
	# 中贯（腰板高度）+ 腰板
	mk.call(Vector3(0.08, 0.07, w - 0.02), Vector3(0, DOOR_H * 0.42, w * 0.5), wood)
	mk.call(Vector3(0.07, DOOR_H * 0.42 - 0.06, w - 0.06), Vector3(0, DOOR_H * 0.21, w * 0.5), wood)
	# 上部竖棂 4 根 + 一根上横棂
	for k in 4:
		mk.call(Vector3(0.08, DOOR_H * 0.58 - 0.10, 0.022), Vector3(0, DOOR_H * 0.71, w * (k + 1) / 5.0), wood)
	mk.call(Vector3(0.08, 0.022, w - 0.04), Vector3(0, DOOR_H * 0.72, w * 0.5), wood)
	# 引手（拉手）
	mk.call(Vector3(0.10, 0.10, 0.02), Vector3(0, DOOR_H * 0.52, w - 0.10), wood)

# ---- 楼梯 + 扶手
# 上一版三个错误：① 顶层没有平台，人爬到顶就掉回一层（这也是"上不了楼梯"的真因）；
#                ② 一层天花整片盖住楼梯井，头顶被顶住；③ 扶手斜条旋转方向反了，成了个"X"。
func _build_stairs(c_wood: Material, c_wood2: Material, c_trim: Material) -> void:
	var n := 13
	var z_bot := 26.60
	var z_top := 24.10
	var x0 := -11.46
	var x1 := -10.32
	var run := (z_bot - z_top) / float(n)
	var rise := (F2 - F1) / float(n)
	var cx := (x0 + x1) * 0.5
	var w := x1 - x0
	for k in n:
		var top := F1 + rise * (k + 1)
		var cz := z_bot - run * (k + 0.5)
		# 每一级是实心踏步（从地面长上来），侧面看就是完整的楼梯轮廓，不会漏空
		_box(Vector3(w, top - F1, run + 0.012), Vector3(cx, (F1 + top) * 0.5, cz), c_wood)
		# 踏面前沿的收边条
		_box(Vector3(w - 0.02, 0.028, 0.05), Vector3(cx, top + 0.014, cz - run * 0.5 + 0.016), c_wood2)
	# 走上去的碰撞：一条连续斜面（比 13 个盒子顺，不会一格一格颠）
	player.call("add_ramp", cx, (z_top + z_bot) * 0.5, w * 0.5, (z_bot - z_top) * 0.5, F2, F1, 0.0)
	# 顶层平台：楼梯口 → 二层地板。没有这块，人上到顶就是一脚踩空
	_box(Vector3(1.35, 0.16, 0.42), Vector3(-10.925, F2 - 0.08, 23.97), c_wood)
	_walk(-10.925, 23.97, 0.675, 0.21, F2)
	# 西侧（靠房间这侧）栏杆：斜扶手 + 4 根立柱
	var ang := rad_to_deg(atan2(F2 - F1, z_bot - z_top))
	var rail_len := sqrt(pow(z_bot - z_top, 2.0) + pow(F2 - F1, 2.0)) + 0.04
	var rx := -11.43
	_box(Vector3(0.06, 0.06, rail_len), Vector3(rx, (F1 + F2) * 0.5 + 0.90, (z_top + z_bot) * 0.5),
		c_trim, false, Vector3(ang, 0, 0))
	for k in 4:
		var t := float(k) / 3.0
		var zz := z_bot + (z_top - z_bot) * t
		var yy := F1 + (F2 - F1) * t
		_box(Vector3(0.05, 0.95, 0.05), Vector3(rx, yy + 0.475, zz), c_trim)
		_box(Vector3(0.12, 0.04, 0.12), Vector3(rx, yy + 0.02, zz), c_wood2)
	# 楼梯西侧不能走空：一道看不见的薄挡墙（视觉上没有大墙，但人不会从侧面掉下去）
	player.call("add_box", -11.52, (z_top + z_bot) * 0.5, 0.03, (z_bot - z_top) * 0.5, F1, F2, 0.0)
	# 二层楼梯井护栏（沿井口西边 x=-11.60、南边 z=26.55）
	for k in 4:
		_box(Vector3(0.05, 0.92, 0.05), Vector3(-11.56, F2 + 0.46, 24.10 + k * 0.75), c_trim)
	_box(Vector3(0.06, 0.06, 2.62), Vector3(-11.56, F2 + 0.94, 25.48), c_trim)
	for k in 3:
		_box(Vector3(0.05, 0.92, 0.05), Vector3(-11.28 + k * 0.40, F2 + 0.46, 26.50), c_trim)
	_box(Vector3(1.24, 0.06, 0.06), Vector3(-10.88, F2 + 0.94, 26.50), c_trim)

# ============================================================ 一层陈设
func _build_1f(c_wood2: Material, c_trim: Material, c_tatami: Material, c_tatami_b: Material) -> void:
	var c_zar := _mat(Color(0.812, 0.788, 0.745), 0.05)          # 走廊/玄关土间色
	var c_sofa := _mat(Color(0.545, 0.596, 0.529), 0.05)
	var c_rug := _mat(Color(0.780, 0.718, 0.616), 0.05)
	var c_counter := _mat(Color(0.866, 0.851, 0.812), 0.04)
	var c_metal := _mat(Color(0.706, 0.718, 0.729), 0.03)
	var c_appl := _mat(Color(0.925, 0.925, 0.925), 0.03)
	var c_white := _mat(Color(0.972, 0.965, 0.945), 0.02)
	var c_dark := _mat(Color(0.216, 0.196, 0.184), 0.03)
	var c_leather := _mat(Color(0.706, 0.451, 0.325), 0.05)

	# ---- 玄关：沓脱石 + 下駄箱 + 挂钟 + 暖簾杆
	_box(Vector3(0.52, 0.02, 1.86), Vector3(IX1 - 0.28, F1 + 0.011, 28.25), c_zar)
	_box(Vector3(0.40, 1.02, 1.25), Vector3(IX1 - 0.24, F1 + 0.51, 29.98), c_wood2, true)
	_box(Vector3(0.44, 0.05, 1.29), Vector3(IX1 - 0.24, F1 + 1.04, 29.98), c_trim)
	_box(Vector3(0.05, 0.30, 0.30), Vector3(IX1 - 0.05, F1 + 1.80, 26.95), c_white)
	_box(Vector3(0.03, 0.20, 0.20), Vector3(IX1 - 0.08, F1 + 1.80, 26.95), c_dark)
	_box(Vector3(0.02, 0.14, 0.02), Vector3(IX1 - 0.10, F1 + 1.86, 26.95), c_dark)
	# 暖簾（下缘抬到 1.62 m，比相机高，走过去不会糊一脸）
	_box(Vector3(0.03, 0.38, DOOR_Z1 - DOOR_Z0 - 0.06), Vector3(IX1 - 0.33, F1 + 1.81, (DOOR_Z0 + DOOR_Z1) * 0.5), _mat(Color(0.290, 0.318, 0.400), 0.05))
	_box(Vector3(0.04, 0.04, DOOR_Z1 - DOOR_Z0 + 0.10), Vector3(IX1 - 0.33, F1 + 2.01, (DOOR_Z0 + DOOR_Z1) * 0.5), c_wood2)
	# 脱下的鞋（放到门框北侧，别摆在门口通道上）
	_box(Vector3(0.12, 0.09, 0.24), Vector3(IX1 - 0.34, F1 + 0.045, 27.16), c_dark)
	_box(Vector3(0.12, 0.09, 0.24), Vector3(IX1 - 0.52, F1 + 0.045, 27.22), c_dark)

	# ---- 起居：地毯 / 沙发 / 茶几 / 电视柜
	_box(Vector3(3.20, 0.02, 2.10), Vector3(-13.30, F1 + 0.012, 28.35), c_rug)
	_box(Vector3(2.20, 0.34, 0.82), Vector3(-13.30, F1 + 0.17, 30.32), c_sofa, true)
	_box(Vector3(2.20, 0.52, 0.16), Vector3(-13.30, F1 + 0.58, 30.66), c_sofa, true)
	for s in [-1.0, 1.0]:
		_box(Vector3(0.16, 0.26, 0.82), Vector3(-13.30 + s * 1.02, F1 + 0.47, 30.32), c_sofa)
		_box(Vector3(0.12, 0.10, 0.12), Vector3(-13.30 + s * 0.95, F1 + 0.05, 29.98), c_wood2)
	# 靠垫
	_box(Vector3(0.34, 0.30, 0.12), Vector3(-14.05, F1 + 0.50, 30.52), _mat(Color(0.949, 0.902, 0.812), 0.04), false, Vector3(0, 0, 8))
	_box(Vector3(0.34, 0.30, 0.12), Vector3(-12.60, F1 + 0.50, 30.52), _mat(Color(0.847, 0.635, 0.545), 0.04), false, Vector3(0, 0, -6))
	# 茶几 + 上面一本摊开的书和一只杯子
	_box(Vector3(1.05, 0.05, 0.62), Vector3(-13.30, F1 + 0.34, 28.35), c_wood2, true)
	for sx in [-0.44, 0.44]:
		for sz in [-0.23, 0.23]:
			_box(Vector3(0.05, 0.32, 0.05), Vector3(-13.30 + sx, F1 + 0.16, 28.35 + sz), c_wood2)
	_box(Vector3(0.26, 0.03, 0.19), Vector3(-13.05, F1 + 0.38, 28.30), c_white)
	_cyl(0.045, 0.09, Vector3(-13.62, F1 + 0.41, 28.42), c_white)
	# ---- 北墙下的收纳柜（顺便把原建筑北面凸进室内的那块东西挡住）
	_box(Vector3(1.27, 2.02, 0.74), Vector3(-12.11, F1 + 1.01, 24.12), c_wood2, true)
	_box(Vector3(1.31, 0.06, 0.78), Vector3(-12.11, F1 + 2.05, 24.12), c_trim)
	for k in 2:
		_box(Vector3(0.60, 1.86, 0.03), Vector3(-12.43 + k * 0.64, F1 + 1.02, 24.50),
			_mat(Color(0.494, 0.427, 0.353), 0.04))
	for k in 2:
		_box(Vector3(0.10, 0.02, 0.05), Vector3(-12.43 + k * 0.64, F1 + 1.02, 24.52), c_metal)
	# 柜子顶上放两本旧书和一只小铃
	_box(Vector3(0.22, 0.05, 0.16), Vector3(-12.42, F1 + 2.10, 24.10), _mat(Color(0.588, 0.451, 0.376), 0.04))
	_box(Vector3(0.20, 0.04, 0.15), Vector3(-12.40, F1 + 2.14, 24.09), _mat(Color(0.361, 0.404, 0.478), 0.04))
	_cyl(0.05, 0.09, Vector3(-11.78, F1 + 2.12, 24.12), _mat(Color(0.827, 0.749, 0.518), 0.03))
	# 电视柜 + 电视（贴北墙，但要贴在加厚后那面墙的内皮 23.75 之前）
	_box(Vector3(1.55, 0.38, 0.42), Vector3(-13.85, F1 + 0.19, 24.02), c_wood2, true)
	_box(Vector3(1.22, 0.70, 0.05), Vector3(-13.85, F1 + 0.90, 23.99), c_dark)
	_box(Vector3(1.14, 0.62, 0.02), Vector3(-13.85, F1 + 0.90, 24.03), _mat(Color(0.404, 0.514, 0.616), 0.04, 0.30))
	_box(Vector3(0.16, 0.03, 0.10), Vector3(-13.85, F1 + 0.52, 23.98), c_dark)

	# ---- 厨房（西墙一字型）
	_box(Vector3(0.62, 0.88, 4.10), Vector3(-16.74, F1 + 0.44, 26.30), c_wood2)
	_box(Vector3(0.66, 0.06, 4.14), Vector3(-16.74, F1 + 0.91, 26.30), c_counter, true)
	# 柜门缝
	for k in 4:
		_box(Vector3(0.02, 0.62, 0.02), Vector3(-16.42, F1 + 0.42, 24.70 + k * 0.95), c_trim)
	# 水槽 + 龙头
	_box(Vector3(0.44, 0.04, 0.52), Vector3(-16.74, F1 + 0.90, 25.05), c_metal)
	_cyl(0.022, 0.28, Vector3(-16.94, F1 + 1.04, 25.05), c_metal)
	# 灶台
	_box(Vector3(0.50, 0.02, 0.62), Vector3(-16.74, F1 + 0.945, 27.55), c_dark)
	for s in [-0.14, 0.14]:
		_cyl(0.09, 0.012, Vector3(-16.74, F1 + 0.955, 27.55 + s), _mat(Color(0.361, 0.353, 0.345), 0.03))
	# 吊柜（整块木头 + 一道压顶，不做零散的柜门板）
	_box(Vector3(0.34, 0.52, 3.00), Vector3(-16.88, F1 + 2.02, 26.30), c_wood2)
	_box(Vector3(0.36, 0.10, 3.02), Vector3(-16.88, F1 + 2.30, 26.30), c_trim)
	# 冰箱
	_box(Vector3(0.64, 1.72, 0.70), Vector3(-16.72, F1 + 0.86, 29.10), c_appl, true)
	_box(Vector3(0.02, 0.62, 0.02), Vector3(-16.39, F1 + 1.24, 28.88), c_metal)
	# 餐桌 + 三把椅子
	_box(Vector3(1.30, 0.06, 0.86), Vector3(-15.05, F1 + 0.71, 25.15), c_wood2, true)
	for sx in [-0.56, 0.56]:
		for sz in [-0.34, 0.34]:
			_box(Vector3(0.06, 0.68, 0.06), Vector3(-15.05 + sx, F1 + 0.34, 25.15 + sz), c_wood2)
	_cyl(0.10, 0.16, Vector3(-15.18, F1 + 0.80, 25.05), c_white)   # 花瓶
	_box(Vector3(0.30, 0.04, 0.22), Vector3(-14.85, F1 + 0.76, 25.25), c_white)
	for cx in [-15.75, -14.35]:
		_box(Vector3(0.42, 0.05, 0.42), Vector3(cx, F1 + 0.44, 25.15), c_wood2)
		_box(Vector3(0.42, 0.48, 0.05), Vector3(cx, F1 + 0.68, 24.97), c_wood2)
		for sx in [-0.17, 0.17]:
			for sz in [-0.17, 0.17]:
				_box(Vector3(0.04, 0.42, 0.04), Vector3(cx + sx, F1 + 0.21, 25.15 + sz), c_wood2)
	_box(Vector3(0.42, 0.05, 0.42), Vector3(-14.55, F1 + 0.44, 26.05), c_wood2)
	_box(Vector3(0.42, 0.48, 0.05), Vector3(-14.55, F1 + 0.68, 26.23), c_wood2)
	for sx in [-0.17, 0.17]:
		for sz in [-0.17, 0.17]:
			_box(Vector3(0.04, 0.42, 0.04), Vector3(-14.55 + sx, F1 + 0.21, 26.05 + sz), c_wood2)

	# ---- 宠物角：两个窝 + 两个食盆 + 玩具筐
	for i in 2:
		var bx: float = -16.45 if i == 0 else -15.15
		_box(Vector3(1.16, 0.16, 0.96), Vector3(bx, F1 + 0.08, 30.02), _mat(Color(0.749, 0.686, 0.596), 0.04), true)
		_box(Vector3(1.00, 0.10, 0.80), Vector3(bx, F1 + 0.15, 30.02), _mat(Color(0.898, 0.847, 0.757), 0.04))
		_box(Vector3(1.16, 0.10, 0.10), Vector3(bx, F1 + 0.20, 29.59), _mat(Color(0.698, 0.635, 0.545), 0.04))
	_box(Vector3(0.26, 0.09, 0.26), Vector3(-16.86, F1 + 0.045, 28.58), c_metal, true)
	_box(Vector3(0.26, 0.09, 0.26), Vector3(-16.36, F1 + 0.045, 28.58), c_metal, true)
	_box(Vector3(0.11, 0.02, 0.11), Vector3(-16.86, F1 + 0.075, 28.58), _mat(Color(0.780, 0.639, 0.400), 0.04))
	_box(Vector3(0.11, 0.02, 0.11), Vector3(-16.36, F1 + 0.075, 28.58), _mat(Color(0.780, 0.639, 0.400), 0.04))
	_box(Vector3(0.44, 0.34, 0.44), Vector3(-15.60, F1 + 0.17, 28.58), c_wood2, true)
	_box(Vector3(0.30, 0.12, 0.16), Vector3(-15.53, F1 + 0.38, 28.52), _mat(Color(0.851, 0.451, 0.400), 0.05), false, Vector3(0, 24, 0))
	_cyl(0.07, 0.14, Vector3(-15.72, F1 + 0.40, 28.64), _mat(Color(0.600, 0.694, 0.812), 0.05))

	# ---- 观叶植物 / 落地灯 / 门边相框（两只狗）
	_cyl(0.14, 0.30, Vector3(-16.55, F1 + 0.15, 24.12), _mat(Color(0.647, 0.463, 0.353), 0.05))
	for k in 3:
		_box(Vector3(0.05, 0.46, 0.05), Vector3(-16.55, F1 + 0.52, 24.12), _mat(Color(0.318, 0.478, 0.294), 0.05), false, Vector3(12 * k - 12, 40 * k, 10 * k))
	_cyl(0.05, 1.42, Vector3(-11.10, F1 + 0.71, 30.38), c_dark)
	_cyl(0.22, 0.36, Vector3(-11.10, F1 + 1.60, 30.38), _mat(Color(0.949, 0.902, 0.800), 0.03, 0.25))
	# 相框：贴在玄关北侧墙上
	_box(Vector3(0.06, 0.06, 0.86), Vector3(IX1 - 0.05, F1 + 1.44, 26.40), c_wood2)
	for i in 2:
		_box(Vector3(0.05, 0.30, 0.24), Vector3(IX1 - 0.06, F1 + 1.62, 26.20 + i * 0.40), _mat(Color(0.545, 0.400, 0.286), 0.04))
		_box(Vector3(0.04, 0.24, 0.18), Vector3(IX1 - 0.08, F1 + 1.62, 26.20 + i * 0.40), _mat(Color(0.855, 0.780, 0.639), 0.03))
	_cyl(0.05, 0.12, Vector3(IX1 - 0.06, F1 + 1.50, 26.85), _mat(Color(0.784, 0.561, 0.620), 0.04))
	# 相框底下的小花
	for k in 3:
		_box(Vector3(0.03, 0.10, 0.03), Vector3(IX1 - 0.10, F1 + 1.58, 26.79 + k * 0.04), _mat(Color(0.898, 0.702, 0.749), 0.04))

	# 2F 用的榻榻米材质在这里先建好（_build_2f 复用同一份缓存）
	c_tatami.set_shader_parameter("u_paint", 0.05)
	c_tatami_b.set_shader_parameter("u_paint", 0.03)

# ============================================================ 二层陈设
func _build_2f(c_wood2: Material, c_trim: Material, c_tatami: Material, c_tatami_b: Material) -> void:
	var c_white := _mat(Color(0.972, 0.965, 0.945), 0.02)
	var c_dark := _mat(Color(0.216, 0.196, 0.184), 0.03)
	var c_futon := _mat(Color(0.945, 0.933, 0.905), 0.03)
	var c_quilt := _mat(Color(0.784, 0.827, 0.867), 0.04)
	var c_floor2 := _mat(Color(0.545, 0.404, 0.286), 0.05)

	# 二层地面铺木地板（楼板本身是白色天花板材质，不铺一层就是一片死白）
	_box(Vector3(5.45, 0.02, IZ1 - IZ0), Vector3(-14.325, F2 + 0.008, (IZ0 + IZ1) * 0.5), c_floor2)
	_box(Vector3(1.35, 0.02, 4.30), Vector3(-10.925, F2 + 0.008, 28.70), c_floor2)
	# ---- 榻榻米区（西侧 2.7 × 3.6，六帖）
	var tx0 := -17.03
	var tz0 := 26.62
	for ix in 3:
		for iz in 2:
			var cx := tx0 + 0.45 + ix * 0.90
			var cz := tz0 + 0.90 + iz * 1.80
			_box(Vector3(0.88, 0.045, 1.78), Vector3(cx, F2 + 0.023, cz), c_tatami)
			for s in [-1.0, 1.0]:
				_box(Vector3(0.88, 0.048, 0.03), Vector3(cx, F2 + 0.024, cz + s * 0.875), c_tatami_b)
	# 洋室那半边的木地板
	_box(Vector3(IX1 - IX0, 0.02, 3.30), Vector3((IX0 + IX1) * 0.5, F2 + 0.01, 24.95), c_floor2)
	# ---- 布団 + 枕 + 掛け布団
	_box(Vector3(1.00, 0.12, 2.00), Vector3(-15.90, F2 + 0.11, 28.90), c_futon, true)
	_box(Vector3(0.52, 0.10, 0.30), Vector3(-15.90, F2 + 0.21, 29.80), c_white)
	_box(Vector3(1.02, 0.10, 1.20), Vector3(-15.90, F2 + 0.20, 28.50), c_quilt)
	# 座卓
	_box(Vector3(0.86, 0.05, 0.86), Vector3(-15.70, F2 + 0.30, 27.30), c_wood2, true)
	for sx in [-0.36, 0.36]:
		for sz in [-0.36, 0.36]:
			_box(Vector3(0.05, 0.28, 0.05), Vector3(-15.70 + sx, F2 + 0.14, 27.30 + sz), c_wood2)
	_box(Vector3(0.26, 0.02, 0.20), Vector3(-15.62, F2 + 0.335, 27.26), c_white)
	# 座布団
	_box(Vector3(0.54, 0.06, 0.54), Vector3(-15.70, F2 + 0.35, 27.98), _mat(Color(0.612, 0.451, 0.478), 0.04), true)
	# 押し入れ（北墙，往室内挪到 23.95，避开墙面那一层）
	_box(Vector3(2.60, 2.05, 0.55), Vector3(-15.70, F2 + 1.02, 24.02), c_wood2, true)
	for k in 2:
		_box(Vector3(1.26, 1.90, 0.03), Vector3(-16.34 + k * 1.30, F2 + 1.02, 24.30), _mat(Color(0.494, 0.427, 0.353), 0.04))
	# 本棚
	_box(Vector3(1.10, 1.68, 0.32), Vector3(-13.20, F2 + 0.84, 24.05), c_wood2, true)
	for k in 3:
		_box(Vector3(0.98, 0.03, 0.30), Vector3(-13.20, F2 + 0.52 + k * 0.52, 24.05), c_trim)
		for j in 6:
			_box(Vector3(0.06, 0.34, 0.22), Vector3(-13.66 + j * 0.16, F2 + 0.70 + k * 0.52, 24.05),
				_mat(Color.from_hsv(fmod(0.09 + 0.13 * j + 0.07 * k, 1.0), 0.42, 0.72), 0.04))
	# 书桌 + 椅子 + 台灯
	_box(Vector3(1.30, 0.05, 0.60), Vector3(-12.30, F2 + 0.72, 30.52), c_wood2, true)
	for sx in [-0.60, 0.60]:
		for sz in [-0.25, 0.25]:
			_box(Vector3(0.05, 0.70, 0.05), Vector3(-12.30 + sx, F2 + 0.35, 30.52 + sz), c_wood2)
	_box(Vector3(0.44, 0.05, 0.44), Vector3(-12.30, F2 + 0.44, 29.80), c_wood2)
	_box(Vector3(0.44, 0.50, 0.05), Vector3(-12.30, F2 + 0.70, 29.60), c_wood2)
	_cyl(0.06, 0.02, Vector3(-12.82, F2 + 0.76, 30.60), c_dark)
	_cyl(0.02, 0.30, Vector3(-12.82, F2 + 0.90, 30.60), c_dark)
	_cyl(0.10, 0.14, Vector3(-12.82, F2 + 1.10, 30.60), _mat(Color(0.973, 0.914, 0.796), 0.03, 0.30))
	# 笔记本 + 杯子
	_box(Vector3(0.36, 0.02, 0.26), Vector3(-12.10, F2 + 0.755, 30.45), c_dark)
	_cyl(0.04, 0.09, Vector3(-12.62, F2 + 0.79, 30.68), c_white)
	# 地毯 + 观叶
	_box(Vector3(1.60, 0.02, 1.20), Vector3(-12.30, F2 + 0.012, 28.60), _mat(Color(0.792, 0.749, 0.678), 0.05))
	_cyl(0.13, 0.26, Vector3(-10.70, F2 + 0.13, 27.30), _mat(Color(0.647, 0.463, 0.353), 0.05))
	for k in 3:
		_box(Vector3(0.05, 0.42, 0.05), Vector3(-10.70, F2 + 0.46, 27.30), _mat(Color(0.298, 0.451, 0.290), 0.05), false, Vector3(10 * k - 10, 35 * k, 8 * k))

# ============================================================ 灯光
func _build_lights() -> void:
	_lamp(Vector3(-13.35, C1 - 0.58, 27.40), Color(1.0, 0.878, 0.706), 1.12, 7.2, 0.40)
	_lamp(Vector3(-16.30, C1 - 0.42, 27.20), Color(1.0, 0.914, 0.800), 0.50, 4.2, 0.28)
	_lamp(Vector3(-11.10, F1 + 1.48, 30.38), Color(1.0, 0.851, 0.663), 0.42, 3.8, 0.45)
	_lamp(Vector3(-11.00, F1 + 2.30, 28.30), Color(1.0, 0.878, 0.706), 0.60, 3.6, 0.35)
	_lamp(Vector3(-14.60, C2 - 0.62, 27.20), Color(1.0, 0.855, 0.678), 1.05, 7.0, 0.40)
	_lamp(Vector3(-12.30, F2 + 1.20, 30.30), Color(1.0, 0.882, 0.706), 0.70, 3.8, 0.35)
	# 灯具外观：吊灯罩
	for p in [Vector3(-13.35, C1 - 0.14, 27.40), Vector3(-14.60, C2 - 0.20, 27.20)]:
		_cyl(0.26, 0.09, p, _mat(Color(0.965, 0.945, 0.898), 0.03, 0.10), 16)
		_cyl(0.02, 0.14, p + Vector3(0, 0.09, 0), _mat(Color(0.216, 0.196, 0.184), 0.03))

func _lamp(pos: Vector3, color: Color, energy: float, rng: float, fill: float) -> void:
	var l := OmniLight3D.new()
	l.light_color = color
	l.light_energy = energy * fill
	l.omni_range = rng
	l.omni_attenuation = 2.0
	l.shadow_enabled = false
	l.position = pos
	l.set_meta("full", energy)
	l.set_meta("fill", fill)
	_root.add_child(l)
	_lamps.append(l)

# ============================================================ 昼夜
func set_night(k: float) -> void:
	var kk := clampf(k, 0.0, 1.0)
	for l in _lamps:
		var full := float(l.get_meta("full"))
		var fill := float(l.get_meta("fill"))
		(l as OmniLight3D).light_energy = full * (fill + (1.0 - fill) * clampf(kk * 1.10, 0.0, 1.0))
	var sky := Vector3(0.663, 0.702, 0.933).lerp(Vector3(0.180, 0.220, 0.380), kk)
	var gnd := Vector3(0.851, 0.776, 0.784).lerp(Vector3(0.190, 0.170, 0.190), kk)
	for m in _mats_night:
		var sm := m as ShaderMaterial
		sm.set_shader_parameter("u_hemi_sky", sky)
		sm.set_shader_parameter("u_hemi_ground", gnd)
		sm.set_shader_parameter("u_hemi_intensity", lerpf(1.62, 0.62, kk))

# ============================================================ 进出（真开门，不走遮幕瞬移）
func is_inside(p: Vector3) -> bool:
	if p.y < F1 - 0.9 or p.y > C2 + 0.4:
		return false
	return p.x > IX0 - 0.25 and p.x < IX1 + 0.25 and p.z > IZ0 - 0.25 and p.z < IZ1 + 0.25

func is_door_open() -> bool:
	return _door_target > 0.5

# 门"真的可以让身体通过"了吗（宠物用它来判断能不能进出）
func door_ready() -> bool:
	return _door_anim > 0.92

func door_anim() -> float:
	return _door_anim

func open_door() -> void:
	_door_target = 1.0

func close_door() -> void:
	_door_target = 0.0

func toggle_door() -> void:
	_door_target = 0.0 if _door_target > 0.5 else 1.0

func _process(dt: float) -> void:
	if player == null:
		return
	# SAKURA_HOMETEST=1：无人值守自检（开门 + 站到门内），只用于跑图验证，不是玩法
	if not _auto and OS.has_environment("SAKURA_HOMETEST"):
		_auto = true
		open_door()
		_door_anim = 1.0
		player.call("set_pose", -11.05, 28.25, 90.0, -3.0, F1 + EYE)
		print("[homew3] hometest pose -> %s" % str(player.get("pos")))
	# SAKURA_DOORTEST=1：只把门推到全开（不改机位），用于拍"门开到位"的画面
	if not _doorinit and OS.has_environment("SAKURA_DOORTEST"):
		_doorinit = true
		open_door()
		_door_anim = 1.0
		_tick_door(1.0)
	_tick_door(dt)
	if not _probed and OS.has_environment("SAKURA_PROBE"):
		_probed = true
		var s := ""
		for i in range(15):
			var zz := 26.60 - 0.20 * i
			s += "z%.1f=%.2f " % [zz, float(player.call("ground_height", -10.90, zz, F1 + 3.5))]
		print("[probe] stair %s" % s)
		print("[probe] pos=(%.2f, %.2f, %.2f) yaw=%.0f" % [player.position.x, player.position.y, player.position.z,
			rad_to_deg(player.rotation.y)])
		print("[probe] landing=%.2f slabA=%.2f slabB=%.2f door=%.2f porch=%.2f yard=%.2f" % [
			float(player.call("ground_height", -10.925, 23.95, F2 + 1.0)),
			float(player.call("ground_height", -12.00, 25.00, F2 + 1.0)),
			float(player.call("ground_height", -10.90, 27.60, F2 + 1.0)),
			float(player.call("ground_height", -10.17, 28.25, F1 + 0.6)),
			float(player.call("ground_height", -9.20, 28.25, F1 + 0.6)),
			float(player.call("ground_height", -8.20, 28.25, GRADE + 0.6))])
	var p: Vector3 = player.get("pos")
	var dz: float = absf(p.z - 28.25)
	var near := dz < 1.85 and p.x > -12.10 and p.x < -8.00 and p.y < F2 - 0.4
	var want := 0
	if near:
		want = 2 if is_door_open() else 1
	if want != _prompt_state:
		_prompt_state = want
		_hint_cd = 0.0
	if want != 0 and _hint_cd <= 0.0 and hud != null:
		_hint_cd = 5.0
		hud.call("say", "按 E 开门 · 这是豆豆和团子的家" if want == 1 else "按 E 关门")
	var e := Input.is_key_pressed(KEY_E)
	var edge := e and not _e_prev
	_e_prev = e
	if _hint_cd > 0.0:
		_hint_cd -= dt
	if edge and near:
		toggle_door()
		if hud != null:
			hud.call("say", "门开了" if is_door_open() else "门关上了")

# 障子开合：手推 dt（不用 tween，无头跑图时才可靠）
func _tick_door(dt: float) -> void:
	if _door_a == null:
		return
	if absf(_door_anim - _door_target) < 0.001:
		_door_anim = _door_target
	else:
		var sp := dt / 0.55
		_door_anim = move_toward(_door_anim, _door_target, sp)
	var s := _door_anim
	_door_a.position.z = _door_a_z - 0.88 * s
	_door_b.position.z = _door_b_z + 0.88 * s
	if _dc_a != null:
		_dc_a["cz"] = _door_a.position.z + 0.44
	if _dc_b != null:
		_dc_b["cz"] = _door_b.position.z + 0.44
