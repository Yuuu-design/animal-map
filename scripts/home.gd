# 家：主人 + 两只狗的家。单层，4.4 x 10 m 的木造小町家，落在街道东侧小巷尽头
# （世界坐标 x 16.7..21.1 / z 19.0..29.0，站台在 z<0 一侧，这里是街道南段东侧）。
#
# 结构：玄关(土间) → 起居室(沙发/茶几/电视柜) → 厨房吧台 → 后院缘侧(樱花小树)
# 交互：朝街的推拉门 E 开关（自身带碰撞盒，进门不会卡在墙上）；夜间室内吊灯/门口灯自动亮。
# 画风：全部复用 shaders/toon.gdshader，屏幕空间描边由 world_root 的 composite 统一吃，几何自身不用描边。
#
# 碰撞：楼板 = WALK 顶面 0.70；四面墙 + 家具 = BOX；门板 = player.add_extra 的动态盒（开门时移除）。
# 这样玩家与宠物（pet.gd 用 player.ground_height）都能正确踩在地板上，不会掉到地形高度。
extends Node3D

const TOON := "res://shaders/toon.gdshader"

# ---- 地块（世界坐标，米）
const X0 := 16.70
const X1 := 21.10
const Z0 := 19.00
const Z1 := 29.00
const CX := 18.90          # 房屋中轴
const CZ := 24.00
const FLOOR_Y := 0.70      # 室内地面
const WALL_H := 2.60
const T := 0.16            # 墙厚
const EAVE_Y := 3.34
const RIDGE_Y := 4.32

# ---- 门洞（朝街的北墙）
const DOOR_X0 := 18.30
const DOOR_X1 := 19.50
const DOOR_H := 2.10

var player: Node = null
var hud: Node = null
var world: Node3D = null

var _mats := {}
var _lamps: Array = []          # 夜间点亮的灯
var _door_mesh: Node3D = null
var _door_open := false
var _door_col: Dictionary = {}
var _door_pos := Vector3(CX, 0.0, Z0)
var _hint_cd := 0.0
var _home_root: Node3D = null

# 宠物用的锚点（世界坐标）
var anchors := {}

func setup(p_world: Node3D, p_player: Node, p_hud: Node = null) -> void:
	world = p_world
	player = p_player
	hud = p_hud
	name = "Home"
	_build()
	anchors = {
		"bowl1": Vector3(17.35, FLOOR_Y, 28.15),
		"bowl2": Vector3(17.95, FLOOR_Y, 28.15),
		"bed1": Vector3(17.45, FLOOR_Y, 21.95),
		"bed2": Vector3(20.28, FLOOR_Y, 21.95),
		"sofa": Vector3(17.55, FLOOR_Y + 0.45, 23.60),
		"door_out": Vector3(CX, 0.0, Z0 - 0.9),
		"door_in": Vector3(CX, FLOOR_Y, Z0 + 0.9),
		"yard": Vector3(20.30, 0.55, 30.10),
		# 从街上走到门口的可行路线（小巷在 z≈14 开口，先北上到巷口，再东进、南下）
		# 宠物和玩家都靠碰撞体走，直线会被建筑挡住，所以必须给这条路点
		"route_in": [
			Vector3(3.6, 0.0, 14.2), Vector3(CX, 0.0, 14.2),
			Vector3(CX, 0.0, 16.6), Vector3(CX, 0.0, Z0 - 0.85),
			Vector3(CX, FLOOR_Y, Z0 + 0.95),
		],
	}
	print("[home] built at x %.1f..%.1f z %.1f..%.1f" % [X0, X1, Z0, Z1])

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
	return m

# ============================================================ 几何小工具
func _box(size: Vector3, pos: Vector3, mat: Material, rot_deg := Vector3.ZERO,
		parent: Node3D = null, collide := false) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	var p: Node3D = parent if parent != null else _home_root
	p.add_child(mi)
	mi.position = pos
	mi.rotation_degrees = rot_deg
	if collide:
		var r := deg_to_rad(rot_deg.y)
		player.call("add_box", pos.x, pos.z, size.x * 0.5, size.z * 0.5, pos.y - size.y * 0.5, pos.y + size.y * 0.5, r)
	return mi

func _cyl(r_top: float, r_bot: float, h: float, pos: Vector3, mat: Material,
		parent: Node3D = null, seg := 12) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = r_top
	cm.bottom_radius = r_bot
	cm.height = h
	cm.radial_segments = seg
	mi.mesh = cm
	mi.material_override = mat
	var p: Node3D = parent if parent != null else _home_root
	p.add_child(mi)
	mi.position = pos
	return mi

func _walk(cx: float, cz: float, hw: float, hd: float, top: float) -> void:
	player.call("add_walk", cx, cz, hw, hd, top)

func _lamp(pos: Vector3, color: Color, energy: float, rng: float, fill := 0.0, shadow := false) -> OmniLight3D:
	var l := OmniLight3D.new()
	l.light_color = color
	l.light_energy = energy * fill
	l.omni_range = rng
	l.omni_attenuation = 2.0   # 衰减快一点，灯光在地板上不会留下一圈硬边
	l.shadow_enabled = shadow
	l.position = pos
	l.set_meta("full", energy)
	l.set_meta("fill", fill)
	_home_root.add_child(l)
	_lamps.append(l)
	return l

# ============================================================ 建造
func _build() -> void:
	_home_root = Node3D.new()
	_home_root.name = "HomeRoot"
	add_child(_home_root)

	var c_plaster := _mat(Color(0.900, 0.876, 0.820), 0.06)
	var c_plaster2 := _mat(Color(0.835, 0.810, 0.760), 0.06)
	var c_wood := _mat(Color(0.470, 0.330, 0.230), 0.07)
	var c_wood_lt := _mat(Color(0.640, 0.480, 0.330), 0.07)
	var c_floor := _mat(Color(0.700, 0.545, 0.385), 0.05)
	var c_roof := _mat(Color(0.300, 0.335, 0.415), 0.05)
	var c_roof2 := _mat(Color(0.250, 0.280, 0.355), 0.05)
	var c_stone := _mat(Color(0.660, 0.650, 0.625), 0.06)
	var c_dark := _mat(Color(0.180, 0.170, 0.180), 0.04)
	var c_glass := _mat(Color(0.760, 0.845, 0.900), 0.02, 0.55)
	var c_warm := _mat(Color(1.000, 0.880, 0.650), 0.02, 0.90)
	var c_pink := _mat(Color(0.960, 0.740, 0.800), 0.05)
	var c_green := _mat(Color(0.480, 0.620, 0.400), 0.05)

	var W := X1 - X0
	var D := Z1 - Z0

	# ---------- 基础台基（把地面 0.39~0.67 的坡度吃掉）
	_box(Vector3(W + 0.30, FLOOR_Y, D + 0.30), Vector3(CX, FLOOR_Y * 0.5, CZ), c_stone, Vector3.ZERO, null, true)
	# 室内地板面层
	_box(Vector3(W - 0.05, 0.04, D - 0.05), Vector3(CX, FLOOR_Y + 0.02, CZ), c_floor)
	_walk(CX, CZ, W * 0.5, D * 0.5, FLOOR_Y)

	# ---------- 四面墙
	var wall_y := FLOOR_Y + WALL_H * 0.5
	# 北墙（朝街）：门洞两侧 + 过梁
	var nw_l := DOOR_X0 - X0
	var nw_r := X1 - DOOR_X1
	_box(Vector3(nw_l, WALL_H, T), Vector3(X0 + nw_l * 0.5, wall_y, Z0 + T * 0.5), c_plaster, Vector3.ZERO, null, true)
	_box(Vector3(nw_r, WALL_H, T), Vector3(X1 - nw_r * 0.5, wall_y, Z0 + T * 0.5), c_plaster, Vector3.ZERO, null, true)
	var lint := WALL_H - DOOR_H
	_box(Vector3(DOOR_X1 - DOOR_X0, lint, T), Vector3((DOOR_X0 + DOOR_X1) * 0.5, FLOOR_Y + DOOR_H + lint * 0.5, Z0 + T * 0.5), c_plaster, Vector3.ZERO, null, true)
	# 南墙 / 东墙 / 西墙
	_box(Vector3(W, WALL_H, T), Vector3(CX, wall_y, Z1 - T * 0.5), c_plaster, Vector3.ZERO, null, true)
	_box(Vector3(T, WALL_H, D - T * 2.0), Vector3(X0 + T * 0.5, wall_y, CZ), c_plaster2, Vector3.ZERO, null, true)
	_box(Vector3(T, WALL_H, D - T * 2.0), Vector3(X1 - T * 0.5, wall_y, CZ), c_plaster2, Vector3.ZERO, null, true)

	# 外墙腰线（木饰带）——北面要给门洞让位，不能横穿门扇
	var band_l := DOOR_X0 - X0
	var band_r := X1 - DOOR_X1
	_box(Vector3(band_l, 0.10, 0.06), Vector3(X0 + band_l * 0.5, FLOOR_Y + 0.55, Z0 + 0.02), c_wood)
	_box(Vector3(band_r, 0.10, 0.06), Vector3(DOOR_X1 + band_r * 0.5, FLOOR_Y + 0.55, Z0 + 0.02), c_wood)
	_box(Vector3(W + 0.06, 0.10, 0.06), Vector3(CX, FLOOR_Y + 0.55, Z1 - 0.02), c_wood)
	for x in [X0 + 0.02, X1 - 0.02]:
		_box(Vector3(0.06, 0.10, D + 0.06), Vector3(x, FLOOR_Y + 0.55, CZ), c_wood)

	# ---------- 屋顶（切妻，屋脊沿 z）
	var half := W * 0.5 + 0.42
	var rise := RIDGE_Y - EAVE_Y
	var slope_len := sqrt(half * half + rise * rise)
	var ang := rad_to_deg(atan2(rise, half))
	for s in [-1.0, 1.0]:
		var mi := _box(Vector3(slope_len, 0.12, D + 0.90),
			Vector3(CX + s * half * 0.5, (RIDGE_Y + EAVE_Y) * 0.5, CZ), c_roof,
			Vector3(0.0, 0.0, -s * ang))
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	_box(Vector3(0.16, 0.12, D + 0.94), Vector3(CX, RIDGE_Y + 0.02, CZ), c_roof)
	# 瓦楞：沿坡面走向的细肋
	var rib := _mat(Color(0.340, 0.375, 0.455), 0.05)
	for s in [-1.0, 1.0]:
		var n := 17
		for i in n:
			var zz := Z0 - 0.42 + (D + 0.84) * (float(i) / float(n - 1))
			_box(Vector3(slope_len - 0.12, 0.03, 0.05),
				Vector3(CX + s * half * 0.5, (RIDGE_Y + EAVE_Y) * 0.5 + 0.075, zz), rib,
				Vector3(0.0, 0.0, -s * ang))
	# 雨樋（檐口细管）
	for s in [-1.0, 1.0]:
		var gut := _cyl(0.045, 0.045, D + 0.86, Vector3(CX + s * (half + 0.02), EAVE_Y - 0.02, CZ), c_dark)
		gut.rotation_degrees = Vector3(90.0, 0.0, 0.0)
	# 山墙三角（PrismMesh，避免用方盒凑出白色箭头）
	for z in [Z0 + 0.05, Z1 - 0.05]:
		var pm := MeshInstance3D.new()
		var pmesh := PrismMesh.new()
		pmesh.size = Vector3(W + 0.84, rise, 0.12)   # 宽度跟屋面的半宽（W/2+0.42）对齐，否则山墙会从瓦面里顶出来
		pm.mesh = pmesh
		pm.material_override = c_plaster2
		_home_root.add_child(pm)
		pm.position = Vector3(CX, EAVE_Y + rise * 0.5, z)
	# 阁楼隔板（浅色天花，从室内看是天井板）
	_box(Vector3(W, 0.10, D - 0.20), Vector3(CX, EAVE_Y - 0.06, CZ), _mat(Color(0.905, 0.895, 0.870), 0.04))

	# ---------- 门（推拉门，两扇）
	var door := Node3D.new()
	door.name = "Door"
	_home_root.add_child(door)
	door.position = Vector3(CX, FLOOR_Y, Z0 + T * 0.5 + 0.02)
	var pw := (DOOR_X1 - DOOR_X0) * 0.5
	for i in 2:
		var px := -pw * 0.5 + pw * float(i)
		_box(Vector3(pw - 0.03, DOOR_H, 0.06), Vector3(px, DOOR_H * 0.5, 0.0), c_wood_lt, Vector3.ZERO, door)
		_box(Vector3(pw - 0.20, DOOR_H - 1.05, 0.02), Vector3(px, DOOR_H * 0.52, -0.05), c_glass, Vector3.ZERO, door)
		_box(Vector3(pw - 0.20, DOOR_H - 1.05, 0.02), Vector3(px, DOOR_H * 0.52, 0.05), c_glass, Vector3.ZERO, door)
		_box(Vector3(0.05, 0.34, 0.05), Vector3(px + (pw * 0.22 if i == 0 else -pw * 0.22), 1.02, -0.07), c_dark, Vector3.ZERO, door)
	_door_mesh = door
	# 门板碰撞（动态盒，开门时从 player.extra 摘掉）
	_door_col = player.call("add_extra", {
		"kind": 0, "cx": CX, "cz": Z0 + T * 0.5, "hw": (DOOR_X1 - DOOR_X0) * 0.5, "hd": 0.09,
		"y0": FLOOR_Y, "y1": FLOOR_Y + DOOR_H, "c": 1.0, "s": 0.0, "r": 0.0,
		"top": FLOOR_Y + DOOR_H, "ya": FLOOR_Y, "yb": FLOOR_Y + DOOR_H})
	# 门框 + 门牌 + 门灯
	_box(Vector3(DOOR_X1 - DOOR_X0 + 0.14, 0.10, 0.16), Vector3(CX, FLOOR_Y + DOOR_H + 0.05, Z0 + 0.02), c_wood)
	_box(Vector3(0.30, 0.16, 0.03), Vector3(DOOR_X1 + 0.34, FLOOR_Y + 1.62, Z0 + 0.01), c_wood_lt)
	_box(Vector3(0.10, 0.26, 0.10), Vector3(DOOR_X0 - 0.34, FLOOR_Y + 2.02, Z0 - 0.05), c_dark)
	_box(Vector3(0.09, 0.11, 0.09), Vector3(DOOR_X0 - 0.34, FLOOR_Y + 1.96, Z0 - 0.05), c_warm)
	_lamp(Vector3(DOOR_X0 - 0.34, FLOOR_Y + 1.90, Z0 - 0.30), Color(1.0, 0.86, 0.62), 0.95, 3.6)

	# ---------- 入户石阶（室外）
	_box(Vector3(1.74, 0.30, 0.46), Vector3(CX, 0.55, Z0 - 0.23), c_stone, Vector3.ZERO, null, true)   # 上一级，顶面与地板齐平
	_box(Vector3(1.74, 0.26, 0.38), Vector3(CX, 0.39, Z0 - 0.63), c_stone, Vector3.ZERO, null, true)   # 下一级
	_walk(CX, Z0 - 0.23, 0.87, 0.23, 0.70)
	_walk(CX, Z0 - 0.63, 0.87, 0.19, 0.52)
	_box(Vector3(2.00, 0.06, 0.26), Vector3(CX, 0.29, Z0 - 0.90), c_stone)

	# ---------- 窗（三面，凹窗 + 夜间暖光）
	_window(Vector3(X0 + 0.02, FLOOR_Y + 1.55, 24.60), Vector3(0.0, 90.0, 0.0), 1.30, 0.95, c_wood, c_glass, c_warm)
	_window(Vector3(X1 - 0.02, FLOOR_Y + 1.55, 24.60), Vector3(0.0, -90.0, 0.0), 1.30, 0.95, c_wood, c_glass, c_warm)
	_window(Vector3(17.90, FLOOR_Y + 1.60, Z1 - 0.02), Vector3(0.0, 0.0, 0.0), 1.60, 1.10, c_wood, c_glass, c_warm)

	# ---------- 室内：玄关
	_box(Vector3(1.15, 0.92, 0.40), Vector3(20.45, FLOOR_Y + 0.46, 19.45), c_wood, Vector3.ZERO, null, true)   # 鞋柜
	_box(Vector3(1.15, 0.05, 0.44), Vector3(20.45, FLOOR_Y + 0.94, 19.45), c_wood_lt)
	_box(Vector3(0.34, 0.02, 0.62), Vector3(18.90, FLOOR_Y + 0.01, 20.30), c_dark)                              # 地垫

	# ---------- 室内：起居室
	# 沙发（贴西墙）
	_box(Vector3(0.86, 0.36, 2.05), Vector3(17.28, FLOOR_Y + 0.18, 23.60), c_wood_lt, Vector3.ZERO, null, true)
	_box(Vector3(0.86, 0.14, 2.05), Vector3(17.28, FLOOR_Y + 0.42, 23.60), _mat(Color(0.600, 0.660, 0.720), 0.05))
	_box(Vector3(0.18, 0.62, 2.05), Vector3(16.94, FLOOR_Y + 0.62, 23.60), c_wood_lt)
	for dz in [-0.95, 0.95]:
		_box(Vector3(0.82, 0.46, 0.16), Vector3(17.30, FLOOR_Y + 0.55, 23.60 + dz), c_wood_lt)
	# 靠垫
	_box(Vector3(0.20, 0.34, 0.34), Vector3(17.10, FLOOR_Y + 0.66, 22.95), _mat(Color(0.930, 0.700, 0.640), 0.05), Vector3(0.0, 0.0, 12.0))
	_box(Vector3(0.20, 0.34, 0.34), Vector3(17.10, FLOOR_Y + 0.66, 24.25), _mat(Color(0.760, 0.820, 0.700), 0.05), Vector3(0.0, 0.0, -10.0))
	# 茶几
	_box(Vector3(1.05, 0.07, 1.55), Vector3(18.72, FLOOR_Y + 0.40, 23.60), c_wood_lt, Vector3.ZERO, null, true)
	for dx in [-0.42, 0.42]:
		for dz in [-0.62, 0.62]:
			_box(Vector3(0.07, 0.38, 0.07), Vector3(18.72 + dx, FLOOR_Y + 0.19, 23.60 + dz), c_wood)
	_box(Vector3(0.26, 0.06, 0.26), Vector3(18.72, FLOOR_Y + 0.46, 23.20), _mat(Color(0.880, 0.900, 0.880), 0.04))  # 茶杯
	_box(Vector3(0.30, 0.09, 0.42), Vector3(18.72, FLOOR_Y + 0.47, 24.00), _mat(Color(0.700, 0.560, 0.440), 0.05))  # 书
	# 地毯
	_box(Vector3(1.70, 0.015, 2.30), Vector3(18.55, FLOOR_Y + 0.02, 23.60), _mat(Color(0.780, 0.700, 0.640), 0.06))
	# 电视柜 + 电视（贴东墙）
	_box(Vector3(0.46, 0.52, 1.70), Vector3(20.72, FLOOR_Y + 0.26, 23.60), c_wood, Vector3.ZERO, null, true)
	_box(Vector3(0.06, 0.78, 1.34), Vector3(20.90, FLOOR_Y + 1.14, 23.60), c_dark)
	_box(Vector3(0.03, 0.70, 1.26), Vector3(20.86, FLOOR_Y + 1.14, 23.60), _mat(Color(0.420, 0.560, 0.640), 0.02, 0.35))
	_lamp(Vector3(20.60, FLOOR_Y + 1.10, 23.60), Color(0.66, 0.82, 0.95), 0.35, 1.30, 0.55)   # 电视冷光

	# ---------- 室内：厨房（南侧）
	_box(Vector3(1.90, 0.92, 2.30), Vector3(19.85, FLOOR_Y + 0.46, 27.35), _mat(Color(0.860, 0.845, 0.815), 0.05), Vector3.ZERO, null, true)   # 吧台
	_box(Vector3(2.00, 0.06, 2.40), Vector3(19.85, FLOOR_Y + 0.95, 27.35), c_wood_lt)                                                          # 台面
	_box(Vector3(0.52, 0.03, 0.40), Vector3(19.60, FLOOR_Y + 0.97, 27.05), _mat(Color(0.700, 0.740, 0.760), 0.03))                             # 水槽
	_cyl(0.10, 0.10, 0.03, Vector3(20.55, FLOOR_Y + 0.98, 26.60), c_dark)
	_cyl(0.10, 0.10, 0.03, Vector3(20.55, FLOOR_Y + 0.98, 27.15), c_dark)    # 灶
	_cyl(0.11, 0.11, 0.16, Vector3(19.15, FLOOR_Y + 1.02, 28.15), _mat(Color(0.860, 0.520, 0.360), 0.04))   # 汤锅
	_box(Vector3(0.90, 1.70, 0.72), Vector3(17.25, FLOOR_Y + 0.85, 27.00), _mat(Color(0.905, 0.910, 0.915), 0.04), Vector3.ZERO, null, true) # 冰箱
	_box(Vector3(0.86, 0.02, 0.68), Vector3(17.25, FLOOR_Y + 1.12, 27.00), _mat(Color(0.760, 0.770, 0.780), 0.04))
	# 吊柜 + 层板
	_box(Vector3(1.60, 0.34, 0.30), Vector3(19.90, FLOOR_Y + 1.86, 28.80), c_wood)
	_box(Vector3(0.34, 0.05, 1.10), Vector3(20.90, FLOOR_Y + 1.55, 26.60), c_wood_lt)

	# ---------- 室内：宠物角（两个窝 + 两个食盆 + 玩具筐）
	_pet_bed(Vector3(17.45, FLOOR_Y, 21.95), _mat(Color(0.780, 0.560, 0.640), 0.05))
	_pet_bed(Vector3(20.28, FLOOR_Y, 21.95), _mat(Color(0.600, 0.680, 0.780), 0.05))
	_pet_bowl(Vector3(17.35, FLOOR_Y, 28.15), _mat(Color(0.900, 0.640, 0.560), 0.05))
	_pet_bowl(Vector3(17.95, FLOOR_Y, 28.15), _mat(Color(0.620, 0.760, 0.860), 0.05))
	# 玩具筐
	_box(Vector3(0.62, 0.34, 0.46), Vector3(17.30, FLOOR_Y + 0.17, 20.10), _mat(Color(0.760, 0.640, 0.460), 0.06), Vector3.ZERO, null, true)
	_cyl(0.075, 0.075, 0.16, Vector3(17.20, FLOOR_Y + 0.40, 20.05), _mat(Color(0.940, 0.800, 0.500), 0.05))
	_cyl(0.07, 0.07, 0.14, Vector3(17.45, FLOOR_Y + 0.40, 20.16), _mat(Color(0.700, 0.860, 0.760), 0.05))

	# ---------- 顶灯（室内）
	_box(Vector3(0.42, 0.05, 0.42), Vector3(CX, FLOOR_Y + 2.46, 23.20), c_warm)
	_cyl(0.05, 0.05, 0.14, Vector3(CX, FLOOR_Y + 2.54, 23.20), c_dark)
	_lamp(Vector3(CX, FLOOR_Y + 2.30, 23.20), Color(1.0, 0.88, 0.70), 2.6, 8.0, 0.42)
	_box(Vector3(0.34, 0.05, 0.34), Vector3(19.90, FLOOR_Y + 2.46, 27.30), c_warm)
	_lamp(Vector3(19.90, FLOOR_Y + 2.30, 27.30), Color(1.0, 0.92, 0.78), 1.7, 5.6, 0.42)

	# ---------- 后院（缘侧 + 樱花 + 石灯 + 竹篱）
	var deck_y := 0.55
	_box(Vector3(W + 0.40, 0.14, 2.20), Vector3(CX, deck_y, Z1 + 1.20), c_wood_lt, Vector3.ZERO, null, true)
	_box(Vector3(W + 0.40, 0.14, 0.30), Vector3(CX, deck_y - 0.18, Z1 + 0.15), c_wood)
	_walk(CX, Z1 + 1.20, (W + 0.40) * 0.5, 1.10, deck_y + 0.07)
	# 樱花小树
	_cyl(0.10, 0.14, 1.60, Vector3(20.55, deck_y + 0.80, Z1 + 2.05), c_wood)
	for s in [[0.0, 1.95, 0.62], [0.42, 2.10, 0.50], [-0.40, 2.02, 0.46], [0.12, 2.35, 0.40]]:
		var mi := MeshInstance3D.new()
		var sm := SphereMesh.new()
		sm.radius = s[2]
		sm.height = s[2] * 1.7
		sm.radial_segments = 10
		sm.rings = 6
		mi.mesh = sm
		mi.material_override = c_pink
		_home_root.add_child(mi)
		mi.position = Vector3(20.55 + s[0], deck_y + s[1], Z1 + 2.05 + (s[0] * 0.6))
	# 石灯
	_cyl(0.13, 0.16, 0.62, Vector3(19.05, deck_y + 0.31, Z1 + 2.10), c_stone)
	_box(Vector3(0.34, 0.26, 0.30), Vector3(19.05, deck_y + 0.80, Z1 + 2.10), c_stone)
	_box(Vector3(0.18, 0.14, 0.16), Vector3(19.05, deck_y + 0.80, Z1 + 2.10), c_warm)
	_lamp(Vector3(19.05, deck_y + 0.80, Z1 + 2.10), Color(1.0, 0.82, 0.58), 0.85, 3.2)
	# 竹篱（后院边界）
	for i in 7:
		var px := X0 + 0.25 + float(i) * 0.62
		_box(Vector3(0.07, 1.05, 0.07), Vector3(px, deck_y + 0.52, Z1 + 2.85), _mat(Color(0.560, 0.640, 0.420), 0.06))
	_box(Vector3(W + 0.30, 0.06, 0.05), Vector3(CX, deck_y + 0.86, Z1 + 2.85), _mat(Color(0.560, 0.640, 0.420), 0.06))

	# ---------- 宅地：巷子尽头这 5 m 宽的一段是自家门前地，先铺装再加地界，
	#            否则房子看起来像直接长在柏油路中间
	var pave := _mat(Color(0.795, 0.782, 0.742), 0.05)
	for i in 5:
		var pz2 := 15.40 + float(i) * 0.90
		var gy2 := 0.028 * (pz2 - 5.0) + 0.020
		_box(Vector3(4.90, 0.05, 1.00), Vector3(18.50, gy2, pz2), pave)
	# 门柱 + 两侧矮栅栏（中间留 1.6 m 的通行口，正对大门）
	var c_post := _mat(Color(0.680, 0.655, 0.600), 0.06)
	var c_fence := _mat(Color(0.545, 0.430, 0.315), 0.06)
	for gx in [18.10, 19.70]:
		_box(Vector3(0.26, 1.10, 0.26), Vector3(gx, 0.028 * (15.15 - 5.0) + 0.55, 15.15), c_post, Vector3.ZERO, null, true)
		_box(Vector3(0.34, 0.07, 0.34), Vector3(gx, 0.028 * (15.15 - 5.0) + 1.10, 15.15), c_post)
	var gy3 := 0.028 * (15.15 - 5.0)
	_box(Vector3(1.90, 0.90, 0.09), Vector3(17.13, gy3 + 0.45, 15.15), c_fence, Vector3.ZERO, null, true)
	_box(Vector3(1.14, 0.90, 0.09), Vector3(20.33, gy3 + 0.45, 15.15), c_fence, Vector3.ZERO, null, true)
	for fx in [16.20, 17.13, 18.06, 20.33, 20.90]:
		_box(Vector3(0.10, 1.00, 0.13), Vector3(fx, gy3 + 0.50, 15.15), c_fence)
	# 房子西墙与邻居之间那条 0.6 m 的缝用绿篱填掉
	var c_hedge := _mat(Color(0.470, 0.610, 0.400), 0.06)
	_box(Vector3(0.50, 1.25, 9.60), Vector3(16.42, 0.028 * (24.0 - 5.0) + 0.62, 24.05), c_hedge, Vector3.ZERO, null, true)
	# 门口小邮箱
	_box(Vector3(0.07, 0.92, 0.07), Vector3(16.62, 0.028 * (16.30 - 5.0) + 0.46, 16.30), c_fence)
	_box(Vector3(0.26, 0.22, 0.34), Vector3(16.62, 0.028 * (16.30 - 5.0) + 1.02, 16.30), _mat(Color(0.720, 0.740, 0.760), 0.05))

	# ---------- 前院（小巷里的引导：石板 + 门前的花坛 + 灯笼）
	for i in 6:
		var pz := Z0 - 1.10 - float(i) * 0.62
		var gy := 0.028 * (pz - 5.0) + 0.015
		_box(Vector3(0.96, 0.06, 0.80), Vector3(CX + sin(float(i) * 1.7) * 0.06, gy, pz),
			_mat(Color(0.720, 0.710, 0.690), 0.06))
	_box(Vector3(0.70, 0.36, 0.70), Vector3(DOOR_X0 - 0.75, 0.52, Z0 - 0.85), c_stone)      # 花坛
	for s in [[-0.12, 0.06], [0.14, -0.10], [0.0, 0.18]]:
		var mi := MeshInstance3D.new()
		var sm := SphereMesh.new()
		sm.radius = 0.17
		sm.height = 0.30
		mi.mesh = sm
		mi.material_override = c_green
		_home_root.add_child(mi)
		mi.position = Vector3(DOOR_X0 - 0.75 + s[0], 0.76 + s[1] * 0.5, Z0 - 0.85 + s[1])
	# 门口小立牌
	_box(Vector3(0.08, 0.86, 0.08), Vector3(DOOR_X1 + 0.62, 0.72, Z0 - 1.05), c_wood)
	_box(Vector3(0.52, 0.32, 0.05), Vector3(DOOR_X1 + 0.62, 1.24, Z0 - 1.05), c_wood_lt)

	print("[home] nodes=%d lamps=%d" % [_home_root.get_child_count(), _lamps.size()])
	_props()

# 软装：让屋里像有人住，而不是空盒子
func _props() -> void:
	var c_wood := _mat(Color(0.470, 0.330, 0.230), 0.07)
	var c_dark := _mat(Color(0.180, 0.170, 0.180), 0.04)
	var c_frame := _mat(Color(0.520, 0.400, 0.300), 0.05)
	# 东墙挂画两幅
	_box(Vector3(0.04, 0.62, 0.86), Vector3(20.88, FLOOR_Y + 1.86, 22.40), c_frame)
	_box(Vector3(0.02, 0.52, 0.76), Vector3(20.84, FLOOR_Y + 1.86, 22.40), _mat(Color(0.720, 0.790, 0.860), 0.04))
	_box(Vector3(0.04, 0.46, 0.60), Vector3(20.88, FLOOR_Y + 1.92, 25.00), c_frame)
	_box(Vector3(0.02, 0.36, 0.50), Vector3(20.84, FLOOR_Y + 1.92, 25.00), _mat(Color(0.930, 0.820, 0.780), 0.04))
	# 挂钟（玄关侧墙）
	var clk := _cyl(0.19, 0.19, 0.05, Vector3(19.90, FLOOR_Y + 2.02, Z0 + 0.10), c_wood)
	clk.rotation_degrees = Vector3(90.0, 0.0, 0.0)
	var clk2 := _cyl(0.15, 0.15, 0.03, Vector3(19.90, FLOOR_Y + 2.02, Z0 + 0.16), _mat(Color(0.960, 0.955, 0.940), 0.03))
	clk2.rotation_degrees = Vector3(90.0, 0.0, 0.0)
	# 西窗窗帘
	for dz in [-0.86, 0.86]:
		_box(Vector3(0.10, 1.30, 0.30), Vector3(X0 + 0.16, FLOOR_Y + 1.62, 24.60 + dz), _mat(Color(0.855, 0.790, 0.720), 0.05))
	_box(Vector3(0.08, 0.06, 2.10), Vector3(X0 + 0.14, FLOOR_Y + 2.30, 24.60), c_wood)
	# 落地灯（沙发旁）
	_cyl(0.16, 0.18, 0.04, Vector3(16.95, FLOOR_Y + 0.02, 24.85), c_dark)
	_cyl(0.03, 0.03, 1.30, Vector3(16.95, FLOOR_Y + 0.67, 24.85), c_dark)
	_cyl(0.16, 0.10, 0.22, Vector3(16.95, FLOOR_Y + 1.38, 24.85), _mat(Color(0.860, 0.815, 0.720), 0.03, 0.70))
	_lamp(Vector3(16.95, FLOOR_Y + 1.40, 24.85), Color(1.0, 0.88, 0.66), 0.85, 3.0, 0.30)
	# 玄关拖鞋 + 屋角绿植
	_box(Vector3(0.22, 0.07, 0.34), Vector3(19.15, FLOOR_Y + 0.03, 20.55), _mat(Color(0.560, 0.640, 0.760), 0.04))
	_box(Vector3(0.22, 0.07, 0.34), Vector3(19.45, FLOOR_Y + 0.03, 20.55), _mat(Color(0.560, 0.640, 0.760), 0.04))
	_cyl(0.18, 0.14, 0.30, Vector3(20.70, FLOOR_Y + 0.15, 20.10), _mat(Color(0.760, 0.620, 0.520), 0.05))
	var leaf := _mat(Color(0.470, 0.640, 0.430), 0.05)
	for s in [[0.0, 0.55, 0.30], [0.16, 0.70, 0.22], [-0.14, 0.66, 0.20]]:
		var mi := MeshInstance3D.new()
		var sm := SphereMesh.new()
		sm.radius = s[2]
		sm.height = s[2] * 1.9
		mi.mesh = sm
		mi.material_override = leaf
		_home_root.add_child(mi)
		mi.position = Vector3(20.70 + s[0], FLOOR_Y + s[1], 20.10)
	# 地板上的玩具（球 + 骨头）
	var ball := _cyl(0.10, 0.10, 0.20, Vector3(18.20, FLOOR_Y + 0.10, 25.60), _mat(Color(0.940, 0.560, 0.480), 0.05))
	ball.rotation_degrees = Vector3(0.0, 0.0, 90.0)
	_box(Vector3(0.34, 0.09, 0.12), Vector3(19.60, FLOOR_Y + 0.05, 26.10), _mat(Color(0.930, 0.880, 0.780), 0.05), Vector3(0.0, 28.0, 0.0))

func _window(pos: Vector3, rot: Vector3, w: float, h: float, frame: Material, glass: Material, warm: Material) -> void:
	var g := Node3D.new()
	g.position = pos
	g.rotation_degrees = rot
	_home_root.add_child(g)
	_box(Vector3(w, h, 0.04), Vector3.ZERO, glass, Vector3.ZERO, g)
	_box(Vector3(w + 0.14, 0.09, 0.10), Vector3(0.0, h * 0.5, -0.03), frame, Vector3.ZERO, g)
	_box(Vector3(w + 0.14, 0.09, 0.10), Vector3(0.0, -h * 0.5, -0.03), frame, Vector3.ZERO, g)
	_box(Vector3(0.09, h, 0.10), Vector3(-w * 0.5 - 0.02, 0.0, -0.03), frame, Vector3.ZERO, g)
	_box(Vector3(0.09, h, 0.10), Vector3(w * 0.5 + 0.02, 0.0, -0.03), frame, Vector3.ZERO, g)
	_box(Vector3(0.06, h, 0.06), Vector3(0.0, 0.0, -0.02), frame, Vector3.ZERO, g)
	_box(Vector3(w - 0.06, 0.04, 0.04), Vector3(0.0, 0.0, -0.04), warm, Vector3.ZERO, g)

func _pet_bed(pos: Vector3, col: Material) -> void:
	_box(Vector3(1.18, 0.10, 0.98), pos + Vector3(0.0, 0.05, 0.0), col, Vector3.ZERO, null, true)
	_box(Vector3(1.24, 0.22, 0.10), pos + Vector3(0.0, 0.16, -0.49), col)
	_box(Vector3(1.24, 0.22, 0.10), pos + Vector3(0.0, 0.16, 0.49), col)
	_box(Vector3(0.10, 0.22, 0.90), pos + Vector3(-0.57, 0.16, 0.0), col)
	_box(Vector3(0.10, 0.22, 0.90), pos + Vector3(0.57, 0.16, 0.0), col)
	_box(Vector3(1.06, 0.07, 0.84), pos + Vector3(0.0, 0.11, 0.0), _mat(Color(0.960, 0.930, 0.900), 0.04))

func _pet_bowl(pos: Vector3, col: Material) -> void:
	_cyl(0.17, 0.13, 0.09, pos + Vector3(0.0, 0.045, 0.0), col, null, 14)
	_cyl(0.12, 0.10, 0.03, pos + Vector3(0.0, 0.10, 0.0), _mat(Color(0.520, 0.400, 0.320), 0.04), null, 14)

# ============================================================ 运行时
func door_open() -> bool:
	return _door_open

func open_door() -> void:
	if not _door_open:
		_set_door(true)

func _set_door(open: bool) -> void:
	if _door_open == open:
		return
	_door_open = open
	if _door_mesh != null:
		var tx := (_door_mesh as Node3D).position
		tx.x = CX + (1.12 if open else 0.0)
		(_door_mesh as Node3D).position = tx
	if open:
		player.call("del_extra", _door_col)
	else:
		player.call("add_extra", _door_col)
	if hud != null:
		hud.call("say", "门：" + ("已拉开" if open else "已关上"))

func _process(delta: float) -> void:
	_hint_cd = maxf(0.0, _hint_cd - delta)
	if player == null:
		return
	var pp_raw = player.get("pos")
	var pp: Vector3 = pp_raw if pp_raw is Vector3 else (player as Node3D).global_position
	# 走到门口提示 + E 开关
	var near_door := pp.distance_to(Vector3(CX, pp.y, Z0)) < 2.0
	if near_door and _hint_cd <= 0.0 and hud != null:
		hud.call("say", "E：开 / 关门   ·   家")
		_hint_cd = 6.0
	if near_door and Input.is_key_pressed(KEY_E) and not _e_prev:
		_set_door(not _door_open)
	_e_prev = Input.is_key_pressed(KEY_E)

var _e_prev := false

# 夜间开关：daynight.gd 调用，0=白天 1=夜晚。fill>0 的灯白天也留一点，室内不至于死黑。
func set_night(k: float) -> void:
	for l in _lamps:
		var full := float(l.get_meta("full"))
		var fill := float(l.get_meta("fill"))
		(l as OmniLight3D).light_energy = full * (fill + (1.0 - fill) * clampf(k * 1.10, 0.0, 1.0))

func is_inside(p: Vector3) -> bool:
	# 只判水平范围：玩家的 y 在不同步进下可能还停在台基/台阶上，用高度卡边界会漏判
	return p.x > X0 + 0.05 and p.x < X1 - 0.05 and p.z > Z0 + 0.10 and p.z < Z1 - 0.05
